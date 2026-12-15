from flask import (
    Blueprint,
    jsonify,
    request,
)

from flask_jwt_extended import get_jwt_identity

from pydantic import ValidationError as PydanticValidationError

from app.extensions import db

from app.core.auth.user.models.user_model import User

from app.core.enums.ambulance_enums import VehicleStatus
from app.core.enums.role_enums import Role

from app.core.exceptions import (
    DomainError,
    ValidationError,
)

from app.core.utils.decorators import (
    active_staff_required,
    get_current_clinic_id,
    role_required,
)

from app.modules.ambulance.schemas.ambulance_vehicle_schema import (
    AmbulanceVehicleCreateSchema,
    AmbulanceVehicleStatusSchema,
)

from app.modules.ambulance.services.ambulance_service import (
    create_vehicle,
    get_vehicle,
    list_vehicles,
    set_vehicle_status,
)


vehicle_bp = Blueprint(
    "ambulance_vehicles",
    __name__,
    url_prefix="/ambulance/vehicles",
)


VEHICLE_MANAGEMENT_ROLES = (
    Role.ADMIN,
    Role.AMBULANCE_COORDINATOR,
)


VEHICLE_VIEW_ROLES = (
    Role.ADMIN,
    Role.AMBULANCE_COORDINATOR,
    Role.AMBULANCE_DISPATCHER,
    Role.DRIVER,
    Role.PARAMEDIC,
    Role.EMT,
)


DEFAULT_PAGE = 1
DEFAULT_PER_PAGE = 50
MAX_PER_PAGE = 500


def _payload(schema):
    # Validate request body.
    payload = request.get_json(silent=True)

    if not isinstance(payload, dict):
        return (
            jsonify(
                {
                    "success": False,
                    "error": "Request body must be a JSON object",
                }
            ),
            422,
        )

    try:
        return schema.model_validate(payload)

    except PydanticValidationError as exc:
        return (
            jsonify(
                {
                    "success": False,
                    "error": "Invalid request payload",
                    "details": exc.errors(),
                }
            ),
            422,
        )


def _current_user():
    # Resolve authenticated user.
    identity = get_jwt_identity()

    try:
        user_id = int(identity)
    except (TypeError, ValueError):
        raise ValidationError(
            "Invalid authentication identity"
        )

    if user_id <= 0:
        raise ValidationError(
            "Invalid authentication identity"
        )

    user = db.session.get(User, user_id)

    if user is None:
        raise ValidationError(
            "Authenticated user could not be resolved"
        )

    if not user.is_active:
        raise ValidationError(
            "User account is inactive"
        )

    return user


def _current_clinic_id() -> int:
    return get_current_clinic_id(required=True)


def _get_int_query_param(
    name: str,
    *,
    default: int,
) -> int:
    raw_value = request.args.get(name)

    if raw_value is None:
        return default

    raw_value = raw_value.strip()

    if not raw_value:
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    try:
        value = int(raw_value)
    except (TypeError, ValueError):
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    if value <= 0:
        raise ValidationError(
            f"{name} must be a positive integer"
        )

    return value


def _pagination_params():
    page = _get_int_query_param(
        "page",
        default=DEFAULT_PAGE,
    )

    per_page = _get_int_query_param(
        "per_page",
        default=DEFAULT_PER_PAGE,
    )

    if per_page > MAX_PER_PAGE:
        raise ValidationError(
            f"per_page cannot exceed {MAX_PER_PAGE}"
        )

    return page, per_page


def _vehicle_data(vehicle):
    # Serialize vehicle.
    return {
        "id": vehicle.id,
        "clinic_id": vehicle.clinic_id,
        "plate_number": vehicle.plate_number,
        "equipment_level": (
            vehicle.equipment_level.value
            if vehicle.equipment_level is not None
            else None
        ),
        "capacity": vehicle.capacity,
        "status": (
            vehicle.status.value
            if vehicle.status is not None
            else None
        ),
        "last_service_date": (
            vehicle.last_service_date.isoformat()
            if vehicle.last_service_date is not None
            else None
        ),
        "created_at": (
            vehicle.created_at.isoformat()
            if vehicle.created_at is not None
            else None
        ),
        "updated_at": (
            vehicle.updated_at.isoformat()
            if vehicle.updated_at is not None
            else None
        ),
    }


@vehicle_bp.post("")
@role_required(*VEHICLE_MANAGEMENT_ROLES)
@active_staff_required
def create_ambulance_vehicle():
    payload = _payload(
        AmbulanceVehicleCreateSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        data = payload.model_dump()

        # Never accept clinic from client.
        data.pop("clinic_id", None)

        vehicle = create_vehicle(
            clinic_id=clinic_id,
            **data,
        )

        return jsonify(
            {
                "success": True,
                "data": _vehicle_data(vehicle),
            }
        ), 201

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@vehicle_bp.get("")
@role_required(*VEHICLE_VIEW_ROLES)
@active_staff_required
def get_ambulance_vehicles():
    try:
        clinic_id = _current_clinic_id()

        status_value = request.args.get("status")
        status = None

        if status_value is not None:
            status_value = status_value.strip()

            if not status_value:
                raise ValidationError(
                    "Vehicle status cannot be empty"
                )

            try:
                status = VehicleStatus(status_value)
            except ValueError:
                raise ValidationError(
                    f"Invalid vehicle status: "
                    f"{status_value}"
                )

        page, per_page = _pagination_params()

        pagination = list_vehicles(
            clinic_id=clinic_id,
            status=status,
            page=page,
            per_page=per_page,
        )

        return jsonify(
            {
                "success": True,
                "data": {
                    "items": [
                        _vehicle_data(vehicle)
                        for vehicle in pagination.items
                    ],
                    "total": pagination.total,
                    "page": pagination.page,
                    "per_page": pagination.per_page,
                    "pages": pagination.pages,
                    "has_next": pagination.has_next,
                    "has_prev": pagination.has_prev,
                },
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@vehicle_bp.get("/operational-overview")
@role_required(Role.ADMIN, Role.AMBULANCE_COORDINATOR, Role.AMBULANCE_DISPATCHER)
@active_staff_required
def operational_fleet_overview():
    """Bounded clinic fleet observation, not a dispatch grant or safety clearance."""
    from app.core.enums.ambulance_enums import TripStatus
    from app.modules.ambulance.models.ambulance_model import AmbulanceTrip
    from app.modules.clinic.services.clinic_service import ensure_clinic_active
    try:
        if set(request.args) - {'page', 'per_page'} or any(len(request.args.getlist(k)) != 1 for k in request.args):
            raise ValidationError('Invalid fleet overview query')
        clinic_id = _current_clinic_id()
        ensure_clinic_active(clinic_id)
        page, per_page = _pagination_params()
        if per_page > 100 or page > 10000:
            raise ValidationError('Fleet overview pagination out of range')
        vehicles = list_vehicles(clinic_id=clinic_id, page=page, per_page=per_page)
        ids = [v.id for v in vehicles.items]
        assignments = {}
        if ids:
            rows = db.session.query(AmbulanceTrip.id, AmbulanceTrip.vehicle_id,
                AmbulanceTrip.status, AmbulanceTrip.driver_id, AmbulanceTrip.paramedic_id).filter(
                AmbulanceTrip.clinic_id == clinic_id, AmbulanceTrip.vehicle_id.in_(ids),
                AmbulanceTrip.status.notin_((TripStatus.COMPLETED, TripStatus.CANCELLED))).all()
            for row in rows:
                assignments.setdefault(row.vehicle_id, []).append(row)
        items = []
        for vehicle in vehicles.items:
            matches = assignments.get(vehicle.id, [])
            current = matches[0] if len(matches) == 1 else None
            if len(matches) > 1 or bool(matches) != (vehicle.status == VehicleStatus.ON_TRIP):
                state = 'inconsistent'
            elif current is not None and current.driver_id is None:
                state = 'incomplete'
            elif current is not None:
                state = 'assigned'
            else:
                state = 'unassigned'
            items.append({**_vehicle_data(vehicle), 'assignment_state': state,
                'active_trip': None if current is None else {'id': current.id,
                    'status': current.status.value, 'driver_id': current.driver_id,
                    'paramedic_id': current.paramedic_id}})
        from app.modules.ambulance.services import ambulance_vehicle_record_service as records
        if records.enabled():
            import time
            now=int(time.time())
            for vehicle,item in zip(vehicles.items,items):
                duty=records.shift(vehicle,now)
                ok,reason=records.clearance(vehicle,duty.payload['driver_id'] if duty else None,now)
                item['duty_driver_id']=duty.payload['driver_id'] if duty else None
                item['dispatch_clearance_verified']=ok and vehicle.status==VehicleStatus.AVAILABLE and item['assignment_state']=='unassigned'
                item['clearance_reason']=reason
        response = jsonify({'success': True, 'data': {'clinic_id': clinic_id,
            'items': items, 'total': vehicles.total, 'page': page, 'per_page': per_page,
            'has_next': vehicles.has_next, 'operational_clearance_verified': False}})
        response.headers['Cache-Control'] = 'no-store'
        return response, 200
    except DomainError as exc:
        response = jsonify({'success': False, 'error': 'Fleet overview unavailable'})
        response.headers['Cache-Control'] = 'no-store'
        return response, exc.status_code


@vehicle_bp.get("/<int:vehicle_id>")
@role_required(*VEHICLE_VIEW_ROLES)
@active_staff_required
def get_ambulance_vehicle(
    vehicle_id: int,
):
    try:
        vehicle = get_vehicle(
            vehicle_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _vehicle_data(vehicle),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@vehicle_bp.patch("/<int:vehicle_id>/status")
@role_required(*VEHICLE_MANAGEMENT_ROLES)
@active_staff_required
def update_ambulance_vehicle_status(
    vehicle_id: int,
):
    payload = _payload(
        AmbulanceVehicleStatusSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        _current_clinic_id()

        vehicle = set_vehicle_status(
            vehicle_id=vehicle_id,
            new_status=payload.status,
        )

        return jsonify(
            {
                "success": True,
                "data": _vehicle_data(vehicle),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code

# ROLE-GAP01 expanded: independent vehicle records (no trip ID required).
@vehicle_bp.route('/<int:vehicle_id>/records', methods=['GET','POST'])
@role_required(*VEHICLE_VIEW_ROLES)
@active_staff_required
def ambulance_vehicle_records(vehicle_id):
    from flask import g
    from app.modules.ambulance.services import ambulance_vehicle_record_service as records
    def reply(body, status):
        response=jsonify(body)
        response.headers['Cache-Control']='no-store'
        response.headers['X-Content-Type-Options']='nosniff'
        return response,status
    try:
        clinic=_current_clinic_id()
        if request.method=='POST':
            if request.args: raise ValidationError('Unexpected query parameters')
            result=records.append(clinic,vehicle_id,g.current_user_id,request.get_json(silent=True))
            return reply({'success':True,'data':result},201)
        if set(request.args)-{'after_revision'} or any(len(request.args.getlist(k))!=1 for k in request.args):
            raise ValidationError('Invalid record cursor')
        after=request.args.get('after_revision','0')
        if not after.isascii() or not after.isdigit() or len(after)>10 or int(after)>2147483647:
            raise ValidationError('Invalid record cursor')
        return reply({'success':True,'data':records.history(clinic,vehicle_id,g.current_user_id,int(after))},200)
    except DomainError as exc:
        return reply({'success':False,'error':'Vehicle records unavailable or invalid'},exc.status_code)


@vehicle_bp.get('/my-duty')
@role_required(Role.DRIVER)
@active_staff_required
def ambulance_my_vehicle_duty():
    from flask import g
    from app.modules.ambulance.services import ambulance_vehicle_record_service as records
    try:
        if request.args: raise ValidationError('Unexpected query parameters')
        result=records.my_duty(_current_clinic_id(),g.current_user_id)
        response=jsonify({'success':True,'data':result})
        response.headers['Cache-Control']='no-store'
        response.headers['X-Content-Type-Options']='nosniff'
        return response,200
    except DomainError as exc:
        response=jsonify({'success':False,'error':'Vehicle duty unavailable'})
        response.headers['Cache-Control']='no-store'
        return response,exc.status_code


@vehicle_bp.get('/<int:vehicle_id>/records/summary')
@role_required(Role.ADMIN,Role.AMBULANCE_COORDINATOR,Role.AMBULANCE_DISPATCHER)
@active_staff_required
def ambulance_vehicle_record_summary(vehicle_id):
    from flask import g
    from app.modules.ambulance.services import ambulance_vehicle_record_service as records
    try:
        if set(request.args)!={'from','to'} or any(len(request.args.getlist(k))!=1 for k in request.args):
            raise ValidationError('Explicit UTC period required')
        values=[request.args[k] for k in ('from','to')]
        if any(not x.isascii() or not x.isdigit() or len(x)>12 for x in values):
            raise ValidationError('Invalid UTC period')
        result=records.summary(_current_clinic_id(),vehicle_id,g.current_user_id,*map(int,values))
        response=jsonify({'success':True,'data':result})
        response.headers['Cache-Control']='no-store'
        return response,200
    except DomainError as exc:
        response=jsonify({'success':False,'error':'Vehicle report unavailable or invalid'})
        response.headers['Cache-Control']='no-store'
        return response,exc.status_code

@vehicle_bp.get('/<int:vehicle_id>/history-report')
@role_required(Role.ADMIN,Role.AMBULANCE_COORDINATOR,Role.AMBULANCE_DISPATCHER)
@active_staff_required
def ambulance_vehicle_history_report(vehicle_id):
    from flask import g
    from app.modules.ambulance.services import ambulance_operations_closure_service as operations
    try:
        if set(request.args)!={'from','to'} or any(len(request.args.getlist(k))!=1 for k in request.args): raise ValidationError('Explicit UTC period required')
        values=[request.args[k] for k in ('from','to')]
        if any(not v.isascii() or not v.isdigit() or len(v)>12 for v in values): raise ValidationError('Invalid UTC period')
        response=jsonify({'success':True,'data':operations.fleet_history(_current_clinic_id(),vehicle_id,g.current_user_id,*map(int,values))});status=200
    except DomainError as exc:
        db.session.rollback();response=jsonify({'success':False,'error':'Fleet history unavailable or invalid'});status=exc.status_code
    response.headers['Cache-Control']='no-store';response.headers['X-Content-Type-Options']='nosniff'
    return response,status


@vehicle_bp.get('/my-history')
@role_required(Role.DRIVER)
@active_staff_required
def ambulance_my_vehicle_history():
    from flask import g
    from app.modules.ambulance.services import ambulance_operations_closure_service as operations
    try:
        if set(request.args)-{'after_id'} or any(len(request.args.getlist(k))!=1 for k in request.args): raise ValidationError('Invalid history query')
        value=request.args.get('after_id','0')
        if not value.isascii() or not value.isdigit() or len(value)>10 or int(value)>2147483647: raise ValidationError('Invalid history cursor')
        response=jsonify({'success':True,'data':operations.my_history(_current_clinic_id(),g.current_user_id,int(value))});status=200
    except DomainError as exc:
        db.session.rollback();response=jsonify({'success':False,'error':'Vehicle history unavailable'});status=exc.status_code
    response.headers['Cache-Control']='no-store';response.headers['X-Content-Type-Options']='nosniff'
    return response,status
