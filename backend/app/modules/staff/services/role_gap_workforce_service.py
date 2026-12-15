"""Shift planning, actual time capture, append-only corrections and approval.
Leave, excuses and payroll remain their existing separate authorities.
"""
from datetime import timedelta
from sqlalchemy import select
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import LeaveStatus
from app.core.utils.decorators import transactional
from app.modules.staff.models.staff_model import Staff,LeaveRequest,PayrollRecord
from app.modules.inventory.models.role_gap_business_models import WorkforceShift,AttendanceEvent
from app.modules.inventory.services import role_gap_business_common as c


def history(r):return [{'revision':e.revision,'action':e.action,'actor_staff_id':e.actor_staff_id,'recorded_at':c.stamp(e.recorded_at),'payload':e.payload} for e in db.session.scalars(select(AttendanceEvent).where(AttendanceEvent.shift_id==r.id,AttendanceEvent.clinic_id==r.clinic_id).order_by(AttendanceEvent.revision))]
def wire(r,detail=False):
    duration=int((c.utc(r.checked_out_at)-c.utc(r.checked_in_at)).total_seconds()) if r.checked_out_at is not None and r.checked_in_at is not None else None
    out={'id':r.id,'clinic_id':r.clinic_id,'staff_id':r.staff_id,'starts_at':c.stamp(r.starts_at),'ends_at':c.stamp(r.ends_at),'state':r.state,'revision':r.revision,'checked_in_at':c.stamp(r.checked_in_at),'checked_out_at':c.stamp(r.checked_out_at),'actual_seconds':duration,'approved_seconds':duration if r.state=='approved' else None,'approved_by_id':r.approved_by_id,'approved_at':c.stamp(r.approved_at),'duty_state':'on_shift' if r.state=='present' and c.utc(r.ends_at)>=c.now() else 'not_confirmed_on_shift'}
    if detail:out['history']=history(r)
    return out

def event(u,r,action,p):
    db.session.add(AttendanceEvent(shift_id=r.id,clinic_id=r.clinic_id,actor_staff_id=u.staff.id,revision=r.revision,action=action,recorded_at=c.now(),payload=p));db.session.flush();c.audit(u,r,'WorkforceShift',action)

def schedule_guard(sid,cid,start,end,exclude=None):
    q=select(WorkforceShift.id).where(WorkforceShift.clinic_id==cid,WorkforceShift.staff_id==sid,WorkforceShift.state!='cancelled',WorkforceShift.starts_at<end,WorkforceShift.ends_at>start)
    if exclude is not None:q=q.where(WorkforceShift.id!=exclude)
    c.need(db.session.scalar(q.limit(1)) is None)
    # Use clinic-local dates for leave coverage (not UTC dates).
    from zoneinfo import ZoneInfo
    from app.modules.clinic.models.clinic_model import Clinic
    try:zone=ZoneInfo(db.session.get(Clinic,cid).timezone)
    except (ValueError,TypeError,KeyError):c.invalid()
    a=start.astimezone(zone).date();b=(end-timedelta(microseconds=1)).astimezone(zone).date()
    c.need(db.session.scalar(select(LeaveRequest.id).where(LeaveRequest.staff_id==sid,LeaveRequest.status==LeaveStatus.APPROVED,LeaveRequest.start_date<=b,LeaveRequest.end_date>=a).limit(1)) is None)

def window(start,end):
    start,end=c.instant(start),c.instant(end);c.need(start<end and end-start<=timedelta(hours=24));return start,end

def shift_list(cid,uid,page):
    u=c.actor(cid,uid,c.STAFF_ROLES);q=select(WorkforceShift).where(WorkforceShift.clinic_id==cid)
    if u.role!=Role.ADMIN:q=q.where(WorkforceShift.staff_id==u.staff.id)
    return c.paginated(q,WorkforceShift,page,wire)
def shift_detail(cid,uid,ident):
    u=c.actor(cid,uid,c.STAFF_ROLES);r=c.scoped(WorkforceShift,cid,ident)
    if u.role!=Role.ADMIN and r.staff_id!=u.staff.id:c.deny()
    return wire(r,True)

@transactional
def shift_create(cid,uid,raw):
    u=c.actor(cid,uid,(Role.ADMIN,),lock=True);c.exact(raw,('staff_id','starts_at','ends_at','request_key'));old,k,d=c.replay(WorkforceShift,cid,u,raw)
    if old:return wire(old,True)
    staff=c.target_staff(cid,raw['staff_id']);start,end=window(raw['starts_at'],raw['ends_at']);c.need(end>c.now() and start<=c.now()+timedelta(days=365));schedule_guard(staff.id,cid,start,end)
    r=WorkforceShift(clinic_id=cid,staff_id=staff.id,starts_at=start,ends_at=end,state='scheduled',revision=1,created_by_id=u.staff.id,created_at=c.now(),request_key=k,request_digest=d);db.session.add(r);db.session.flush();event(u,r,'create',{'starts_at':c.stamp(start),'ends_at':c.stamp(end)});return wire(r,True)

@transactional
def shift_action(cid,uid,ident,raw):
    u=c.actor(cid,uid,c.STAFF_ROLES,lock=True);r=c.scoped(WorkforceShift,cid,ident,True);action,p=c.envelope(raw);c.revision(r,raw);now=c.now();own=r.staff_id==u.staff.id;manager=u.role==Role.ADMIN
    if action in ('check_in','check_out'):
        if not own:c.deny()
        c.exact(p,('confirm',));c.need(p['confirm'] is True)
        if action=='check_in':
            c.need(r.state=='scheduled' and c.utc(r.starts_at)-timedelta(hours=2)<=now<c.utc(r.ends_at));schedule_guard(r.staff_id,cid,c.utc(r.starts_at),c.utc(r.ends_at),r.id)
            c.need(db.session.scalar(select(WorkforceShift.id).where(WorkforceShift.staff_id==r.staff_id,WorkforceShift.clinic_id==cid,WorkforceShift.state=='present').limit(1)) is None)
            r.checked_in_at=now;r.state='present'
        else:
            c.need(r.state=='present' and r.checked_in_at is not None and c.utc(r.checked_in_at)<=now and now-c.utc(r.checked_in_at)<=timedelta(hours=48));r.checked_out_at=now;r.state='submitted'
        evidence={'time':c.stamp(now)}
    elif action in ('cancel','reschedule','mark_absent','approve','correct','reopen'):
        if not manager:c.deny()
        if action=='reschedule':
            c.exact(p,('starts_at','ends_at','reason','confirm'));c.need(p['confirm'] is True and r.state=='scheduled');start,end=window(p['starts_at'],p['ends_at']);c.need(end>now);schedule_guard(r.staff_id,cid,start,end,r.id);evidence={'reason':c.text(p['reason'],300),'prior_start':c.stamp(r.starts_at),'prior_end':c.stamp(r.ends_at),'starts_at':c.stamp(start),'ends_at':c.stamp(end)};r.starts_at=start;r.ends_at=end
        elif action=='correct':
            c.exact(p,('checked_in_at','checked_out_at','reason','confirm'));c.need(p['confirm'] is True and not own and r.state in ('scheduled','present','submitted','absent'))
            a,b=window(p['checked_in_at'],p['checked_out_at']);c.need(c.utc(r.starts_at)-timedelta(hours=2)<=a<b<=now and b<=c.utc(r.ends_at)+timedelta(hours=12))
            # Preserve actual prior evidence; corrected times cannot overlap another attendance record.
            c.need(db.session.scalar(select(WorkforceShift.id).where(WorkforceShift.clinic_id==cid,WorkforceShift.staff_id==r.staff_id,WorkforceShift.id!=r.id,WorkforceShift.state.in_(('present','submitted','approved')),WorkforceShift.checked_in_at<b,((WorkforceShift.checked_out_at.is_(None))|(WorkforceShift.checked_out_at>a))).limit(1)) is None)
            evidence={'reason':c.text(p['reason'],300),'previous_check_in':c.stamp(r.checked_in_at),'previous_check_out':c.stamp(r.checked_out_at),'corrected_check_in':c.stamp(a),'corrected_check_out':c.stamp(b)};r.checked_in_at=a;r.checked_out_at=b;r.state='submitted';r.approved_by_id=None;r.approved_at=None
        else:
            c.exact(p,('reason','confirm'));c.need(p['confirm'] is True);evidence={'reason':c.text(p['reason'],300)}
            if action=='cancel':c.need(r.state=='scheduled');r.state='cancelled'
            elif action=='mark_absent':c.need(not own and r.state=='scheduled' and now>=c.utc(r.ends_at));r.state='absent'
            elif action=='approve':c.need(not own and r.state=='submitted' and r.checked_in_at is not None and r.checked_out_at is not None);r.state='approved';r.approved_by_id=u.staff.id;r.approved_at=now
            else:c.need(not own and r.state=='approved');r.state='submitted';r.approved_by_id=None;r.approved_at=None
    else:c.invalid()
    r.revision+=1;event(u,r,action,evidence);return wire(r,True)


def payroll_evidence(cid,uid,ident):
    u=c.actor(cid,uid,(Role.ADMIN,Role.ACCOUNTANT));p=db.session.scalar(select(PayrollRecord).join(Staff,Staff.id==PayrollRecord.staff_id).where(PayrollRecord.id==c.integer(ident),Staff.clinic_id==cid))
    if p is None:c.deny()
    from datetime import datetime,time,timezone
    from zoneinfo import ZoneInfo
    from app.modules.clinic.models.clinic_model import Clinic
    try:zone=ZoneInfo(db.session.get(Clinic,cid).timezone)
    except (ValueError,TypeError,KeyError):c.invalid()
    a=datetime.combine(p.pay_period_start,time.min,tzinfo=zone).astimezone(timezone.utc);b=datetime.combine(p.pay_period_end+timedelta(days=1),time.min,tzinfo=zone).astimezone(timezone.utc)
    rows=list(db.session.scalars(select(WorkforceShift).where(WorkforceShift.clinic_id==cid,WorkforceShift.staff_id==p.staff_id,WorkforceShift.starts_at<b,WorkforceShift.ends_at>a,WorkforceShift.state!='cancelled').order_by(WorkforceShift.starts_at).limit(501)));c.need(len(rows)<=500)
    seconds=sum(max(0,int((min(b,c.utc(r.checked_out_at))-max(a,c.utc(r.checked_in_at))).total_seconds())) for r in rows if r.state=='approved' and r.checked_in_at and r.checked_out_at)
    return {'payroll_id':p.id,'staff_id':p.staff_id,'period_start':p.pay_period_start.isoformat(),'period_end':p.pay_period_end.isoformat(),'approved_attendance_seconds':seconds,'unapproved_shift_count':sum(r.state in ('scheduled','present','submitted') for r in rows),'absent_shift_count':sum(r.state=='absent' for r in rows),'shift_count':len(rows),'currency':p.currency,'recorded_net_pay':str(p.net_pay),'payroll_amount_recalculated':False,'coverage_verified':False}


def own_payroll(cid,uid,page):
    u=c.actor(cid,uid,c.STAFF_ROLES)
    q=select(PayrollRecord).where(PayrollRecord.staff_id==u.staff.id)
    def wire_pay(p):return {'id':p.id,'staff_id':p.staff_id,'pay_period_start':p.pay_period_start.isoformat(),'pay_period_end':p.pay_period_end.isoformat(),'currency':p.currency,'base_salary':str(p.base_salary),'bonuses':str(p.bonuses),'deductions':str(p.deductions),'net_pay':str(p.net_pay),'paid_at':c.stamp(p.paid_at)}
    return c.paginated(q,PayrollRecord,page,wire_pay)
