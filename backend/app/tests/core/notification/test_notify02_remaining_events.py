"""Staged notification extension proofs; no real provider or patient data."""
from datetime import date, timedelta
import pytest
from app.core.enums.role_enums import Role
from app.core.enums.notification_enums import NotificationChannel
from app.core.enums.hie_enums import HIEOperation, HIESubmissionStatus
from app.core.auth.user.services import user_device_service as devices
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events, inventory_expiry_service as expiry
from app.modules.hie.models.hie_model import HIEIntegration, HIESubmission
from app.modules.hie.services import hie_service as hie
from app.modules.inventory.models.inventory_model import InventoryItem, InventoryBatch
from app.modules.prescription.services import prescription_service as prescriptions
from app.tests.modules.chat.test_chat_management_boundary import grant

@pytest.fixture(autouse=True)
def stage(app):
    app.config['NOTIFY_01_STAGED_ENABLED'] = True


def alerts(db, event):
    return db.session.query(Notification).filter(Notification.reference_type.like(event+'%')).all()


def assert_safe(rows, user_ids):
    assert len(rows) == len(user_ids) and {r.user_id for r in rows} == set(user_ids)
    assert all(r.channel == NotificationChannel.IN_APP and not r.is_read and r.message == 'Open Clinic System Pro to verify the current status.' for r in rows)


def test_hie_outcomes_explicit_admin_only(app, db, clinic, make_staff, make_clinic):
    admin=make_staff(clinic,role=Role.ADMIN); grant(db,clinic,admin.user)
    unrelated=make_staff(clinic,role=Role.ADMIN); grant(db,clinic,unrelated.user)
    doc=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,doc.user)
    other=make_clinic(); foreign=make_staff(other,role=Role.ADMIN); grant(db,other,foreign.user)
    app.config['NOTIFY_02_HIE_REVIEW_STAFF_IDS']={str(clinic.id):[admin.id,doc.id,foreign.id]}
    integration=HIEIntegration(clinic_id=clinic.id,provider='synthetic'); db.session.add(integration); db.session.flush()
    a=HIESubmission(clinic_id=clinic.id,integration_id=integration.id,operation=HIEOperation.PATIENT_QUERY)
    b=HIESubmission(clinic_id=clinic.id,integration_id=integration.id,operation=HIEOperation.PATIENT_QUERY)
    db.session.add_all([a,b]); db.session.commit()
    for _ in range(2): hie._mark_submission_success(a.id,{'status_code':200,'synthetic_private':'hidden'})
    hie._mark_submission_failure(b.id,RuntimeError('synthetic private failure'))
    assert a.status == HIESubmissionStatus.SUCCESS and b.status == HIESubmissionStatus.FAILED
    assert_safe(alerts(db,'hie_submission_succeeded'),[admin.user_id]); assert_safe(alerts(db,'hie_submission_failed'),[admin.user_id])
    assert alerts(db,'hie_submission_succeeded')[0].reference_id==a.id


def test_hie_default_deny_and_revoked_membership(app,db,clinic,make_staff):
    admin=make_staff(clinic,role=Role.ADMIN); membership=grant(db,clinic,admin.user); db.session.commit()
    assert events.emit('hie_submission_failed',clinic.id,101)==[]
    app.config['NOTIFY_02_HIE_REVIEW_STAFF_IDS']={str(clinic.id):[admin.id]}
    membership.is_active=False; db.session.flush()
    assert events.emit('hie_submission_failed',clinic.id,101)==[]


def test_new_push_registration_only(db,clinic,make_staff):
    staff=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,staff.user); db.session.commit()
    first=devices.register_device(staff.user_id,device_token='synthetic-notify02-token',platform='android',device_name='private name')
    again=devices.register_device(staff.user_id,device_token='synthetic-notify02-token',platform='android')
    assert first.id==again.id
    rows=alerts(db,'device_registered'); assert_safe(rows,[staff.user_id]); assert rows[0].reference_id==first.id
    assert 'token' not in rows[0].message.lower() and 'private name' not in rows[0].title


def test_expiry_scan_paging_and_dedup(db,clinic,make_staff,make_clinic):
    staff=make_staff(clinic,role=Role.PHARMACIST); grant(db,clinic,staff.user)
    other=make_clinic(); foreign=make_staff(other,role=Role.PHARMACIST); grant(db,other,foreign.user)
    now=date(2026,11,29)
    for site,name,delta,qty,active in [(clinic,'soon',5,2,True),(clinic,'old',-1,3,True),(clinic,'far',60,2,True),(clinic,'empty',1,0,True),(clinic,'inactive',2,5,False),(other,'foreign',2,2,True)]:
        item=InventoryItem(clinic_id=site.id,name=name,quantity_on_hand=qty,reorder_level=0); db.session.add(item); db.session.flush()
        db.session.add(InventoryBatch(item_id=item.id,batch_number=name,quantity_on_hand=qty,expiry_date=now+timedelta(days=delta),is_active=active))
    db.session.commit()
    first=expiry.scan_clinic_expiry(clinic.id,as_of=now,limit=1); assert first['scanned']==first['created']==1 and first['next_after_id'] is not None
    second=expiry.scan_clinic_expiry(clinic.id,as_of=now,limit=1,after_id=first['next_after_id']); assert second=={'scanned':1,'created':1,'next_after_id':None}
    assert expiry.scan_clinic_expiry(clinic.id,as_of=now)['created']==0
    assert_safe(alerts(db,'inventory_expiring'),[staff.user_id]); assert_safe(alerts(db,'inventory_expired'),[staff.user_id])
    assert expiry.scan_clinic_expiry(clinic.id,as_of=now+timedelta(days=6))['created']==1


def test_actual_prescription_issue_cancel(db,clinic,make_staff,make_user,make_patient,make_drug):
    user=make_user(clinic,role=Role.PATIENT); patient=make_patient(clinic,user_id=user.id)
    doctor=make_staff(clinic,role=Role.DOCTOR); grant(db,clinic,doctor.user)
    drug=make_drug(clinic); db.session.commit()
    row,_=prescriptions.create_prescription(clinic.id,patient.id,doctor.id,[{'drug_id':drug.id,'dosage':'1 unit','frequency':'once daily','duration':'1 day','quantity':1}])
    assert_safe(alerts(db,'prescription_issued'),[user.id]); prescriptions.cancel_prescription(row.id,clinic.id,reason='synthetic')
    assert_safe(alerts(db,'prescription_cancelled'),[user.id])


def test_stage_off_no_scan_or_notification(app,db,clinic):
    app.config['NOTIFY_01_STAGED_ENABLED']=False
    assert expiry.scan_clinic_expiry(clinic.id,as_of=date(2026,11,29))=={'scanned':0,'created':0,'next_after_id':None}
    assert events.emit('hie_submission_failed',clinic.id,100)==[]
    assert alerts(db,'hie_submission_failed')==[]
