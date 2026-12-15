"""Minimal, read-only, clinic-scoped ambulance workflow selection options."""
from dataclasses import dataclass
import unicodedata

from sqlalchemy import func, or_

from app.core.auth.user.models.user_model import User
from app.core.enums.ambulance_enums import TripStatus, VehicleStatus
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceVehicle
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.ward.models.ward_model import Admission

MANAGERS = frozenset({'admin', 'ambulance_coordinator', 'ambulance_dispatcher'})
CREW = MANAGERS | {'driver', 'paramedic', 'emt'}
FLEET = frozenset({'admin', 'ambulance_coordinator'})
ROLE_POLICY = {
    'requested_trip': MANAGERS, 'available_vehicle': MANAGERS,
    'driver': MANAGERS, 'crew': MANAGERS, 'patient': MANAGERS,
    'admission': MANAGERS, 'link_trip': MANAGERS, 'cancel_trip': MANAGERS,
    'progress_trip': CREW, 'complete_trip': CREW,
    'lifecycle_vehicle': FLEET,
}


@dataclass(frozen=True)
class SelectionRequest:
    kind: str
    q: str
    page: int
    patient_id: int | None

    @classmethod
    def parse(cls, raw):
        if type(raw) is not dict or set(raw) - {'kind', 'q', 'page', 'patient_id'}:
            raise ValueError('Invalid selection request')
        kind, q, page = raw.get('kind'), raw.get('q', ''), raw.get('page', 1)
        patient_id = raw.get('patient_id')
        if type(kind) is not str or kind not in ROLE_POLICY:
            raise ValueError('Invalid selection kind')
        if type(q) is not str or len(q) > 120 or any(unicodedata.category(c).startswith('C') for c in q):
            raise ValueError('Invalid search term')
        if type(page) is not int or not 1 <= page <= 10000:
            raise ValueError('Invalid page')
        if kind == 'admission':
            if type(patient_id) is not int or not 1 <= patient_id <= 2147483647:
                raise ValueError('Patient selection required')
        elif 'patient_id' in raw:
            raise ValueError('Unexpected patient selection')
        return cls(kind, q.strip(), page, patient_id)


def _label(value):
    return value.value.replace('_', ' ').capitalize()


def _filter(query, model, term, *columns):
    if not term:
        return query
    if term.startswith('#'):
        number = term[1:]
        if not number.isascii() or not number.isdigit() or len(number) > 10 or not 1 <= int(number) <= 2147483647:
            return query.filter(False)
        return query.filter(model.id == int(number))
    criteria = [func.lower(column).contains(term.lower(), autoescape=True) for column in columns]
    if term.isascii() and term.isdigit() and len(term) <= 10 and 1 <= int(term) <= 2147483647:
        criteria.append(model.id == int(term))
    return query.filter(or_(*criteria)) if criteria else query.filter(False)


def selection_page(clinic_id, role, request, *, crew_staff_id=None):
    """Caller resolves clinic from authenticated session; never accept a clinic input."""
    if role not in ROLE_POLICY[request.kind]:
        raise PermissionError('Selection access denied')
    ensure_clinic_active(clinic_id)
    kind = request.kind
    if kind in {'requested_trip', 'link_trip', 'cancel_trip', 'progress_trip', 'complete_trip'}:
        model = AmbulanceTrip
        query = model.query.filter(model.clinic_id == clinic_id)
        if role not in MANAGERS:
            if type(crew_staff_id) is not int or crew_staff_id <= 0:
                raise PermissionError('Assigned staff required')
            assignment = model.driver_id if role == 'driver' else model.paramedic_id
            if role in ('paramedic','emt'):
                from app.modules.ambulance.services.ambulance_service import additional_crew_clause
                query = query.filter(or_(assignment == crew_staff_id, additional_crew_clause(model,clinic_id,crew_staff_id)))
            else:
                query = query.filter(assignment == crew_staff_id)
        terminal = (TripStatus.COMPLETED, TripStatus.CANCELLED)
        if kind == 'requested_trip':
            query = query.filter(model.status == TripStatus.REQUESTED, model.vehicle_id.is_(None),
                                 model.driver_id.is_(None), model.paramedic_id.is_(None))
        elif kind == 'link_trip':
            query = query.filter(model.status.notin_(terminal), model.patient_id.is_(None))
        elif kind == 'cancel_trip':
            query = query.filter(model.status.notin_(terminal))
        elif kind == 'progress_trip':
            query = query.filter(model.status.in_((TripStatus.DISPATCHED, TripStatus.EN_ROUTE_TO_PICKUP,
                                                   TripStatus.AT_PICKUP, TripStatus.PATIENT_ON_BOARD)))
        else:
            query = query.filter(model.status == TripStatus.EN_ROUTE_TO_DESTINATION)
        query = _filter(query, model, request.q)
        def label(row):
            return f'Trip #{row.id} · {_label(row.trip_type)} · {_label(row.status)}'
    elif kind in {'available_vehicle', 'lifecycle_vehicle'}:
        model = AmbulanceVehicle
        query = model.query.filter(model.clinic_id == clinic_id)
        query = query.filter(model.status == VehicleStatus.AVAILABLE) if kind == 'available_vehicle' else query.filter(model.status != VehicleStatus.ON_TRIP)
        query = _filter(query, model, request.q, model.plate_number)
        def label(row):
            return f'{row.plate_number} · {row.equipment_level.value.upper()} · {_label(row.status)} · #{row.id}'
    elif kind in {'driver', 'crew'}:
        model = Staff
        roles = (Role.DRIVER,) if kind == 'driver' else (Role.PARAMEDIC, Role.EMT)
        query = model.query.join(User, model.user_id == User.id).filter(
            model.clinic_id == clinic_id, model.status == StaffStatus.ACTIVE,
            User.is_active.is_(True), User.role.in_(roles))
        query = _filter(query, model, request.q, model.first_name, model.last_name, model.first_name + ' ' + model.last_name)
        def label(row):
            return f'{row.first_name} {row.last_name} · {_label(row.user.role)} · Staff #{row.id}'
    elif kind == 'patient':
        model = Patient
        query = model.query.filter(model.clinic_id == clinic_id, model.is_active.is_(True))
        query = _filter(query, model, request.q, model.first_name, model.last_name,
                        model.first_name + ' ' + model.last_name, model.patient_number)
        def label(row):
            return f'{row.first_name} {row.last_name} · Patient #{row.id}' + (f' · {row.patient_number}' if row.patient_number else '')
    else:
        model = Admission
        query = model.query.join(Patient, model.patient_id == Patient.id).filter(
            Patient.clinic_id == clinic_id, Patient.is_active.is_(True), model.patient_id == request.patient_id)
        query = _filter(query, model, request.q)
        def label(row):
            date = row.admitted_at.date().isoformat() if row.admitted_at else ''
            return f'Admission #{row.id} · {_label(row.status)} · {date}'.rstrip(' ·')
    size = 30
    rows = query.order_by(model.id.asc()).offset((request.page - 1) * size).limit(size + 1).all()
    items = []
    for row in rows[:size]:
        item = {'id': row.id, 'clinic_id': clinic_id, 'label': label(row)}
        if kind == 'admission':
            item['patient_id'] = row.patient_id
        items.append(item)
    return {'kind': kind, 'clinic_id': clinic_id, 'page': request.page,
            'has_next': len(rows) > size, 'items': items}
