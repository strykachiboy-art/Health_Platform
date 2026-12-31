"""Focused staged scheduler and live-inbox contract tests."""
from datetime import datetime, timezone, timedelta
from unittest.mock import Mock
import pytest
from app.extensions import celery
from app.core.enums.role_enums import Role
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events
from app.core.notifications.services import stock_schedule_service as stock, live_notification_service as live
from app.modules.chat.models.chat_outbox_model import ChatOutbox
from app.modules.chat.tasks import chat_outbox_task as worker
from app.modules.chat.realtime.chat_socket import user_room
from app.modules.inventory.models.inventory_model import InventoryItem, InventoryBatch
from app.tests.modules.chat.test_chat_management_boundary import grant, context, ROOT, data
from app.tests.modules.chat.test_chat_live_session import ready, start, action
from app.tests.modules.blood_bank.test_inventory_closed_loop import bb

@pytest.fixture(autouse=True)
def stage(app):
    app.config['NOTIFY_01_STAGED_ENABLED']=True
    app.config['NOTIFY_03_STOCK_SCHEDULE_ENABLED']=True
    app.config['NOTIFY_03_LIVE_ENABLED']=True


def test_schedule_registered_and_default_off(app):
    assert celery.conf.beat_schedule['scan-staged-stock-notifications-hourly']['task']=='scan_staged_stock_notifications'
    app.config['NOTIFY_03_STOCK_SCHEDULE_ENABLED']=False
    assert stock.scan_staged_stock_notifications.run()=={'clinics':0,'created':0}


def test_scheduled_inventory_real_rows_and_retry(db,clinic,make_staff,make_clinic):
    staff=make_staff(clinic,role=Role.PHARMACIST); grant(db,clinic,staff.user)
    other=make_clinic(); foreign=make_staff(other,role=Role.PHARMACIST); grant(db,other,foreign.user)
    item=InventoryItem(clinic_id=clinic.id,name='Synthetic stock',quantity_on_hand=2,reorder_level=0)
    db.session.add(item); db.session.flush()
    db.session.add(InventoryBatch(item_id=item.id,batch_number='synthetic',quantity_on_hand=2,
        expiry_date=datetime.now(timezone.utc).date()+timedelta(days=2),is_active=True))
    db.session.commit()
    assert stock.scan_staged_stock_notifications.run()['created']==1
    assert stock.scan_staged_stock_notifications.run()['created']==0
    rows=db.session.query(Notification).filter(Notification.reference_type.like('inventory_expiring%')).all()
    assert len(rows)==1 and rows[0].user_id==staff.user_id and rows[0].clinic_id==clinic.id


def test_live_opaque_transaction_and_egress_revocation(db,clinic,make_staff,monkeypatch):
    staff=make_staff(clinic,role=Role.PHARMACIST); membership=grant(db,clinic,staff.user); db.session.commit()
    assert len(events.emit('inventory_low_stock',clinic.id,101))==1
    assert db.session.query(ChatOutbox).filter_by(event_type=live.EVENT).count()==1
    db.session.rollback()
    assert db.session.query(ChatOutbox).filter_by(event_type=live.EVENT).count()==0
    assert len(events.emit('inventory_low_stock',clinic.id,101))==1
    db.session.commit()
    row=db.session.query(ChatOutbox).filter_by(event_type=live.EVENT).one()
    from app.tests.saas.socket_session_test_support import registered_room
    room=registered_room(staff.user,clinic.id)
    emit=Mock(); monkeypatch.setattr(live.socketio,'emit',emit)
    worker._emit_outbox_event(row)
    emit.assert_called_once_with(live.EVENT,{'kind':'inbox_changed'},room=room,namespace='/chat')
    emit.reset_mock(); membership.is_active=False; db.session.commit()
    worker._emit_outbox_event(row); emit.assert_not_called()


def test_incoming_only_recipient_and_current_state(client,ready):
    s=start(client,ready)
    def incoming(i):
        return data(client.get(ROOT+'/live-sessions/incoming',headers=ready[2][i]))['items']
    assert incoming(0)==[] and incoming(2)==[]
    assert incoming(1)==[{'id':s['id'],'version':s['version'],'ring_deadline':s['ring_deadline']}]
    assert action(client,ready,s,'cancel').status_code==200
    assert incoming(1)==[]


def test_expired_call_does_not_ring(client,ready):
    s=start(client,ready)
    ready[3][0]=s['ring_deadline']+1
    assert data(client.get(ROOT+'/live-sessions/incoming',headers=ready[2][1]))['items']==[]


def test_actual_password_signin_new_installation_only(app,db,clinic,make_staff):
    from uuid import uuid4
    from app.core.auth.user.models.user_model import UserLoginInstallation
    from app.core.auth.user.services.user_service import authenticate_user
    from app.core.exceptions import ValidationError
    staff=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,staff.user); db.session.commit()
    app.config['NOTIFY_03_LOGIN_INSTALLATION_ENABLED']=True
    raw=str(uuid4())
    with app.test_request_context(headers={'X-CSP-Installation-ID':raw}):
        with pytest.raises(ValidationError):
            authenticate_user(staff.user.email,'wrong-password')
        assert db.session.query(UserLoginInstallation).count()==0
        assert authenticate_user(staff.user.email,'supersecret')['access_token']
        assert authenticate_user(staff.user.email,'supersecret')['access_token']
    with app.test_request_context():
        authenticate_user(staff.user.email,'supersecret')
    assert db.session.query(UserLoginInstallation).count()==1
    record=db.session.query(UserLoginInstallation).one()
    assert len(record.installation_digest)==64 and raw not in record.installation_digest
    ns=db.session.query(Notification).filter(Notification.reference_type.like('new_installation_signin%')).all()
    assert len(ns)==1 and ns[0].user_id==staff.user_id and ns[0].clinic_id==clinic.id
    with app.test_request_context(headers={'X-CSP-Installation-ID':str(uuid4())}):
        authenticate_user(staff.user.email,'supersecret')
    assert db.session.query(UserLoginInstallation).count()==2
    assert db.session.query(Notification).filter(Notification.reference_type.like('new_installation_signin%')).count()==2


def test_actual_password_change_reports_revocation(app,db,clinic,make_staff,monkeypatch):
    from app.core.auth.user.services import password_security_service as passwords
    staff=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,staff.user); db.session.commit()
    monkeypatch.setattr(passwords,'_assert_change_password_attempt_allowed',lambda user_id:None)
    monkeypatch.setattr(passwords,'_clear_change_password_failures',lambda user_id:None)
    previous=staff.user.token_version
    passwords.change_password(user_id=staff.user_id,current_password='supersecret',
        new_password='NewStrongPass123!',confirm_password='NewStrongPass123!',ip_address='127.0.0.1')
    assert staff.user.token_version==previous+1
    row=db.session.query(Notification).filter(Notification.reference_type.like('credential_changed%')).one()
    assert row.user_id==staff.user_id and 'sessions revoked' in row.title


def test_scheduled_blood_expiry_and_threshold(app,db,bb,make_staff):
    from app.tests.modules.blood_bank.test_inventory_closed_loop import supplier, receive
    from app.modules.blood_bank.models.blood_bank_model import BloodStockThreshold
    release=bb['release']; lab=bb['lab_tech']; clinic=bb['clinic']
    grant(db,clinic,release.user); grant(db,clinic,lab.user)
    outsider=make_staff(clinic,role=Role.LAB_TECHNICIAN); grant(db,clinic,outsider.user)
    db.session.commit()
    unit=receive(bb,supplier(bb))
    admin=make_staff(clinic,role=Role.ADMIN); grant(db,clinic,admin.user)
    db.session.add(BloodStockThreshold(clinic_id=clinic.id,product_type=unit.product_type,
        blood_type=unit.blood_type,minimum_units=2,critical_units=1,updated_by_staff_id=admin.id))
    db.session.commit()
    assert stock.scan_blood_clinic(clinic.id)==2
    assert stock.scan_blood_clinic(clinic.id)==0
    soon=db.session.query(Notification).filter(Notification.reference_type.like('blood_expiring%')).one()
    low=db.session.query(Notification).filter(Notification.reference_type.like('blood_stock_critical%')).one()
    assert soon.user_id==release.user_id and low.user_id==lab.user_id
    assert unit.status=='quarantined'


def test_autonomous_missed_call(app,client,ready,db):
    app.config['CHAT_G_NOTIFICATIONS_STAGED_ENABLED']=True
    s=start(client,ready)
    ready[3][0]=s['ring_deadline']+1
    result=live.reconcile_staged_due_calls.run()
    assert result=={'checked':1,'reconciled':1,'unavailable':0}
    from app.modules.chat.models.live_session_model import LiveSession
    assert db.session.get(LiveSession,s['id']).status=='missed'
    assert db.session.query(Notification).filter_by(reference_type='chat_missed_call',reference_id=s['id']).count()==2
    assert live.reconcile_staged_due_calls.run()['checked']==0


def test_security_rotation_reason_and_no_revoked_membership_leak(db,clinic,make_staff):
    from app.core.auth.user.services.token_service import revoke_user_tokens
    staff=make_staff(clinic,role=Role.DOCTOR); membership=grant(db,clinic,staff.user);db.session.commit()
    revoke_user_tokens(staff.user_id);db.session.commit()
    assert db.session.query(Notification).filter(Notification.reference_type.like('session_%')).count()==0
    revoke_user_tokens(staff.user_id,reason='membership_revoked');db.session.commit()
    row=db.session.query(Notification).filter(Notification.reference_type.like('session_membership_revoked%')).one()
    assert row.user_id==staff.user_id
    membership.is_active=False
    revoke_user_tokens(staff.user_id,reason='membership_revoked');db.session.commit()
    assert db.session.query(Notification).filter(Notification.reference_type.like('session_membership_revoked%')).count()==1


def test_actual_staff_leave_and_payroll(db,clinic,make_staff):
    from datetime import date
    from decimal import Decimal
    from app.core.enums.staff_enums import LeaveType
    from app.modules.staff.services import staff_service as svc
    staff=make_staff(clinic,role=Role.NURSE); grant(db,clinic,staff.user)
    admin=make_staff(clinic,role=Role.ADMIN); grant(db,clinic,admin.user); db.session.commit()
    d=date.today()+timedelta(days=2)
    first=svc.request_leave(clinic.id,staff.id,staff.user_id,LeaveType.ANNUAL,d,d)
    svc.approve_leave_request(first.id,clinic.id,admin.user_id)
    d+=timedelta(days=2)
    second=svc.request_leave(clinic.id,staff.id,staff.user_id,LeaveType.ANNUAL,d,d)
    svc.reject_leave_request(second.id,clinic.id,admin.user_id,reason='Synthetic reason')
    payroll=svc.create_payroll_record(clinic.id,staff.id,d,d+timedelta(days=10),Decimal('100.00'),currency='NGN')
    svc.mark_payroll_paid(payroll.id,clinic.id)
    for event,ref in [('leave_approved',first.id),('leave_rejected',second.id),('payroll_paid',payroll.id)]:
        row=db.session.query(Notification).filter_by(reference_type=event,reference_id=ref).one()
        assert row.user_id==staff.user_id and row.clinic_id==clinic.id


def test_actual_pharmacy_dispensing_and_consultation_cancellation(db,clinic,make_staff,make_user,make_patient,make_drug,make_prescription,make_prescription_item,make_drug_batch):
    from app.modules.pharmacy.services import pharmacy_service as pharmacy
    from app.modules.consultation.services import consultation_service as consult
    user=make_user(clinic,role=Role.PATIENT); patient=make_patient(clinic,user_id=user.id)
    doctor=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,doctor.user)
    pharmacist=make_staff(clinic,role=Role.PHARMACIST); grant(db,clinic,pharmacist.user)
    prescription=make_prescription(clinic,patient,doctor)
    drug=make_drug(clinic); item=make_prescription_item(prescription,drug,quantity=30)
    batch=make_drug_batch(clinic,drug,quantity_on_hand=100);db.session.commit()
    record=pharmacy.create_dispense_record(clinic_id=clinic.id,prescription_id=prescription.id,
        dispensed_by_id=pharmacist.id,items=[{'prescription_item_id':item.id,'batch_id':batch.id,'quantity':10}])
    row=db.session.query(Notification).filter_by(reference_type='pharmacy_dispensed',reference_id=record.id).one()
    assert row.user_id==user.id
    c=consult.start_consultation(clinic.id,patient.id,doctor.id,chief_complaint='Synthetic private text')
    consult.cancel_consultation(c.id,clinic.id,reason='Synthetic')
    row=db.session.query(Notification).filter_by(reference_type='consultation_cancelled',reference_id=c.id).one()
    assert row.user_id==user.id
