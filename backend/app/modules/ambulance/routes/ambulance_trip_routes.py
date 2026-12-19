from flask import (
    Blueprint,
    current_app,
    jsonify,
    request,
)

from flask_jwt_extended import get_jwt_identity

from pydantic import ValidationError as PydanticValidationError

from app.extensions import db

from app.core.auth.user.models.user_model import User

from app.core.enums.ambulance_enums import TripStatus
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

from app.modules.ambulance.schemas.ambulance_trip_schema import (
    AmbulanceTripCancelSchema,
    AmbulanceTripDispatchSchema,
    AmbulanceTripInvoiceSchema,
    AmbulanceTripPatientSchema,
    AmbulanceTripRequestSchema,
    AmbulanceTripStatusSchema,
)

from app.modules.ambulance.services.ambulance_service import (
    cancel_trip,
    complete_trip,
    dispatch_trip,
    get_trip,
    link_invoice,
    link_patient,
    list_trips,
    request_trip,
    review_invoice_link,
    update_trip_status,
)


trip_bp = Blueprint(
    "ambulance_trips",
    __name__,
    url_prefix="/ambulance/trips",
)


TRIP_MANAGEMENT_ROLES = (
    Role.ADMIN,
    Role.AMBULANCE_COORDINATOR,
    Role.AMBULANCE_DISPATCHER,
)


TRIP_VIEW_ROLES = (
    Role.ADMIN,
    Role.AMBULANCE_COORDINATOR,
    Role.AMBULANCE_DISPATCHER,
    Role.DRIVER,
    Role.PARAMEDIC,
    Role.EMT,
)


TRIP_CREW_ROLES = (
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
                    "details": exc.errors(include_context=False, include_input=False, include_url=False),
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


def _trip_data(trip):
    # Serialize trip.
    return {
        "id": trip.id,
        "clinic_id": trip.clinic_id,
        "vehicle_id": trip.vehicle_id,
        "patient_id": trip.patient_id,
        "driver_id": trip.driver_id,
        "paramedic_id": trip.paramedic_id,
        "admission_id": trip.admission_id,
        "trip_type": (
            trip.trip_type.value
            if trip.trip_type is not None
            else None
        ),
        "status": (
            trip.status.value
            if trip.status is not None
            else None
        ),
        "pickup_address": trip.pickup_address,
        "pickup_lat": (
            float(trip.pickup_lat)
            if trip.pickup_lat is not None
            else None
        ),
        "pickup_lng": (
            float(trip.pickup_lng)
            if trip.pickup_lng is not None
            else None
        ),
        "destination_address": trip.destination_address,
        "destination_lat": (
            float(trip.destination_lat)
            if trip.destination_lat is not None
            else None
        ),
        "destination_lng": (
            float(trip.destination_lng)
            if trip.destination_lng is not None
            else None
        ),
        "requested_at": (
            trip.requested_at.isoformat()
            if trip.requested_at is not None
            else None
        ),
        "dispatched_at": (
            trip.dispatched_at.isoformat()
            if trip.dispatched_at is not None
            else None
        ),
        "pickup_at": (
            trip.pickup_at.isoformat()
            if trip.pickup_at is not None
            else None
        ),
        "completed_at": (
            trip.completed_at.isoformat()
            if trip.completed_at is not None
            else None
        ),
        "cancelled_at": (
            trip.cancelled_at.isoformat()
            if trip.cancelled_at is not None
            else None
        ),
        "cancellation_reason": trip.cancellation_reason,
        "notes": trip.notes,
        "invoice_id": trip.invoice_id,
    }


@trip_bp.post("")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def create_ambulance_trip():
    payload = _payload(
        AmbulanceTripRequestSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        clinic_id = _current_clinic_id()

        data = payload.model_dump()

        # Never accept clinic from client.
        data.pop("clinic_id", None)

        trip = request_trip(
            clinic_id=clinic_id,
            **data,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 201

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.get("")
@role_required(*TRIP_VIEW_ROLES)
@active_staff_required
def get_ambulance_trips():
    try:
        clinic_id = _current_clinic_id()

        status_value = request.args.get("status")
        status = None

        if status_value is not None:
            status_value = status_value.strip()

            if not status_value:
                raise ValidationError(
                    "Trip status cannot be empty"
                )

            try:
                status = TripStatus(status_value)
            except ValueError:
                raise ValidationError(
                    f"Invalid trip status: "
                    f"{status_value}"
                )

        page, per_page = _pagination_params()

        pagination = list_trips(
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
                        _trip_data(trip)
                        for trip in pagination.items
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


@trip_bp.get("/<int:trip_id>")
@role_required(*TRIP_VIEW_ROLES)
@active_staff_required
def get_ambulance_trip(
    trip_id: int,
):
    try:
        trip = get_trip(
            trip_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.post("/<int:trip_id>/dispatch")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def dispatch_ambulance_trip(
    trip_id: int,
):
    payload = _payload(
        AmbulanceTripDispatchSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        trip = dispatch_trip(
            trip_id=trip_id,
            **payload.model_dump(),
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.patch("/<int:trip_id>/status")
@role_required(*TRIP_CREW_ROLES)
@active_staff_required
def update_ambulance_trip_status(
    trip_id: int,
):
    payload = _payload(
        AmbulanceTripStatusSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        trip = update_trip_status(
            trip_id=trip_id,
            new_status=payload.status,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.post("/<int:trip_id>/patient")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def link_ambulance_patient(
    trip_id: int,
):
    payload = _payload(
        AmbulanceTripPatientSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        trip = link_patient(
            trip_id=trip_id,
            patient_id=payload.patient_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.post("/<int:trip_id>/complete")
@role_required(*TRIP_CREW_ROLES)
@active_staff_required
def complete_ambulance_trip(
    trip_id: int,
):
    try:
        trip = complete_trip(
            trip_id,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.get("/<int:trip_id>/invoice-review/<int:invoice_id>")
@role_required(Role.ADMIN)
@active_staff_required
def get_ambulance_invoice_review(trip_id: int, invoice_id: int):
    if request.query_string:
        return jsonify({"success": False, "error": "Invoice review unavailable"}), 400
    try:
        data = review_invoice_link(trip_id, invoice_id, _current_user().id)
        response = jsonify({"success": True, "data": data})
        response.headers["Cache-Control"] = "private, no-store"
        return response
    except DomainError as exc:
        response = jsonify({"success": False, "error": "Invoice review unavailable"})
        response.headers["Cache-Control"] = "private, no-store"
        return response, exc.status_code


@trip_bp.post("/<int:trip_id>/invoice")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def link_ambulance_invoice(
    trip_id: int,
):
    payload = _payload(
        AmbulanceTripInvoiceSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        if payload.review_token is None:
            # Preserve existing authorized backend consumers.
            trip = link_invoice(trip_id=trip_id, invoice_id=payload.invoice_id)
        else:
            trip = link_invoice(
                trip_id=trip_id,
                invoice_id=payload.invoice_id,
                review_token=payload.review_token,
                actor_user_id=_current_user().id,
            )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code


@trip_bp.post("/<int:trip_id>/cancel")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def cancel_ambulance_trip(
    trip_id: int,
):
    payload = _payload(
        AmbulanceTripCancelSchema,
    )

    if isinstance(payload, tuple):
        return payload

    try:
        trip = cancel_trip(
            trip_id=trip_id,
            reason=payload.reason,
        )

        return jsonify(
            {
                "success": True,
                "data": _trip_data(trip),
            }
        ), 200

    except DomainError as exc:
        return jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ), exc.status_code

# Staged trip-specific call control; actual media uses existing CHAT-G signaling.
from typing import Literal
from pydantic import BaseModel, ConfigDict, Field, StrictInt
from app.modules.ambulance.services import ambulance_call_service as calls


class CallTeamInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    er_staff_id: StrictInt | None = Field(default=None,gt=0)
    dispatcher_staff_id: StrictInt | None = Field(default=None,gt=0)
    expected_team_version: StrictInt | None = Field(default=None,gt=0)
    use_duty_roster: bool = False


class AmbulanceCallInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    target: Literal["er", "dispatcher", "driver", "paramedic"]
    request_key: str = Field(pattern=r"^[A-Za-z0-9_-]{16,64}$")


def _call_response(operation, schema, trip_id):
    try:
        calls.staged()
        body = schema.model_validate(request.get_json(silent=True))
        result = operation(_current_clinic_id(), trip_id, _current_user().id, **body.model_dump())
        response = jsonify({"success": True, "data": result})
        status = 200
    except PydanticValidationError:
        response, status = jsonify({"success": False, "error": "Invalid ambulance call input"}), 422
    except DomainError as exc:
        response, status = jsonify({"success": False, "error": str(exc)}), exc.status_code
    response.headers["Cache-Control"] = "private, no-store, max-age=0"
    return response, status


@trip_bp.post("/<int:trip_id>/call-team")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def assign_ambulance_call_team(trip_id):
    return _call_response(calls.assign_team, CallTeamInput, trip_id)


@trip_bp.post("/<int:trip_id>/calls")
@role_required(Role.DRIVER, Role.PARAMEDIC, Role.EMT, Role.DOCTOR, Role.AMBULANCE_DISPATCHER)
@active_staff_required
def start_ambulance_call(trip_id):
    return _call_response(calls.start_call, AmbulanceCallInput, trip_id)


from pydantic import StrictBool
from app.modules.ambulance.services import ambulance_verbal_order_service as verbal


class VerbalOrderInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    session_id: StrictInt = Field(gt=0)
    body: str = Field(min_length=1,max_length=2000)
    read_back_attested: StrictBool
    request_key: str = Field(pattern=r"^[A-Za-z0-9_-]{16,64}$")


class VerbalConfirmInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    expected_body_sha256: str = Field(pattern=r"^[a-f0-9]{64}$")
    acknowledge: StrictBool


@trip_bp.post("/<int:trip_id>/verbal-order")
@role_required(Role.PARAMEDIC, Role.EMT)
@active_staff_required
def record_ambulance_verbal_order(trip_id):
    return _call_response(verbal.record, VerbalOrderInput, trip_id)


@trip_bp.get("/<int:trip_id>/verbal-orders/<int:order_id>")
@role_required(Role.PARAMEDIC, Role.EMT, Role.DOCTOR)
@active_staff_required
def read_ambulance_verbal_order(trip_id, order_id):
    try:
        result = verbal.read(_current_clinic_id(),trip_id,_current_user().id,order_id)
        response,status = jsonify({"success":True,"data":result}),200
    except DomainError as exc:
        response,status = jsonify({"success":False,"error":str(exc)}),exc.status_code
    response.headers["Cache-Control"] = "private, no-store, max-age=0"
    return response,status


@trip_bp.post("/<int:trip_id>/verbal-orders/<int:order_id>/confirm")
@role_required(Role.DOCTOR)
@active_staff_required
def confirm_ambulance_verbal_order(trip_id, order_id):
    def operation(clinic_id, trip_id, user_id, **data):
        return verbal.confirm(clinic_id,trip_id,user_id,order_id,**data)
    return _call_response(operation, VerbalConfirmInput, trip_id)


class DutyCoverageInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    er_staff_id: StrictInt = Field(gt=0)
    dispatcher_staff_id: StrictInt = Field(gt=0)
    starts_at: StrictInt = Field(gt=0)
    ends_at: StrictInt = Field(gt=0)


class RequesterContactInput(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    phone: str | None = Field(pattern=r"^[+][1-9][0-9]{7,14}$")
    verified: StrictBool


@trip_bp.post("/call-duty-coverage")
@role_required(Role.ADMIN, Role.AMBULANCE_COORDINATOR)
@active_staff_required
def create_ambulance_duty_coverage():
    def operation(clinic_id, unused, user_id, **body):
        return calls.create_coverage(clinic_id,user_id,**body)
    return _call_response(operation,DutyCoverageInput,None)


def _call_get(operation,trip_id):
    try:
        result=operation(_current_clinic_id(),trip_id,_current_user().id)
        response,status=jsonify({"success":True,"data":result}),200
    except DomainError as exc:
        response,status=jsonify({"success":False,"error":str(exc)}),exc.status_code
    response.headers["Cache-Control"]="private, no-store, max-age=0"
    return response,status


@trip_bp.get("/<int:trip_id>/call-team")
@role_required(*TRIP_VIEW_ROLES,Role.DOCTOR)
@active_staff_required
def get_ambulance_call_team(trip_id):
    return _call_get(calls.team_status,trip_id)


@trip_bp.post("/<int:trip_id>/requester-contact")
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def set_ambulance_requester_contact(trip_id):
    return _call_response(calls.set_requester_contact,RequesterContactInput,trip_id)


@trip_bp.get("/<int:trip_id>/requester-contact")
@role_required(Role.DRIVER,Role.PARAMEDIC,Role.EMT)
@active_staff_required
def get_ambulance_requester_contact(trip_id):
    return _call_get(calls.requester_contact,trip_id)


# GPS responses are non-cacheable; never echo invalid coordinate payloads.
from app.modules.ambulance.services import ambulance_tracking_service as gps


def _gps_response(action, trip_id, *args):
    try:
        result = action(_current_clinic_id(), trip_id, _current_user().id, *args)
        response = jsonify({"success": True, "data": result})
    except DomainError as exc:
        response = jsonify({"success": False, "error": str(exc)})
        response.status_code = exc.status_code
    response.headers["Cache-Control"] = "no-store"
    return response


def _gps_invalid():
    response = jsonify({"success": False, "error": "Invalid tracking payload"})
    response.status_code = 422
    response.headers["Cache-Control"] = "no-store"
    return response


@trip_bp.post("/<int:trip_id>/tracking/start")
@role_required(Role.DRIVER)
@active_staff_required
def start_tracking(trip_id):
    if request.get_json(silent=True) != {}:
        return _gps_invalid()
    return _gps_response(gps.start, trip_id)


@trip_bp.post("/<int:trip_id>/tracking/point")
@role_required(Role.DRIVER)
@active_staff_required
def submit_tracking_point(trip_id):
    try:
        sample = gps.Sample.model_validate(request.get_json(silent=True))
    except PydanticValidationError:
        return _gps_invalid()
    return _gps_response(gps.update, trip_id, sample)


@trip_bp.post("/<int:trip_id>/tracking/stop")
@role_required(Role.DRIVER)
@active_staff_required
def stop_tracking(trip_id):
    import re
    body = request.get_json(silent=True)
    if not isinstance(body, dict) or set(body) != {"lease"} or not isinstance(body["lease"], str) or not re.fullmatch(r"[0-9a-f]{32}", body["lease"]):
        return _gps_invalid()
    return _gps_response(gps.stop, trip_id, body["lease"])


@trip_bp.get("/<int:trip_id>/tracking")
@role_required(*TRIP_VIEW_ROLES, Role.DOCTOR)
@active_staff_required
def read_tracking(trip_id):
    return _gps_response(gps.read, trip_id)


# Private staged mapping: never accept coordinates, provider URLs or region from a client.
from app.modules.ambulance.services import ambulance_map_service as maps


@trip_bp.get("/<int:trip_id>/map")
@role_required(*TRIP_VIEW_ROLES, Role.DOCTOR)
@active_staff_required
def ambulance_map_manifest(trip_id):
    if request.args:
        return _gps_invalid()
    return _gps_response(maps.manifest, trip_id)


@trip_bp.post("/<int:trip_id>/map/route")
@role_required(*TRIP_VIEW_ROLES, Role.DOCTOR)
@active_staff_required
def ambulance_map_route(trip_id):
    if request.args or request.get_json(silent=True) != {}:
        return _gps_invalid()
    return _gps_response(maps.route, trip_id)


@trip_bp.get("/<int:trip_id>/map/tiles/<int:z>/<int:x>/<int:y>.png")
@role_required(*TRIP_VIEW_ROLES, Role.DOCTOR)
@active_staff_required
def ambulance_map_tile(trip_id, z, x, y):
    if request.args:
        return _gps_invalid()
    try:
        raw = maps.tile(_current_clinic_id(), trip_id, _current_user().id, z, x, y)
        response = current_app.response_class(raw, mimetype="image/png")
    except DomainError as exc:
        response = jsonify({"success": False, "error": str(exc)})
        response.status_code = exc.status_code
    response.headers["Cache-Control"] = "private, no-store, max-age=0"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return response


# WIN10-AMB: bounded read-only selection, with private search terms in JSON.
@trip_bp.post('/selection-options')
@role_required(*TRIP_VIEW_ROLES)
@active_staff_required
def ambulance_selection_options():
    from flask import g
    from app.modules.ambulance.services.ambulance_selection_service import (
        SelectionRequest, selection_page,
    )

    def response(body, status):
        result = jsonify(body)
        result.headers['Cache-Control'] = 'no-store'
        return result, status

    try:
        if request.args:
            raise ValueError('Query parameters not supported')
        selection = SelectionRequest.parse(request.get_json(silent=True))
        from app.modules.ambulance.services.ambulance_service import authenticated_crew_staff
        clinic_id = _current_clinic_id()
        data = selection_page(clinic_id, g.current_user_role, selection,
                              crew_staff_id=authenticated_crew_staff(clinic_id))
        return response({'success': True, 'data': data}, 200)
    except ValueError:
        return response({'success': False, 'error': 'Invalid selection request'}, 422)
    except PermissionError:
        return response({'success': False, 'error': 'Selection access denied'}, 403)
    except DomainError as exc:
        return response({'success': False, 'error': 'Selection unavailable'}, exc.status_code)


# WIN11-B1: independent operational team. No chat or media authority.
from app.modules.ambulance.services import operational_team_service as operational_team


def _operational_team_response(operation, *args, body=False):
    try:
        if request.args:
            raise ValidationError('Query parameters not supported')
        cid, uid = _current_clinic_id(), _current_user().id
        if body:
            result = operation(cid, *args, uid, request.get_json(silent=True))
        else:
            result = operation(cid, *args, uid)
        response, status = jsonify({'success': True, 'data': result}), 200
    except DomainError as exc:
        response, status = jsonify({'success': False, 'error': str(exc)}), exc.status_code
    response.headers['Cache-Control'] = 'private, no-store, max-age=0'
    return response, status


@trip_bp.get('/<int:trip_id>/operational-team')
@role_required(*operational_team.READ_ROLES)
@active_staff_required
def read_operational_ambulance_team(trip_id):
    return _operational_team_response(operational_team.read, trip_id)


@trip_bp.post('/<int:trip_id>/operational-team')
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def assign_operational_ambulance_team(trip_id):
    return _operational_team_response(operational_team.assign, trip_id, body=True)


@trip_bp.post('/operational-duty-coverage')
@role_required(Role.ADMIN, Role.AMBULANCE_COORDINATOR)
@active_staff_required
def create_operational_ambulance_coverage():
    return _operational_team_response(operational_team.coverage, body=True)


@trip_bp.post('/operational-team-options')
@role_required(*operational_team.READ_ROLES)
@active_staff_required
def operational_ambulance_team_options():
    return _operational_team_response(operational_team.selections, body=True)

@trip_bp.post('/<int:trip_id>/operational-team/reconcile-legacy')
@role_required(*TRIP_MANAGEMENT_ROLES)
@active_staff_required
def reconcile_legacy_ambulance_team(trip_id):
    return _operational_team_response(operational_team.reconcile_legacy, trip_id, body=True)


@trip_bp.post('/<int:trip_id>/operational-milestone')
@role_required(*operational_team.READ_ROLES)
@active_staff_required
def confirm_operational_ambulance_milestone(trip_id):
    return _operational_team_response(operational_team.milestone, trip_id, body=True)


# ROLE-GAP01 B1-B: staged documentary streams, independent of trip transition authority.
@trip_bp.route('/<int:trip_id>/records/<string:stream>', methods=['GET', 'POST'])
@role_required(*TRIP_VIEW_ROLES, Role.DOCTOR, Role.NURSE)
@active_staff_required
def ambulance_documentary_records(trip_id, stream):
    from flask import g
    from app.modules.ambulance.services import ambulance_record_service as records
    def reply(body, status):
        response = jsonify(body)
        response.headers['Cache-Control'] = 'no-store'
        response.headers['X-Content-Type-Options'] = 'nosniff'
        return response, status
    try:
        clinic_id = _current_clinic_id()
        if request.method == 'POST':
            if request.args:
                raise ValidationError('Unexpected query parameters')
            result = records.append(clinic_id, trip_id, g.current_user_id, stream,
                                    request.get_json(silent=True))
            return reply({'success': True, 'data': result}, 201)
        if set(request.args) - {'after_revision'} or any(len(request.args.getlist(k)) != 1 for k in request.args):
            raise ValidationError('Invalid record history query')
        after = request.args.get('after_revision', '0')
        if not after.isascii() or not after.isdigit() or len(after) > 10 or int(after) > 2147483647:
            raise ValidationError('Invalid record cursor')
        return reply({'success': True, 'data': records.history(clinic_id, trip_id,
                     g.current_user_id, stream, int(after))}, 200)
    except DomainError as exc:
        return reply({'success': False, 'error': 'Ambulance record unavailable or invalid'}, exc.status_code)

# ROLE-GAP01 B1-C: clinical and driver-transfer contracts, default-off.
def _closure_reply(operation, *args):
    from flask import g
    try:
        result=operation(_current_clinic_id(),*args,g.current_user_id)
        if isinstance(result,tuple): result,status=result
        else: status=200
        response=jsonify({'success':True,'data':result})
    except DomainError as exc:
        db.session.rollback();response=jsonify({'success':False,'error':str(exc) if exc.status_code in (409,422) else 'Ambulance closure unavailable'});status=exc.status_code
    response.headers['Cache-Control']='no-store';response.headers['X-Content-Type-Options']='nosniff'
    return response,status


def _closure_cursor(name):
    if set(request.args)-{name} or any(len(request.args.getlist(k))!=1 for k in request.args): raise ValidationError('Invalid closure query')
    value=request.args.get(name,'0')
    if not value.isascii() or not value.isdigit() or len(value)>10 or int(value)>2147483647: raise ValidationError('Invalid closure cursor')
    return int(value)


@trip_bp.route('/<int:trip_id>/medication-records',methods=['GET','POST'])
@role_required(Role.DOCTOR,Role.NURSE,Role.EMT,Role.PARAMEDIC)
@active_staff_required
def ambulance_medication_records(trip_id):
    from app.modules.ambulance.services import ambulance_clinical_closure_service as clinical
    def operation(clinic,tid,uid):
        if request.method=='POST':
            if request.args: raise ValidationError('Unexpected query parameters')
            return clinical.medication_write(clinic,tid,uid,request.get_json(silent=True))
        return clinical.medication_history(clinic,tid,uid,_closure_cursor('after_revision'))
    return _closure_reply(operation,trip_id)


@trip_bp.get('/<int:trip_id>/epcr-integrity')
@role_required(Role.DOCTOR,Role.NURSE,Role.EMT,Role.PARAMEDIC)
@active_staff_required
def ambulance_epcr_integrity(trip_id):
    from app.modules.ambulance.services import ambulance_clinical_closure_service as clinical
    def operation(clinic,tid,uid):
        if request.args: raise ValidationError('Unexpected query parameters')
        return clinical.integrity_status(clinic,tid,uid)
    return _closure_reply(operation,trip_id)


@trip_bp.route('/<int:trip_id>/driver-transfer',methods=['GET','POST'])
@role_required(Role.ADMIN,Role.AMBULANCE_COORDINATOR)
@active_staff_required
def ambulance_driver_transfer(trip_id):
    from app.modules.ambulance.services import ambulance_operations_closure_service as operations
    def operation(clinic,tid,uid):
        if request.method=='POST':
            if request.args: raise ValidationError('Unexpected query parameters')
            return operations.transfer(clinic,tid,uid,request.get_json(silent=True))
        return operations.transfer_options(clinic,tid,uid,_closure_cursor('after_staff_id'))
    return _closure_reply(operation,trip_id)

@trip_bp.get('/<int:trip_id>/medication-options')
@role_required(Role.DOCTOR)
@active_staff_required
def ambulance_medication_options(trip_id):
    from app.modules.ambulance.services import ambulance_clinical_closure_service as clinical
    def operation(clinic,tid,uid):
        if set(request.args)-{'after_drug_id','q'} or any(len(request.args.getlist(k))!=1 for k in request.args): raise ValidationError('Invalid medication options query')
        value=request.args.get('after_drug_id','0')
        if not value.isascii() or not value.isdigit() or len(value)>10 or int(value)>2147483647: raise ValidationError('Invalid medication cursor')
        return clinical.medication_options(clinic,tid,uid,int(value),request.args.get('q',''))
    return _closure_reply(operation,trip_id)
