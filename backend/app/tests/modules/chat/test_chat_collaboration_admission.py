"""Focused CHAT-C admission proof using existing real app/database fixtures."""
import pytest

from app.core.auth.user.models.user_model import User
from app.core.enums.chat_enums import ConversationStatus, ConversationType, ParticipantStatus
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import NotFoundError
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.services.collaboration_admission_service import require_collaboration_context
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.tests.modules.chat.test_chat_management_boundary import context, create, data, grant, pending, ROOT
from app.tests.modules.chat.test_case_chat_membership_sync_and_guard import _case, _assign, _end


def check(clinic_id, conversation_id, user_id):
    return require_collaboration_context(clinic_id=clinic_id, conversation_id=conversation_id,
                                         user_id=user_id)


def test_pending_invitation_is_not_admission_then_accept(client, context, clinic, db):
    row, invite = pending(client, context)
    a, b, _, _ = context[0]
    assert check(clinic.id, row['id'], a.user_id).admission_id is None
    with pytest.raises(NotFoundError):
        check(clinic.id, row['id'], b.user_id)
    data(client.post(ROOT+f'/management/invitations/{invite["id"]}/respond',
                     headers=context[1][1], json={'status':'accepted'}))
    admitted = check(clinic.id, row['id'], b.user_id)
    assert admitted.user_id == b.user_id and admitted.patient_id is None
    assert admitted.conversation_id == row['id']
    assert db.session.get(ConversationParticipant, admitted.participant_id).status == ParticipantStatus.ACCEPTED


@pytest.mark.parametrize('kind', ['direct', 'group'])
def test_ordinary_owner_can_start_context(client, context, clinic, kind):
    row = create(client, context, kind)
    actor = context[0][0].user_id
    result = check(clinic.id, row['id'], actor)
    assert result.clinic_id == clinic.id and result.user_id == actor
    assert result.admission_id is None and result.patient_id is None


@pytest.mark.parametrize('actor_index', [2, 3])
def test_nonmember_or_foreign_staff_denied(client, context, clinic, actor_index):
    row = create(client, context)
    with pytest.raises(NotFoundError, match='Collaboration unavailable'):
        check(clinic.id, row['id'], context[0][actor_index].user_id)


def test_wrong_effective_clinic_denied(client, context):
    row = create(client, context)
    a, _, _, foreign = context[0]
    with pytest.raises(NotFoundError):
        check(foreign.clinic_id, row['id'], a.user_id)


@pytest.mark.parametrize('state', [ConversationStatus.ARCHIVED, ConversationStatus.CLOSED])
def test_inactive_conversation_denied(client, context, clinic, db, state):
    row = create(client, context)
    actor = context[0][0].user_id
    db.session.get(Conversation, row['id']).status = state
    db.session.commit()
    with pytest.raises(NotFoundError):
        check(clinic.id, row['id'], actor)


@pytest.mark.parametrize('change', ['membership', 'tenant', 'staff', 'participant', 'role'])
def test_revalidation_denies_revoked_or_invalid_authority(client, context, clinic, db, change):
    row = create(client, context)
    a = context[0][0]
    result = check(clinic.id, row['id'], a.user_id)
    if change in ('membership', 'role'):
        membership = db.session.execute(db.select(ClinicMembership).where(
            ClinicMembership.user_id == a.user_id, ClinicMembership.clinic_id == clinic.id)).scalar_one()
        if change == 'membership':
            membership.is_active = False
        else:
            membership.role = 'nurse'
    elif change == 'tenant':
        membership = db.session.execute(db.select(TenantMembership).where(
            TenantMembership.user_id == a.user_id, TenantMembership.organization_id == clinic.organization_id)).scalar_one()
        membership.is_active = False
    elif change == 'staff':
        a.status = StaffStatus.SUSPENDED
    else:
        db.session.get(ConversationParticipant, result.participant_id).status = ParticipantStatus.REMOVED
    db.session.commit()
    with pytest.raises(NotFoundError):
        check(clinic.id, row['id'], a.user_id)


def test_case_assignment_required_even_with_accepted_membership(clinic, db, make_patient,
        make_staff, make_conversation, make_conversation_participant, make_clinic_settings):
    ids = _case(clinic, make_patient, make_staff)
    _assign(ids, 'primary_doctor', ids['doctor'])
    _assign(ids, 'primary_nurse', ids['nurse'])
    make_clinic_settings(clinic=clinic, feature_flags={'chat_enabled':True})
    doctor = db.session.get(User, ids['doctor_user'])
    nurse = db.session.get(User, ids['nurse_user'])
    admin = db.session.get(User, ids['admin'])
    for u in (doctor, nurse, admin):
        grant(db, clinic, u)
    c = make_conversation(clinic, doctor, conversation_type=ConversationType.PATIENT,
                          patient_id=ids['patient'])
    db.session.add(AdmissionCaseConversation(clinic_id=clinic.id, patient_id=ids['patient'],
        admission_id=ids['admission'], conversation_id=c.id, linked_by_user_id=admin.id))
    for u in (doctor, nurse, admin):
        make_conversation_participant(clinic, c, u, status=ParticipantStatus.ACCEPTED)
    db.session.commit()
    for u in (doctor, nurse):
        result = check(clinic.id, c.id, u.id)
        assert result.admission_id == ids['admission'] and result.patient_id == ids['patient']
    with pytest.raises(NotFoundError):
        check(clinic.id, c.id, admin.id)
    _end(ids, 'primary_doctor')
    with pytest.raises(NotFoundError):
        check(clinic.id, c.id, doctor.id)
    assert check(clinic.id, c.id, nurse.id).admission_id == ids['admission']
    # Guard must not rewrite case membership or imply clinical record access.
    row = db.session.execute(db.select(ConversationParticipant).where(
        ConversationParticipant.conversation_id == c.id,
        ConversationParticipant.user_id == doctor.id)).scalar_one()
    assert row.status == ParticipantStatus.ACCEPTED


def test_unlinked_legacy_patient_context_denied(client, context, clinic, db, make_patient):
    row = create(client, context, 'group')
    c = db.session.get(Conversation, row['id'])
    c.patient_id = make_patient(clinic).id
    db.session.commit()
    with pytest.raises(NotFoundError):
        check(clinic.id, row['id'], context[0][0].user_id)


@pytest.mark.parametrize('invalid', [True, 0, -1, '1'])
def test_invalid_identity_rejected_without_db(invalid):
    with pytest.raises(NotFoundError):
        check(1, 1, invalid)
