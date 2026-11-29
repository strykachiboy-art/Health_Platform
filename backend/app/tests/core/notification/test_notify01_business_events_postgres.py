"""Two independent PostgreSQL transactions must create one inbox record."""
from app.extensions import db as database
from app.core.enums.role_enums import Role
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events
from app.tests.modules.chat.test_chat_management_postgres import app, race


def test_parallel_business_notification_deduplicates(app,clinic,make_user,make_patient):
    app.config['NOTIFY_01_STAGED_ENABLED']=True
    user=make_user(clinic,role=Role.PATIENT);patient=make_patient(clinic,user_id=user.id)
    cid,pid,uid=clinic.id,patient.id,user.id
    database.session.commit()
    def op(i):
        count=len(events.emit('payment_recorded',cid,123,patient_id=pid))
        database.session.commit()
        return count
    results=race(app,op)
    assert all(r.error is None for r in results),repr(results)
    assert sorted(r.value for r in results)==[0,1]
    database.session.expire_all()
    ns=database.session.query(Notification).filter_by(clinic_id=cid,user_id=uid,reference_type='payment_recorded',reference_id=123).all()
    assert len(ns)==1
