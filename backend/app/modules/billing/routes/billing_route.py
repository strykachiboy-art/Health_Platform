from flask import Blueprint, current_app, g, jsonify, request
from flask_jwt_extended import get_jwt_identity
from pydantic import ValidationError as PydanticValidationError

from app.extensions import db, limiter

from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.exceptions import (
    DomainError,
    ValidationError,
)
from app.core.utils.decorators import active_staff_required, get_current_clinic_id, role_required

from app.modules.billing.schemas.billing_schema import (
    CreateInvoiceRequest,
    InitializePaymentRequest,
    InvoiceResponse,
    OutstandingInvoiceQuery,
    OutstandingInvoiceResponse,
    PaymentResponse,
    RecordPaymentRequest,
)

from app.modules.billing.services.billing_service import (
    create_invoice,
    get_outstanding_invoices,
    mark_overdue_invoices,
    record_payment,
)
from app.modules.billing.services.payment_orchestration_service import (
    orchestrate_payment,
)

from app.modules.billing.services.payment_webhook_service import (
    process_payment_webhook,
)


billing_bp = Blueprint(
    "billing",
    __name__,
    url_prefix="/billing",
)


# ============================================================================
# Authentication / Clinic Helpers
# ============================================================================


def _current_user():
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


def _current_clinic_id():
    return get_current_clinic_id(required=True)


# ============================================================================
# Validation Helpers
# ============================================================================


def _sanitize_pydantic_errors(errors):
    sanitized = []

    for error in errors:
        item = dict(error)

        if (
            "ctx" in item
            and isinstance(item["ctx"], dict)
        ):
            item["ctx"] = {
                key: str(value)
                for key, value in item["ctx"].items()
            }

        sanitized.append(item)

    return sanitized


def _payload(schema):
    raw = request.get_json(
        silent=True
    )

    if raw is None:
        raw = {}

    if not isinstance(raw, dict):
        return (
            None,
            (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Request body must be "
                            "a JSON object"
                        ),
                    }
                ),
                422,
            ),
        )

    try:
        payload = schema.model_validate(
            raw
        )

        return payload, None

    except PydanticValidationError:
        return (
            None,
            (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Invalid request payload"
                        ),
                    }
                ),
                422,
            ),
        )


def _query_payload(schema):
    data = request.args.to_dict()

    try:
        if "page" in data:
            data["page"] = int(
                data["page"]
            )

        if "per_page" in data:
            data["per_page"] = int(
                data["per_page"]
            )

    except (TypeError, ValueError):
        return (
            None,
            (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Invalid query parameters"
                        ),
                    }
                ),
                422,
            ),
        )

    try:
        payload = schema.model_validate(
            data
        )

        return payload, None

    except PydanticValidationError:
        return (
            None,
            (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Invalid query parameters"
                        ),
                    }
                ),
                422,
            ),
        )


def _serialize_response(
    schema,
    value,
):
    return (
        schema.model_validate(
            value
        ).model_dump(
            mode="json"
        )
    )


def _serialize_page(
    page,
    schema,
):
    return {
        "items": [
            _serialize_response(
                schema,
                item,
            )
            for item in page.items
        ],
        "page": page.page,
        "per_page": page.per_page,
        "total": page.total,
        "pages": page.pages,
        "has_next": page.has_next,
        "has_prev": page.has_prev,
    }


def _domain_error_response(exc):
    return (
        jsonify(
            {
                "success": False,
                "error": str(exc),
            }
        ),
        exc.status_code,
    )


def _read_idempotency_key():
    raw = request.headers.get(
        "Idempotency-Key"
    )

    if raw is None:
        return None, None

    key = raw.strip()

    if not key:
        return (
            None,
            (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Idempotency-Key cannot be blank"
                        ),
                    }
                ),
                400,
            ),
        )

    return key, None


# ============================================================================
# Invoice Creation
# ============================================================================


@billing_bp.route(
    "/invoices",
    methods=["POST"],
)
@role_required(Role.ACCOUNTANT)
def create_invoice_route():
    payload, error = _payload(
        CreateInvoiceRequest
    )

    if error:
        return error

    try:
        clinic_id = _current_clinic_id()

        idempotency_key, idempotency_error = (
            _read_idempotency_key()
        )

        if idempotency_error:
            return idempotency_error

        if idempotency_key is None:
            invoice = create_invoice(
                clinic_id=clinic_id,
                patient_id=payload.patient_id,
                actor_user_id=_current_user().id,
                currency=payload.currency,
                appointment_id=payload.appointment_id,
                due_date=payload.due_date,
                is_insurance_claim=(
                    payload.is_insurance_claim
                ),
                insurance_provider=(
                    payload.insurance_provider
                ),
                items=[
                    item.model_dump()
                    for item in payload.items
                ],
            )

        else:
            current_user = _current_user()

            invoice = create_invoice(
                clinic_id=clinic_id,
                patient_id=payload.patient_id,
                actor_user_id=current_user.id,
                currency=payload.currency,
                appointment_id=payload.appointment_id,
                due_date=payload.due_date,
                is_insurance_claim=(
                    payload.is_insurance_claim
                ),
                insurance_provider=(
                    payload.insurance_provider
                ),
                items=[
                    item.model_dump()
                    for item in payload.items
                ],
                idempotency_key=idempotency_key,
                idempotency_user_id=current_user.id,
            )

        return (
            jsonify(
                {
                    "success": True,
                    "data": _serialize_response(
                        InvoiceResponse,
                        invoice,
                    ),
                }
            ),
            201,
        )

    except DomainError as exc:
        return _domain_error_response(exc)


# ============================================================================
# Outstanding Invoices
# ============================================================================


@billing_bp.route(
    "/invoices/outstanding",
    methods=["GET"],
)
@role_required(Role.ACCOUNTANT)
def get_outstanding_invoices_route():
    payload, error = _query_payload(
        OutstandingInvoiceQuery
    )

    if error:
        return error

    try:
        clinic_id = _current_clinic_id()

        invoices = get_outstanding_invoices(
            clinic_id=clinic_id,
            page=payload.page,
            per_page=payload.per_page,
            **({"exact_id": payload.exact_id} if payload.exact_id is not None else {}),
        )

        return (
            jsonify(
                {
                    "success": True,
                    "data": _serialize_page(
                        invoices,
                        OutstandingInvoiceResponse,
                    ),
                }
            ),
            200,
        )

    except DomainError as exc:
        return _domain_error_response(exc)


# ============================================================================
# Payment Orchestration
# ============================================================================


@billing_bp.route(
    "/payments/initialize",
    methods=["POST"],
)
@role_required(Role.ACCOUNTANT)
def initialize_payment_route():
    payload, error = _payload(
        InitializePaymentRequest
    )

    if error:
        return error

    try:
        clinic_id = _current_clinic_id()

        idempotency_key, idempotency_error = (
            _read_idempotency_key()
        )

        if idempotency_error:
            return idempotency_error

        if idempotency_key is None:
            return (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            "Idempotency-Key is required "
                            "for gateway payment "
                            "orchestration"
                        ),
                    }
                ),
                400,
            )

        current_user = _current_user()

        result = orchestrate_payment(
            clinic_id=clinic_id,
            invoice_id=payload.invoice_id,
            amount=payload.amount,
            method=payload.method,
            gateway=payload.gateway,
            currency=payload.currency,
            reference=payload.reference,
            idempotency_key=idempotency_key,
            idempotency_user_id=current_user.id,
            actor_user_id=current_user.id,
        )

        payment = result["payment"]
        outcome = result["outcome"]

        data = {
            "payment": _serialize_response(
                PaymentResponse,
                payment,
            ),
            "outcome": outcome,
        }

        if outcome == "failed":
            return (
                jsonify(
                    {
                        "success": False,
                        "error": (
                            payment.failure_reason
                            or "Payment failed"
                        ),
                        "data": data,
                    }
                ),
                422,
            )

        if outcome == "pending":
            return (
                jsonify(
                    {
                        "success": True,
                        "data": data,
                    }
                ),
                202,
            )

        return (
            jsonify(
                {
                    "success": True,
                    "data": data,
                }
            ),
            201,
        )

    except DomainError as exc:
        return _domain_error_response(exc)


# ============================================================================
# ============================================================================
# Payment Provider Webhooks
# ============================================================================


@billing_bp.route(
    "/webhooks/<int:clinic_id>/<gateway>",
    methods=["POST"],
)
@limiter.limit(
    lambda: current_app.config.get(
        "PAYMENT_WEBHOOK_RATE_LIMIT",
        "300 per minute",
    )
)
def payment_webhook_route(
    clinic_id,
    gateway,
):
    payload = request.get_data(
        cache=True,
    )

    try:
        result = process_payment_webhook(
            clinic_id=clinic_id,
            gateway=gateway,
            payload=payload,
            headers=dict(request.headers),
        )

        return (
            jsonify(
                {
                    "success": True,
                    "data": result,
                }
            ),
            200,
        )

    except DomainError as exc:
        return _domain_error_response(exc)

# Payment Recording
# ============================================================================


@billing_bp.route(
    "/payments",
    methods=["POST"],
)
@role_required(Role.ACCOUNTANT)
def record_payment_route():
    payload, error = _payload(
        RecordPaymentRequest
    )

    if error:
        return error

    try:
        clinic_id = _current_clinic_id()

        idempotency_key, idempotency_error = (
            _read_idempotency_key()
        )

        if idempotency_error:
            return idempotency_error

        if idempotency_key is None:
            payment = record_payment(
                clinic_id=clinic_id,
                invoice_id=payload.invoice_id,
                amount=payload.amount,
                method=payload.method,
                gateway=payload.gateway,
                reference=payload.reference,
                gateway_transaction_id=(
                    payload.gateway_transaction_id
                ),
            )

        else:
            current_user = _current_user()

            payment = record_payment(
                clinic_id=clinic_id,
                invoice_id=payload.invoice_id,
                amount=payload.amount,
                method=payload.method,
                gateway=payload.gateway,
                reference=payload.reference,
                gateway_transaction_id=(
                    payload.gateway_transaction_id
                ),
                idempotency_key=idempotency_key,
                idempotency_user_id=current_user.id,
            )

        return (
            jsonify(
                {
                    "success": True,
                    "data": _serialize_response(
                        PaymentResponse,
                        payment,
                    ),
                }
            ),
            201,
        )

    except DomainError as exc:
        return _domain_error_response(exc)


# ============================================================================
# Mark Overdue Invoices
# ============================================================================


@billing_bp.route(
    "/invoices/mark-overdue",
    methods=["POST"],
)
@role_required(Role.ACCOUNTANT)
def mark_overdue_invoices_route():
    try:
        clinic_id = _current_clinic_id()

        updated_count = mark_overdue_invoices(
            clinic_id=clinic_id
        )

        return (
            jsonify(
                {
                    "success": True,
                    "data": {
                        "updated_count": updated_count,
                    },
                }
            ),
            200,
        )

    except DomainError as exc:
        return _domain_error_response(exc)

# SELECT01 B3: Accountant billing authority; no payment initiation here.

@billing_bp.get('/selection/patients')
@role_required(Role.ACCOUNTANT)
@active_staff_required
@limiter.limit("60 per minute")
def billing_patient_selection():
    # A staged selector is not a patient-directory or invoice-write grant.
    if current_app.config.get("BILLING_PATIENT_SELECTION_STAGED_ENABLED") is not True:
        return jsonify(success=False, error="Billing patient selection unavailable"), 404
    try:
        from app.core.utils import administrative_selection as selection
        return selection.billing_patients(_current_clinic_id())
    except DomainError as exc:
        return _domain_error_response(exc)


@billing_bp.get('/selection/invoices')
@role_required(Role.ACCOUNTANT)
def b3_billing_invoices():
    from app.core.utils import administrative_selection as b3_selection
    return b3_selection.invoices(_current_clinic_id())

@billing_bp.get('/selection/invoices/<int:invoice_id>/payments')
@role_required(Role.ACCOUNTANT)
def b3_billing_payments(invoice_id):
    from app.core.utils import administrative_selection as b3_selection
    return b3_selection.payments(_current_clinic_id(), invoice_id)


@billing_bp.post('/invoices/<int:invoice_id>/void-unpaid')
@role_required(Role.ACCOUNTANT)
def void_unpaid_invoice_route(invoice_id):
    from app.modules.printing.services.document_closure import void_unpaid
    from app.modules.printing.services.print_policy import PrintDenied
    from flask import abort
    try:
        if request.query_string or request.headers.get('Idempotency-Key') is not None or request.content_length is None or request.content_length>256 or not request.is_json or request.get_json(silent=True)!={'reason_code':'unpaid_invoice_void'}:
            raise PrintDenied('Invoice void unavailable')
        user=_current_user();clinic_id=_current_clinic_id()
        data=void_unpaid(clinic_id,invoice_id,user.id)
        db.session.commit()
        response=jsonify({'success':True,'data':data});response.headers['Cache-Control']='private, no-store'
        return response
    except PrintDenied:
        db.session.rollback();abort(404)
    except DomainError as exc:
        db.session.rollback();return _domain_error_response(exc)
    except Exception:
        db.session.rollback();raise

# ROLE-GAP01 B3 recorded adjustments; no gateway payout initiation.
from app.modules.inventory.services import role_gap_business_common as _rg3c
from app.modules.billing.services import role_gap_finance_service as _rg3f

@billing_bp.get('/payment-adjustments')
@role_required(Role.ACCOUNTANT)
@active_staff_required
def rg3_adjustments():return _rg3c.reply(lambda c,u:_rg3f.adjustment_list(c,u,_rg3c.page()))

@billing_bp.post('/payments/<int:payment_id>/adjustments')
@role_required(Role.ACCOUNTANT)
@active_staff_required
def rg3_adjustment_create(payment_id):return _rg3c.reply(_rg3f.adjustment_create,payment_id,request.get_json(silent=True),created=True,write=True)

@billing_bp.post('/payment-adjustments/<int:adjustment_id>/decision')
@role_required(Role.ACCOUNTANT)
@active_staff_required
def rg3_adjustment_decide(adjustment_id):return _rg3c.reply(_rg3f.adjustment_action,adjustment_id,request.get_json(silent=True),write=True)

@billing_bp.get('/invoices/<int:invoice_id>/reconciliation')
@role_required(Role.ACCOUNTANT)
@active_staff_required
def rg3_invoice_reconciliation(invoice_id):return _rg3c.reply(_rg3f.invoice_reconciliation,invoice_id)

@billing_bp.get('/reconciliation')
@role_required(Role.ACCOUNTANT)
@active_staff_required
def rg3_period_reconciliation():
    def run(c,u):
        if set(request.args)!= {'start','end'} or any(len(request.args.getlist(k))!=1 for k in request.args):_rg3c.invalid()
        return _rg3f.period_reconciliation(c,u,request.args['start'],request.args['end'])
    return _rg3c.reply(run)
