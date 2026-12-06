"""Independent operational roster, explicit opt-in; no live communication grant."""
import time
import unicodedata
from flask import current_app, has_app_context
from sqlalchemy import func, or_
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.core.audit.services.audit_service import create_audit_log
from app.core.utils.decorators import transactional
from app.modules.ambulance.models.ambulance_model import (
    AmbulanceTrip, AmbulanceOperationalTeam, AmbulanceOperationalMember, AmbulanceCallRoom, AmbulanceDutyCoverage)
from app.modules.ambulance.services import ambulance_call_service as calls
from app.modules.chat.services.chat_management_service import _eligible, require_eligible_staff
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.staff.models.staff_model import Staff

POSITIONS = {'lead_doctor': (Role.DOCTOR,), 'support_doctor': (Role.DOCTOR,),
    'receiving_nurse': (Role.NURSE,), 'dispatcher': (Role.AMBULANCE_DISPATCHER,),
    'coordinator': (Role.AMBULANCE_COORDINATOR,), 'additional_crew': (Role.PARAMEDIC, Role.EMT)}
READ_ROLES = (*calls.MANAGERS, Role.DOCTOR, Role.NURSE, Role.DRIVER, Role.PARAMEDIC, Role.EMT)


def enabled():
    return (has_app_context() and current_app.config.get('AMBULANCE_OPERATIONAL_TEAM_ENABLED') is True
            and current_app.config.get('AMBULANCE_OPERATIONAL_INBOX_ENABLED') is True)


def require_enabled():
    if not enabled():
        raise NotFoundError('Operational team unavailable')


def actor(clinic_id, user_id, roles):
    require_enabled()
    ensure_clinic_active(clinic_id)
    user = require_eligible_staff(clinic_id, user_id)
    if user.role not in roles or user.staff is None:
        raise NotFoundError('Operational team unavailable')
    return user


def staff_user(clinic_id, staff_id, roles):
    staff = db.session.get(Staff, staff_id)
    if staff is None or staff.clinic_id != clinic_id or staff.user_id is None:
        raise NotFoundError('Staff selection unavailable')
    user = require_eligible_staff(clinic_id, staff.user_id)
    if user.role not in roles or user.staff is None or user.staff.id != staff_id:
        raise NotFoundError('Staff selection unavailable')
    return user


def trip_for(clinic_id, trip_id, lock=False):
    stmt = db.select(AmbulanceTrip).where(AmbulanceTrip.clinic_id == clinic_id,
        AmbulanceTrip.id == trip_id, AmbulanceTrip.status.in_(calls.ACTIVE))
    if lock:
        stmt = stmt.with_for_update()
    trip = db.session.scalar(stmt.execution_options(populate_existing=True))
    if trip is None:
        raise NotFoundError('Operational trip unavailable')
    return trip


def team_for(trip):
    team = db.session.get(AmbulanceOperationalTeam, trip.id)
    if team is not None and team.clinic_id != trip.clinic_id:
        raise ConflictError('Operational team scope mismatch')
    return team


def members(trip):
    if team_for(trip) is None:
        return []
    return db.session.scalars(db.select(AmbulanceOperationalMember).where(
        AmbulanceOperationalMember.trip_id == trip.id).order_by(AmbulanceOperationalMember.staff_id)).all()


def slots(trip):
    if not enabled():
        return []
    return [(m.staff_id, POSITIONS[m.position]) for m in members(trip)]


def _legacy_hold(trip):
    # Never create competing operational and private-call authority on a legacy trip.
    if db.session.get(AmbulanceCallRoom, trip.id) is not None and team_for(trip) is None:
        raise ConflictError('Legacy call team requires separate reconciliation')


def _parse(raw):
    if type(raw) is not list or not 2 <= len(raw) <= 16:
        raise ValidationError('Select between 2 and 16 team members')
    wanted = {}
    for m in raw:
        if type(m) is not dict or set(m) != {'staff_id', 'position'}:
            raise ValidationError('Invalid team member')
        sid, pos = m['staff_id'], m['position']
        if type(sid) is not int or not 1 <= sid <= 2147483647 or type(pos) is not str or pos not in POSITIONS or sid in wanted:
            raise ValidationError('Invalid or duplicate staff selection')
        wanted[sid] = pos
    values = list(wanted.values())
    if values.count('lead_doctor') != 1 or values.count('dispatcher') != 1 or values.count('coordinator') > 1:
        raise ValidationError('Exactly one lead doctor and dispatcher required; at most one coordinator')
    return wanted


def _snapshot(trip):
    team = team_for(trip)
    rows = []
    for m in members(trip):
        # Do not expose stale staff details; retain the slot for manager review.
        try:
            user = staff_user(trip.clinic_id, m.staff_id, POSITIONS[m.position])
            label = f'{user.staff.first_name} {user.staff.last_name}'
            eligible = True
        except NotFoundError:
            label = 'Staff no longer eligible'
            eligible = False
        rows.append({'staff_id': m.staff_id, 'position': m.position, 'label': label, 'eligible': eligible})
    return {'trip_id': trip.id, 'clinic_id': trip.clinic_id, 'version': team.version if team else 0,
            'status': trip.status.value, 'members': rows, 'driver_id': trip.driver_id, 'paramedic_id': trip.paramedic_id,
            **({'milestones': arrival_snapshot(trip)} if arrival_enabled() else {})}


def _replace(trip, wanted, expected, actor_id, *, notify=True, reconcile=False):
    if not reconcile:
        _legacy_hold(trip)
    team = team_for(trip)
    current = team.version if team else 0
    if type(expected) is not int or expected != current:
        raise ConflictError('Team version changed; refresh and review')
    for sid, pos in wanted.items():
        if sid in (trip.driver_id, trip.paramedic_id):
            raise ValidationError('Primary vehicle crew is already assigned')
        staff_user(trip.clinic_id, sid, POSITIONS[pos])
    old = {m.staff_id: m.position for m in members(trip)}
    if old == wanted:
        return _snapshot(trip)
    if team is None:
        team = AmbulanceOperationalTeam(trip_id=trip.id, clinic_id=trip.clinic_id, version=1)
        db.session.add(team)
    else:
        if team.version >= 2147483647:
            raise ConflictError('Team version exhausted')
        team.version += 1
    db.session.flush()
    for m in members(trip):
        if m.staff_id not in wanted:
            db.session.delete(m)
        elif m.position != wanted[m.staff_id]:
            m.position = wanted[m.staff_id]
    for sid, pos in wanted.items():
        if sid not in old:
            db.session.add(AmbulanceOperationalMember(trip_id=trip.id, staff_id=sid, position=pos))
    db.session.flush()
    create_audit_log(action=AuditAction.UPDATE, entity_type='AmbulanceTrip', entity_id=trip.id,
        clinic_id=trip.clinic_id, user_id=actor_id, description='Operational ambulance team assigned',
        new_value={'version': team.version, 'members': [{'staff_id': sid, 'position': pos} for sid,pos in sorted(wanted.items())]})
    if notify:
        from app.core.notifications.services import business_event_service as events
        for event, selection in [('ambulance_operational_assigned', {sid:pos for sid,pos in wanted.items() if old.get(sid)!=pos}),
                                 ('ambulance_operational_removed', {sid:pos for sid,pos in old.items() if sid not in wanted})]:
            selected = [(sid, POSITIONS[pos]) for sid,pos in selection.items()]
            if selected:
                events.emit(event, trip.clinic_id, trip.id, staff_ids=tuple(selection), version=team.version, _slot_roles=selected)
    return _snapshot(trip)


@transactional
def assign(clinic_id, trip_id, actor_id, raw):
    actor(clinic_id, actor_id, calls.MANAGERS)
    if type(raw) is not dict or set(raw) != {'expected_version', 'members', 'use_duty_roster'} or type(raw['use_duty_roster']) is not bool:
        raise ValidationError('Invalid assignment request')
    trip = trip_for(clinic_id, trip_id, lock=True)
    if raw['use_duty_roster']:
        if raw['members'] != []:
            raise ValidationError('Choose roster or manual assignment')
        coverage = calls.current_coverage(clinic_id)
        if coverage is None:
            raise ConflictError('No eligible duty coverage')
        wanted = {coverage[0]: 'lead_doctor', coverage[1]: 'dispatcher'}
    else:
        wanted = _parse(raw['members'])
    return _replace(trip, wanted, raw['expected_version'], actor_id)


def auto_assign(trip):
    # Called under dispatch's existing row lock. No automatic arbitrary clinician.
    if not enabled():
        return
    db.session.flush()
    coverage = calls.current_coverage(trip.clinic_id)
    if coverage is not None:
        _replace(trip, {coverage[0]: 'lead_doctor', coverage[1]: 'dispatcher'}, 0, None, notify=False)


def _can_read(user, trip):
    if user.role in calls.MANAGERS or calls.is_crew(user, trip):
        return True
    return any(m.staff_id == user.staff.id and user.role in POSITIONS[m.position] for m in members(trip))


def read(clinic_id, trip_id, actor_id):
    user = actor(clinic_id, actor_id, READ_ROLES)
    trip = trip_for(clinic_id, trip_id)
    if not _can_read(user, trip):
        raise NotFoundError('Operational trip unavailable')
    _legacy_hold(trip)
    return _snapshot(trip)


@transactional
def coverage(clinic_id, actor_id, raw):
    actor(clinic_id, actor_id, calls.ROSTER_MANAGERS)
    if type(raw) is not dict or set(raw) != {'er_staff_id','dispatcher_staff_id','starts_at','ends_at'} or any(type(v) is not int for v in raw.values()):
        raise ValidationError('Invalid duty coverage request')
    er, dispatcher, start, end = (raw[k] for k in ('er_staff_id','dispatcher_staff_id','starts_at','ends_at'))
    now = int(time.time())
    if not (1 <= er <= 2147483647 and 1 <= dispatcher <= 2147483647 and er != dispatcher and now-86400 <= start < end and now < end <= now+31*86400 and end-start <= 7*86400):
        raise ValidationError('Invalid duty coverage window or staff')
    db.session.scalar(db.select(Clinic.id).where(Clinic.id == clinic_id).with_for_update())
    staff_user(clinic_id, er, POSITIONS['lead_doctor']); staff_user(clinic_id, dispatcher, POSITIONS['dispatcher'])
    rows = db.session.scalars(db.select(AmbulanceDutyCoverage).where(AmbulanceDutyCoverage.clinic_id==clinic_id,
        AmbulanceDutyCoverage.starts_at < end, AmbulanceDutyCoverage.ends_at > start)).all()
    if rows:
        r=rows[0]
        if len(rows)==1 and (r.er_staff_id,r.dispatcher_staff_id,r.starts_at,r.ends_at)==(er,dispatcher,start,end):
            return {'id':r.id,'starts_at':start,'ends_at':end}
        raise ConflictError('Overlapping ambulance coverage')
    r=AmbulanceDutyCoverage(clinic_id=clinic_id,er_staff_id=er,dispatcher_staff_id=dispatcher,starts_at=start,ends_at=end)
    db.session.add(r);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceDutyCoverage',entity_id=r.id,clinic_id=clinic_id,user_id=actor_id,description='Operational ambulance duty coverage scheduled')
    return {'id':r.id,'starts_at':start,'ends_at':end}


def selections(clinic_id, actor_id, raw):
    if type(raw) is not dict or set(raw)-{'kind','q','page'}:
        raise ValidationError('Invalid selection request')
    kind,q,page=raw.get('kind'),raw.get('q',''),raw.get('page',1)
    if type(kind) is not str or kind not in (*POSITIONS,'trip','legacy_trip') or type(q) is not str or len(q)>120 or any(unicodedata.category(c).startswith('C') for c in q) or type(page) is not int or not 1<=page<=10000:
        raise ValidationError('Invalid selection request')
    q=q.strip().lower(); size=30
    user=actor(clinic_id, actor_id, READ_ROLES if kind=='trip' else calls.MANAGERS)
    if kind in ('trip','legacy_trip'):
        legacy=db.select(AmbulanceCallRoom.trip_id).where(AmbulanceCallRoom.trip_id==AmbulanceTrip.id).exists()
        adopted=db.select(AmbulanceOperationalTeam.trip_id).where(AmbulanceOperationalTeam.trip_id==AmbulanceTrip.id, AmbulanceOperationalTeam.clinic_id==clinic_id).exists()
        stmt=db.select(AmbulanceTrip).where(AmbulanceTrip.clinic_id==clinic_id, AmbulanceTrip.status.in_(calls.ACTIVE),
            (legacy & ~adopted) if kind=='legacy_trip' else (~legacy | adopted))
        if user.role not in calls.MANAGERS:
            allowed=[p for p,r in POSITIONS.items() if user.role in r]
            assigned=db.select(AmbulanceOperationalMember.trip_id).join(AmbulanceOperationalTeam,AmbulanceOperationalTeam.trip_id==AmbulanceOperationalMember.trip_id).where(
                AmbulanceOperationalTeam.clinic_id==clinic_id,AmbulanceOperationalMember.staff_id==user.staff.id,AmbulanceOperationalMember.position.in_(allowed))
            clause=AmbulanceTrip.id.in_(assigned)
            if user.role==Role.DRIVER: clause=or_(clause,AmbulanceTrip.driver_id==user.staff.id)
            if user.role in (Role.PARAMEDIC,Role.EMT): clause=or_(clause,AmbulanceTrip.paramedic_id==user.staff.id)
            stmt=stmt.where(clause)
        if q:
            # Search by human-readable status or visible trip reference, not PHI.
            number=q.removeprefix('#').removeprefix('trip #')
            matches=[s for s in calls.ACTIVE if q in s.value.replace('_',' ')]
            stmt=stmt.where(or_(AmbulanceTrip.status.in_(matches), AmbulanceTrip.id==int(number) if number.isascii() and number.isdigit() and len(number)<=10 and int(number)<=2147483647 else False))
        rows=db.session.scalars(stmt.order_by(AmbulanceTrip.id).offset((page-1)*size).limit(size+1)).all()
        items=[{'id':t.id,'clinic_id':clinic_id,'label':f'Trip #{t.id} · {t.status.value.replace("_"," ")}'} for t in rows[:size]]
        if kind=='legacy_trip':
            for item in items:
                room=db.session.get(AmbulanceCallRoom,item['id'])
                if room.clinic_id != clinic_id:
                    raise ConflictError('Legacy team scope mismatch')
                item['legacy_version']=room.team_version
                item['er_staff_id']=room.er_staff_id
                item['dispatcher_staff_id']=room.dispatcher_staff_id
    else:
        stmt=_eligible(clinic_id).where(User.role.in_(POSITIONS[kind]),or_(*(db.and_(User.role==r,ClinicMembership.role==r.value) for r in POSITIONS[kind])))
        if q:
            stmt=stmt.where(or_(*(func.lower(c).contains(q,autoescape=True) for c in (Staff.first_name,Staff.last_name,Staff.first_name+' '+Staff.last_name))))
        rows=db.session.execute(stmt.order_by(Staff.id).offset((page-1)*size).limit(size+1)).all()
        items=[{'id':s.id,'clinic_id':clinic_id,'label':f'{s.first_name} {s.last_name} · {u.role.value.replace("_"," ")}'} for u,s,_ in rows[:size]]
    return {'kind':kind,'clinic_id':clinic_id,'page':page,'has_next':len(rows)>size,'items':items}

# WIN11 combined: explicit legacy adoption and inbound milestones. No media grant.
def reconcile_legacy(clinic_id, trip_id, actor_id, raw):
    return _reconcile_legacy(clinic_id, trip_id, actor_id, raw)


@transactional
def _reconcile_legacy(clinic_id, trip_id, actor_id, raw):
    actor(clinic_id, actor_id, calls.MANAGERS)
    if type(raw) is not dict or set(raw) != {'expected_version','expected_legacy_version','members'} or type(raw['expected_version']) is not int or raw['expected_version'] != 0 or type(raw['expected_legacy_version']) is not int:
        raise ValidationError('Explicit legacy version and complete roster required')
    wanted = _parse(raw['members'])
    trip = trip_for(clinic_id, trip_id, lock=True)
    room = db.session.get(AmbulanceCallRoom, trip.id)
    if room is None or room.clinic_id != clinic_id or room.team_version != raw['expected_legacy_version'] or team_for(trip) is not None:
        raise ConflictError('Legacy team changed or already reconciled')
    from app.modules.chat.models.live_session_model import LiveSession
    from app.modules.chat.models.conversation_model import Conversation
    parent = db.session.get(Conversation, room.conversation_id)
    if parent is None or parent.clinic_id != clinic_id:
        raise ConflictError('Legacy parent scope mismatch')
    # Legacy call execution is mutually exclusive with operational mode. Do not
    # end or rewrite live sessions here; require a separate controlled closure.
    if db.session.scalar(db.select(LiveSession.id).where(LiveSession.conversation_id==room.conversation_id,
            LiveSession.status.notin_(('ended','cancelled','missed','declined'))).limit(1)) is not None:
        raise ConflictError('Legacy call must be closed before reconciliation')
    # Explicit selection permits replacing obsolete staff after checking authority.
    result = _replace(trip, wanted, 0, actor_id, reconcile=True)
    from app.core.notifications.services import business_event_service as events
    removed = [(sid,roles) for sid,roles in ((room.er_staff_id,POSITIONS['lead_doctor']),
        (room.dispatcher_staff_id,POSITIONS['dispatcher'])) if sid is not None and sid not in wanted]
    if removed:
        events.emit('ambulance_operational_removed', clinic_id, trip.id,
            staff_ids=tuple(sid for sid,_ in removed), version=result['version'], _slot_roles=removed)
    create_audit_log(action=AuditAction.UPDATE, entity_type='AmbulanceTrip', entity_id=trip.id,
        clinic_id=clinic_id, user_id=actor_id, description='Legacy ambulance team reconciled to operational roster',
        new_value={'legacy_team_version':room.team_version,'operational_team_version':result['version']})
    return result


def arrival_enabled():
    return enabled() and current_app.config.get('AMBULANCE_OPERATIONAL_ARRIVAL_ENABLED') is True


def _arrival_row(trip):
    from app.modules.ambulance.models.ambulance_model import AmbulanceOperationalArrival
    row = db.session.get(AmbulanceOperationalArrival, trip.id)
    if row is not None and row.clinic_id != trip.clinic_id:
        raise ConflictError('Arrival scope mismatch')
    return row


def arrival_snapshot(trip):
    row = _arrival_row(trip) if arrival_enabled() else None
    return {'approaching_at':row.approaching_at if row else None,
            'arrived_at':row.arrived_at if row else None,
            'handed_over_at':row.handed_over_at if row else None}


def _inbound(trip):
    # Explicit receiving-team workflow only for emergency pickup. External
    # transfers/discharge transport cannot imply arrival at our own clinic.
    from app.core.enums.ambulance_enums import TripType
    return trip.trip_type == TripType.EMERGENCY_PICKUP and team_for(trip) is not None


@transactional
def milestone(clinic_id, trip_id, actor_id, raw):
    if not arrival_enabled():
        raise NotFoundError('Arrival workflow unavailable')
    user = actor(clinic_id, actor_id, READ_ROLES)
    if type(raw) is not dict or set(raw) != {'action','expected_version','confirm'} or type(raw['action']) is not str or raw['action'] not in ('approaching','arrived','handed_over') or type(raw['expected_version']) is not int or raw['confirm'] is not True:
        raise ValidationError('Explicit milestone confirmation required')
    trip = trip_for(clinic_id, trip_id, lock=True)
    _legacy_hold(trip)
    from app.core.enums.ambulance_enums import TripStatus
    if not _inbound(trip) or trip.status != TripStatus.EN_ROUTE_TO_DESTINATION or trip.patient_id is None:
        raise ConflictError('Inbound trip with assigned receiving team and patient required')
    team = team_for(trip)
    if team.version != raw['expected_version']:
        raise ConflictError('Team version changed; refresh and review')
    action = raw['action']
    own = next((m.position for m in members(trip) if m.staff_id == user.staff.id and user.role in POSITIONS[m.position]), None)
    if action == 'handed_over':
        authorized = own in ('lead_doctor','support_doctor','receiving_nurse')
    else:
        authorized = calls.is_crew(user, trip) or own == 'additional_crew'
    if not authorized:
        raise NotFoundError('Milestone unavailable')
    row = _arrival_row(trip)
    field = action+'_at'
    if row is not None and getattr(row,field) is not None:
        return {'trip_id':trip.id,'clinic_id':clinic_id,'version':team.version,**arrival_snapshot(trip)}
    if action == 'handed_over' and (row is None or row.arrived_at is None):
        raise ConflictError('Confirmed arrival required before handover')
    if action == 'approaching' and row is not None and row.arrived_at is not None:
        raise ConflictError('Trip has already arrived')
    if row is None:
        from app.modules.ambulance.models.ambulance_model import AmbulanceOperationalArrival
        row = AmbulanceOperationalArrival(trip_id=trip.id, clinic_id=clinic_id)
        db.session.add(row)
    now = int(time.time())
    if any(v is not None and v > now for v in (row.approaching_at,row.arrived_at,row.handed_over_at)):
        raise ConflictError('Server clock precedes recorded milestone')
    setattr(row,field,now);setattr(row,action+'_by',user.staff.id)
    db.session.flush()
    create_audit_log(action=AuditAction.UPDATE,entity_type='AmbulanceTrip',entity_id=trip.id,
        clinic_id=clinic_id,user_id=actor_id,description='Ambulance operational milestone confirmed',
        new_value={'milestone':action,'timestamp':now,'team_version':team.version})
    from app.core.notifications.services import business_event_service as events
    events.ambulance_trip(trip, 'ambulance_'+action)
    return {'trip_id':trip.id,'clinic_id':clinic_id,'version':team.version,**arrival_snapshot(trip)}


def require_handover_before_completion(trip):
    if not arrival_enabled() or not _inbound(trip):
        return
    row = _arrival_row(trip)
    if row is None or row.handed_over_at is None:
        raise ConflictError('Confirm receiving-team handover before completing this inbound trip')
