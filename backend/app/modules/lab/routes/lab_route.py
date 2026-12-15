from __future__ import annotations

from flask import Blueprint, jsonify, request
from flask_jwt_extended import get_jwt_identity
from pydantic import ValidationError as PydanticValidationError
from sqlalchemy import select

from app.extensions import db
from app.core.exceptions import DomainError, ValidationError
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.utils.decorators import (
    active_staff_required,
    emergency_aware_role_required,
    get_current_clinic_id,
    role_required,
)
from app.core.emergency_access.services.emergency_access_service import (
    assert_emergency_access,
)

from app.modules.lab.schemas.lab_schema import (
    LabEquipmentLinkSchema,
    LabOrderCancelSchema,
    LabOrderCreateSchema,
    LabOrderListQuerySchema,
    LabProcessingSchema,
    LabResultCreateSchema,
    LabSampleCollectionSchema,
    LabTestCreateSchema,
    LabTestListQuerySchema,
    LabTestUpdateSchema,
    LabVerificationSchema,
)

from app.modules.lab.services.lab_service import (
    cancel_order,
    collect_sample,
    complete_order,
    create_lab_order,
    create_lab_test,
    enter_result,
    get_lab_order,
    get_lab_test,
    link_equipment,
    list_lab_tests,
    list_orders_for_patient,
    process_sample,
    update_lab_test,
    verify_results,
)

from app.modules.staff.models.staff_model import Staff


# ============================================================================
# BLUEPRINT
# ============================================================================

lab_bp = Blueprint(
    "lab",
    __name__,
    url_prefix="/lab",
)


# ============================================================================
# ROLE GROUPS
# ============================================================================

LAB_MANAGEMENT_ROLES = (
    Role.ADMIN,
)

LAB_CLINICAL_ROLES = (
    Role.DOCTOR,
    Role.NURSE,
)

LAB_TECHNICIAN_ROLES = (
    Role.LAB_TECHNICIAN,
)

LAB_VIEW_ROLES = (
    Role.ADMIN,
    Role.DOCTOR,
    Role.NURSE,
    Role.RECEPTIONIST,
    Role.LAB_TECHNICIAN,
)


# ============================================================================
# AUTHENTICATION / TENANCY HELPERS
# ============================================================================

def _get_current_user() -> User:
    """
    Return the authenticated active user.
    """
    identity = get_jwt_identity()

    try:
        user_id = int(identity)
    except (TypeError, ValueError):
        raise ValidationError(
            "Invalid authentication identity"
        )

    user = db.session.get(
        User,
        user_id,
    )

    if user is None:
        raise ValidationError(
            "Authenticated user could not be resolved"
        )

    if not user.is_active:
        raise ValidationError(
            "User account is inactive"
        )

    return user


def _get_current_clinic_id() -> int:
    return get_current_clinic_id(required=True)


def _get_current_staff() -> Staff:
    """
    Resolve the authenticated user's Staff record.

    Actor IDs are never accepted from the client.
    """
    user = _get_current_user()

    clinic_id = getattr(
        user,
        "clinic_id",
        None,
    )

    if clinic_id is None:
        raise DomainError(
            "Authenticated user is not associated "
            "with a clinic"
        )

    statement = (
        select(Staff)
        .where(
            Staff.user_id == user.id,
            Staff.clinic_id == clinic_id,
        )
    )

    staff = (
        db.session.execute(statement)
        .scalars()
        .first()
    )

    if staff is None:
        raise DomainError(
            "Authenticated user is not associated "
            "with a staff record"
        )

    return staff


def _get_current_staff_id() -> int:
    return _get_current_staff().id


# ============================================================================
# ERROR HANDLING
# ============================================================================

def _handle_route_error(exc):
    """
    Convert application/domain errors into consistent API responses.

    Unexpected exceptions are intentionally not exposed.
    """
    if isinstance(exc, DomainError):
        return jsonify({
            "success": False,
            "error": str(exc),
        }), exc.status_code

    return jsonify({
        "success": False,
        "error": "An unexpected error occurred",
    }), 400


def _validation_error_response(
    exc: PydanticValidationError,
):
    details = []

    for error in exc.errors():
        clean_error = {
            "type": error.get("type"),
            "loc": list(error.get("loc", ())),
            "msg": error.get("msg"),
        }

        if "input" in error:
            clean_error["input"] = error["input"]

        details.append(clean_error)

    return jsonify({
        "success": False,
        "error": "Validation failed",
        "details": details,
    }), 422


# ============================================================================
# SERIALIZERS
# ============================================================================

def _serialize_lab_test(test):
    return {
        "id": test.id,
        "clinic_id": test.clinic_id,
        "loinc_code": test.loinc_code,
        "name": test.name,
        "code": test.code,
        "sample_type": (
            test.sample_type.value
            if test.sample_type
            else None
        ),
        "reference_range": test.reference_range,
        "unit": test.unit,
        "price": (
            str(test.price)
            if test.price is not None
            else None
        ),
        "critical_low": (
            str(test.critical_low)
            if test.critical_low is not None
            else None
        ),
        "critical_high": (
            str(test.critical_high)
            if test.critical_high is not None
            else None
        ),
        "is_active": test.is_active,
        "created_at": (
            test.created_at.isoformat()
            if test.created_at
            else None
        ),
        "updated_at": (
            test.updated_at.isoformat()
            if test.updated_at
            else None
        ),
    }


def _serialize_lab_order_item(item):
    return {
        "id": item.id,
        "order_id": item.order_id,
        "test_id": item.test_id,
        "test": (
            _serialize_lab_test(item.test)
            if item.test
            else None
        ),
        "result_value": item.result_value,
        "flag": (
            item.flag.value
            if item.flag
            else None
        ),
        "result_notes": item.result_notes,
        "result_file_url": item.result_file_url,
        "resulted_at": (
            item.resulted_at.isoformat()
            if item.resulted_at
            else None
        ),
    }


def _serialize_lab_order(order):
    return {
        "id": order.id,
        "clinic_id": order.clinic_id,
        "patient_id": order.patient_id,
        "consultation_id": order.consultation_id,
        "ordered_by_id": order.ordered_by_id,
        "collected_by_id": order.collected_by_id,
        "processed_by_id": order.processed_by_id,
        "verified_by_id": order.verified_by_id,
        "status": (
            order.status.value
            if order.status
            else None
        ),
        "qr_code": order.qr_code,
        "sample_collected_at": (
            order.sample_collected_at.isoformat()
            if order.sample_collected_at
            else None
        ),
        "processed_at": (
            order.processed_at.isoformat()
            if order.processed_at
            else None
        ),
        "verified_at": (
            order.verified_at.isoformat()
            if order.verified_at
            else None
        ),
        "completed_at": (
            order.completed_at.isoformat()
            if order.completed_at
            else None
        ),
        "equipment_reference_id": (
            order.equipment_reference_id
        ),
        "cancellation_reason": (
            order.cancellation_reason
        ),
        "created_at": (
            order.created_at.isoformat()
            if order.created_at
            else None
        ),
        "updated_at": (
            order.updated_at.isoformat()
            if order.updated_at
            else None
        ),
        "items": [
            _serialize_lab_order_item(item)
            for item in order.items
        ],
    }


def _serialize_administrative_lab_order(order):
    """Deliberately separate projection; no test names, QR, results or notes."""
    from datetime import timezone
    def utc_stamp(value):
        if value is None:
            return None
        value = value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)
        return value.isoformat()
    return {
        "id": order.id, "clinic_id": order.clinic_id,
        "patient_id": order.patient_id, "status": order.status.value,
        "ordered_by_id": order.ordered_by_id,
        "collected_by_id": order.collected_by_id,
        "processed_by_id": order.processed_by_id,
        "verified_by_id": order.verified_by_id,
        "created_at": utc_stamp(order.created_at),
        "sample_collected_at": utc_stamp(order.sample_collected_at),
        "processed_at": utc_stamp(order.processed_at),
        "verified_at": utc_stamp(order.verified_at),
        "completed_at": utc_stamp(order.completed_at),
        "updated_at": utc_stamp(order.updated_at),
        "administrative_only": True,
    }


def _serialize_lab_test_page(result):
    return {
        "items": [
            _serialize_lab_test(test)
            for test in result.items
        ],
        "total": result.total,
        "page": result.page,
        "per_page": result.per_page,
    }


def _serialize_lab_order_page(result):
    return {
        "items": [
            _serialize_lab_order(order)
            for order in result.items
        ],
        "total": result.total,
        "page": result.page,
        "per_page": result.per_page,
    }


# ============================================================================
# LAB TEST CATALOG
# ============================================================================

@lab_bp.post("/tests")
@role_required(*LAB_MANAGEMENT_ROLES)
@active_staff_required
def create_lab_test_route():
    try:
        data = LabTestCreateSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()

        test = create_lab_test(
            clinic_id=clinic_id,
            name=data.name,
            loinc_code=data.loinc_code,
            code=data.code,
            sample_type=data.sample_type,
            reference_range=data.reference_range,
            unit=data.unit,
            price=data.price,
            critical_low=data.critical_low,
            critical_high=data.critical_high,
            is_active=data.is_active,
        )

        return jsonify({
            "success": True,
            "message": "Lab test created successfully",
            "data": _serialize_lab_test(test),
        }), 201

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


@lab_bp.get("/tests")
@role_required(*LAB_VIEW_ROLES)
@active_staff_required
def list_lab_tests_route():
    try:
        data = LabTestListQuerySchema.model_validate(
            request.args.to_dict()
        )

        clinic_id = _get_current_clinic_id()

        result = list_lab_tests(
            clinic_id=clinic_id,
            active_only=data.active_only,
            page=data.page,
            per_page=data.per_page,
        )

        return jsonify({
            "success": True,
            "data": _serialize_lab_test_page(result),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


@lab_bp.get("/tests/<int:test_id>")
@role_required(*LAB_VIEW_ROLES)
@active_staff_required
def get_lab_test_route(test_id: int):
    try:
        clinic_id = _get_current_clinic_id()

        test = get_lab_test(
            test_id=test_id,
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "data": _serialize_lab_test(test),
        }), 200

    except Exception as exc:
        return _handle_route_error(exc)


@lab_bp.patch("/tests/<int:test_id>")
@role_required(*LAB_MANAGEMENT_ROLES)
@active_staff_required
def update_lab_test_route(test_id: int):
    try:
        data = LabTestUpdateSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()

        fields = data.model_dump(
            exclude_unset=True,
        )

        test = update_lab_test(
            test_id=test_id,
            clinic_id=clinic_id,
            **fields,
        )

        return jsonify({
            "success": True,
            "message": "Lab test updated successfully",
            "data": _serialize_lab_test(test),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# LAB ORDERS
# ============================================================================

@lab_bp.post("/orders")
@role_required(*LAB_CLINICAL_ROLES)
@active_staff_required
def create_lab_order_route():
    try:
        data = LabOrderCreateSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()
        ordered_by_id = _get_current_staff_id()

        order = create_lab_order(
            clinic_id=clinic_id,
            patient_id=data.patient_id,
            ordered_by_id=ordered_by_id,
            test_ids=data.test_ids,
            consultation_id=data.consultation_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab order created successfully",
            "data": _serialize_lab_order(order),
        }), 201

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


@lab_bp.get("/orders/<int:order_id>")
@emergency_aware_role_required(*LAB_VIEW_ROLES)
@active_staff_required
def get_lab_order_route(order_id: int):
    try:
        clinic_id = _get_current_clinic_id()

        order = get_lab_order(
            order_id=order_id,
            clinic_id=clinic_id,
        )

        emergency_access_header = request.headers.get(
            "X-Emergency-Access-ID"
        )
        if emergency_access_header is not None:
            try:
                emergency_access_id = int(
                    emergency_access_header
                )
            except (TypeError, ValueError):
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

            if emergency_access_id <= 0:
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

            if not assert_emergency_access(
                actor_id=_get_current_user().id,
                patient_id=order.patient_id,
                resource_type="lab_order",
                resource_id=order.id,
                action="read",
                emergency_access_id=emergency_access_id,
            ):
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

        administrative = _get_current_user().role is Role.ADMIN
        if administrative:
            response = jsonify({"success": True, "data": _serialize_administrative_lab_order(order)})
            response.headers["Cache-Control"] = "private, no-store, max-age=0"
            return response, 200
        return jsonify({
            "success": True,
            "data": _serialize_lab_order(order),
        }), 200

    except Exception as exc:
        return _handle_route_error(exc)


@lab_bp.get("/orders")
@emergency_aware_role_required(*LAB_VIEW_ROLES)
@active_staff_required
def list_orders_for_patient_route():
    try:
        data = LabOrderListQuerySchema.model_validate(
            request.args.to_dict()
        )

        clinic_id = _get_current_clinic_id()

        emergency_access_header = request.headers.get(
            "X-Emergency-Access-ID"
        )
        if emergency_access_header is not None:
            try:
                emergency_access_id = int(emergency_access_header)
            except (TypeError, ValueError):
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

            if emergency_access_id <= 0:
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

            if not assert_emergency_access(
                actor_id=_get_current_user().id,
                patient_id=data.patient_id,
                resource_type="lab_order_list",
                resource_id=data.patient_id,
                action="read",
                emergency_access_id=emergency_access_id,
            ):
                return jsonify({
                    "success": False,
                    "message": "Emergency access is not authorized",
                }), 403

        result = list_orders_for_patient(
            patient_id=data.patient_id,
            clinic_id=clinic_id,
            page=data.page,
            per_page=data.per_page,
        )

        if _get_current_user().role is Role.ADMIN:
            response = jsonify({"success": True, "data": {
                "items": [_serialize_administrative_lab_order(order) for order in result.items],
                "total": result.total, "page": result.page, "per_page": result.per_page,
                "administrative_only": True,
            }})
            response.headers["Cache-Control"] = "private, no-store, max-age=0"
            return response, 200
        return jsonify({
            "success": True,
            "data": _serialize_lab_order_page(result),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# SAMPLE COLLECTION
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/collect-sample"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def collect_sample_route(order_id: int):
    try:
        data = LabSampleCollectionSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()
        collected_by_id = _get_current_staff_id()

        order = collect_sample(
            order_id=order_id,
            collected_by_id=collected_by_id,
            scanned_qr_code=data.scanned_qr_code,
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab sample collected successfully",
            "data": _serialize_lab_order(order),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# EQUIPMENT
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/equipment"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def link_equipment_route(order_id: int):
    try:
        data = LabEquipmentLinkSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()

        order = link_equipment(
            order_id=order_id,
            equipment_reference_id=(
                data.equipment_reference_id
            ),
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "message": (
                "Lab order linked to equipment successfully"
            ),
            "data": _serialize_lab_order(order),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# SAMPLE PROCESSING
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/process"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def process_sample_route(order_id: int):
    try:
        data = LabProcessingSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()
        processed_by_id = _get_current_staff_id()

        order = process_sample(
            order_id=order_id,
            processed_by_id=processed_by_id,
            clinic_id=clinic_id,
            equipment_reference_id=(
                data.equipment_reference_id
            ),
        )

        return jsonify({
            "success": True,
            "message": "Lab sample processed successfully",
            "data": _serialize_lab_order(order),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# RESULT ENTRY
# ============================================================================

@lab_bp.post(
    "/order-items/<int:order_item_id>/result"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def enter_result_route(order_item_id: int):
    try:
        data = LabResultCreateSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()

        item = enter_result(
            order_item_id=order_item_id,
            result_value=data.result_value,
            flag=data.flag,
            result_notes=data.result_notes,
            result_file_url=data.result_file_url,
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab result entered successfully",
            "data": _serialize_lab_order_item(item),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# RESULT VERIFICATION
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/verify"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def verify_results_route(order_id: int):
    try:
        LabVerificationSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()
        verified_by_id = _get_current_staff_id()

        order = verify_results(
            order_id=order_id,
            verified_by_id=verified_by_id,
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab results verified successfully",
            "data": _serialize_lab_order(order),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# ORDER COMPLETION
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/complete"
)
@role_required(*LAB_TECHNICIAN_ROLES)
@active_staff_required
def complete_order_route(order_id: int):
    try:
        clinic_id = _get_current_clinic_id()

        order = complete_order(
            order_id=order_id,
            clinic_id=clinic_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab order completed successfully",
            "data": _serialize_lab_order(order),
        }), 200

    except Exception as exc:
        return _handle_route_error(exc)


# ============================================================================
# CANCELLATION
# ============================================================================

@lab_bp.post(
    "/orders/<int:order_id>/cancel"
)
@role_required(*LAB_CLINICAL_ROLES)
@active_staff_required
def cancel_order_route(order_id: int):
    try:
        data = LabOrderCancelSchema.model_validate(
            request.get_json(silent=True) or {}
        )

        clinic_id = _get_current_clinic_id()
        cancelled_by_id = _get_current_staff_id()

        order = cancel_order(
            order_id=order_id,
            reason=data.reason,
            clinic_id=clinic_id,
            cancelled_by_id=cancelled_by_id,
        )

        return jsonify({
            "success": True,
            "message": "Lab order cancelled successfully",
            "data": _serialize_lab_order(order),
        }), 200

    except PydanticValidationError as exc:
        return _validation_error_response(exc)

    except Exception as exc:
        return _handle_route_error(exc)


# Patient release is independent from the existing staff lab-order API.
def _release_response(data):
    response = jsonify({'success': True, 'data': data})
    response.headers['Cache-Control'] = 'no-store'
    return response, 200


def _release_body(key):
    body = request.get_json(silent=True)
    if not isinstance(body, dict) or set(body) != {key} or not isinstance(body[key], str):
        raise ValidationError('Invalid laboratory release request')
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return body[key]


@lab_bp.get('/orders/<int:order_id>/patient-release-preview')
@role_required(Role.DOCTOR)
@active_staff_required
def patient_release_preview_route(order_id):
    from app.modules.lab.services.lab_release_service import preview_release
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return _release_response(preview_release(order_id=order_id, clinic_id=_get_current_clinic_id(), doctor_user_id=_get_current_user().id))


@lab_bp.get('/orders/<int:order_id>/patient-release')
@role_required(Role.DOCTOR, Role.LAB_TECHNICIAN)
@active_staff_required
def patient_release_status_route(order_id):
    from app.modules.lab.services.lab_release_service import release_status
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return _release_response(release_status(order_id=order_id, clinic_id=_get_current_clinic_id(), doctor_user_id=_get_current_user().id))


@lab_bp.post('/orders/<int:order_id>/patient-release')
@role_required(Role.DOCTOR)
@active_staff_required
def patient_release_route(order_id):
    from app.modules.lab.services.lab_release_service import release_report
    return _release_response(release_report(order_id=order_id, clinic_id=_get_current_clinic_id(), doctor_user_id=_get_current_user().id, preview_sha256=_release_body('preview_sha256')))


@lab_bp.post('/orders/<int:order_id>/patient-release-withdrawal')
@role_required(Role.DOCTOR)
@active_staff_required
def patient_release_withdrawal_route(order_id):
    from app.modules.lab.services.lab_release_service import withdraw_report
    return _release_response(withdraw_report(order_id=order_id, clinic_id=_get_current_clinic_id(), doctor_user_id=_get_current_user().id, reason_code=_release_body('reason_code')))


@lab_bp.get('/me/released-results')
@role_required(Role.PATIENT)
def my_released_lab_results_route():
    from app.modules.lab.services.lab_release_service import list_released
    if set(request.args) - {'page'} or len(request.args.getlist('page')) > 1:
        raise ValidationError('Unsupported query parameters')
    page = request.args.get('page', '1')
    if not page.isascii() or not page.isdecimal() or len(page) > 5:
        raise ValidationError('Invalid page')
    return _release_response(list_released(user_id=_get_current_user().id, clinic_id=_get_current_clinic_id(), page=int(page)))


@lab_bp.get('/me/released-results/<int:order_id>')
@role_required(Role.PATIENT)
def my_released_lab_result_route(order_id):
    from app.modules.lab.services.lab_release_service import get_released
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return _release_response(get_released(user_id=_get_current_user().id, clinic_id=_get_current_clinic_id(), order_id=order_id))

@lab_bp.post('/orders/<int:order_id>/patient-release-correction')
@role_required(Role.LAB_TECHNICIAN)
@active_staff_required
def verify_lab_release_correction_route(order_id):
    from app.modules.lab.services.lab_replacement_service import verify_correction
    payload = request.get_json(silent=True)
    if request.args or not isinstance(payload, dict) or set(payload) != {'expected_version','changes','reason'}:
        raise ValidationError('Invalid laboratory correction request')
    return _release_response(verify_correction(order_id=order_id,clinic_id=_get_current_clinic_id(),tech_user_id=_get_current_user().id,expected_version=payload['expected_version'],changes=payload['changes'],reason=payload['reason']))


@lab_bp.get('/orders/<int:order_id>/patient-replacement-preview')
@role_required(Role.DOCTOR)
@active_staff_required
def lab_replacement_preview_route(order_id):
    from app.modules.lab.services.lab_replacement_service import preview_replacement
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return _release_response(preview_replacement(order_id=order_id,clinic_id=_get_current_clinic_id(),doctor_user_id=_get_current_user().id))


@lab_bp.post('/orders/<int:order_id>/patient-replacement')
@role_required(Role.DOCTOR)
@active_staff_required
def lab_replacement_publish_route(order_id):
    from app.modules.lab.services.lab_replacement_service import publish_replacement
    return _release_response(publish_replacement(order_id=order_id,clinic_id=_get_current_clinic_id(),doctor_user_id=_get_current_user().id,preview_sha256=_release_body('preview_sha256')))

@lab_bp.post('/orders/<int:order_id>/patient-replacement-rejection')
@role_required(Role.DOCTOR)
@active_staff_required
def reject_lab_replacement_route(order_id):
    from app.modules.lab.services.lab_replacement_service import reject_correction
    body = request.get_json(silent=True)
    if request.args or not isinstance(body,dict) or set(body) != {'preview_sha256','reason_code'}:
        raise ValidationError('Invalid correction rejection request')
    return _release_response(reject_correction(order_id=order_id,clinic_id=_get_current_clinic_id(),doctor_user_id=_get_current_user().id,preview_sha256=body['preview_sha256'],reason_code=body['reason_code']))


@lab_bp.get('/orders/<int:order_id>/patient-critical-release-preview')
@role_required(Role.DOCTOR)
@active_staff_required
def critical_lab_release_preview_route(order_id):
    from app.modules.lab.services.lab_release_service import preview_critical_release
    if request.args:
        raise ValidationError('Unsupported query parameters')
    return _release_response(preview_critical_release(order_id=order_id,clinic_id=_get_current_clinic_id(),doctor_user_id=_get_current_user().id))


@lab_bp.post('/orders/<int:order_id>/patient-critical-release')
@role_required(Role.DOCTOR)
@active_staff_required
def critical_lab_release_route(order_id):
    from app.modules.lab.services.lab_release_service import release_critical_report
    body = request.get_json(silent=True)
    if request.args or not isinstance(body,dict) or set(body) != {'preview_sha256','communication_confirmed','communication_method'}:
        raise ValidationError('Invalid critical release request')
    return _release_response(release_critical_report(order_id=order_id,clinic_id=_get_current_clinic_id(),doctor_user_id=_get_current_user().id,**body))


@lab_bp.get('/me/released-results/<int:order_id>/pdf')
@role_required(Role.PATIENT)
def released_lab_pdf_route(order_id):
    from flask import current_app, send_file, abort
    from io import BytesIO
    from app.modules.lab.services.lab_release_print_service import released_pdf
    from app.modules.printing.services.print_policy import PrintDenied
    if request.args or request.headers.get('Idempotency-Key') is not None or not current_app.testing or current_app.config.get('RAD6_PRINTING_ENABLED') is not True:
        abort(404)
    try:
        data, doc = released_pdf(order_id=order_id,clinic_id=_get_current_clinic_id(),user_id=_get_current_user().id)
    except PrintDenied:
        abort(404)
    response = send_file(BytesIO(data),mimetype='application/pdf',as_attachment=True,download_name=f'released-lab-{order_id}-v{doc.source_version}.pdf',max_age=0)
    response.headers['Cache-Control']='private, no-store, max-age=0'
    response.headers['X-Content-Type-Options']='nosniff'
    response.headers['X-Source-SHA256']=doc.source_digest
    response.headers['X-Clinical-Release']='patient-copy'
    return response

# SELECT01 B2: strict, bounded selection without result content or emergency grant expansion.
@lab_bp.get('/selection/tests')
@role_required(*LAB_VIEW_ROLES)
@active_staff_required
def select01_lab_catalogue():
    from app.core.utils import specialized_selection as selection
    return selection.lab_tests(_get_current_clinic_id())


@lab_bp.get('/selection/patients/<int:patient_id>/orders')
@role_required(Role.DOCTOR, Role.NURSE, Role.LAB_TECHNICIAN)
@active_staff_required
def select01_patient_lab_orders(patient_id):
    from app.core.utils import specialized_selection as selection
    return selection.lab_orders(_get_current_clinic_id(), patient_id)


@lab_bp.get('/selection/orders/<int:order_id>/items')
@role_required(Role.DOCTOR, Role.NURSE, Role.LAB_TECHNICIAN)
@active_staff_required
def select01_lab_order_items(order_id):
    from app.core.utils import specialized_selection as selection
    return selection.lab_items(_get_current_clinic_id(), order_id)

# ROLE-GAP01 B2: specimen identity and critical-result communication.
from flask import g as _rg_g
from app.modules.appointment.services import role_gap_clinical_service as _rg


def _rg_lab_response(operation,*args,write=False):
    try:
        if request.args:raise ValidationError('Unexpected query parameters')
        result=operation(_get_current_clinic_id(),_rg_g.current_user_id,*args)
        response=jsonify({'success':True,'data':result});response.headers['Cache-Control']='private, no-store, max-age=0'
        return response,201 if write else 200
    except DomainError as exc:
        db.session.rollback();response=jsonify({'success':False,'error':str(exc)});response.headers['Cache-Control']='no-store';return response,exc.status_code

@lab_bp.get('/orders/<int:order_id>/specimens')
@role_required(Role.LAB_TECHNICIAN)
@active_staff_required
def rg_specimens(order_id):
    return _rg_lab_response(_rg.specimen_list,order_id)

@lab_bp.post('/orders/<int:order_id>/specimens')
@role_required(Role.LAB_TECHNICIAN)
@active_staff_required
def rg_specimen_write(order_id):
    return _rg_lab_response(_rg.specimen_write,order_id,request.get_json(silent=True),write=True)

@lab_bp.get('/orders/<int:order_id>/critical-communication')
@role_required(Role.LAB_TECHNICIAN,Role.DOCTOR)
@active_staff_required
def rg_critical_read(order_id):
    return _rg_lab_response(_rg.critical_read,order_id)

@lab_bp.post('/orders/<int:order_id>/critical-communication')
@role_required(Role.LAB_TECHNICIAN,Role.DOCTOR)
@active_staff_required
def rg_critical_write(order_id):
    return _rg_lab_response(_rg.critical_write,order_id,request.get_json(silent=True),write=True)

@lab_bp.get('/orders/critical-communication-queue')
@role_required(Role.LAB_TECHNICIAN,Role.DOCTOR)
@active_staff_required
def rg_critical_queue():
    try:
        if set(request.args)-{'page'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Invalid pagination')
        raw=request.args.get('page','1')
        if not raw.isascii() or not raw.isdigit() or len(raw)>5 or not 1<=int(raw)<=10000:raise ValidationError('Invalid pagination')
        result=_rg.critical_queue(_get_current_clinic_id(),_rg_g.current_user_id,int(raw))
        response=jsonify({'success':True,'data':result});response.headers['Cache-Control']='private, no-store, max-age=0';return response,200
    except DomainError as exc:
        db.session.rollback();return jsonify({'success':False,'error':str(exc)}),exc.status_code
