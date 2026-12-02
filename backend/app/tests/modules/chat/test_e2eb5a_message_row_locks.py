"""Message writes must work with joined sender loading and PostgreSQL row locks.

The same assertions are exercised by the migrated disposable E2E harness and
normal pytest collection. No production configuration or notification mock.
"""
from uuid import uuid4
import pytest
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.core.enums.chat_enums import MessageType, MessageStatus, MessagePriority
from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
from app.modules.chat.models.message_model import Message
from app.core.notifications.models.notification_models import Notification

CASES = ('create_and_deduplicate', 'edit_and_read_watermark', 'delete_and_ownership')


class UnexpectedStatus(AssertionError):
    def __init__(self, method, route, expected, actual):
        self.method, self.route, self.expected, self.actual = method, route, expected, actual
        super().__init__(f'{method} {route}: expected {expected}, got {actual}')


def exercise(app, clinic_id, doctor_id, nurse_id, case):
    assert app.testing and app.config['CHAT_G_NOTIFICATIONS_STAGED_ENABLED'] is True
    assert case in CASES
    client = app.test_client()
    headers = {}
    for uid in (doctor_id, nurse_id):
        with app.test_request_context():
            user = db.session.get(User, uid)
            pair = issue_auth_tokens(user, clinic_context_id=clinic_id)
            assert pair['clinic_context_id'] == clinic_id
            headers[uid] = {'Authorization': 'Bearer ' + pair['access_token']}

    def request(uid, method, route, expected, body=None, key=None):
        h = dict(headers[uid])
        if key is not None:
            h['Idempotency-Key'] = key
        response = client.open('/api/v1/' + route, method=method, headers=h, json=body)
        if response.status_code != expected:
            raise UnexpectedStatus(method, route, expected, response.status_code)
        payload = response.get_json()
        assert isinstance(payload, dict)
        assert payload['success'] is (expected < 400)
        return payload

    def data(*args, **kwargs):
        return request(*args, **kwargs)['data']

    title = 'Synthetic row lock regression ' + uuid4().hex
    group = data(doctor_id, 'POST', 'chat/conversations', 201, {
        'conversation_type': 'group', 'title': title,
        'participant_user_ids': [nurse_id],
    })
    cid = group['id']
    base = f'chat/conversations/{cid}'
    assert group['clinic_id'] == clinic_id
    request(nurse_id, 'GET', base, 404)
    invites = data(nurse_id, 'GET', 'chat/management/invitations?per_page=100', 200)['items']
    invitation, = [x for x in invites if x['conversation_id'] == cid]
    assert data(nurse_id, 'POST', f"chat/management/invitations/{invitation['id']}/respond", 200,
                {'status': 'accepted'})['status'] == 'accepted'

    if case == 'create_and_deduplicate':
        key = 'B5R03-' + uuid4().hex
        body = {'content': 'Synthetic lock regression create'}
        row = data(doctor_id, 'POST', base + '/messages', 201, body, key)
        mid = row['id']
        assert row['status'] == 'pending' and row['sender_id'] == doctor_id
        assert data(doctor_id, 'POST', base + '/messages', 201, body, key)['id'] == mid
        request(doctor_id, 'POST', base + '/messages', 409, {'content': 'Different payload'}, key)
        assert data(nurse_id, 'GET', f'chat/messages/{mid}', 200)['content'] == body['content']
        history = request(nurse_id, 'GET', base + '/messages', 200)
        assert history['total'] == 1 and [x['id'] for x in history['data']] == [mid]
        with app.app_context():
            alerts = db.session.scalars(db.select(Notification).where(
                Notification.clinic_id == clinic_id,
                Notification.reference_type == 'chat_message',
                Notification.reference_id == mid)).all()
            assert len(alerts) == 1 and alerts[0].user_id == nurse_id
            assert alerts[0].message == 'Open Clinic System Pro to verify the current status.'
        return

    # Seed an independent message so that edit/delete reproduce their own
    # locking bug even on the original broken message-create implementation.
    with app.app_context():
        seed = Message(clinic_id=clinic_id, conversation_id=cid, sender_id=doctor_id,
                       message_type=MessageType.TEXT, status=MessageStatus.PENDING,
                       priority=MessagePriority.NORMAL, content='Synthetic original')
        db.session.add(seed); db.session.flush(); mid = seed.id; db.session.commit()
    path = f'chat/messages/{mid}'
    if case == 'edit_and_read_watermark':
        assert data(nurse_id, 'GET', base + '/unread', 200)['unread_count'] == 0
        request(nurse_id, 'POST', base + '/read', 409, {'last_read_message_id': mid})
        changed = data(doctor_id, 'PATCH', path, 200, {'content': 'Synthetic edited'})
        assert changed['status'] == 'edited' and changed['content'] == 'Synthetic edited'
        request(nurse_id, 'PATCH', path, 422, {'content': 'Unauthorized edit'})
        assert data(nurse_id, 'GET', path, 200)['content'] == 'Synthetic edited'
        assert data(nurse_id, 'GET', base + '/unread', 200)['unread_count'] == 1
        assert data(nurse_id, 'POST', base + '/read', 200,
                    {'last_read_message_id': mid})['last_read_message_id'] == mid
        assert data(nurse_id, 'GET', base + '/unread', 200)['unread_count'] == 0
    else:
        # Unauthorized actor is checked with the same locked lookup.
        request(nurse_id, 'DELETE', path, 422)
        assert data(doctor_id, 'GET', path, 200)['status'] == 'pending'
        assert data(doctor_id, 'DELETE', path, 200)['status'] == 'deleted'
        request(doctor_id, 'DELETE', path, 409)
        with app.app_context():
            row = db.session.get(Message, mid)
            assert row.status == MessageStatus.DELETED and row.deleted_at is not None


@pytest.mark.parametrize('case', CASES)
def test_message_row_lock_lifecycle(app, clinic, make_staff, case):
    app.config['CHAT_G_NOTIFICATIONS_STAGED_ENABLED'] = True
    staff = [make_staff(clinic, role=r) for r in (Role.DOCTOR, Role.NURSE)]
    ids = [s.user_id for s in staff]
    cid = clinic.id
    for s in staff:
        u = s.user
        db.session.add(TenantMembership(user_id=u.id, organization_id=clinic.organization_id,
                                        role='member', is_active=True, status='active'))
        db.session.flush()
        db.session.add(ClinicMembership(user_id=u.id, organization_id=clinic.organization_id,
                                        clinic_id=cid, role=u.role.value, is_active=True))
    db.session.commit()
    exercise(app, cid, *ids, case)
