"""Staged, trip-bound ambulance documents. No automatic clinical or vehicle clearance."""
import re
import time
import unicodedata
from decimal import Decimal
from flask import current_app, has_app_context
from app.extensions import db
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.role_enums import Role
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.audit.services.audit_service import create_audit_log
from app.core.utils.decorators import transactional
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceVehicle, AmbulanceTripRecord, AmbulanceVerbalOrder
from app.modules.ambulance.services import operational_team_service as team
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.patient.models.patient_model import Patient

STREAMS = {'inspection', 'fuel', 'epcr'}
MANAGERS = {Role.ADMIN, Role.AMBULANCE_COORDINATOR, Role.AMBULANCE_DISPATCHER}
REVIEWERS = {Role.ADMIN, Role.AMBULANCE_COORDINATOR}
CLINICAL_CREW = {Role.PARAMEDIC, Role.EMT}
ACTIVE = {TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP, TripStatus.AT_PICKUP,
          TripStatus.PATIENT_ON_BOARD, TripStatus.EN_ROUTE_TO_DESTINATION}
CHECKS = ('tires', 'brakes', 'lights', 'communications', 'required_equipment', 'vehicle_cleanliness')
VITALS = {'heart_rate_bpm': (0,400), 'respiratory_rate_per_min': (0,200),
          'oxygen_saturation_percent': (0,100), 'systolic_mm_hg': (0,300),
          'diastolic_mm_hg': (0,300), 'gcs_total': (3,15), 'gcs_eye': (1,4),
          'gcs_verbal': (1,5), 'gcs_motor': (1,6), 'pain_numeric_0_10': (0,10)}


def invalid():
    raise ValidationError('Invalid ambulance record')


def deny():
    raise NotFoundError('Ambulance record unavailable')


def exact(raw, keys):
    if type(raw) is not dict or set(raw) != set(keys):
        invalid()


def integer(value, low=1, high=2147483647):
    if type(value) is not int or not low <= value <= high:
        invalid()
    return value


def text(value, limit=2000, empty=False):
    if type(value) is not str or len(value) > limit or (not empty and not value.strip()) or any(unicodedata.category(c).startswith('C') and c not in '\n\t' for c in value):
        invalid()
    return value.strip()


def decimal_string(value, positive=False):
    if type(value) is not str or not re.fullmatch(r'(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,3})?', value):
        invalid()
    number = Decimal(value)
    if positive and number <= 0:
        invalid()
    return format(number, 'f')


def context(clinic_id, trip_id, actor_id, stream, lock=False):
    if current_app.config.get('ROLE_GAP01_AMBULANCE_RECORDS_ENABLED') is not True or stream not in STREAMS:
        deny()
    ensure_clinic_active(clinic_id)
    actor = require_eligible_staff(clinic_id, actor_id)
    if actor.staff is None:
        deny()
    stmt = db.select(AmbulanceTrip).where(AmbulanceTrip.id == trip_id, AmbulanceTrip.clinic_id == clinic_id)
    if lock:
        stmt = stmt.with_for_update()
    trip = db.session.scalar(stmt.execution_options(populate_existing=True))
    if trip is None or trip.status not in ACTIVE | {TripStatus.COMPLETED} or trip.vehicle_id is None:
        deny()
    vehicle = db.session.get(AmbulanceVehicle, trip.vehicle_id)
    if vehicle is None or vehicle.clinic_id != clinic_id:
        deny()
    role, sid = actor.role, actor.staff.id
    driver = role == Role.DRIVER and sid == trip.driver_id
    clinical = role in CLINICAL_CREW and sid == trip.paramedic_id
    positions = set()
    if stream == 'epcr' and team.enabled():
        positions = {m.position for m in team.members(trip) if m.staff_id == sid and role in team.POSITIONS.get(m.position, ())}
    clinical = clinical or 'additional_crew' in positions
    receiving = bool(positions & {'lead_doctor', 'support_doctor', 'receiving_nurse'})
    acknowledge = bool(positions & {'lead_doctor','receiving_nurse'})
    actions = []
    if stream != 'epcr':
        if not (driver or role in MANAGERS):
            deny()
        if stream == 'inspection':
            if driver and trip.status == TripStatus.DISPATCHED:
                actions.append('record')
            if role in REVIEWERS and trip.status in ACTIVE:
                actions.append('review')
        else:
            if driver and trip.status in ACTIVE:
                actions.append('record')
            if (driver or role in REVIEWERS) and trip.status in ACTIVE | {TripStatus.COMPLETED}:
                actions.append('correct')
    else:
        if not (clinical or receiving) or trip.patient_id is None:
            deny()
        patient = db.session.get(Patient, trip.patient_id)
        if patient is None or patient.clinic_id != clinic_id:
            deny()
        if clinical and trip.status in ACTIVE - {TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP}:
            actions.extend(('draft','sign','observe'))
        if clinical and trip.status in (ACTIVE - {TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP}) | {TripStatus.COMPLETED}:
            actions.append('amend')
        if acknowledge and trip.status in {TripStatus.EN_ROUTE_TO_DESTINATION, TripStatus.COMPLETED}:
            actions.append('acknowledge')
        if 'lead_doctor' in positions and trip.status in {TripStatus.EN_ROUTE_TO_DESTINATION, TripStatus.COMPLETED}:
            actions.extend(('release','exception'))
    return actor, trip, actions


def query(trip, stream):
    q = AmbulanceTripRecord.query.filter_by(clinic_id=trip.clinic_id, trip_id=trip.id, stream=stream)
    # A changed patient/vehicle must not expose documentary records of the former subject.
    q = q.filter(AmbulanceTripRecord.vehicle_id == trip.vehicle_id)
    if stream == 'epcr':
        q = q.filter(AmbulanceTripRecord.patient_id == trip.patient_id)
    return q


def row(record):
    return {'id': record.id, 'clinic_id': record.clinic_id, 'trip_id': record.trip_id,
            'vehicle_id': record.vehicle_id, 'patient_id': record.patient_id,
            'actor_staff_id': record.actor_staff_id, 'actor_role': record.actor_role,
            'stream': record.stream, 'action': record.action, 'revision': record.revision,
            'target_id': record.target_id, 'recorded_at': record.recorded_at, 'payload': record.payload}


def history(clinic_id, trip_id, actor_id, stream, after):
    _, trip, actions = context(clinic_id, trip_id, actor_id, stream)
    q = query(trip, stream)
    latest = q.order_by(AmbulanceTripRecord.revision.desc()).first()
    rows = q.filter(AmbulanceTripRecord.revision > after).order_by(AmbulanceTripRecord.revision).limit(31).all()
    return {'clinic_id': clinic_id, 'trip_id': trip.id, 'stream': stream,
            'latest_revision': latest.revision if latest else 0, 'allowed_actions': actions,
            'items': [row(r) for r in rows[:30]], 'has_next': len(rows)>30,
            'next_after_revision': rows[29].revision if len(rows)>30 else None,
            'operational_clearance_verified': False, 'clinical_release_verified': stream=='epcr' and release_state(trip)['released'],
            **({'clinical_state':release_state(trip)} if stream=='epcr' else {})}


def validate_payload(stream, action, raw, now):
    if stream == 'inspection' and action == 'record':
        exact(raw, {'checks','defects','attested'})
        exact(raw['checks'], CHECKS)
        if any(type(v) is not str or v not in {'pass','fail','not_checked'} for v in raw['checks'].values()) or raw['attested'] is not True:
            invalid()
        defects = text(raw['defects'], 2000, empty=True)
        passed = all(v=='pass' for v in raw['checks'].values()) and not defects
        if not passed and not defects:
            invalid()
        return {'checks': dict(raw['checks']), 'defects': defects, 'attested': True,
                'result': 'all_checks_reported_pass' if passed else 'defects_or_unchecked'}
    if stream == 'inspection':
        exact(raw, {'disposition','reason','attested'})
        if raw['disposition'] not in ('reviewed','requires_followup') or raw['attested'] is not True:
            invalid()
        return {'disposition':raw['disposition'], 'reason':text(raw['reason']), 'attested':True}
    if stream == 'fuel':
        keys = {'quantity','unit','odometer','odometer_unit','attested'} | ({'reason'} if action=='correct' else set())
        if type(raw) is dict and ('cost' in raw or 'currency' in raw):
            keys |= {'cost','currency'}
        exact(raw, keys)
        if raw['unit'] != 'litre' or raw['odometer_unit'] != 'km' or raw['attested'] is not True:
            invalid()
        value = {'quantity':decimal_string(raw['quantity'], True), 'unit':'litre',
                 'odometer':decimal_string(raw['odometer']), 'odometer_unit':'km','attested':True}
        if 'cost' in keys:
            cost,currency=raw['cost'],raw['currency']
            if (cost is None)!=(currency is None) or (currency is not None and (type(currency) is not str or not re.fullmatch('[A-Z]{3}',currency))): invalid()
            value.update(cost=decimal_string(cost) if cost is not None else None,currency=currency)
        if action=='correct':
            value['reason'] = text(raw['reason'])
        return value
    if action in ('release','exception'):
        exact(raw, {'attested','note'})
        if raw['attested'] is not True: invalid()
        return {'attested':True,'note':text(raw['note'])}
    if action == 'observe':
        exact(raw, {'observed_at','observations','intervention','verbal_order_id','attested'})
        if raw['attested'] is not True: invalid()
        values=validate_observations(raw['observations'])
        intervention=text(raw['intervention'], empty=True)
        order=raw['verbal_order_id']
        if order is not None: integer(order)
        if not values and not intervention: invalid()
        return {'observed_at':integer(raw['observed_at'],1,now),'observations':values,
                'intervention':intervention,'verbal_order_id':order,'attested':True}
    if action == 'acknowledge':
        exact(raw, {'attested','note'})
        if raw['attested'] is not True:
            invalid()
        return {'attested':True,'note':text(raw['note'])}
    exact(raw, {'observed_at','assessment','observations','interventions','handover_summary','attested'} | ({'reason'} if action=='amend' else set()))
    observed = integer(raw['observed_at'], 1, now)
    obs = validate_observations(raw['observations'])
    if raw['attested'] is not (action!='draft'): invalid()
    result = {'observed_at':observed, 'assessment':text(raw['assessment']),
              'observations':dict(obs), 'interventions':text(raw['interventions'], empty=True),
              'handover_summary':text(raw['handover_summary'], empty=True), 'attested':action!='draft'}
    if action=='amend':
        result['reason']=text(raw['reason'])
    return result


@transactional
def append(clinic_id, trip_id, actor_id, stream, raw):
    actor, trip, actions = context(clinic_id, trip_id, actor_id, stream, lock=True)
    exact(raw, {'action','expected_revision','target_id','payload'})
    action=raw['action']
    if type(action) is not str or action not in actions:
        deny()
    revision=integer(raw['expected_revision'], 0, 2147483646)
    q=query(trip, stream)
    # Check the global stream identity too; fail closed if linked subject changed.
    latest=AmbulanceTripRecord.query.filter_by(trip_id=trip.id,stream=stream).order_by(AmbulanceTripRecord.revision.desc()).first()
    if latest is not None and (latest.clinic_id!=clinic_id or latest.vehicle_id!=trip.vehicle_id or (stream=='epcr' and latest.patient_id!=trip.patient_id)):
        raise ConflictError('Documentary subject changed; review required')
    if revision != (latest.revision if latest else 0):
        raise ConflictError('Record revision changed')
    now=int(time.time())
    payload=validate_payload(stream, action, raw['payload'], now)
    target=None
    if action in ('review','correct','amend','acknowledge','release','exception'):
        target=q.filter_by(id=integer(raw['target_id'])).one_or_none()
        if target is None:
            deny()
        if stream=='inspection':
            if target.action!='record' or latest.id!=target.id:
                raise ConflictError('Review current inspection only')
            if target.payload['result']!='all_checks_reported_pass' and payload['disposition']!='requires_followup':
                raise ConflictError('Defect follow-up required')
        elif stream=='fuel':
            if target.action not in ('record','correct') or q.filter_by(target_id=target.id,action='correct').first() is not None:
                raise ConflictError('Fuel entry already superseded')
            if actor.role==Role.DRIVER and target.actor_staff_id!=actor.staff.id:
                deny()
        else:
            signed=q.filter(AmbulanceTripRecord.action.in_(('sign','amend'))).order_by(AmbulanceTripRecord.revision.desc()).first()
            if signed is None or signed.id!=target.id:
                raise ConflictError('Review latest signed revision')
            if action in ('acknowledge','release','exception'):
                if not target.payload['handover_summary'] or q.filter(AmbulanceTripRecord.action=='observe', AmbulanceTripRecord.revision>target.revision).first() is not None:
                    raise ConflictError('Latest observations require signed handover summary')
                if q.filter_by(target_id=target.id,action=action).first() is not None:
                    raise ConflictError('Decision already recorded')
                if action=='exception' and not q.filter_by(target_id=target.id,action='release').first():
                    raise ConflictError('Clinical release required before exception')
                if action=='exception' and q.filter_by(target_id=target.id,action='acknowledge').first():
                    raise ConflictError('Handover already acknowledged')
    else:
        if raw['target_id'] is not None:
            invalid()
        if stream=='epcr' and action in ('draft','sign') and q.filter(AmbulanceTripRecord.action.in_(('sign','amend'))).first() is not None:
            raise ConflictError('Amend existing signed record')
        if action=='observe' and payload['verbal_order_id'] is not None:
            order=db.session.get(AmbulanceVerbalOrder,payload['verbal_order_id'])
            if order is None or order.clinic_id!=clinic_id or order.trip_id!=trip.id or order.patient_id!=trip.patient_id or order.confirmed_at is None:
                deny()
    record=AmbulanceTripRecord(clinic_id=clinic_id, trip_id=trip.id, vehicle_id=trip.vehicle_id,
             patient_id=trip.patient_id if stream=='epcr' else None, actor_user_id=actor.id,
             actor_staff_id=actor.staff.id, actor_role=actor.role.value, stream=stream,
             action=action, revision=revision+1, target_id=target.id if target else None,
             recorded_at=now, payload=payload)
    db.session.add(record);db.session.flush()
    from app.modules.ambulance.services import ambulance_clinical_closure_service as closure
    closure.on_record(trip,record,target)
    create_audit_log(action=AuditAction.CREATE, entity_type='AmbulanceTripRecord', entity_id=record.id,
                     clinic_id=clinic_id,user_id=actor_id,description='Ambulance documentary evidence appended',
                     new_value={'trip_id':trip.id,'stream':stream,'action':action,'revision':record.revision})
    return row(record)


def validate_observations(obs):
    if type(obs) is not dict or set(obs)-set(VITALS): invalid()
    for k,v in obs.items(): integer(v,*VITALS[k])
    components={'gcs_eye','gcs_verbal','gcs_motor'}
    if components & set(obs):
        if not components <= set(obs): invalid()
        if 'gcs_total' in obs and obs['gcs_total']!=sum(obs[k] for k in components): invalid()
    return dict(obs)


def release_state(trip):
    q=query(trip,'epcr')
    signed=q.filter(AmbulanceTripRecord.action.in_(('sign','amend'))).order_by(AmbulanceTripRecord.revision.desc()).first()
    if signed is None or q.filter(AmbulanceTripRecord.action=='observe', AmbulanceTripRecord.revision>signed.revision).first() is not None:
        return {'signed_record_id':None,'released':False,'acknowledged':False,'exception_recorded':False}
    released=q.filter_by(action='release',target_id=signed.id).first() is not None
    from app.modules.ambulance.services import ambulance_closure_common as closure, ambulance_clinical_closure_service as clinical
    if closure.enabled(): released=released and clinical.release_valid(trip,signed)
    return {'signed_record_id':signed.id,'released':released,
            'acknowledged':q.filter_by(action='acknowledge',target_id=signed.id).first() is not None,
            'exception_recorded':q.filter_by(action='exception',target_id=signed.id).first() is not None}


def require_handover(trip):
    # Called under the existing trip row lock. No manufactured acknowledgement.
    if not has_app_context() or current_app.config.get('ROLE_GAP01_AMBULANCE_RECORDS_ENABLED') is not True: return
    state=release_state(trip)
    if not state['released'] or not (state['acknowledged'] or state['exception_recorded']):
        raise ConflictError('Signed clinical release and handover acknowledgement or recorded exception required')


def require_departure(trip):
    if not has_app_context() or current_app.config.get('ROLE_GAP01_AMBULANCE_RECORDS_ENABLED') is not True: return
    from app.modules.ambulance.services import ambulance_vehicle_record_service as vehicle_records
    vehicle_records.require_departure_clearance(trip)
    q=query(trip,'inspection')
    latest=q.filter_by(action='record').order_by(AmbulanceTripRecord.revision.desc()).first()
    if latest is not None and (latest.payload['result']!='all_checks_reported_pass' or not any(r.payload['disposition']=='reviewed' for r in q.filter_by(action='review',target_id=latest.id).all())):
        raise ConflictError('Resolve and review trip inspection before departure')
