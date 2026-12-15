"""Quarantine and supplier lifecycle, with authoritative available-stock mutation."""
from decimal import Decimal
from datetime import date
from sqlalchemy import select,func
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.inventory_enums import StockMovementType
from app.core.utils.decorators import transactional
from app.modules.inventory.models.inventory_model import InventoryItem,InventoryBatch,InventorySupplier
from app.modules.pharmacy.models.pharmacy_model import Drug,DrugBatch
from app.modules.inventory.services import inventory_service as inventory
from app.modules.pharmacy.services import pharmacy_service as pharmacy
from app.modules.inventory.models.role_gap_business_models import StockDisposition,PurchaseOrder,PurchaseLine,PurchaseReceipt,PurchaseReturn
from app.modules.inventory.services import role_gap_business_common as c


def batch_for(cid,kind,bid):
    bid=c.integer(bid)
    if kind=='inventory':
        candidate=db.session.get(InventoryBatch,bid)
        if candidate is None:c.deny()
        item=c.scoped(InventoryItem,cid,candidate.item_id,True)
        b=db.session.scalar(select(InventoryBatch).where(InventoryBatch.id==bid,InventoryBatch.item_id==item.id).with_for_update().execution_options(populate_existing=True))
        if b is None:c.deny()
        return b,item
    if kind=='drug':
        b=c.scoped(DrugBatch,cid,bid,True)
        d=db.session.get(Drug,b.drug_id,populate_existing=True)
        if d is None or d.clinic_id not in (None,cid):c.deny()
        return b,d
    c.invalid()


def expired(b):return b.expiry_date is not None and b.expiry_date<=c.now().date()

def kind_of(r):return 'inventory' if r.inventory_batch_id is not None else 'drug'
def bid_of(r):return r.inventory_batch_id or r.drug_batch_id

def mutate_stock(u,b,item,kind,qty,reference,reference_id,reason):
    # Inventory must use the canonical stock movement ledger. Unwrapped call
    # deliberately joins the enclosing transaction rather than committing early.
    if qty<0:c.need(b.quantity_on_hand>=-qty)
    if qty>0:c.need(not expired(b) and item.is_active and (kind!='inventory' or b.is_active))
    if kind=='inventory':
        movement=inventory.record_stock_movement.__wrapped__(item_id=item.id,batch_id=b.id,movement_type=StockMovementType.ADJUSTMENT,quantity=qty,performed_by_id=u.staff.id,reason=reason,reference_type=reference,reference_id=reference_id,clinic_id=u.staff.clinic_id,_rg3_authorized=True)
        return movement.id
    from app.modules.appointment.services import role_gap_controlled_service as controlled
    if controlled.controlled(item):
        controlled.require(b.clinic_id,u.staff.id,(Role.PHARMACIST,),'pharmacist_staff_ids',[item.id])
    before=b.quantity_on_hand;b.quantity_on_hand+=qty;db.session.flush()
    c.create_audit_log(action=c.AuditAction.UPDATE,entity_type='DrugBatch',entity_id=b.id,clinic_id=b.clinic_id,user_id=u.id,description='ROLE-GAP01 pharmacy stock adjustment',new_value={'quantity_before':before,'quantity_after':b.quantity_on_hand,'delta':qty,'reference_type':reference,'reference_id':reference_id})
    return None


def stock_wire(r):return {'id':r.id,'clinic_id':r.clinic_id,'kind':kind_of(r),'batch_id':bid_of(r),'quantity':r.quantity,'reason_code':r.reason_code,'reason':r.reason,'state':r.state,'revision':r.revision,'requested_by_id':r.requested_by_id,'reviewed_by_id':r.reviewed_by_id,'created_at':c.stamp(r.created_at),'reviewed_at':c.stamp(r.reviewed_at),'decision_reason':r.decision_reason,'removal_movement_id':r.removal_movement_id,'release_movement_id':r.release_movement_id}

def stock_list(cid,uid,page):
    c.actor(cid,uid,c.STOCK_ROLES)
    return c.paginated(select(StockDisposition).where(StockDisposition.clinic_id==cid),StockDisposition,page,stock_wire)

@transactional
def stock_create(cid,uid,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);c.exact(raw,('kind','batch_id','quantity','reason_code','reason','request_key'))
    old,k,d=c.replay(StockDisposition,cid,u,raw)
    if old:return stock_wire(old)
    kind=raw['kind'];b,item=batch_for(cid,kind,raw['batch_id']);q=c.integer(raw['quantity']);reason=c.text(raw['reason'],300);code=raw['reason_code']
    if code not in ('damaged','expired','quarantine'):c.invalid()
    if code=='expired':c.need(expired(b))
    if code=='quarantine':c.need(not expired(b))
    if kind=='drug' and u.role!=Role.PHARMACIST:c.deny()
    c.need(item.is_active and (kind!='inventory' or b.is_active) and b.quantity_on_hand>=q)
    r=StockDisposition(clinic_id=cid,inventory_batch_id=b.id if kind=='inventory' else None,drug_batch_id=b.id if kind=='drug' else None,quantity=q,reason_code=code,reason=reason,state='quarantined',requested_by_id=u.staff.id,created_at=c.now(),revision=1,request_key=k,request_digest=d)
    db.session.add(r);db.session.flush();r.removal_movement_id=mutate_stock(u,b,item,kind,-q,'role_gap_stock_case',r.id,reason);c.audit(u,r,'StockDisposition','create',{'quantity':q,'reason_code':code,'state':r.state,'kind':kind,'batch_id':b.id});return stock_wire(r)

@transactional
def stock_decide(cid,uid,ident,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);r=c.scoped(StockDisposition,cid,ident,True);action,p=c.envelope(raw);c.revision(r,raw);c.exact(p,('reason','confirm'));reason=c.text(p['reason'],300)
    c.need(p['confirm'] is True and r.state=='quarantined' and r.requested_by_id!=u.staff.id)
    b,item=batch_for(cid,kind_of(r),bid_of(r))
    if action=='release':
        if u.role!=(Role.PHARMACIST if kind_of(r)=='drug' else Role.ADMIN):c.deny()
        c.need(r.reason_code=='quarantine' and not expired(b));r.release_movement_id=mutate_stock(u,b,item,kind_of(r),r.quantity,'role_gap_stock_case',r.id,reason);r.state='released'
    elif action=='write_off':
        if u.role!=Role.ADMIN:c.deny()
        r.state='written_off'
    else:c.invalid()
    r.reviewed_by_id=u.staff.id;r.reviewed_at=c.now();r.decision_reason=reason;r.revision+=1;c.audit(u,r,'StockDisposition',action);return stock_wire(r)


def item_for(cid,kind,ident):
    if kind=='inventory':r=c.scoped(InventoryItem,cid,ident,True)
    elif kind=='drug':
        r=db.session.scalar(select(Drug).where(Drug.id==c.integer(ident), (Drug.clinic_id==cid)|(Drug.clinic_id.is_(None))).with_for_update().execution_options(populate_existing=True))
        if r is None:c.deny()
    else:c.invalid()
    c.need(r.is_active);return r

def supplier(cid,ident,active=True):
    r=c.scoped(InventorySupplier,cid,ident,True)
    if active:c.need(r.is_active)
    return r

def lines(order):return list(db.session.scalars(select(PurchaseLine).where(PurchaseLine.order_id==order.id).order_by(PurchaseLine.id)))
def receipts(line):return list(db.session.scalars(select(PurchaseReceipt).where(PurchaseReceipt.line_id==line.id).order_by(PurchaseReceipt.id)))
def returns(receipt):return list(db.session.scalars(select(PurchaseReturn).where(PurchaseReturn.receipt_id==receipt.id).order_by(PurchaseReturn.id)))
def qty_received(line):return int(db.session.scalar(select(func.coalesce(func.sum(PurchaseReceipt.quantity),0)).where(PurchaseReceipt.line_id==line.id)))
def receipt_wire(r):return {'id':r.id,'line_id':r.line_id,'kind':kind_of(r),'batch_id':bid_of(r),'quantity':r.quantity,'received_at':c.stamp(r.received_at),'received_by_id':r.received_by_id,'delivery_reference':r.delivery_reference,'movement_id':r.movement_id}
def return_wire(r):return {'id':r.id,'receipt_id':r.receipt_id,'quantity':r.quantity,'state':r.state,'revision':r.revision,'reason':r.reason,'requested_by_id':r.requested_by_id,'reviewed_by_id':r.reviewed_by_id,'returned_by_id':r.returned_by_id,'reconciled_by_id':r.reconciled_by_id,'created_at':c.stamp(r.created_at),'returned_at':c.stamp(r.returned_at),'reconciled_at':c.stamp(r.reconciled_at),'return_reference':r.return_reference,'credit_reference':r.credit_reference,'credit_amount':str(r.credit_amount) if r.credit_amount is not None else None,'decision_reason':r.decision_reason}
def line_wire(l):
    rs=receipts(l);return {'id':l.id,'kind':'inventory' if l.inventory_item_id else 'drug','item_id':l.inventory_item_id or l.drug_id,'quantity':l.quantity,'unit_cost':str(l.unit_cost),'received_quantity':sum(r.quantity for r in rs),'receipts':[receipt_wire(r) for r in rs]}
def po_wire(o,detail=False):
    row={'id':o.id,'clinic_id':o.clinic_id,'supplier_id':o.supplier_id,'state':o.state,'revision':o.revision,'currency':o.currency,'requested_by_id':o.requested_by_id,'approved_by_id':o.approved_by_id,'created_at':c.stamp(o.created_at),'approved_at':c.stamp(o.approved_at),'closed_at':c.stamp(o.closed_at),'close_reason':o.close_reason}
    if detail:
        ls=lines(o);rs=[r for l in ls for r in receipts(l)];ret=[r for q in rs for r in returns(q)]
        unit={l.id:l.unit_cost for l in ls};receipt_line={r.id:r.line_id for r in rs}
        gross=sum((r.quantity*unit[r.line_id] for r in rs),Decimal(0));returned=sum((r.quantity*unit[receipt_line[r.receipt_id]] for r in ret if r.state in ('returned','reconciled')),Decimal(0));credit=sum((r.credit_amount for r in ret if r.state=='reconciled'),Decimal(0))
        row.update(lines=[line_wire(l) for l in ls],returns=[return_wire(r) for r in ret],ordered_value=str(sum((l.quantity*l.unit_cost for l in ls),Decimal(0))),received_value=str(gross),returned_value=str(returned),supplier_credit_recorded=str(credit),credit_outstanding=str(returned-credit),net_received_value=str(gross-returned),supplier_funds_moved=False)
    return row

def purchase_list(cid,uid,page):
    c.actor(cid,uid,(*c.STOCK_ROLES,Role.ACCOUNTANT));return c.paginated(select(PurchaseOrder).where(PurchaseOrder.clinic_id==cid),PurchaseOrder,page,po_wire)
def purchase_detail(cid,uid,ident):
    c.actor(cid,uid,(*c.STOCK_ROLES,Role.ACCOUNTANT));return po_wire(c.scoped(PurchaseOrder,cid,ident),True)

@transactional
def purchase_create(cid,uid,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);c.exact(raw,('supplier_id','currency','lines','request_key'));old,k,d=c.replay(PurchaseOrder,cid,u,raw)
    if old:return po_wire(old,True)
    s=supplier(cid,raw['supplier_id']);cur=c.currency(raw['currency']);rows=raw['lines'];seen=set();items=[];total=Decimal(0)
    if type(rows) is not list or not 1<=len(rows)<=30:c.invalid()
    for p in rows:
        c.exact(p,('kind','item_id','quantity','unit_cost'));item=item_for(cid,p['kind'],p['item_id']);q=c.integer(p['quantity'],1,1000000);cost=c.money(p['unit_cost'],cur)
        # InventoryBatch.unit_cost stores two decimal places. Avoid silent rounding.
        if p['kind']=='inventory' and cost!=cost.quantize(Decimal('.01')):c.invalid()
        pair=(p['kind'],item.id)
        if pair in seen:c.invalid()
        seen.add(pair);items.append((pair,q,cost));total+=q*cost
    c.money(format(total,'f'),cur)
    o=PurchaseOrder(clinic_id=cid,supplier_id=s.id,currency=cur,state='requested',revision=1,requested_by_id=u.staff.id,created_at=c.now(),request_key=k,request_digest=d);db.session.add(o);db.session.flush()
    for (kind,i),q,cost in items:db.session.add(PurchaseLine(order_id=o.id,inventory_item_id=i if kind=='inventory' else None,drug_id=i if kind=='drug' else None,quantity=q,unit_cost=cost))
    db.session.flush();c.audit(u,o,'PurchaseOrder','create',{'line_count':len(items),'currency':cur,'ordered_value':str(total)});return po_wire(o,True)

@transactional
def purchase_decide(cid,uid,ident,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);o=c.scoped(PurchaseOrder,cid,ident,True);action,p=c.envelope(raw);c.revision(o,raw);c.exact(p,('reason','confirm'));reason=c.text(p['reason'],300);c.need(p['confirm'] is True)
    if action in ('approve','reject'):
        if u.role!=Role.ADMIN:c.deny()
        c.need(o.state=='requested' and o.requested_by_id!=u.staff.id)
        if action=='approve':supplier(cid,o.supplier_id);o.state='approved';o.approved_by_id=u.staff.id;o.approved_at=c.now()
        else:o.state='rejected';o.closed_at=c.now();o.close_reason=reason
    elif action=='cancel':
        c.need(o.state in ('requested','approved') and (u.role==Role.ADMIN or o.requested_by_id==u.staff.id));o.state='cancelled';o.closed_at=c.now();o.close_reason=reason
    elif action=='close':
        if u.role!=Role.ADMIN:c.deny()
        c.need(o.state in ('part_received','received'));o.state='closed';o.closed_at=c.now();o.close_reason=reason
    else:c.invalid()
    o.revision+=1;c.audit(u,o,'PurchaseOrder',action,{'state':o.state,'revision':o.revision,'reason':reason});return po_wire(o,True)


def receiving_batch(cid,o,l,p,u):
    kind='inventory' if l.inventory_item_id is not None else 'drug';item=item_for(cid,kind,l.inventory_item_id or l.drug_id);name=c.text(p['batch_number'],100);expiry=c.day(p['expiry_date']) if p['expiry_date'] is not None else None
    if expiry is not None:c.need(expiry>c.now().date())
    if kind=='drug' and expiry is None:c.invalid()
    if kind=='inventory':
        b=db.session.scalar(select(InventoryBatch).where(InventoryBatch.item_id==item.id,InventoryBatch.batch_number==name).with_for_update().execution_options(populate_existing=True))
        if b is None:b=inventory.create_inventory_batch.__wrapped__(item_id=item.id,batch_number=name,unit_cost=l.unit_cost,expiry_date=expiry,supplier_id=o.supplier_id,clinic_id=cid)
        c.need(b.is_active and b.supplier_id==o.supplier_id and b.expiry_date==expiry and b.unit_cost==l.unit_cost)
    else:
        b=db.session.scalar(select(DrugBatch).where(DrugBatch.clinic_id==cid,DrugBatch.drug_id==item.id,DrugBatch.batch_number==name).with_for_update().execution_options(populate_existing=True))
        if b is None:b=pharmacy.add_batch.__wrapped__(cid,item.id,name,0,expiry,supplier_id=o.supplier_id)
        c.need(b.supplier_id==o.supplier_id and b.expiry_date==expiry)
    return kind,item,b

@transactional
def purchase_receive(cid,uid,ident,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);o=c.scoped(PurchaseOrder,cid,ident,True);c.exact(raw,('expected_revision','line_id','quantity','batch_number','expiry_date','delivery_reference','confirmed'));c.revision(o,raw);c.need(raw['confirmed'] is True and o.state in ('approved','part_received'));supplier(cid,o.supplier_id)
    l=db.session.scalar(select(PurchaseLine).where(PurchaseLine.id==c.integer(raw['line_id']),PurchaseLine.order_id==o.id).with_for_update());
    if l is None:c.deny()
    q=c.integer(raw['quantity']);ref=c.text(raw['delivery_reference']);prior=receipts(l);c.need(len(prior)<100 and qty_received(l)+q<=l.quantity and not any(r.delivery_reference==ref for r in prior))
    if l.drug_id is not None and u.role!=Role.PHARMACIST:c.deny()
    kind,item,b=receiving_batch(cid,o,l,raw,u)
    r=PurchaseReceipt(clinic_id=cid,line_id=l.id,inventory_batch_id=b.id if kind=='inventory' else None,drug_batch_id=b.id if kind=='drug' else None,quantity=q,received_by_id=u.staff.id,received_at=c.now(),delivery_reference=ref);db.session.add(r);db.session.flush()
    r.movement_id=mutate_stock(u,b,item,kind,q,'role_gap_purchase_receipt',r.id,'Supplier delivery received');db.session.flush()
    o.revision+=1;o.state='received' if all(qty_received(x)==x.quantity for x in lines(o)) else 'part_received';c.audit(u,o,'PurchaseOrder','receive',{'receipt_id':r.id,'line_id':l.id,'quantity':q,'revision':o.revision,'state':o.state});return po_wire(o,True)


def return_context(cid,rid):
    r=c.scoped(PurchaseReceipt,cid,rid,True);l=db.session.get(PurchaseLine,r.line_id);o=c.scoped(PurchaseOrder,cid,l.order_id,True)
    return r,l,o

@transactional
def return_create(cid,uid,raw):
    u=c.actor(cid,uid,c.STOCK_ROLES,lock=True);c.exact(raw,('receipt_id','quantity','reason','request_key'));old,k,d=c.replay(PurchaseReturn,cid,u,raw)
    if old:return return_wire(old)
    receipt,l,o=return_context(cid,raw['receipt_id']);q=c.integer(raw['quantity']);reason=c.text(raw['reason'],300)
    c.need(len(returns(receipt))<100 and o.state in ('part_received','received','closed') and sum(x.quantity for x in returns(receipt) if x.state not in ('rejected','cancelled'))+q<=receipt.quantity)
    b,item=batch_for(cid,kind_of(receipt),bid_of(receipt));c.need(b.quantity_on_hand>=q and b.supplier_id==o.supplier_id)
    r=PurchaseReturn(clinic_id=cid,receipt_id=receipt.id,quantity=q,state='requested',revision=1,reason=reason,request_key=k,request_digest=d,requested_by_id=u.staff.id,created_at=c.now());db.session.add(r);db.session.flush();c.audit(u,r,'PurchaseReturn','create');return return_wire(r)

@transactional
def return_action(cid,uid,ident,raw):
    u=c.actor(cid,uid,(*c.STOCK_ROLES,Role.ACCOUNTANT),lock=True);r=c.scoped(PurchaseReturn,cid,ident,True);action,p=c.envelope(raw);c.revision(r,raw);receipt,l,o=return_context(cid,r.receipt_id)
    if action in ('approve','reject','cancel'):
        c.exact(p,('reason','confirm'));reason=c.text(p['reason'],300);c.need(p['confirm'] is True)
        if action=='cancel':c.need(r.state in ('requested','approved') and (u.role==Role.ADMIN or u.staff.id==r.requested_by_id));r.state='cancelled'
        else:
            if u.role!=Role.ADMIN:c.deny()
            c.need(r.state=='requested' and r.requested_by_id!=u.staff.id);r.state='approved' if action=='approve' else 'rejected';r.reviewed_by_id=u.staff.id;r.reviewed_at=c.now()
        r.decision_reason=reason
    elif action=='return':
        if u.role not in c.STOCK_ROLES:c.deny()
        c.exact(p,('return_reference','confirm'));c.need(p['confirm'] is True and r.state=='approved');b,item=batch_for(cid,kind_of(receipt),bid_of(receipt));c.need(b.supplier_id==o.supplier_id)
        if kind_of(receipt)=='drug' and u.role!=Role.PHARMACIST:c.deny()
        r.return_reference=c.text(p['return_reference']);r.movement_id=mutate_stock(u,b,item,kind_of(receipt),-r.quantity,'role_gap_purchase_return',r.id,'Supplier return');r.returned_by_id=u.staff.id;r.returned_at=c.now();r.state='returned'
    elif action=='reconcile':
        if u.role!=Role.ACCOUNTANT:c.deny()
        c.exact(p,('credit_reference','credit_amount','currency','confirm'));c.need(p['confirm'] is True and r.state=='returned' and c.currency(p['currency'])==o.currency and u.staff.id!=r.returned_by_id)
        amount=c.money(p['credit_amount'],o.currency);ref=c.text(p['credit_reference']);c.need(amount==r.quantity*l.unit_cost and db.session.scalar(select(PurchaseReturn.id).where(PurchaseReturn.clinic_id==cid,PurchaseReturn.credit_reference==ref)) is None)
        r.credit_amount=amount;r.credit_reference=ref;r.reconciled_by_id=u.staff.id;r.reconciled_at=c.now();r.state='reconciled'
    else:c.invalid()
    r.revision+=1;c.audit(u,r,'PurchaseReturn',action);return return_wire(r)

def return_list(cid,uid,page):
    c.actor(cid,uid,(*c.STOCK_ROLES,Role.ACCOUNTANT));return c.paginated(select(PurchaseReturn).where(PurchaseReturn.clinic_id==cid),PurchaseReturn,page,return_wire)


def inventory_available_guard(item,batch,quantity,*,allow_expired=False):
    """Guard existing generic outflows/transfers while feature is enabled."""
    if not c.enabled():return
    if batch is None:
        allocated=db.session.scalar(select(func.coalesce(func.sum(InventoryBatch.quantity_on_hand),0)).where(InventoryBatch.item_id==item.id));c.need(item.quantity_on_hand-int(allocated)>=quantity)
    elif not allow_expired:c.need(not expired(batch))
