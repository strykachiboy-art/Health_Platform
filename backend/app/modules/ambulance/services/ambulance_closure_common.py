"""Exact staged trip closure scope, shared ledger and integrity primitives."""
import hashlib
import hmac
import json
import re
import time
from datetime import datetime, timezone
from flask import current_app, has_app_context
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.audit_enums import AuditAction
from app.core.audit.services.audit_service import create_audit_log
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceClosureEvent, AmbulanceChartPublication
from app.modules.ambulance.services import ambulance_record_service as records
from app.modules.ambulance.services import operational_team_service as team
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.clinic.services.clinic_service import ensure_clinic_active


def enabled():
    return has_app_context() and current_app.config.get('ROLE_GAP01_AMBULANCE_RECORDS_ENABLED') is True and current_app.config.get('ROLE_GAP01_AMBULANCE_CLOSURE_ENABLED') is True


def require_enabled():
    if not enabled(): records.deny()


def now():
    return datetime.now(timezone.utc)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False, allow_nan=False).encode('utf-8')


def digest(value):
    return hashlib.sha256(canonical(value)).hexdigest()


def key(key_id):
    keys=current_app.config.get('ROLE_GAP01_AMBULANCE_SIGNING_KEYS')
    if type(keys) is not dict or not isinstance(key_id,str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,48}',key_id):
        raise ConflictError('Clinical signing key unavailable')
    value=keys.get(key_id)
    if not isinstance(value,str) or not re.fullmatch(r'[a-fA-F0-9]{64}',value):
        raise ConflictError('Clinical signing key unavailable')
    return bytes.fromhex(value)


def seal(domain, value, key_id=None):
    key_id=key_id or current_app.config.get('ROLE_GAP01_AMBULANCE_SIGNING_KEY_ID')
    sha=digest(value)
    mac=hmac.new(key(key_id),canonical([domain,key_id,sha]),hashlib.sha256).hexdigest()
    return key_id,sha,mac


def verified(domain,value,key_id,sha,mac):
    try:
        _,actual,expected=seal(domain,value,key_id)
        return hmac.compare_digest(actual,sha) and hmac.compare_digest(expected,mac)
    except (ConflictError,TypeError,ValueError): return False


def scoped_trip(clinic,tid,uid,lock=False):
    require_enabled();ensure_clinic_active(clinic)
    actor=require_eligible_staff(clinic,uid)
    if actor.staff is None: records.deny()
    stmt=db.select(AmbulanceTrip).where(AmbulanceTrip.id==tid,AmbulanceTrip.clinic_id==clinic)
    if lock: stmt=stmt.with_for_update()
    trip=db.session.scalar(stmt.execution_options(populate_existing=True))
    if trip is None: records.deny()
    return actor,trip


def position(trip,actor,positions):
    return bool(team.enabled() and any(m.staff_id==actor.staff.id and m.position in positions and actor.role in team.POSITIONS.get(m.position,()) for m in team.members(trip)))


def clinical_crew(trip,actor):
    return actor.role in records.CLINICAL_CREW and (trip.paramedic_id==actor.staff.id or position(trip,actor,{'additional_crew'}))


def lead(trip,actor):
    return actor.role==Role.DOCTOR and position(trip,actor,{'lead_doctor'})


def q(trip):
    return AmbulanceClosureEvent.query.filter_by(clinic_id=trip.clinic_id,trip_id=trip.id)


def meds(trip):
    return q(trip).filter(AmbulanceClosureEvent.action!='driver_transfer',AmbulanceClosureEvent.patient_id==trip.patient_id)


def latest(trip):
    row=q(trip).order_by(AmbulanceClosureEvent.revision.desc()).first()
    return row.revision if row else 0


def med_revision(trip):
    row=meds(trip).order_by(AmbulanceClosureEvent.revision.desc()).first()
    return row.revision if row else 0


def wire(row):
    return {'id':row.id,'clinic_id':row.clinic_id,'trip_id':row.trip_id,'patient_id':row.patient_id,'drug_id':row.drug_id,'actor_user_id':row.actor_user_id,'actor_staff_id':row.actor_staff_id,'action':row.action,'revision':row.revision,'target_id':row.target_id,'recorded_at':row.recorded_at,'payload':row.payload}


def envelope(raw):
    records.exact(raw,{'action','expected_revision','target_id','request_key','payload'})
    action=raw['action'];request_key=raw['request_key']
    if type(action) is not str or not isinstance(request_key,str) or not re.fullmatch('[A-Za-z0-9_-]{16,64}',request_key): records.invalid()
    revision=records.integer(raw['expected_revision'],0,2147483646)
    try: request_sha=digest(raw)
    except (TypeError,ValueError): records.invalid()
    return action,revision,request_key,request_sha


def replay(trip,actor,request_key,request_sha):
    old=q(trip).filter_by(request_key=request_key).one_or_none()
    if old is not None:
        if old.actor_user_id!=actor.id or not hmac.compare_digest(old.request_sha256,request_sha):
            raise ConflictError('Closure request key already used')
    return old


def append(trip,actor,action,revision,request_key,request_sha,payload,target=None,drug_id=None):
    if latest(trip)!=revision: raise ConflictError('Closure revision changed; reload')
    row=AmbulanceClosureEvent(clinic_id=trip.clinic_id,trip_id=trip.id,patient_id=trip.patient_id if drug_id is not None else None,drug_id=drug_id,
        actor_user_id=actor.id,actor_staff_id=actor.staff.id,revision=revision+1,action=action,target_id=target.id if target else None,
        request_key=request_key,request_sha256=request_sha,recorded_at=int(time.time()),payload=payload)
    db.session.add(row);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceClosureEvent',entity_id=row.id,clinic_id=trip.clinic_id,user_id=actor.id,
        description='Ambulance closure evidence recorded',new_value={'trip_id':trip.id,'action':action,'revision':row.revision,'payload_sha256':digest(payload)})
    return row


def withdraw(trip,reason):
    for row in AmbulanceChartPublication.query.filter_by(clinic_id=trip.clinic_id,trip_id=trip.id,withdrawn_at=None).all():
        row.withdrawn_at=now();row.withdrawal_reason=reason


def terminal(trip,order):
    return meds(trip).filter_by(target_id=order.id).filter(AmbulanceClosureEvent.action.in_(('administered','held','refused','cancelled','expired'))).one_or_none()


def pending(trip):
    # Trip row lock serializes writes; bounded order count checked on authorization.
    return [o for o in meds(trip).filter_by(action='authorize').order_by(AmbulanceClosureEvent.revision).all() if terminal(trip,o) is None]
