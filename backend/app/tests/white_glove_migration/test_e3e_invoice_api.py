"""Historical invoice evidence does not create, settle or collect a live invoice."""
from uuid import uuid4
import sqlite3
import pytest
from sqlalchemy import event,select,func
from flask_jwt_extended import decode_token
from app.core.auth.user.services.token_service import revoke_token
from app.core.audit.models.audit_model import AuditLog
from app.modules.billing.models.billing_model import Invoice,InvoiceItem,Payment,PaymentWebhookEvent
from decimal import Decimal
from app.modules.patient.models.patient_model import Patient
from app.core.notifications.models.notification_models import Notification
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.tests.white_glove_migration.test_e2_api import headers
from app.tests.white_glove_migration.test_e3a_allergy_api import lane,api,fixture,world,bridge,post,counts as core_counts
DECISION="archive_invoice_balance_unverified"

@pytest.fixture
def invoice_lane(lane,db,world,make_staff):
    a=lane;c=world["clinic"];foreign=world["foreign"]
    for site,who in ((c,"accountant"),(c,"other_accountant"),(foreign,"foreign_accountant")):
        staff=make_staff(site,role=Role.ACCOUNTANT)
        db.session.add(TenantMembership(organization_id=site.organization_id,user_id=staff.user_id,is_active=True,status="active",role="member"))
        db.session.flush()
        db.session.add(ClinicMembership(organization_id=site.organization_id,clinic_id=site.id,user_id=staff.user_id,is_active=True,role="accountant"))
        db.session.commit()
        a["h"][who]=headers(a["app"],db,staff.user_id,site.id);a[who+"_id"]=staff.user_id
    db.session.rollback()
    a["path"]=a["session_path"]+"/invoice-history-plan"
    a["app"].config.update(WG_E3B_STAGED_ENABLED=True,WG_E3C_STAGED_ENABLED=True,WG_E3D_STAGED_ENABLED=True,WG_E3E_STAGED_ENABLED=True)
    return a

def counts(db):
    return {**core_counts(db),**{m.__tablename__:db.session.scalar(select(func.count()).select_from(m))
                         for m in (Invoice,InvoiceItem,Payment,PaymentWebhookEvent,Notification)}}

def open_plan(a,status=200):
    return post(a,a["path"],"owner",{"accountant_id":a["accountant_id"]},status)
def review(a,p,who,status=200,decision=DECISION):
    kind="admin" if who=="reviewer" else "finance"
    return post(a,a["path"]+"/"+kind+"-review",who,{"plan_sha":p["plan_sha"],"decision":decision},status)
def read(a,who,kind):
    return a["client"].get(a["path"]+"/"+kind,headers=a["h"][who])
def send(a,p,op,status=200,epoch=None):
    return post(a,a["path"]+"/submit","worker",{"plan_sha":p["plan_sha"],"operation_id":op,"epoch":a["lease"]["epoch"] if epoch is None else epoch},status)
def approved(a):
    p=open_plan(a);assert read(a,"accountant","finance-preview").status_code==200
    review(a,p,"reviewer");review(a,p,"accountant");return p
def n(db,name):
    return db.session.scalar(select(func.count()).select_from(db.metadata.tables["wg_e3e_"+name]))

def test_exact_invoice_archive_and_no_payments(db,invoice_lane,world):
    a=invoice_lane;before=counts(db);p=open_plan(a)
    assert p==open_plan(a) and p["canonical_financial_import_held"] and "source" not in p and "balance" not in p
    preview=read(a,"accountant","finance-preview").json["data"]
    assert preview["patient_id"]==a["patient_id"]
    src=preview["source"];balance=preview["balance"]
    assert src["invoice_number"]=="INV-FIXTURE" and src["currency"]=="NGN"
    assert src["description"]=="Synthetic service" and src["quantity"]=="3" and src["due_date"]=="2027-01-15"
    assert Decimal(src["unit_price"])==Decimal("12.34") and Decimal(src["total_amount"])==Decimal("37.02") and Decimal(src["amount_paid"])==Decimal("10.00")
    assert balance==dict(currency="NGN",minor_units=2,quantity=3,unit_price="12.34",total_amount="37.02",
                        source_reported_paid="10.00",source_outstanding="27.02",settlement_verified=False,ledger_reconciliation_pending=True)
    assert read(a,"accountant","finance-record").status_code==404
    op=str(uuid4());send(a,p,op,404);review(a,p,"reviewer");send(a,p,op,404)
    review(a,p,"accountant")
    def no_finance_dml(_conn,_cursor,statement,*args):
        import re
        assert not re.match(r"\s*(INSERT INTO|UPDATE|DELETE FROM)\s+(invoices|invoice_items|payments|payment_webhook_events|notifications)\b",statement,re.I)
    event.listen(db.engine,"before_cursor_execute",no_finance_dml)
    try:r=send(a,p,op)
    finally:event.remove(db.engine,"before_cursor_execute",no_finance_dml)
    assert r["state"]=="historical_invoice_archived" and all(not r[k] for k in ("canonical_invoice_created","payment_created","payment_verified","accounting_posted","collection_enabled","production_activation"))
    current=read(a,"accountant","finance-record").json["data"];assert current["source"]==src and current["balance"]==balance
    assert current["record_id"]==r["record_id"]
    audit=db.session.get(AuditLog,r["audit_id"])
    assert audit.operation_id==op and audit.user_id==a["auth"].worker[0] and audit.patient_id==a["patient_id"]
    assert src["invoice_number"] not in str(audit.new_value) and "10.00" not in str(audit.new_value)
    assert counts(db)=={**before,"audit_logs":before["audit_logs"]+1}
    assert [n(db,k) for k in ("plan","review","record","receipt")]==[1,2,1,1]
    t=db.metadata.tables["wg_e3e_plan"];row=db.session.execute(select(t)).mappings().one()
    assert (row["unit_price_minor"],row["total_minor"],row["source_paid_minor"],row["outstanding_minor"])==(1234,3702,1000,2702)
    t=db.metadata.tables["wg_e2_event"]
    tags=db.session.scalars(select(t.c.action).where(t.c.grant_id==p["grant_id"]).order_by(t.c.seq)).all()
    assert [v for v in tags if v.startswith("inv_hist_")]==["inv_hist_plan_opened","inv_hist_migration_reviewed","inv_hist_finance_reviewed","inv_hist_archived"]
    assert send(a,p,op)==r;send(a,p,str(uuid4()),404)
    assert read(a,"owner","receipts/"+op).json["data"]==r and "balance" not in r
    for who in ("owner","reviewer","worker","other_accountant","foreign","doctor","foreign_accountant"):
        assert read(a,who,"finance-record").status_code==404
    with sqlite3.connect(a["directory"]/"fixture.sqlite") as conn:conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    post(a,a["url"]+"/revoke","owner",{"expected_epoch":a["lease"]["epoch"]})
    assert read(a,"reviewer","receipts/"+op).json["data"]==r
    assert read(a,"worker","receipts/"+op).status_code==404
    assert read(a,"accountant","finance-record").json["data"]==current

def test_default_off_and_missing_prior_gate(db,invoice_lane):
    a=invoice_lane;a["app"].config["WG_E3E_STAGED_ENABLED"]=False
    open_plan(a,404)
    a["app"].config["WG_E3E_STAGED_ENABLED"]=True
    a["app"].config["WG_E3D_STAGED_ENABLED"]=False
    open_plan(a,404)
    assert n(db,"plan")==n(db,"record")==0

def test_role_and_decision_fences(db,invoice_lane):
    a=invoice_lane
    post(a,a["path"],"owner",{"accountant_id":a["doctor_id"]},404)
    post(a,a["path"],"owner",{"accountant_id":a["accountant_id"],"amount_paid":"0"},404)
    p=open_plan(a)
    for who in ("owner","worker","other_accountant","foreign","doctor","foreign_accountant"):
        assert read(a,who,"finance-preview").status_code==404
    review(a,p,"accountant",404,"verify_payment")
    post(a,a["path"]+"/admin-review","owner",{"plan_sha":p["plan_sha"],"decision":DECISION},404)
    assert n(db,"review")==n(db,"record")==0

@pytest.mark.parametrize("foreign",[False,True])
def test_invoice_collision_after_review_is_held(db,invoice_lane,world,foreign):
    a=invoice_lane;p=approved(a)
    clinic=world["foreign"] if foreign else world["clinic"]
    patient=world["foreign_p"] if foreign else world["p"]
    db.session.add(Invoice(clinic_id=clinic.id,patient_id=patient.id,invoice_number="INV-FIXTURE",currency="NGN",
                           total_amount=Decimal("37.02"),amount_paid=0))
    db.session.commit();before=counts(db)
    response=a["client"].post(a["path"]+"/submit",headers=a["h"]["worker"],json={"plan_sha":p["plan_sha"],"operation_id":str(uuid4()),"epoch":a["lease"]["epoch"]})
    assert response.status_code==404
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before
    # Same response regardless of which clinic owns the reference.
    assert response.get_json()=={"success":False,"error":"Migration scope or operation unavailable"}

@pytest.mark.parametrize("kind",["tenant","clinic","staff"])
def test_accountant_membership_or_staff_drift_fences_submit(db,invoice_lane,world,kind):
    a=invoice_lane;p=approved(a);uid=a["accountant_id"]
    if kind=="tenant":
        item=db.session.scalar(select(TenantMembership).where(TenantMembership.user_id==uid));item.is_active=False
    elif kind=="clinic":
        item=db.session.scalar(select(ClinicMembership).where(ClinicMembership.user_id==uid));item.is_active=False
    else:
        from app.modules.staff.models.staff_model import Staff
        from app.core.enums.staff_enums import StaffStatus
        item=db.session.scalar(select(Staff).where(Staff.user_id==uid));item.status=next(x for x in StaffStatus if x is not StaffStatus.ACTIVE)
    db.session.commit();before=counts(db);send(a,p,str(uuid4()),404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

@pytest.mark.parametrize("who",["accountant","reviewer"])
def test_revoked_reviewers_and_stale_lease(db,invoice_lane,who):
    a=invoice_lane;p=approved(a);before=counts(db);op=str(uuid4())
    send(a,p,op,404,epoch=a["lease"]["epoch"]+1)
    revoke_token(decode_token(a["h"][who]["Authorization"].split()[1]))
    send(a,p,op,404)
    assert n(db,"record")==n(db,"receipt")==0 and counts(db)==before

def test_invoice_history_receipt_failure_rolls_back(db,invoice_lane):
    a=invoice_lane;p=approved(a);before=counts(db);op=str(uuid4())
    def fail(_conn,_cursor,statement,*args):
        if statement.lstrip().upper().startswith("INSERT INTO WG_E3E_RECEIPT"):raise RuntimeError("synthetic history receipt fault")
    event.listen(db.engine,"before_cursor_execute",fail)
    try:send(a,p,op,409)
    finally:event.remove(db.engine,"before_cursor_execute",fail)
    assert counts(db)==before and n(db,"record")==n(db,"receipt")==0
    assert send(a,p,op)["row_count"]==1


def test_patient_identity_fence(db,invoice_lane):
    from app.modules.patient.models.patient_model import Patient
    a=invoice_lane;p=approved(a);before=counts(db)
    patient=db.session.get(Patient,a["patient_id"]);patient.last_name="Synthetic Changed";db.session.commit()
    send(a,p,str(uuid4()),404)
    assert n(db,"record")==0 and counts(db)==before

def test_designated_accountant_generation_revoked(db,invoice_lane):
    a=invoice_lane;p=approved(a);r=send(a,p,str(uuid4()))
    u=db.session.get(User,a["accountant_id"]);u.token_version+=1;db.session.commit()
    assert read(a,"accountant","finance-record").status_code in (401,404)
    assert n(db,"record")==n(db,"receipt")==1


@pytest.mark.parametrize("currency,price,total,paid,expected",[
    ("NGN","12.34","37.02","10.00",(1234,3702,1000,2702)),
    ("JPY","12","36","10",(12,36,10,26)),
    ("KWD","12.341","37.023","37.023",(12341,37023,37023,0)),
    ("USD","0.00","0.00","0.00",(0,0,0,0)),
])
def test_exact_native_currency_minor_units(db,world,currency,price,total,paid,expected):
    from app.tests.white_glove_migration.test_d2a_domain_validation import GOLD
    from app.modules.white_glove_migration.invoice_history_import import _minor_balance,_balance
    row={**GOLD["invoice"],"currency":currency,"unit_price":price,"total_amount":total,"amount_paid":paid}
    plan=_minor_balance(row,world["p"],world["clinic"].id)
    assert tuple(plan[k] for k in ("unit_price_minor","total_minor","source_paid_minor","outstanding_minor"))==expected
    b=_balance(plan)
    assert b["currency"]==currency and Decimal(b["source_outstanding"])==Decimal(total)-Decimal(paid) and not b["settlement_verified"]
