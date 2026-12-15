"""Vehicle-level duty, inspection, maintenance and fuel history.

A clearance is a recorded manager decision, not an automated safety certification.
The feature gate governs both records and the dispatch restriction.
"""
import re
import time
from decimal import Decimal
from flask import current_app, has_app_context
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import VehicleStatus, TripStatus
from app.core.enums.audit_enums import AuditAction
from app.core.audit.services.audit_service import create_audit_log
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.modules.ambulance.models.ambulance_model import AmbulanceVehicle, AmbulanceTrip, AmbulanceVehicleRecord, AmbulanceTripRecord
from app.modules.ambulance.services import ambulance_record_service as records
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.staff.models.staff_model import Staff

MANAGERS = records.REVIEWERS
READERS = records.MANAGERS


def enabled():
    return has_app_context() and current_app.config.get('ROLE_GAP01_AMBULANCE_RECORDS_ENABLED') is True


def q(vehicle):
    return AmbulanceVehicleRecord.query.filter_by(clinic_id=vehicle.clinic_id, vehicle_id=vehicle.id)


def last(vehicle, actions):
    return q(vehicle).filter(AmbulanceVehicleRecord.action.in_(actions)).order_by(AmbulanceVehicleRecord.revision.desc()).first()


def shift(vehicle, now):
    entry = last(vehicle, ('shift_start', 'shift_end'))
    if entry is None or entry.action != 'shift_start' or entry.payload['ends_at'] <= now:
        return None
    return entry


def clearance(vehicle, driver_id, now):
    duty = shift(vehicle, now)
    inspection = last(vehicle, ('inspection',))
    review = last(vehicle, ('clearance',))
    maintenance = last(vehicle, ('maintenance_open','maintenance_close'))
    if duty is None or duty.payload['driver_id'] != driver_id:
        return False, 'driver_duty_required'
    staff = db.session.get(Staff, driver_id)
    if staff is None or staff.clinic_id != vehicle.clinic_id or staff.user_id is None:
        return False, 'driver_ineligible'
    try:
        actor = require_eligible_staff(vehicle.clinic_id, staff.user_id)
        if actor.role != Role.DRIVER or actor.staff is None or actor.staff.id != driver_id:
            return False, 'driver_ineligible'
    except NotFoundError:
        return False, 'driver_ineligible'
    if maintenance is not None and maintenance.action == 'maintenance_open':
        return False, 'maintenance_open'
    if (inspection is None or inspection.revision <= duty.revision or inspection.actor_staff_id != driver_id
            or inspection.payload['result'] != 'all_checks_reported_pass'
            or review is None or review.target_id != inspection.id or review.payload['disposition'] != 'cleared'
            or (maintenance is not None and inspection.revision <= maintenance.revision)):
        return False, 'inspection_clearance_required'
    # A completed trip after this inspection requires a new off-trip inspection.
    from datetime import timezone
    completed=db.session.query(AmbulanceTrip.completed_at).filter_by(clinic_id=vehicle.clinic_id,vehicle_id=vehicle.id).filter(
        AmbulanceTrip.completed_at.isnot(None)).order_by(AmbulanceTrip.completed_at.desc()).first()
    if completed is not None:
        stamp=completed[0]
        if stamp.tzinfo is None: stamp=stamp.replace(tzinfo=timezone.utc)
        if stamp.timestamp()>=inspection.recorded_at: return False,'post_trip_inspection_required'
    return True, 'cleared_for_dispatch'


def assert_dispatch(vehicle, driver_id):
    if enabled():
        if active_trip(vehicle) is not None: raise ConflictError('Vehicle has an active trip')
        ok, reason = clearance(vehicle, driver_id, int(time.time()))
        if not ok:
            raise ConflictError('Vehicle dispatch blocked: '+reason)


def active_trip(vehicle):
    return AmbulanceTrip.query.filter_by(clinic_id=vehicle.clinic_id, vehicle_id=vehicle.id).filter(
        AmbulanceTrip.status.in_(records.ACTIVE)).first()


def context(clinic, vid, uid, lock=False):
    if not enabled(): records.deny()
    ensure_clinic_active(clinic)
    actor = require_eligible_staff(clinic, uid)
    if actor.staff is None: records.deny()
    stmt = db.select(AmbulanceVehicle).where(AmbulanceVehicle.id==vid, AmbulanceVehicle.clinic_id==clinic)
    if lock: stmt=stmt.with_for_update()
    v=db.session.scalar(stmt.execution_options(populate_existing=True))
    if v is None: records.deny()
    duty=shift(v,int(time.time()))
    if actor.role not in READERS and not (actor.role==Role.DRIVER and duty is not None and duty.payload['driver_id']==actor.staff.id):
        records.deny()
    return actor,v,duty


def serialize(r):
    return {'id':r.id,'clinic_id':r.clinic_id,'vehicle_id':r.vehicle_id,'actor_staff_id':r.actor_staff_id,
            'actor_role':r.actor_role,'revision':r.revision,'action':r.action,'target_id':r.target_id,
            'recorded_at':r.recorded_at,'payload':r.payload}


def history(clinic,vid,uid,after):
    actor,v,duty=context(clinic,vid,uid)
    latest=last(v, ACTIONS)
    rows=q(v).filter(AmbulanceVehicleRecord.revision>after)
    # A driver sees only records from the currently assigned duty window.
    if actor.role==Role.DRIVER: rows=rows.filter(AmbulanceVehicleRecord.revision>=duty.revision)
    rows=rows.order_by(AmbulanceVehicleRecord.revision).limit(31).all()
    ok,reason=clearance(v,duty.payload['driver_id'] if duty else None,int(time.time()))
    return {'clinic_id':clinic,'vehicle_id':vid,'latest_revision':latest.revision if latest else 0,
            'active_duty':serialize(duty) if duty else None,'clearance_verified':ok,'clearance_reason':reason,
            'vehicle_status':v.status.value,'items':[serialize(r) for r in rows[:30]],
            'has_next':len(rows)>30,'next_after_revision':rows[29].revision if len(rows)>30 else None}

ACTIONS=('shift_start','shift_end','inspection','clearance','fuel','fuel_correct','maintenance_open','maintenance_close')


def attested(raw, keys):
    records.exact(raw,set(keys)|{'attested'})
    if raw['attested'] is not True: records.invalid()


def fuel(raw, correct):
    attested(raw, {'quantity','unit','odometer','odometer_unit','cost','currency'} | ({'reason'} if correct else set()))
    if raw['unit']!='litre' or raw['odometer_unit']!='km': records.invalid()
    cost=raw['cost'];currency=raw['currency']
    if (cost is None)!=(currency is None): records.invalid()
    if currency is not None and (type(currency) is not str or not re.fullmatch('[A-Z]{3}',currency)):
        records.invalid()
    result={'quantity':records.decimal_string(raw['quantity'],True),'unit':'litre',
            'odometer':records.decimal_string(raw['odometer']),'odometer_unit':'km',
            'cost':records.decimal_string(cost) if cost is not None else None,'currency':currency,'attested':True}
    if correct: result['reason']=records.text(raw['reason'])
    return result


@transactional
def append(clinic,vid,uid,raw):
    actor,v,duty=context(clinic,vid,uid,lock=True)
    records.exact(raw,{'action','expected_revision','target_id','payload'})
    action=raw['action']; p=raw['payload']; now=int(time.time())
    if type(action) is not str or action not in ACTIONS: records.invalid()
    latest=last(v,ACTIONS); revision=records.integer(raw['expected_revision'],0,2147483646)
    if revision!=(latest.revision if latest else 0): raise ConflictError('Vehicle record revision changed')
    driver=actor.role==Role.DRIVER; manager=actor.role in MANAGERS
    if action in ('inspection','fuel') and not driver: records.deny()
    if action=='fuel_correct' and not (driver or manager): records.deny()
    if action not in ('inspection','fuel','fuel_correct') and not manager: records.deny()
    target=None
    if action in ('shift_end','clearance','fuel_correct','maintenance_close'):
        target=q(v).filter_by(id=records.integer(raw['target_id'])).one_or_none()
        if target is None: records.deny()
    elif raw['target_id'] is not None: records.invalid()
    if action=='shift_start':
        attested(p,{'driver_id','ends_at'})
        sid=records.integer(p['driver_id']);end=records.integer(p['ends_at'],now+1,now+86400)
        staff=db.session.get(Staff,sid)
        if staff is None or staff.clinic_id!=clinic or staff.user_id is None: records.deny()
        u=require_eligible_staff(clinic,staff.user_id)
        if u.role!=Role.DRIVER or u.staff is None or u.staff.id!=sid: records.deny()
        # Serialize overlapping duty assignment for the same driver across vehicles.
        db.session.execute(db.select(Staff.id).where(Staff.id==sid).with_for_update()).one()
        if duty is not None or active_trip(v) is not None: raise ConflictError('Vehicle already assigned')
        if AmbulanceTrip.query.filter_by(clinic_id=clinic,driver_id=sid).filter(AmbulanceTrip.status.in_(records.ACTIVE)).first() is not None:
            raise ConflictError('Driver has active trip')
        from sqlalchemy import func
        latest_ids=db.session.query(func.max(AmbulanceVehicleRecord.id)).filter(AmbulanceVehicleRecord.clinic_id==clinic).filter(
            AmbulanceVehicleRecord.action.in_(('shift_start','shift_end'))).group_by(AmbulanceVehicleRecord.vehicle_id)
        others=AmbulanceVehicleRecord.query.filter(AmbulanceVehicleRecord.id.in_(latest_ids),AmbulanceVehicleRecord.action=='shift_start').all()
        for entry in others:
            if entry.vehicle_id==vid or entry.payload['driver_id']!=sid or entry.payload['ends_at']<=now: continue
            other=db.session.get(AmbulanceVehicle,entry.vehicle_id)
            current=shift(other,now)
            if current is not None and current.id==entry.id: raise ConflictError('Driver already on vehicle duty')
        p={'driver_id':sid,'ends_at':end,'attested':True}
    elif action=='shift_end':
        attested(p,{'reason'})
        if duty is None or target.id!=duty.id or active_trip(v) is not None: raise ConflictError('Duty cannot close')
        p={'reason':records.text(p['reason']),'attested':True}
    elif action=='inspection':
        attested(p,{'phase','checks','defects'})
        if p['phase'] not in ('pre_shift','post_trip'): records.invalid()
        if active_trip(v) is not None: raise ConflictError('Vehicle on active trip')
        if p['phase']=='post_trip' and AmbulanceTrip.query.filter_by(clinic_id=clinic,vehicle_id=vid,status=TripStatus.COMPLETED).first() is None:
            raise ConflictError('No completed trip for post-trip inspection')
        phase=p['phase']; p=records.validate_payload('inspection','record',{k:p[k] for k in ('checks','defects','attested')},now);p['phase']=phase
    elif action=='clearance':
        attested(p,{'disposition','reason'})
        inspection=last(v,('inspection',));maintenance=last(v,('maintenance_open','maintenance_close'))
        if inspection is None or target.id!=inspection.id or duty is None or inspection.revision<=duty.revision or active_trip(v) is not None:
            raise ConflictError('Current off-trip inspection required')
        if p['disposition'] not in ('cleared','held'): records.invalid()
        if p['disposition']=='cleared' and (inspection.payload['result']!='all_checks_reported_pass' or
            (maintenance is not None and (maintenance.action=='maintenance_open' or inspection.revision<=maintenance.revision))):
            raise ConflictError('Unresolved vehicle defects or maintenance')
        p={'disposition':p['disposition'],'reason':records.text(p['reason']),'attested':True}
    elif action in ('fuel','fuel_correct'):
        if action=='fuel' and active_trip(v) is not None: raise ConflictError('Use trip fuel stream during active trip')
        p=fuel(p,action=='fuel_correct')
        if action=='fuel_correct':
            if target.action not in ('fuel','fuel_correct') or q(v).filter_by(action='fuel_correct',target_id=target.id).first() is not None:
                raise ConflictError('Fuel record already superseded')
            if driver and (target.actor_staff_id!=actor.staff.id or target.revision<duty.revision): records.deny()
    elif action=='maintenance_open':
        attested(p,{'description','odometer'})
        m=last(v,('maintenance_open','maintenance_close'))
        if m is not None and m.action=='maintenance_open': raise ConflictError('Maintenance already open')
        p={'description':records.text(p['description']),'odometer':records.decimal_string(p['odometer']),'attested':True}
    elif action=='maintenance_close':
        attested(p,{'service_summary','odometer'})
        m=last(v,('maintenance_open','maintenance_close'))
        if m is None or m.action!='maintenance_open' or target.id!=m.id or active_trip(v) is not None:
            raise ConflictError('Current maintenance record required')
        if Decimal(records.decimal_string(p['odometer']))<Decimal(m.payload['odometer']): records.invalid()
        p={'service_summary':records.text(p['service_summary']),'odometer':records.decimal_string(p['odometer']),'attested':True}
    r=AmbulanceVehicleRecord(clinic_id=clinic,vehicle_id=vid,actor_user_id=uid,actor_staff_id=actor.staff.id,
        actor_role=actor.role.value,revision=revision+1,action=action,target_id=target.id if target else None,recorded_at=now,payload=p)
    db.session.add(r);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceVehicleRecord',entity_id=r.id,
        clinic_id=clinic,user_id=uid,description='Vehicle operational record appended',new_value={'vehicle_id':vid,'action':action,'revision':r.revision})
    return serialize(r)


def my_duty(clinic,uid):
    if not enabled(): records.deny()
    ensure_clinic_active(clinic)
    actor=require_eligible_staff(clinic,uid)
    if actor.role!=Role.DRIVER or actor.staff is None: records.deny()
    now=int(time.time()); entries=[]
    # Latest duty record per vehicle, not the entire historical event ledger.
    from sqlalchemy import func
    ids=db.session.query(func.max(AmbulanceVehicleRecord.id)).filter(AmbulanceVehicleRecord.clinic_id==clinic).filter(
        AmbulanceVehicleRecord.action.in_(('shift_start','shift_end'))).group_by(AmbulanceVehicleRecord.vehicle_id)
    for r in AmbulanceVehicleRecord.query.filter(AmbulanceVehicleRecord.id.in_(ids)).all():
        if r.action=='shift_start' and r.payload['driver_id']==actor.staff.id and r.payload['ends_at']>now:
            v=db.session.get(AmbulanceVehicle,r.vehicle_id)
            if v is None or v.clinic_id!=clinic: records.deny()
            ok,reason=clearance(v,actor.staff.id,now)
            entries.append({'vehicle_id':v.id,'plate_number':v.plate_number,'vehicle_status':v.status.value,
                'duty':serialize(r),'dispatch_clearance_verified':ok and v.status==VehicleStatus.AVAILABLE,'clearance_reason':reason})
    if len(entries)>1: raise ConflictError('Conflicting active vehicle duties')
    return {'clinic_id':clinic,'items':entries}


def summary(clinic,vid,uid,start,end):
    actor,v,_=context(clinic,vid,uid)
    if actor.role not in READERS: records.deny()
    records.integer(start,1,253402300799);records.integer(end,start+1,253402300799)
    if end-start>31*86400: records.invalid()
    # Corrections are effective as of now; date attribution remains the original event date.
    # Query bounded root events and follow each audited correction chain.
    roots=q(v).filter_by(action='fuel').filter(AmbulanceVehicleRecord.recorded_at>=start,
        AmbulanceVehicleRecord.recorded_at<end).order_by(AmbulanceVehicleRecord.revision).limit(501).all()
    if len(roots)>500: raise ConflictError('Narrow report period')
    trip_q=AmbulanceTripRecord.query.filter_by(clinic_id=clinic,vehicle_id=vid,stream='fuel')
    trip_roots=trip_q.filter_by(action='record').filter(AmbulanceTripRecord.recorded_at>=start,AmbulanceTripRecord.recorded_at<end).limit(501).all()
    if len(roots)+len(trip_roots)>500: raise ConflictError('Narrow report period')
    totals={};quantity=Decimal(0);odometer=[]
    for root in roots+trip_roots:
        current=root
        corrections=trip_q if isinstance(root,AmbulanceTripRecord) else q(v)
        correction_action='correct' if isinstance(root,AmbulanceTripRecord) else 'fuel_correct'
        for _ in range(100):
            successor=corrections.filter_by(action=correction_action,target_id=current.id).one_or_none()
            if successor is None: break
            current=successor
        else: raise ConflictError('Fuel correction history review required')
        quantity+=Decimal(current.payload['quantity']);odometer.append(Decimal(current.payload['odometer']))
        if current.payload.get('cost') is not None:
            c=current.payload['currency'];totals[c]=totals.get(c,Decimal(0))+Decimal(current.payload['cost'])
    from datetime import datetime, timezone
    begin=datetime.fromtimestamp(start,timezone.utc).replace(tzinfo=None);finish=datetime.fromtimestamp(end,timezone.utc).replace(tzinfo=None)
    trips=AmbulanceTrip.query.filter_by(clinic_id=clinic,vehicle_id=vid,status=TripStatus.COMPLETED).filter(
        AmbulanceTrip.completed_at>=begin,AmbulanceTrip.completed_at<finish).limit(501).all()
    if len(trips)>500: raise ConflictError('Narrow report period')
    elapsed=[]
    for trip in trips:
        if trip.dispatched_at is not None and trip.completed_at is not None:
            d=trip.completed_at-trip.dispatched_at
            if d.total_seconds()>=0: elapsed.append(int(d.total_seconds()))
    def count(action):
        return q(v).filter_by(action=action).filter(AmbulanceVehicleRecord.recorded_at>=start,
            AmbulanceVehicleRecord.recorded_at<end).count()
    return {'clinic_id':clinic,'vehicle_id':vid,'from':start,'to':end,'fuel_entry_count':len(roots)+len(trip_roots),
            'fuel_litres':format(quantity,'f'),'fuel_cost_by_currency':{k:format(n,'f') for k,n in sorted(totals.items())},
            'completed_trip_count':len(trips),'duration_known_count':len(elapsed),'completed_trip_seconds':sum(elapsed),
            'inspection_count':count('inspection'),'maintenance_open_count':count('maintenance_open'),
            'maintenance_close_count':count('maintenance_close'),'odometer_min_km':format(min(odometer),'f') if odometer else None,
            'odometer_max_km':format(max(odometer),'f') if odometer else None,'historical_utilization_verified':False}


def assert_crew_available(trip,driver,paramedic):
    if not enabled(): return
    staff_ids=sorted({driver.id} | ({paramedic.id} if paramedic is not None else set()))
    db.session.execute(db.select(Staff.id).where(Staff.id.in_(staff_ids)).order_by(Staff.id).with_for_update()).all()
    if AmbulanceTrip.query.filter(AmbulanceTrip.clinic_id==trip.clinic_id,AmbulanceTrip.id!=trip.id,
        AmbulanceTrip.status.in_(records.ACTIVE),db.or_(AmbulanceTrip.driver_id.in_(staff_ids),AmbulanceTrip.paramedic_id.in_(staff_ids))).first() is not None:
        raise ConflictError('Crew member already assigned to an active trip')


def require_departure_clearance(trip):
    if not enabled(): return
    vehicle=db.session.scalar(db.select(AmbulanceVehicle).where(AmbulanceVehicle.id==trip.vehicle_id,
        AmbulanceVehicle.clinic_id==trip.clinic_id).with_for_update().execution_options(populate_existing=True))
    if vehicle is None or vehicle.status!=VehicleStatus.ON_TRIP:
        raise ConflictError('Assigned vehicle unavailable')
    ok,reason=clearance(vehicle,trip.driver_id,int(time.time()))
    if not ok: raise ConflictError('Departure blocked: '+reason)
