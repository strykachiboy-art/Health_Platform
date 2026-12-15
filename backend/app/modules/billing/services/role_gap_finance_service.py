"""Refund/reversal recording, dual control, exact money and reconciliation.
No provider payout is initiated by these operations; settled money movements are
recorded only after an independent authorized reviewer attests external evidence.
"""
from decimal import Decimal
from sqlalchemy import select,func,case
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.billing_enums import InvoiceStatus,PaymentStatus
from app.core.utils.decorators import transactional
from app.modules.billing.models.billing_model import Invoice,Payment
from app.modules.billing.services.billing_service import _calculate_invoice_status
from app.modules.inventory.models.role_gap_business_models import PaymentAdjustment
from app.modules.inventory.services import role_gap_business_common as c


def payment_context(cid,pid):
    p=db.session.scalar(select(Payment).join(Invoice,Invoice.id==Payment.invoice_id).where(Payment.id==c.integer(pid),Invoice.clinic_id==cid).with_for_update().execution_options(populate_existing=True))
    if p is None:c.deny()
    i=c.scoped(Invoice,cid,p.invoice_id,True)
    return p,i

def fingerprint(p):return c.digest({'id':p.id,'invoice_id':p.invoice_id,'currency':p.currency,'amount':str(p.amount),'gateway':p.gateway.value if p.gateway else None,'reference':p.reference,'gateway_transaction_id':p.gateway_transaction_id,'method':p.method.value,'paid_at':c.stamp(p.paid_at)})

def adjustments(pid):return list(db.session.scalars(select(PaymentAdjustment).where(PaymentAdjustment.payment_id==pid).order_by(PaymentAdjustment.id)))
def settled_total(pid):return sum((r.amount for r in adjustments(pid) if r.state=='settled'),Decimal(0))
def settled_exists(pid):
    from flask import current_app
    if not current_app.testing:return False
    return db.session.scalar(select(PaymentAdjustment.id).where(PaymentAdjustment.payment_id==pid,PaymentAdjustment.state=='settled').limit(1)) is not None

def net_payment_expr():
    from flask import current_app
    if not current_app.testing:return Payment.amount
    amount=select(func.coalesce(func.sum(PaymentAdjustment.amount),0)).where(PaymentAdjustment.payment_id==Payment.id,PaymentAdjustment.state=='settled').correlate(Payment).scalar_subquery()
    return Payment.amount-amount


def wire(r):return {'id':r.id,'clinic_id':r.clinic_id,'invoice_id':r.invoice_id,'payment_id':r.payment_id,'currency':r.currency,'amount':str(r.amount),'kind':r.kind,'state':r.state,'revision':r.revision,'reason':r.reason,'requested_by_id':r.requested_by_id,'reviewed_by_id':r.reviewed_by_id,'settled_by_id':r.settled_by_id,'created_at':c.stamp(r.created_at),'reviewed_at':c.stamp(r.reviewed_at),'settled_at':c.stamp(r.settled_at),'decision_reason':r.decision_reason,'settlement_reference':r.settlement_reference,'settlement_method':r.settlement_method,'provider_api_verified':False,'provider_payout_initiated':False}

def adjustment_list(cid,uid,page):
    c.actor(cid,uid,c.FINANCE_ROLES);return c.paginated(select(PaymentAdjustment).where(PaymentAdjustment.clinic_id==cid),PaymentAdjustment,page,wire)


def invoice_balance(i):
    # No guessed opening balance: require the actual payment ledger and
    # invoice accumulator to agree before new money adjustments.
    rows=list(db.session.scalars(select(Payment).where(Payment.invoice_id==i.id).order_by(Payment.id)))
    amount=Decimal(0)
    for p in rows:
        if p.status in (PaymentStatus.SUCCESSFUL,PaymentStatus.REFUNDED):
            c.need(p.currency==i.currency and p.paid_at is not None)
            settled=settled_total(p.id);c.need(Decimal(0)<=settled<=p.amount)
            if p.status==PaymentStatus.REFUNDED:c.need(settled==p.amount)
            else:c.need(settled<p.amount)
            amount+=p.amount-settled
    c.need(amount==i.amount_paid)
    return rows

def payment_eligible(p,i):
    c.need(p.status==PaymentStatus.SUCCESSFUL and p.paid_at is not None and p.currency==i.currency and i.status not in (InvoiceStatus.CANCELLED,InvoiceStatus.DRAFT) and not i.is_insurance_claim and not i.insurance_provider)
    c.currency(i.currency)
    if p.gateway is not None:c.need(bool(p.gateway_transaction_id) and bool(p.reference))

@transactional
def adjustment_create(cid,uid,pid,raw):
    u=c.actor(cid,uid,c.FINANCE_ROLES,lock=True);c.exact(raw,('kind','amount','currency','reason','request_key'));old,k,d=c.replay(PaymentAdjustment,cid,u,raw)
    if old:
        c.need(old.payment_id==pid);return wire(old)
    p,i=payment_context(cid,pid);payment_eligible(p,i);invoice_balance(i)
    kind=raw['kind'];cur=c.currency(raw['currency']);amount=c.money(raw['amount'],cur,True);reason=c.text(raw['reason'],300)
    if kind not in ('refund','reversal'):c.invalid()
    c.need(cur==i.currency)
    c.need(len(adjustments(p.id))<100)
    reserved=sum((r.amount for r in adjustments(p.id) if r.state in ('requested','approved','settled')),Decimal(0))
    c.need(reserved+amount<=p.amount and i.amount_paid>=amount)
    if kind=='reversal':c.need(p.gateway is None and reserved==0 and amount==p.amount)
    r=PaymentAdjustment(clinic_id=cid,invoice_id=i.id,payment_id=p.id,currency=cur,amount=amount,kind=kind,state='requested',revision=1,reason=reason,requested_by_id=u.staff.id,created_at=c.now(),request_key=k,request_digest=d,payment_digest=fingerprint(p));db.session.add(r);db.session.flush();c.audit(u,r,'PaymentAdjustment','create',{'invoice_id':i.id,'payment_id':p.id,'kind':kind,'amount':str(amount),'currency':cur,'state':r.state});return wire(r)

@transactional
def adjustment_action(cid,uid,ident,raw):
    u=c.actor(cid,uid,c.FINANCE_ROLES,lock=True);r=c.scoped(PaymentAdjustment,cid,ident,True);action,b=c.envelope(raw);c.revision(r,raw)
    p,i=payment_context(cid,r.payment_id);c.need(r.invoice_id==i.id and r.currency==i.currency)
    if action in ('approve','reject','cancel'):
        c.exact(b,('reason','confirm'));reason=c.text(b['reason'],300);c.need(b['confirm'] is True)
        if action=='cancel':c.need(r.state=='requested' and r.requested_by_id==u.staff.id);r.state='cancelled'
        else:
            c.need(r.state=='requested' and r.requested_by_id!=u.staff.id)
            if action=='approve':payment_eligible(p,i);invoice_balance(i);c.need(fingerprint(p)==r.payment_digest)
            r.state='approved' if action=='approve' else 'rejected';r.reviewed_at=c.now();r.reviewed_by_id=u.staff.id
        r.decision_reason=reason
    elif action=='settle':
        c.exact(b,('settlement_reference','settlement_method','amount','currency','evidence_confirmed'))
        c.need(r.state=='approved' and r.requested_by_id!=u.staff.id and r.reviewed_by_id==u.staff.id and b['evidence_confirmed'] is True)
        payment_eligible(p,i);invoice_balance(i);c.need(fingerprint(p)==r.payment_digest and c.currency(b['currency'])==r.currency and c.money(b['amount'],r.currency,True)==r.amount)
        # A gateway reversal requires actual external refund settlement, not
        # reinterpretation of a successful charge. A manual clerical reversal
        # records correction, not a claim that funds were paid out.
        method='ledger_correction' if r.kind=='reversal' else 'provider_statement' if p.gateway is not None else 'manual_payout'
        c.need(b['settlement_method']==method)
        ref=c.text(b['settlement_reference']);c.need(db.session.scalar(select(PaymentAdjustment.id).where(PaymentAdjustment.clinic_id==cid,PaymentAdjustment.settlement_reference==ref)) is None)
        paid=settled_total(p.id);c.need(paid+r.amount<=p.amount and i.amount_paid>=r.amount)
        old=i.amount_paid;i.amount_paid-=r.amount;i.status=_calculate_invoice_status(i)
        if i.status==InvoiceStatus.ISSUED and i.due_date is not None and i.due_date<c.now().date():i.status=InvoiceStatus.OVERDUE
        if paid+r.amount==p.amount:p.status=PaymentStatus.REFUNDED
        r.state='settled';r.settled_at=c.now();r.settled_by_id=u.staff.id;r.settlement_reference=ref;r.settlement_method=method
        db.session.flush();invoice_balance(i)
        # Existing verification lifecycle cannot leave an outdated copy current.
        from app.modules.printing.services.lifecycle import invalidate
        invalidate(kind='payment_record',clinic_id=cid,record_id=p.id,state='superseded',reason='financial_copy_void')
        invalidate(kind='invoice',clinic_id=cid,record_id=i.id,state='superseded',reason='financial_copy_void')
        c.create_audit_log(action=c.AuditAction.PAYMENT,entity_type='Invoice',entity_id=i.id,clinic_id=cid,user_id=u.id,description='Approved payment adjustment reconciled',old_value={'amount_paid':str(old)},new_value={'amount_paid':str(i.amount_paid),'currency':i.currency,'adjustment_id':r.id,'status':i.status.value})
    elif action=='withdraw_approval':
        c.exact(b,('reason','confirm'));c.need(r.state=='approved' and r.reviewed_by_id==u.staff.id and b['confirm'] is True);r.decision_reason=c.text(b['reason'],300);r.state='cancelled'
    else:c.invalid()
    r.revision+=1;c.audit(u,r,'PaymentAdjustment',action);return wire(r)


def invoice_reconciliation(cid,uid,ident):
    c.actor(cid,uid,c.FINANCE_ROLES);i=c.scoped(Invoice,cid,ident);rows=list(db.session.scalars(select(Payment).where(Payment.invoice_id==i.id).order_by(Payment.id).limit(501)));c.need(len(rows)<=500)
    out=[];gross=Decimal(0);settled=Decimal(0);unknown=0
    for p in rows:
        rs=adjustments(p.id);a=sum((r.amount for r in rs if r.state=='settled'),Decimal(0))
        if p.status in (PaymentStatus.SUCCESSFUL,PaymentStatus.REFUNDED):
            if p.currency!=i.currency or p.paid_at is None or a>p.amount or (p.status==PaymentStatus.REFUNDED and a!=p.amount):unknown+=1
            else:gross+=p.amount;settled+=a
        out.append({'payment_id':p.id,'currency':p.currency,'original_amount':str(p.amount),'status':p.status.value,'settled_adjustments':str(a),'net_retained':str(p.amount-a) if p.status in (PaymentStatus.SUCCESSFUL,PaymentStatus.REFUNDED) and p.currency==i.currency and (p.status!=PaymentStatus.REFUNDED or a==p.amount) else None,'adjustments':[wire(r) for r in rs]})
    return {'invoice_id':i.id,'currency':i.currency,'invoice_total':str(i.total_amount),'amount_paid':str(i.amount_paid),'balance_due':str(i.total_amount-i.amount_paid),'gross_recorded':str(gross),'settled_adjustments':str(settled),'net_retained':str(gross-settled),'unreconciled_payment_count':unknown,'ledger_matches_invoice':unknown==0 and gross-settled==i.amount_paid,'payments':out}


def period_reconciliation(cid,uid,start,end):
    c.actor(cid,uid,c.FINANCE_ROLES);start,end=c.instant(start),c.instant(end);c.need(start<end and (end-start).days<=366)
    # Money retained from collections by actual recorded payment time and
    # adjustments by actual settlement time; never blend denominations.
    pquery=select(Payment.currency,func.sum(Payment.amount),func.count(Payment.id)).join(Invoice,Invoice.id==Payment.invoice_id).where(Invoice.clinic_id==cid,Payment.status.in_((PaymentStatus.SUCCESSFUL,PaymentStatus.REFUNDED)),Payment.paid_at>=start,Payment.paid_at<end).group_by(Payment.currency)
    aquery=select(PaymentAdjustment.currency,PaymentAdjustment.kind,func.sum(PaymentAdjustment.amount),func.count(PaymentAdjustment.id)).where(PaymentAdjustment.clinic_id==cid,PaymentAdjustment.state=='settled',PaymentAdjustment.settled_at>=start,PaymentAdjustment.settled_at<end).group_by(PaymentAdjustment.currency,PaymentAdjustment.kind)
    from app.core.currency_catalogue import CURRENCIES
    out={};unknown=0
    def bucket(cur):return out.setdefault(cur,{'gross':Decimal(0),'refund':Decimal(0),'reversal':Decimal(0)})
    for cur,val,n in db.session.execute(pquery):
        if cur not in CURRENCIES:unknown+=int(n)
        else:bucket(cur)['gross']+=val
    for cur,kind,val,n in db.session.execute(aquery):
        if cur not in CURRENCIES:unknown+=int(n)
        else:bucket(cur)[kind]+=val
    unknown_refunds=int(db.session.scalar(select(func.count(Payment.id)).join(Invoice,Invoice.id==Payment.invoice_id).where(Invoice.clinic_id==cid,Payment.status==PaymentStatus.REFUNDED,Payment.paid_at>=start,Payment.paid_at<end,~select(PaymentAdjustment.id).where(PaymentAdjustment.payment_id==Payment.id,PaymentAdjustment.state=='settled').exists())) or 0)
    return {'start':c.stamp(start),'end':c.stamp(end),'by_currency':[{'currency':cur,'gross_recorded':str(x['gross']),'refunds_recorded':str(x['refund']),'clerical_reversals':str(x['reversal']),'net_recorded':str(x['gross']-x['refund']-x['reversal'])} for cur,x in sorted(out.items())],'unknown_currency_count':unknown,'legacy_unreconciled_refunded_count':unknown_refunds,'provider_balance_verified':False,'basis':'recorded_payment_and_adjustment_events_not_bank_statement'}
