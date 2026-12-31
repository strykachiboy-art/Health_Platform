"""Synthetic B3 business workflow coverage; real funds/PHI never used."""
from datetime import datetime,timezone,timedelta,date
from decimal import Decimal
from pathlib import Path
import importlib.util
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from alembic.script import ScriptDirectory
from app.core.enums.role_enums import Role
from app.core.enums.billing_enums import InvoiceStatus,PaymentStatus,PaymentGateway,PaymentMethod
from app.core.enums.inventory_enums import StockMovementType
from app.core.enums.staff_enums import LeaveStatus,LeaveType
from app.core.exceptions import ConflictError,ValidationError
from app.modules.inventory.models.inventory_model import InventoryBatch,InventorySupplier,StockMovement
from app.modules.inventory.models.role_gap_business_models import StockDisposition,PurchaseOrder,PurchaseLine,PurchaseReceipt,PurchaseReturn,PaymentAdjustment,WorkforceShift,AttendanceEvent
from app.modules.inventory.services import inventory_service as inv
from app.modules.billing.services import role_gap_finance_service as finance
from app.modules.staff.models.staff_model import LeaveRequest,PayrollRecord
from app.tests.modules.chat.test_chat_management_boundary import grant,headers,data

I='/api/v1/inventory';B='/api/v1/billing';S='/api/v1/staff'
ST=I+'/stock-dispositions';PO=I+'/purchase-orders';PR=I+'/purchase-returns';PA=B+'/payment-adjustments';SH=S+'/workforce/shifts'

def now():return datetime.now(timezone.utc)
def act(action,rev,payload):return {'action':action,'expected_revision':rev,'payload':payload}
def decision(action,rev):return act(action,rev,{'reason':'Synthetic review','confirm':True})
def get(client,w,role,url):return client.get(url,headers=w['headers'][role])
def post(client,w,role,url,body):return client.post(url,headers=w['headers'][role],json=body)

@pytest.fixture
def world(app,db,clinic,make_clinic,make_staff,make_patient,monkeypatch):
    monkeypatch.setitem(app.config,'ROLE_GAP01_BUSINESS_OPERATIONS_ENABLED',True);clinic.timezone='Africa/Lagos'
    roles={'admin':Role.ADMIN,'admin2':Role.ADMIN,'pharmacist':Role.PHARMACIST,'pharmacist2':Role.PHARMACIST,'accountant':Role.ACCOUNTANT,'accountant2':Role.ACCOUNTANT,'nurse':Role.NURSE}
    ss={k:make_staff(clinic,role=r) for k,r in roles.items()}
    for s in ss.values():grant(db,clinic,s.user)
    other=make_clinic();ss['foreign']=make_staff(other,role=Role.ACCOUNTANT);grant(db,other,ss['foreign'].user)
    patient=make_patient(clinic);db.session.commit()
    return {'clinic':clinic,'patient':patient,'staff':ss,'headers':{k:headers(app,s.user) for k,s in ss.items()}}

@pytest.fixture
def stock(db,world,make_inventory_item,make_drug,make_drug_batch):
    c=world['clinic'];item=make_inventory_item(c,quantity_on_hand=10);supplier=InventorySupplier(clinic_id=c.id,name='Synthetic vendor',is_active=True);db.session.add(supplier);db.session.flush()
    batch=InventoryBatch(item_id=item.id,supplier_id=supplier.id,batch_number='SYNTHETIC-BATCH',quantity_on_hand=10,unit_cost=Decimal('2.00'),expiry_date=date.today()+timedelta(days=10),is_active=True);db.session.add(batch)
    drug=make_drug(c);d=make_drug_batch(c,drug,quantity_on_hand=10,supplier_id=supplier.id);db.session.commit();return item,batch,supplier,drug,d

def stock_body(b,kind='inventory',reason='quarantine',qty=3,key='synthetic_stock_001'):
    return {'kind':kind,'batch_id':b.id,'quantity':qty,'reason_code':reason,'reason':'Synthetic inspection','request_key':key}

def test_inventory_quarantine_release_uses_existing_ledger(client,world,stock):
    item,b,*_=stock;w=world;r=data(post(client,w,'pharmacist',ST,stock_body(b)),201);assert r['state']=='quarantined' and item.quantity_on_hand==7 and b.quantity_on_hand==7
    assert StockMovement.query.filter_by(id=r['removal_movement_id']).one().quantity==3
    assert data(post(client,w,'pharmacist',ST,stock_body(b)),201)['id']==r['id'] and b.quantity_on_hand==7
    url=f'{ST}/{r["id"]}/decision';assert post(client,w,'pharmacist',url,decision('release',1)).status_code==409
    r=data(post(client,w,'admin',url,decision('release',1)));assert r['state']=='released' and b.quantity_on_hand==10 and item.quantity_on_hand==10 and StockMovement.query.count()==2
    assert post(client,w,'admin',url,decision('release',1)).status_code==409

def test_damaged_drug_writeoff_no_double_decrement(client,world,stock):
    w=world;d=stock[-1];r=data(post(client,w,'pharmacist',ST,stock_body(d,'drug','damaged')),201);assert d.quantity_on_hand==7
    url=f'{ST}/{r["id"]}/decision';assert post(client,w,'pharmacist2',url,decision('release',1)).status_code==409
    r=data(post(client,w,'admin',url,decision('write_off',1)));assert r['state']=='written_off' and d.quantity_on_hand==7
    assert post(client,w,'admin',url,decision('write_off',2)).status_code==409

def test_expiry_and_quarantine_validation(client,db,world,stock):
    w=world;item,b,*_=stock;assert post(client,w,'pharmacist',ST,stock_body(b,reason='expired')).status_code==409
    b.expiry_date=date.today()-timedelta(days=1);db.session.commit()
    assert post(client,w,'pharmacist',ST,stock_body(b)).status_code==409
    r=data(post(client,w,'pharmacist',ST,stock_body(b,reason='expired')),201);assert b.quantity_on_hand==7
    assert post(client,w,'admin',f'{ST}/{r["id"]}/decision',decision('release',1)).status_code==409
    assert data(post(client,w,'admin',f'{ST}/{r["id"]}/decision',decision('write_off',1)))['state']=='written_off'

def test_generic_outflow_cannot_spend_quarantined_or_expired_stock(client,db,world,stock):
    item,b,*_=stock;w=world;data(post(client,w,'pharmacist',ST,stock_body(b)),201)
    args={'item_id':item.id,'performed_by_id':w['staff']['pharmacist'].id,'clinic_id':w['clinic'].id,'movement_type':StockMovementType.USAGE,'quantity':8,'batch_id':b.id}
    with pytest.raises(ConflictError):inv.record_stock_movement(**args)
    with pytest.raises(ConflictError):inv.record_stock_movement(**(args|{'quantity':1,'batch_id':None}))
    b.expiry_date=date.today()-timedelta(days=1);db.session.commit()
    with pytest.raises(ConflictError):inv.record_stock_movement(**(args|{'quantity':1}))
    with pytest.raises(ValidationError):inv.record_stock_movement(**(args|{'quantity':1,'reference_type':'role_gap_stock_case','reference_id':1}))
    assert b.quantity_on_hand==7

def test_stock_scope_and_pharmacy_custody(client,world,stock):
    d=stock[-1];w=world
    assert post(client,w,'admin',ST,stock_body(d,'drug')).status_code==404
    assert post(client,w,'nurse',ST,stock_body(d,'drug')).status_code==403
    r=data(post(client,w,'pharmacist',ST,stock_body(d,'drug')),201)
    assert post(client,w,'admin',f'{ST}/{r["id"]}/decision',decision('release',1)).status_code==404
    r=data(post(client,w,'pharmacist2',f'{ST}/{r["id"]}/decision',decision('release',1)));assert r['state']=='released' and d.quantity_on_hand==10

def po_body(stock):
    item,b,s,d,_=stock;return {'supplier_id':s.id,'currency':'NGN','lines':[{'kind':'inventory','item_id':item.id,'quantity':6,'unit_cost':'2.00'},{'kind':'drug','item_id':d.id,'quantity':4,'unit_cost':'3.00'}],'request_key':'synthetic_order_001'}
def order(client,w,stock):return data(post(client,w,'pharmacist',PO,po_body(stock)),201)
def po_decide(client,w,o,action,role='admin'):return post(client,w,role,f'{PO}/{o["id"]}/decision',decision(action,o['revision']))
def receive(client,w,o,line,qty,batch,ref,role='pharmacist'):
    return post(client,w,role,f'{PO}/{o["id"]}/receive',{'expected_revision':o['revision'],'line_id':line['id'],'quantity':qty,'batch_number':batch,'expiry_date':(date.today()+timedelta(days=30)).isoformat(),'delivery_reference':ref,'confirmed':True})

def test_purchase_approval_partial_receive_and_close(client,world,stock):
    w=world;item,b,_,d,drug=stock;o=order(client,w,stock);assert o['state']=='requested' and Decimal(o['ordered_value'])==24
    assert receive(client,w,o,o['lines'][0],3,'NEW-INV','DEL-1').status_code==409
    assert po_decide(client,w,o,'approve','pharmacist').status_code==404
    o=data(po_decide(client,w,o,'approve'));l=o['lines'][0];o=data(receive(client,w,o,l,3,'NEW-INV','DEL-1'));assert o['state']=='part_received' and item.quantity_on_hand==13
    assert receive(client,w,o,l,4,'NEW-INV','DEL-2').status_code==409
    o=data(receive(client,w,o,l,3,'NEW-INV','DEL-2'));assert item.quantity_on_hand==16
    assert receive(client,w,o,o['lines'][1],4,'NEW-DRUG','DEL-3','admin').status_code==404
    o=data(receive(client,w,o,o['lines'][1],4,'NEW-DRUG','DEL-3'));assert o['state']=='received' and Decimal(o['received_value'])==24
    o=data(po_decide(client,w,o,'close'));assert o['state']=='closed'

def test_purchase_idempotency_and_duplicate_delivery(client,world,stock):
    w=world;o=order(client,w,stock);assert order(client,w,stock)['id']==o['id'];body=po_body(stock);body['lines'][0]['quantity']=7
    assert post(client,w,'pharmacist',PO,body).status_code==409
    o=data(po_decide(client,w,o,'approve'));l=o['lines'][0];o=data(receive(client,w,o,l,2,'NEW-INV','DEL-1'))
    assert receive(client,w,o,l,2,'NEW-INV','DEL-1').status_code==409 and PurchaseReceipt.query.count()==1

def test_purchase_return_approval_stock_and_credit(client,world,stock):
    w=world;item=stock[0];o=data(po_decide(client,w,order(client,w,stock),'approve'));o=data(receive(client,w,o,o['lines'][0],4,'RETURN-BATCH','DEL-1'));receipt=o['lines'][0]['receipts'][0]
    r=data(post(client,w,'pharmacist',PR,{'receipt_id':receipt['id'],'quantity':2,'reason':'Synthetic return','request_key':'synthetic_return_01'}),201);url=f'{PR}/{r["id"]}/decision'
    r=data(post(client,w,'admin',url,decision('approve',1)));r=data(post(client,w,'pharmacist',url,act('return',2,{'return_reference':'RETURN-1','confirm':True})));assert r['state']=='returned' and item.quantity_on_hand==12
    bad={'credit_reference':'CREDIT-1','credit_amount':'3.00','currency':'NGN','confirm':True};assert post(client,w,'accountant',url,act('reconcile',3,bad)).status_code==409
    r=data(post(client,w,'accountant',url,act('reconcile',3,bad|{'credit_amount':'4.00'})));assert r['state']=='reconciled'
    detail=data(get(client,w,'accountant',f'{PO}/{o["id"]}'));assert Decimal(detail['supplier_credit_recorded'])==4 and Decimal(detail['credit_outstanding'])==0 and detail['supplier_funds_moved'] is False

def test_purchase_scope_cancel_and_return_limit(client,world,stock):
    w=world;o=order(client,w,stock);assert get(client,w,'foreign',f'{PO}/{o["id"]}').status_code==404
    assert po_decide(client,w,o,'cancel','pharmacist').status_code==200
    assert po_decide(client,w,o,'approve').status_code==409
    assert post(client,w,'nurse',PO,po_body(stock)).status_code==403

@pytest.fixture
def paid(db,world,make_invoice,make_payment):
    i=make_invoice(world['clinic'],world['patient'],currency='NGN',total_amount=Decimal('100'),amount_paid=Decimal('100'),status=InvoiceStatus.PAID);p=make_payment(i,amount=Decimal('100'),currency='NGN',paid_at=now()-timedelta(minutes=5));db.session.commit();return i,p

def refund_body(amount='30.00',kind='refund',key='synthetic_refund_01'):return {'kind':kind,'amount':amount,'currency':'NGN','reason':'Synthetic adjustment','request_key':key}
def refund(client,w,p,body=None):return data(post(client,w,'accountant',f'{B}/payments/{p.id}/adjustments',body or refund_body()),201)
def review(client,w,r,action='approve',role='accountant2'):return post(client,w,role,f'{PA}/{r["id"]}/decision',decision(action,r['revision']))
def settle_body(amount='30.00',method='manual_payout',ref='SYNTHETIC-PAYOUT-1'):return {'amount':amount,'currency':'NGN','settlement_method':method,'settlement_reference':ref,'evidence_confirmed':True}
def settle(client,w,r,body=None,role='accountant2'):return post(client,w,role,f'{PA}/{r["id"]}/decision',act('settle',r['revision'],body or settle_body()))

def test_refund_dual_control_partial_and_full(client,world,paid):
    w=world;i,p=paid;r=refund(client,w,p);assert i.amount_paid==100
    assert review(client,w,r,role='accountant').status_code==409
    r=data(review(client,w,r));assert settle(client,w,r,role='accountant').status_code==409
    r=data(settle(client,w,r));assert r['state']=='settled' and p.amount==100 and i.amount_paid==70 and p.status==PaymentStatus.SUCCESSFUL and i.status==InvoiceStatus.PARTIALLY_PAID
    assert settle(client,w,r).status_code==409
    r2=refund(client,w,p,refund_body('70.00',key='synthetic_refund_02'));r2=data(review(client,w,r2));r2=data(settle(client,w,r2,settle_body('70.00',ref='SYNTHETIC-PAYOUT-2')));assert p.status==PaymentStatus.REFUNDED and i.amount_paid==0 and p.amount==100
    result=data(get(client,w,'accountant',f'{B}/invoices/{i.id}/reconciliation'));assert result['ledger_matches_invoice'] and Decimal(result['settled_adjustments'])==100

def test_refund_reservation_currency_and_scope(client,world,paid):
    w=world;i,p=paid;r=refund(client,w,p,refund_body('80.00'));url=f'{B}/payments/{p.id}/adjustments'
    assert post(client,w,'accountant',url,refund_body('21.00',key='synthetic_refund_02')).status_code==409
    assert post(client,w,'accountant',url,refund_body('1.00',key='synthetic_refund_03')|{'currency':'USD'}).status_code==409
    assert post(client,w,'foreign',url,refund_body('1.00',key='synthetic_refund_04')).status_code==404
    assert post(client,w,'admin',url,refund_body('1.00',key='synthetic_refund_05')).status_code==403
    assert review(client,w,r,'reject').status_code==200
    assert refund(client,w,p,refund_body('100.00',key='synthetic_refund_06'))['state']=='requested'

def test_manual_reversal_preserves_original_record(client,world,paid):
    i,p=paid;w=world;r=refund(client,w,p,refund_body('100.00','reversal'));r=data(review(client,w,r))
    assert settle(client,w,r,settle_body('100.00')).status_code==409
    r=data(settle(client,w,r,settle_body('100.00','ledger_correction')));assert r['kind']=='reversal' and p.status==PaymentStatus.REFUNDED and i.amount_paid==0 and r['provider_payout_initiated'] is False

def test_gateway_requires_external_statement_evidence(client,db,world,paid):
    i,p=paid;w=world;p.gateway=PaymentGateway.PAYSTACK;p.method=PaymentMethod.CARD;p.gateway_transaction_id='synthetic-gateway-id';db.session.commit()
    assert post(client,w,'accountant',f'{B}/payments/{p.id}/adjustments',refund_body('100.00','reversal')).status_code==409
    r=refund(client,w,p);r=data(review(client,w,r));assert settle(client,w,r).status_code==409
    assert settle(client,w,r,settle_body(method='provider_statement')|{'evidence_confirmed':False}).status_code==409
    r=data(settle(client,w,r,settle_body(method='provider_statement')));assert r['provider_api_verified'] is False and p.amount==100 and i.amount_paid==70

def test_refund_period_and_adjusted_receipt_guard(client,world,paid,db):
    i,p=paid;w=world;r=data(review(client,w,refund(client,w,p)));r=data(settle(client,w,r))
    assert finance.settled_exists(p.id);assert db.session.scalar(sa.select(finance.net_payment_expr()).where(finance.Payment.id==p.id))==70
    from app.modules.printing.services.document_extension import _payment_doc
    from app.modules.printing.services.print_policy import PrintDenied
    with pytest.raises(PrintDenied):_payment_doc(p,i)
    start=(now()-timedelta(hours=1)).isoformat();end=(now()+timedelta(hours=1)).isoformat();r=data(client.get(B+'/reconciliation',query_string={'start':start,'end':end},headers=w['headers']['accountant']));x=r['by_currency'][0];assert Decimal(x['gross_recorded'])==100 and Decimal(x['refunds_recorded'])==30 and Decimal(x['net_recorded'])==70

def test_refund_rejects_unreconciled_legacy_balance(client,db,world,paid):
    i,p=paid;i.amount_paid=Decimal('90');db.session.commit();assert post(client,world,'accountant',f'{B}/payments/{p.id}/adjustments',refund_body()).status_code==409 and PaymentAdjustment.query.count()==0


def shift_body(w,key='synthetic_shift_001',role='nurse',start=None,end=None):
    start=start or now()-timedelta(minutes=15);end=end or now()+timedelta(hours=1);return {'staff_id':w['staff'][role].id,'starts_at':start.isoformat(),'ends_at':end.isoformat(),'request_key':key}
def shift(client,w,body=None):return data(post(client,w,'admin',SH,body or shift_body(w)),201)
def shift_act(client,w,r,action,role,p=None):return post(client,w,role,f'{SH}/{r["id"]}/action',act(action,r['revision'],p or {'confirm':True}))

def test_shift_actual_time_approval_and_history(client,world):
    w=world;r=shift(client,w);assert r['checked_in_at'] is None and r['approved_seconds'] is None
    r=data(shift_act(client,w,r,'check_in','nurse'));assert r['state']=='present' and r['duty_state']=='on_shift'
    r=data(shift_act(client,w,r,'check_out','nurse'));assert r['state']=='submitted' and r['approved_seconds'] is None
    r=data(shift_act(client,w,r,'approve','admin',{'reason':'Verified synthetic time','confirm':True}));assert r['state']=='approved' and r['approved_seconds']>=0 and len(r['history'])==4

def test_shift_overlap_leave_and_privacy(client,db,world):
    w=world;r=shift(client,w);assert post(client,w,'admin',SH,shift_body(w,'synthetic_shift_002')).status_code==409
    assert get(client,w,'pharmacist',f'{SH}/{r["id"]}').status_code==404 and get(client,w,'foreign',f'{SH}/{r["id"]}').status_code==404
    assert shift_act(client,w,r,'check_in','admin').status_code==404
    assert post(client,w,'nurse',SH,shift_body(w,'synthetic_shift_003')).status_code==403
    leave=LeaveRequest(staff_id=w['staff']['pharmacist'].id,leave_type=LeaveType.ANNUAL,status=LeaveStatus.APPROVED,start_date=date.today(),end_date=date.today()+timedelta(days=2),reason='Synthetic leave');db.session.add(leave);db.session.commit()
    assert post(client,w,'admin',SH,shift_body(w,'synthetic_shift_004',role='pharmacist')).status_code==409

def test_shift_correction_and_reapproval(client,world):
    w=world;r=shift(client,w);r=data(shift_act(client,w,r,'correct','admin',{'checked_in_at':(now()-timedelta(minutes=10)).isoformat(),'checked_out_at':(now()-timedelta(minutes=1)).isoformat(),'reason':'Synthetic missed check-in','confirm':True}));assert r['state']=='submitted'
    r=data(shift_act(client,w,r,'approve','admin',{'reason':'Review','confirm':True}));assert r['approved_seconds']>=539
    r=data(shift_act(client,w,r,'reopen','admin2',{'reason':'Correction review','confirm':True}));assert r['approved_seconds'] is None and len(r['history'])==4

def test_shift_reschedule_cancel_and_stale_revision(client,world):
    w=world;r=shift(client,w);p={'starts_at':(now()+timedelta(hours=2)).isoformat(),'ends_at':(now()+timedelta(hours=3)).isoformat(),'reason':'Reschedule','confirm':True};r2=data(shift_act(client,w,r,'reschedule','admin',p));assert r2['revision']==2
    assert shift_act(client,w,r,'cancel','admin',{'reason':'Cancel','confirm':True}).status_code==409
    r=data(shift_act(client,w,r2,'cancel','admin',{'reason':'Cancel','confirm':True}));assert r['state']=='cancelled'

def test_payroll_attendance_evidence_and_self_only(client,db,world):
    w=world;r=shift(client,w);r=data(shift_act(client,w,r,'correct','admin',{'checked_in_at':(now()-timedelta(minutes=10)).isoformat(),'checked_out_at':(now()-timedelta(minutes=1)).isoformat(),'reason':'Synthetic time','confirm':True}));r=data(shift_act(client,w,r,'approve','admin',{'reason':'Review','confirm':True}));p=PayrollRecord(staff_id=w['staff']['nurse'].id,pay_period_start=date.today()-timedelta(days=1),pay_period_end=date.today()+timedelta(days=1),currency='NGN',base_salary=100,bonuses=0,deductions=0,net_pay=100);db.session.add(p);db.session.commit()
    url=f'{S}/payroll/{p.id}/attendance-evidence';out=data(get(client,w,'accountant',url));assert out['approved_attendance_seconds']>=539 and out['payroll_amount_recalculated'] is False and p.net_pay==100
    assert get(client,w,'nurse',url).status_code==403
    assert len(data(get(client,w,'nurse',S+'/me/payroll'))['items'])==1 and data(get(client,w,'pharmacist',S+'/me/payroll'))['items']==[]

def test_support_identity_and_business_role_default_deny(client,world,db,app,make_staff):
    w=world;staff=make_staff(w['clinic'],role=Role.SUPPORT_STAFF);grant(db,w['clinic'],staff.user);db.session.commit()
    # Test the actual default-deny boundary without inventing onboarding receipts.
    from flask_jwt_extended import create_access_token
    with app.app_context():
        token=create_access_token(identity=str(staff.user_id),additional_claims={'role':'support_staff','token_version':staff.user.token_version,'clinic_id':w['clinic'].id})
    w['headers']['support']={'Authorization':'Bearer '+token}
    assert get(client,w,'support',SH).status_code in (401,403,404,422)
    assert get(client,w,'support',PO).status_code in (401,403,404,422) and get(client,w,'support',PA).status_code in (401,403,404,422)

def test_business_flag_off_preserves_legacy(client,app,world,stock,monkeypatch):
    w=world;item,b,*_=stock;monkeypatch.setitem(app.config,'ROLE_GAP01_BUSINESS_OPERATIONS_ENABLED',False)
    assert get(client,w,'admin',ST).status_code==404 and get(client,w,'accountant',PA).status_code==404 and get(client,w,'nurse',SH).status_code==404
    m=inv.record_stock_movement(item_id=item.id,batch_id=b.id,movement_type=StockMovementType.USAGE,quantity=1,performed_by_id=w['staff']['pharmacist'].id,clinic_id=w['clinic'].id);assert m.quantity==1 and item.quantity_on_hand==9

def test_business_migration_matches_models(app,db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'rolebiz20261215b3_business_operations.py';spec=importlib.util.spec_from_file_location('rolebiz_b3_migration',path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    assert mod.down_revision=='roleclinic20261215b2'
    graph=ScriptDirectory(str(path.parent.parent))
    assert len(graph.get_heads())==1
    assert 'rolebiz20261215b3' in {revision.revision for revision in graph.walk_revisions()}
    tables=[x.__table__ for x in (StockDisposition,PurchaseOrder,PurchaseLine,PurchaseReceipt,PurchaseReturn,PaymentAdjustment,WorkforceShift,AttendanceEvent)];db.session.rollback()
    with db.engine.begin() as conn:
        for t in reversed(tables):t.drop(conn)
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        ins=sa.inspect(conn)
        for t in tables:
            assert set(t.columns.keys())=={x['name'] for x in ins.get_columns(t.name)}
            assert {f.column.table.name for f in t.foreign_keys}=={f['referred_table'] for f in ins.get_foreign_keys(t.name)}
            assert {c.name for c in t.constraints if isinstance(c,sa.CheckConstraint)}=={c['name'] for c in ins.get_check_constraints(t.name)}
            assert {i.name for i in t.indexes}=={i['name'] for i in ins.get_indexes(t.name) if not i.get('duplicates_constraint')}
    with pytest.raises(RuntimeError):mod.downgrade()
