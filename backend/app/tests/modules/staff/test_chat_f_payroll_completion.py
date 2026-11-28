from datetime import date,datetime,timezone
from decimal import Decimal
import pytest
from app.core.enums.role_enums import Role
from app.core.audit.models.audit_model import AuditLog
from app.core.exceptions import ConflictError,NotFoundError,ValidationError
from app.modules.staff.models.staff_model import PayrollRecord
from app.modules.staff.services import staff_service as svc
from app.tests.modules.chat.test_chat_management_boundary import grant,headers


def legacy(db,staff,paid=False):
    r=PayrollRecord(staff_id=staff.id,pay_period_start=date(2026,2,1),pay_period_end=date(2026,2,28),base_salary=Decimal('100'),bonuses=Decimal('5'),deductions=Decimal('2'),net_pay=Decimal('103'),paid_at=datetime.now(timezone.utc) if paid else None)
    db.session.add(r);db.session.commit();return r


def test_legacy_annotation_admin_only_and_audited(app,db,client,clinic,make_staff):
    admin=make_staff(clinic,role=Role.ADMIN);acct=make_staff(clinic,role=Role.ACCOUNTANT);person=make_staff(clinic,role=Role.DOCTOR)
    for s in (admin,acct,person):grant(db,clinic,s.user)
    db.session.commit();r=legacy(db,person);rid=r.id
    p=f'/api/v1/staff/payroll/{rid}/currency';body={'currency':'USD','reason':'Verified original salary contract'}
    assert client.post(p,headers=headers(app,acct.user),json=body).status_code==403
    response=client.post(p,headers=headers(app,admin.user),json=body);assert response.status_code==200,response.get_json()
    db.session.expire_all();r=db.session.get(PayrollRecord,rid);assert r.currency=='USD' and r.net_pay==Decimal('103')
    assert client.post(p,headers=headers(app,admin.user),json={'currency':'NGN','reason':'Attempt to change currency'}).status_code==409
    log=db.session.query(AuditLog).filter_by(description='Legacy payroll currency annotation',entity_id=rid).one();assert log.user_id==admin.user_id


def test_legacy_paid_unknown_not_relabelled(db,clinic,make_staff):
    admin=make_staff(clinic,role=Role.ADMIN);person=make_staff(clinic,role=Role.DOCTOR);grant(db,clinic,admin.user);db.session.commit()
    r=legacy(db,person,paid=True)
    with pytest.raises(ConflictError):svc.annotate_legacy_payroll_currency(clinic_id=clinic.id,record_id=r.id,actor_user_id=admin.user_id,currency='USD',reason='Verified original salary contract')
    assert r.currency is None


def test_unknown_unpaid_cannot_mark_paid(db,clinic,make_staff):
    person=make_staff(clinic,role=Role.DOCTOR);r=legacy(db,person)
    with pytest.raises(ValidationError):svc.mark_payroll_paid(record_id=r.id,clinic_id=clinic.id)
    assert r.paid_at is None
