"""Driver transfer and historical fleet reporting over actual recorded evidence."""
from datetime import datetime, timezone
from decimal import Decimal
import time
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus,VehicleStatus
from app.core.enums.audit_enums import AuditAction
from app.core.audit.services.audit_service import create_audit_log
from app.core.audit.models.audit_model import AuditLog
from app.core.audit.integrity import calculate_audit_evidence_sha256
from app.core.exceptions import ConflictError,ValidationError
from app.core.utils.decorators import transactional
from app.modules.ambulance.models.ambulance_model import (AmbulanceTrip,AmbulanceVehicle,AmbulanceVehicleRecord,AmbulanceClosureEvent,AmbulanceCallRoom)
from app.modules.ambulance.services import ambulance_closure_common as c, ambulance_record_service as records, ambulance_vehicle_record_service as vr
from app.modules.ambulance.services import ambulance_call_service as calls, operational_team_service as team, ambulance_tracking_service as gps
from app.modules.staff.models.staff_model import Staff
from app.modules.chat.services.chat_management_service import require_eligible_staff,_eligible

MOVING_PHASES={TripStatus.EN_ROUTE_TO_PICKUP,TripStatus.AT_PICKUP,TripStatus.PATIENT_ON_BOARD,TripStatus.EN_ROUTE_TO_DESTINATION}


def current_duty_vehicle(clinic,sid,now,exclude):
    from sqlalchemy import func
    ids=db.session.query(func.max(AmbulanceVehicleRecord.id)).filter(AmbulanceVehicleRecord.clinic_id==clinic,
        AmbulanceVehicleRecord.action.in_(('shift_start','shift_end'))).group_by(AmbulanceVehicleRecord.vehicle_id)
    rows=AmbulanceVehicleRecord.query.filter(AmbulanceVehicleRecord.id.in_(ids),AmbulanceVehicleRecord.vehicle_id!=exclude).all()
    return any(r.action=='shift_start' and r.payload['driver_id']==sid and r.payload['ends_at']>now for r in rows)


def driver_available(t,sid,now):
    if sid==t.driver_id: return False
    if AmbulanceTrip.query.filter(AmbulanceTrip.clinic_id==t.clinic_id,AmbulanceTrip.id!=t.id,AmbulanceTrip.status.in_(records.ACTIVE),
        db.or_(AmbulanceTrip.driver_id==sid,AmbulanceTrip.paramedic_id==sid)).first() is not None: return False
    return not current_duty_vehicle(t.clinic_id,sid,now,t.vehicle_id)


def transfer_options(clinic,tid,uid,after=0):
    a,t=c.scoped_trip(clinic,tid,uid)
    if a.role not in records.REVIEWERS: records.deny()
    rows=c.q(t).filter_by(action='driver_transfer').order_by(AmbulanceClosureEvent.revision.desc()).limit(30).all()
    candidates=[];next_after=None
    if t.status in MOVING_PHASES:
        from app.core.auth.user.models.user_model import User
        # Bounded eligibility page, with exact role grant revalidation. The
        # final write independently locks the new driver and checks conflicts.
        staff_rows=db.session.execute(_eligible(clinic).where(User.role==Role.DRIVER,Staff.id>after).order_by(Staff.id).limit(101)).all()
        for u,s,role in staff_rows[:100]:
            if role==Role.DRIVER.value and driver_available(t,s.id,int(time.time())):
                candidates.append({'id':s.id,'label':f'{s.first_name} {s.last_name}'})
        if len(staff_rows)>100: next_after=staff_rows[99][1].id
    return {'trip_id':t.id,'current_driver_id':t.driver_id,'latest_revision':c.latest(t),'allowed':t.status in MOVING_PHASES,
        'replacement_drivers':candidates,'next_after_staff_id':next_after,'recent_transfers':[c.wire(r) for r in rows]}


def append_duty(v,a,action,target,payload,now):
    old=vr.last(v,vr.ACTIONS)
    row=AmbulanceVehicleRecord(clinic_id=v.clinic_id,vehicle_id=v.id,actor_user_id=a.id,actor_staff_id=a.staff.id,
        actor_role=a.role.value,revision=(old.revision if old else 0)+1,action=action,target_id=target.id if target else None,recorded_at=now,payload=payload)
    db.session.add(row);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceVehicleRecord',entity_id=row.id,clinic_id=v.clinic_id,user_id=a.id,
        description='Vehicle duty transferred with active trip',new_value={'action':action,'revision':row.revision})
    return row


@transactional
def transfer(clinic,tid,uid,raw):
    a,t=c.scoped_trip(clinic,tid,uid)
    if a.role not in records.REVIEWERS: records.deny()
    action,rev,rkey,rsha=c.envelope(raw)
    if action!='driver_transfer' or raw['target_id'] is not None: records.invalid()
    # Preserve existing chat-parent -> trip -> session lock order. A room is
    # never provisioned by reassignment; old sessions are explicitly revoked.
    room=db.session.get(AmbulanceCallRoom,t.id,populate_existing=True)
    if room is not None:
        t,room=calls.locked_room(clinic,tid)
    else:
        _,t=c.scoped_trip(clinic,tid,uid,lock=True)
        if db.session.get(AmbulanceCallRoom,t.id,populate_existing=True) is not None: raise ConflictError('Call room changed; retry')
    old=c.replay(t,a,rkey,rsha)
    if old is not None: return c.wire(old),200
    if t.status not in MOVING_PHASES or t.vehicle_id is None or t.driver_id is None: raise ConflictError('Active departed trip required')
    p=raw['payload'];records.exact(p,{'expected_driver_id','new_driver_id','ends_at','reason','stationary_confirmed','handover_confirmed'})
    if p['stationary_confirmed'] is not True or p['handover_confirmed'] is not True: records.invalid()
    if records.integer(p['expected_driver_id'])!=t.driver_id: raise ConflictError('Assigned driver changed')
    sid=records.integer(p['new_driver_id']);now=int(time.time());ends=records.integer(p['ends_at'],now+1,now+86400)
    reason=records.text(p['reason']);v=db.session.scalar(db.select(AmbulanceVehicle).where(AmbulanceVehicle.id==t.vehicle_id,
        AmbulanceVehicle.clinic_id==clinic).with_for_update().execution_options(populate_existing=True))
    if v is None or v.status!=VehicleStatus.ON_TRIP: raise ConflictError('Active vehicle required')
    s=db.session.scalar(db.select(Staff).where(Staff.id==sid,Staff.clinic_id==clinic).with_for_update().execution_options(populate_existing=True))
    if s is None or s.user_id is None: records.deny()
    driver=require_eligible_staff(clinic,s.user_id)
    if driver.role!=Role.DRIVER or driver.staff is None or driver.staff.id!=sid: records.deny()
    if not driver_available(t,sid,now): raise ConflictError('Replacement driver unavailable')
    current=vr.last(v,('shift_start','shift_end'))
    if current is not None and current.action=='shift_start':
        if current.payload['driver_id']!=t.driver_id: raise ConflictError('Current vehicle duty conflicts with trip')
        append_duty(v,a,'shift_end',current,{'reason':'Authorized mid-trip driver reassignment','attested':True},now)
    newduty=append_duty(v,a,'shift_start',None,{'driver_id':sid,'ends_at':ends,'attested':True},now)
    oldid=t.driver_id;gps.clear_tracking(t.id)
    if room is not None:
        if room.clinic_id!=clinic: records.deny()
        calls.revoke_calls(clinic,room,a.id);room.team_version+=1
    t.driver=s
    roster=team.team_for(t)
    if roster is not None: roster.version+=1
    db.session.flush()
    result=c.append(t,a,action,rev,rkey,rsha,{'previous_driver_id':oldid,'new_driver_id':sid,'vehicle_id':v.id,
        'duty_id':newduty.id,'ends_at':ends,'reason':reason,'stationary_confirmed':True,'handover_confirmed':True,
        'gps_lease_revoked':True,'new_driver_must_start_tracking':True})
    return c.wire(result),201


def epoch(v):
    if v is None: return None
    return int((v.replace(tzinfo=timezone.utc) if v.tzinfo is None else v.astimezone(timezone.utc)).timestamp())


def union(intervals,start,end):
    out=[]
    for a,b in sorted((max(a,start),min(b,end)) for a,b in intervals if a is not None and b is not None and a<b and a<end and b>start):
        if out and a<=out[-1][1]: out[-1]=(out[-1][0],max(out[-1][1],b))
        else: out.append((a,b))
    return out


def seconds(intervals): return sum(b-a for a,b in intervals)


def overlap(left,right):
    return sum(max(0,min(b,d)-max(a,c)) for a,b in left for c,d in right)


def percent(part,whole):
    return format((Decimal(part)*100/Decimal(whole)).quantize(Decimal('0.01')),'f') if whole else None


def fleet_history(clinic,vid,uid,start,end):
    c.require_enabled();a,v,_=vr.context(clinic,vid,uid)
    if a.role not in vr.READERS: records.deny()
    now=int(time.time());records.integer(start,1,253402300799);records.integer(end,start+1,253402300799)
    if end-start>366*86400 or start>=now: records.invalid()
    # Historical duration is clipped to actual recorded ownership time and now.
    # Do not infer availability for any period lacking status evidence.
    created=epoch(v.created_at);begin=max(start,created or start);finish=min(end,now)
    if finish<=begin:
        return {'clinic_id':clinic,'vehicle_id':vid,'from':start,'to':end,'observed_from':None,'observed_to':None,'calendar_seconds':0,
            'recorded_trip_seconds':0,'recorded_downtime_seconds':0,'unclassified_seconds':0,'trip_utilization_percent':None,'downtime_percent':None,'history_complete':False,'limitations':['vehicle_not_registered_in_period']}
    trips=AmbulanceTrip.query.filter_by(clinic_id=clinic,vehicle_id=vid).filter(db.or_(AmbulanceTrip.dispatched_at.isnot(None),AmbulanceTrip.status.in_(records.ACTIVE|{TripStatus.COMPLETED}))).limit(10001).all()
    audits=AuditLog.query.filter_by(clinic_id=clinic,entity_type='AmbulanceVehicle',entity_id=vid).filter(AuditLog.action.in_((AuditAction.CREATE,AuditAction.STATUS_CHANGE))).order_by(AuditLog.created_at,AuditLog.id).limit(10001).all()
    maintenance=vr.q(v).filter(AmbulanceVehicleRecord.action.in_(('maintenance_open','maintenance_close'))).order_by(AmbulanceVehicleRecord.revision).limit(10001).all()
    if max(len(trips),len(audits),len(maintenance))>10000: raise ConflictError('Historical record volume requires reviewed archive report')
    issues=[];trip_intervals=[];downtime=[];status_intervals=[]
    for t in trips:
        st=epoch(t.dispatched_at)
        terminal=epoch(t.completed_at) if t.status==TripStatus.COMPLETED else epoch(t.cancelled_at) if t.status==TripStatus.CANCELLED else now if t.status in records.ACTIVE else None
        if st is None or terminal is None or terminal<st:
            issues.append('incomplete_trip_timestamps');continue
        trip_intervals.append((st,terminal))
    last=None;state=None;baseline=None
    for r in audits:
        if calculate_audit_evidence_sha256(r)!=r.evidence_sha256:
            issues.append('vehicle_audit_integrity_unverified');last=None;state=None;continue
        stamp=epoch(r.created_at);new=(r.new_value or {}).get('status');old=(r.old_value or {}).get('status')
        if new not in ('available','maintenance','out_of_service') or stamp is None:
            issues.append('vehicle_audit_state_unavailable');last=None;state=None;continue
        if last is not None and stamp>=last and (r.action==AuditAction.STATUS_CHANGE and old==state):
            status_intervals.append((last,stamp,state))
        elif last is not None:
            issues.append('vehicle_audit_discontinuity')
        if baseline is None and r.action==AuditAction.CREATE: baseline=stamp
        state=new;last=stamp
    # Only extend final state when consistent with current live state. On-trip
    # vehicle status is represented by independently recorded trip intervals.
    current=v.status.value
    if last is not None and state is not None and (current==state or current=='on_trip' and state=='available'):
        status_intervals.append((last,now,state))
    elif last is not None: issues.append('vehicle_current_state_disagrees')
    for l,r,s in status_intervals:
        if s in ('maintenance','out_of_service'): downtime.append((l,r))
    opened=None
    for m in maintenance:
        if m.action=='maintenance_open':
            if opened is not None: issues.append('maintenance_sequence_inconsistent')
            opened=m
        elif opened is not None and m.target_id==opened.id and m.recorded_at>=opened.recorded_at:
            downtime.append((opened.recorded_at,m.recorded_at));opened=None
        else: issues.append('maintenance_sequence_inconsistent')
    if opened is not None: downtime.append((opened.recorded_at,now))
    active=union(trip_intervals,begin,finish);down=union(downtime,begin,finish)
    trip_seconds=seconds(active);overlapping=overlap(active,down);down_seconds=seconds(down)-overlapping
    if overlapping: issues.append('maintenance_hold_overlaps_trip')
    known=union([(l,r) for l,r,s in status_intervals]+active+down,begin,finish)
    window=finish-begin;coverage=seconds(known)
    if baseline is None or baseline>begin: issues.append('pre_baseline_history_unavailable')
    if coverage<window: issues.append('unclassified_history')
    # Ratios measure recorded activity/downtime over elapsed calendar time, not
    # roadworthiness or inferred availability. Unknown time remains explicit.
    return {'clinic_id':clinic,'vehicle_id':vid,'from':start,'to':end,'observed_from':begin,'observed_to':finish,
        'calendar_seconds':window,'recorded_trip_seconds':trip_seconds,'recorded_downtime_seconds':down_seconds,
        'maintenance_hold_overlap_seconds':overlapping,'recorded_status_coverage_seconds':coverage,'unclassified_seconds':window-coverage,
        'trip_utilization_percent':percent(trip_seconds,window),'downtime_percent':percent(down_seconds,window),
        'history_complete':not issues and coverage==window,'limitations':sorted(set(issues)),
        'basis':'recorded_dispatch_to_terminal_and_vehicle_audit_maintenance_intervals','roadworthiness_certified':False}


def my_history(clinic,uid,after):
    c.require_enabled();from app.modules.clinic.services.clinic_service import ensure_clinic_active
    ensure_clinic_active(clinic);a=require_eligible_staff(clinic,uid)
    if a.role!=Role.DRIVER or a.staff is None: records.deny()
    rows=AmbulanceVehicleRecord.query.filter_by(clinic_id=clinic,actor_user_id=uid,actor_staff_id=a.staff.id).filter(AmbulanceVehicleRecord.id>after).order_by(AmbulanceVehicleRecord.id).limit(31).all()
    return {'clinic_id':clinic,'items':[vr.serialize(r) for r in rows[:30]],'has_next':len(rows)>30,
        'next_after_id':rows[29].id if len(rows)>30 else None,'scope':'own_vehicle_records_only'}
