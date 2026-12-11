"""C8 additive appointment workspace. Reads only; no implied clinical access grant."""
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError
from sqlalchemy import and_, or_, func
from app.extensions import db
from app.core.enums.appointment_enums import AppointmentStatus, AppointmentType
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import ValidationError, NotFoundError
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.consultation.models.consultation_model import Consultation

OPEN = (AppointmentStatus.SCHEDULED, AppointmentStatus.CONFIRMED)
VIEWS = {'all', 'today', 'active', 'upcoming', 'history', 'pending', 'expired_review'}
KEYS = {'page', 'per_page', 'search', 'status', 'appointment_type', 'view', 'appointment_id'}


def parse_filters(args):
    if set(args) - KEYS or any(len(args.getlist(key)) != 1 for key in args):
        raise ValidationError('Unsupported or repeated appointment query parameters')
    def number(key, default, maximum):
        value = args.get(key)
        if value is None:
            return default
        if not value.isascii() or not value.isdecimal() or len(value) > 10 or not 1 <= int(value) <= maximum:
            raise ValidationError('Invalid ' + key)
        return int(value)
    view = args.get('view', 'all')
    if view not in VIEWS:
        raise ValidationError('Invalid appointment view')
    search = args.get('search', '').strip()
    if len(search) > 100 or any(ord(c) < 32 for c in search):
        raise ValidationError('Invalid appointment search')
    try:
        status = AppointmentStatus(args['status']) if 'status' in args else None
        kind = AppointmentType(args['appointment_type']) if 'appointment_type' in args else None
    except ValueError as exc:
        raise ValidationError('Invalid appointment status or type') from exc
    return dict(page=number('page', 1, 10000), per_page=number('per_page', 30, 100),
                appointment_id=number('appointment_id', None, 2147483647),
                view=view, search=search, status=status, kind=kind)


def utc(value):
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)


def clinic_zone(clinic):
    try:
        return ZoneInfo(clinic.timezone)
    except (TypeError, ValueError, ZoneInfoNotFoundError) as exc:
        raise ValidationError('Clinic timezone configuration unavailable') from exc


def local_day_bounds(now, zone):
    local = utc(now).astimezone(zone)
    start = local.replace(hour=0, minute=0, second=0, microsecond=0)
    end = start + timedelta(days=1)
    return utc(start).replace(tzinfo=None), utc(end).replace(tzinfo=None)


def display_state(appointment, now):
    state = appointment.status
    if state not in OPEN:
        return state.value
    if utc(appointment.scheduled_end) <= utc(now):
        return 'expired_review'
    if state == AppointmentStatus.SCHEDULED:
        return 'awaiting_confirmation'
    if utc(appointment.scheduled_start) <= utc(now):
        return 'active_window'
    return 'upcoming'


def _conditions(now, zone):
    point = utc(now).replace(tzinfo=None)
    start, end = local_day_bounds(now, zone)
    open_ = Appointment.status.in_(OPEN)
    return {
        'today': and_(open_, Appointment.scheduled_start >= start, Appointment.scheduled_start < end),
        'active': and_(Appointment.status == AppointmentStatus.CONFIRMED, Appointment.scheduled_start <= point, Appointment.scheduled_end > point),
        'upcoming': and_(open_, Appointment.scheduled_start > point, Appointment.scheduled_end > point),
        'history': or_(Appointment.status.notin_(OPEN), Appointment.scheduled_end <= point),
        'pending': and_(Appointment.status == AppointmentStatus.SCHEDULED, Appointment.scheduled_end > point),
        'expired_review': and_(open_, Appointment.scheduled_end <= point),
    }


def _text_filter(search, entity):
    value = search.lower()
    full = func.lower(entity.first_name + ' ' + entity.last_name)
    choices = [full.contains(value, autoescape=True)]
    if value.startswith('#'):
        value = value[1:]
    if value.isascii() and value.isdecimal() and len(value) <= 10 and 0 < int(value) <= 2147483647:
        choices.append(Appointment.id == int(value))
        if entity is Patient:
            choices.append(Patient.id == int(value))
    return or_(*choices)


def _row(a, patient, staff, zone, now, *, doctor=False, consultations=()):
    start, end = utc(a.scheduled_start), utc(a.scheduled_end)
    row = dict(id=a.id, status=a.status.value, appointment_type=a.appointment_type.value,
               staff_id=a.staff_id, scheduled_start=a.scheduled_start.isoformat(),
               scheduled_end=a.scheduled_end.isoformat(), reason=a.reason,
               scheduled_start_utc=start.isoformat(), scheduled_end_utc=end.isoformat(),
               scheduled_start_local=start.astimezone(zone).isoformat(),
               scheduled_end_local=end.astimezone(zone).isoformat(), timezone=zone.key,
               display_status=display_state(a, now),
               clinician_name=(staff.first_name + ' ' + staff.last_name).strip() if staff else None,
               clinician_specialty=staff.specialty if staff else None)
    if doctor:
        row.update(patient_id=patient.id, patient_name=(patient.first_name+' '+patient.last_name).strip(),
                   clinic_id=a.clinic_id,
                   consultation_id=consultations[0][0] if len(consultations)==1 else None,
                   consultation_status=consultations[0][1] if len(consultations)==1 else None,
                   consultation_link_state=('existing' if len(consultations)==1 else 'ambiguous' if consultations else 'not_linked'))
    return row


def workspace(*, clinic_id, filters, patient_id=None, actor=None, now=None):
    """Exactly one principal: server-resolved enrolled patient or assigned doctor."""
    if (actor is None) == (patient_id is None):
        raise ValidationError('Exactly one appointment workspace principal is required')
    clinic = db.session.get(Clinic, clinic_id)
    if clinic is None:
        raise NotFoundError('Appointment workspace unavailable')
    zone = clinic_zone(clinic)
    now = utc(now or datetime.now(timezone.utc))
    q = db.session.query(Appointment, Patient, Staff).select_from(Appointment).join(Patient, and_(Patient.id == Appointment.patient_id,
        Patient.clinic_id == Appointment.clinic_id)).outerjoin(Staff, and_(Staff.id == Appointment.staff_id,
        Staff.clinic_id == Appointment.clinic_id)).filter(Appointment.clinic_id == clinic_id, Patient.is_active.is_(True))
    doctor = actor is not None
    if doctor:
        staff = actor.staff
        if not actor.is_active or actor.role != Role.DOCTOR or actor.clinic_id != clinic_id or staff is None or staff.clinic_id != clinic_id or staff.status != StaffStatus.ACTIVE or staff.user_id != actor.id:
            raise NotFoundError('Appointment workspace unavailable')
        q = q.filter(Appointment.staff_id == staff.id)
    else:
        q = q.filter(Appointment.patient_id == patient_id)
    conditions = _conditions(now, zone)
    counts = {key: q.filter(condition).count() for key, condition in conditions.items()}
    if filters['view'] != 'all':
        q = q.filter(conditions[filters['view']])
    if filters['appointment_id'] is not None:
        q = q.filter(Appointment.id == filters['appointment_id'])
    if filters['status'] is not None:
        q = q.filter(Appointment.status == filters['status'])
    if filters['kind'] is not None:
        q = q.filter(Appointment.appointment_type == filters['kind'])
    if filters['search']:
        q = q.filter(_text_filter(filters['search'], Patient if doctor else Staff))
    total = q.count()
    page, limit = filters['page'], filters['per_page']
    order = (Appointment.scheduled_start.asc(), Appointment.id.asc()) if filters['view'] in {'active','upcoming','today','pending'} else (Appointment.scheduled_start.desc(), Appointment.id.desc())
    records = q.order_by(*order).offset((page-1)*limit).limit(limit).all()
    links = {}
    if doctor and records:
        ids = [a.id for a, _, _ in records]
        for c in db.session.query(Consultation).join(Appointment, and_(Consultation.appointment_id == Appointment.id,
             Consultation.clinic_id == Appointment.clinic_id, Consultation.staff_id == Appointment.staff_id,
             Consultation.patient_id == Appointment.patient_id)).filter(Appointment.id.in_(ids), Appointment.clinic_id == clinic_id,
             Appointment.staff_id == actor.staff.id).all():
            links.setdefault(c.appointment_id, []).append((c.id, c.status.value))
    return dict(items=[_row(a,p,s,zone,now,doctor=doctor,consultations=links.get(a.id,())) for a,p,s in records],
                page=page, per_page=limit, total=total, pages=(total+limit-1)//limit,
                has_next=page*limit<total, has_previous=page>1, timezone=zone.key,
                as_of_utc=now.isoformat(), counts=counts)
