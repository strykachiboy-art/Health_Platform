from __future__ import annotations

import os
import re

from flask import Flask, request
from sqlalchemy.engine import make_url

from app.config import config_by_name
from app.extensions import (
    celery,
    db,
    init_extensions,
)
from app.core.api import register_api_blueprint
from app.core.api.versioning import validate_api_version
from app.core.error_handlers import register_error_handlers
from app.core.logging_safety import (
    install_phi_safe_logging,
)
from app.core.observability.health_routes import (
    health_bp,
)
from app.core.observability.metrics_routes import (
    metrics_bp,
)
from app.core.observability import (
    init_celery_metrics,
    init_db_metrics,
    init_request_metrics,
)
from app.core.autoscaling.drain_state import (
    init_backend_drain,
)
from app.core.observability.request_context import (
    init_request_context,
)
from app.core.observability.tracing import (
    init_tracing,
)
from app.core.security.http_security import (
    register_security_headers,
)
from app.core.security.trusted_proxy import (
    configure_trusted_proxy,
)


_API_VERSION_PATH_PATTERN = re.compile(
    r"^/api/(?P<version>v\d+)(?:/|$)"
)


def create_app(config_name=None):
    config_name = config_name or os.environ.get(
        "FLASK_ENV",
        "development",
    )

    if config_name not in config_by_name:
        raise ValueError(
            f"Unknown configuration: {config_name}"
        )

    app = Flask(__name__)

    install_phi_safe_logging(
        app
    )

    app.config.from_object(
        config_by_name[config_name]
    )

    if config_name == "production":
        secret_key = os.environ.get(
            "SECRET_KEY"
        )

        jwt_secret_key = os.environ.get(
            "JWT_SECRET_KEY"
        )

        database_url = os.environ.get(
            "DATABASE_URL"
        )

        redis_url = os.environ.get(
            "REDIS_URL"
        )

        cors_origins = os.environ.get(
            "CORS_ALLOWED_ORIGINS"
        )
        hie_allowed_endpoint_hosts = os.environ.get(
            "HIE_ALLOWED_ENDPOINT_HOSTS",
            "",
        )

        backup_encryption_key = os.environ.get(
            "BACKUP_ENCRYPTION_KEY"
        )
        backup_encryption_key_version = os.environ.get(
            "BACKUP_ENCRYPTION_KEY_VERSION",
            "1",
        )

        if (
            not secret_key
            or not secret_key.strip()
        ):
            raise RuntimeError(
                "Production SECRET_KEY is not configured"
            )

        if (
            not jwt_secret_key
            or not jwt_secret_key.strip()
        ):
            raise RuntimeError(
                "Production JWT_SECRET_KEY is not configured"
            )

        if (
            not database_url
            or not database_url.strip()
        ):
            raise RuntimeError(
                "Production DATABASE_URL is not configured"
            )

        try:
            database_scheme = make_url(
                database_url
            ).get_backend_name()
        except Exception as exc:
            raise RuntimeError(
                "Production DATABASE_URL is invalid"
            ) from exc

        if database_scheme != "postgresql":
            raise RuntimeError(
                "Production DATABASE_URL must use PostgreSQL"
            )

        if (
            not redis_url
            or not redis_url.strip()
        ):
            raise RuntimeError(
                "Production REDIS_URL is not configured"
            )

        if (
            not cors_origins
            or not cors_origins.strip()
        ):
            raise RuntimeError(
                "Production CORS_ALLOWED_ORIGINS is not configured"
            )

        if (
            not backup_encryption_key
            or not backup_encryption_key.strip()
        ):
            raise RuntimeError(
                "Production BACKUP_ENCRYPTION_KEY is not configured"
            )

        app.config["SECRET_KEY"] = secret_key
        app.config["JWT_SECRET_KEY"] = jwt_secret_key
        app.config["SQLALCHEMY_DATABASE_URI"] = database_url
        app.config["REDIS_URL"] = redis_url
        app.config["CELERY_BROKER_URL"] = redis_url
        app.config["CELERY_RESULT_BACKEND"] = redis_url
        app.config["RATELIMIT_STORAGE_URI"] = redis_url
        app.config["CORS_ALLOWED_ORIGINS"] = cors_origins
        app.config["HIE_ALLOWED_ENDPOINT_HOSTS"] = (
            hie_allowed_endpoint_hosts
        )
        app.config["BACKUP_ENCRYPTION_KEY"] = backup_encryption_key
        app.config["BACKUP_ENCRYPTION_KEY_VERSION"] = (
            backup_encryption_key_version
        )

        with app.app_context():
            from app.core.backup.backup_encryption import (
                validate_backup_encryption_configuration,
            )

            validate_backup_encryption_configuration()

    init_extensions(app)

    # Provider registration is app-local and inert while reset MFA is disabled.
    # Activation requires a deployed schema, enrolled factors and security sign-off.
    register_super_admin_recovery_provider(app)

    register_security_headers(app)

    init_celery_metrics(celery)
    init_db_metrics(app)
    init_request_context(app)
    init_tracing(app)
    init_request_metrics(app)
    init_backend_drain(app)

    with app.app_context():
        from app import models_registry  # noqa: F401
        from app.modules.chat.realtime import chat_socket
        chat_socket.register_chat_socket_handlers()
        from app.modules.hie.providers.fhir_r4_provider import register_fhir_r4_provider
        register_fhir_r4_provider()

    register_error_handlers(app)
    register_api_version_boundary(app)
    register_blueprints(app)

    configure_trusted_proxy(app)

    return app


def register_super_admin_recovery_provider(app: Flask) -> None:
    """Bind the existing reset-factor contract to the real TOTP provider.

    Disabled in every default environment, including tests. Enabling is a
    backend deployment decision; this does not run any migration or DB read.
    """
    configured = app.config.get(
        "AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_POLICY", "disabled"
    )
    if not isinstance(configured, str):
        raise RuntimeError("Privileged recovery policy is invalid")
    policy = configured.strip().lower()
    if policy not in {"disabled", "if_enrolled", "required"}:
        raise RuntimeError("Privileged recovery policy is invalid")
    if policy == "disabled":
        return

    pepper = app.config.get("SUPER_ADMIN_MFA_RECOVERY_PEPPER")
    if not isinstance(pepper, str) or len(pepper) < 32:
        raise RuntimeError("Privileged recovery pepper is not configured")

    from app.core.auth.user.services.recovery_factor_service import (
        register_super_admin_recovery_factor_provider,
    )
    from app.core.auth.user.services.super_admin_mfa_provider import (
        DatabaseSuperAdminRecoveryFactorProvider,
    )

    register_super_admin_recovery_factor_provider(
        app, DatabaseSuperAdminRecoveryFactorProvider()
    )


def register_api_version_boundary(
    app: Flask,
) -> None:

    @app.before_request
    def validate_api_version_boundary():
        match = _API_VERSION_PATH_PATTERN.match(
            request.path
        )

        if not match:
            return None

        validate_api_version(
            match.group("version")
        )

        return None


def register_blueprints(app):
    from app.core.web_routes import web_bp

    from app.core.audit.routes.audit_route import (
        audit_bp,
    )

    from app.core.auth.user.routes.auth_routes import (
        auth_bp,
    )

    from app.core.auth.user.routes.password_security_routes import (
        password_security_bp,
    )

    from app.core.notifications.routes.notification_route import (
        notification_bp,
    )

    from app.modules.ai.routes.ai_route import (
        ai_bp,
    )

    from app.modules.ambulance.routes.ambulance_vehicle_routes import (
        vehicle_bp,
    )

    from app.modules.ambulance.routes.ambulance_trip_routes import (
        trip_bp,
    )

    from app.modules.appointment.routes.appointment_route import (
        appointment_bp,
    )

    from app.core.offline_operations.routes.disposition_route import (
        offline_operation_bp,
    )

    from app.modules.billing.routes.billing_route import (
        billing_bp,
    )

    from app.modules.clinic.routes.clinic_route import (
        clinic_bp,
    )

    from app.modules.consultation.routes.consultation_route import (
        consultation_bp,
    )

    from app.modules.department.routes.department_route import (
        department_bp,
    )

    from app.modules.hie.routes.hie_route import (
        hie_bp,
    )
    from app.modules.hie.routes.fhir_export_route import fhir_export_bp

    from app.modules.inventory.routes.inventory_route import (
        inventory_bp,
    )

    from app.modules.lab.routes.lab_route import (
        lab_bp,
    )

    from app.modules.patient.routes.patient_route import (
        patient_bp,
    )
    from app.modules.patient.problems.routes import problem_bp
    from app.modules.patient.timeline.routes import clinical_timeline_bp
    from app.modules.unified_search.routes import unified_search_bp
    from app.modules.patient.routes.patient_portal_route import patient_portal_bp
    from app.modules.patient.routes.patient_portal_services_route import patient_portal_services_bp

    from app.modules.pharmacy.routes.pharmacy_routes import (
        pharmacy_bp,
    )

    from app.modules.prescription.routes.prescription_routes import (
        prescription_bp,
    )

    from app.modules.emar.routes.emar_routes import (
        emar_bp,
    )

    from app.modules.reports.routes.reports_route import (
        reports_bp,
    )

    from app.modules.settings.routes.settings_routes import (
        settings_bp,
    )

    from app.modules.staff.routes.staff_route import (
        staff_bp,
    )

    from app.modules.staff.routes.staff_department_routes import (
        staff_department_bp,
    )

    from app.modules.ward.routes.ward_route import (
        ward_bp,
    )

    from app.modules.nursing.routes.nursing_route import (
        nursing_bp,
    )

    from app.modules.clinical_orders.routes.clinical_order_route import (
        clinical_order_bp,
    )

    from app.modules.medication_reconciliation.routes.medication_reconciliation_route import (
        medication_reconciliation_bp,
    )

    from app.core.auth.user.routes.user_device_routes import (
        user_device_bp,
    )

    from app.modules.asset_control.routes.asset_route import (
        asset_bp,
    )

    from app.modules.profile.routes.profile_route import (
        profile_bp,
    )

    from app.modules.access_control.routes.access_control_routes import (
        access_control_bp,
    )

    from app.modules.chat.routes.chat_routes import (
        chat_bp,
    )

    from app.modules.dashboard.routes.dashboard_route import (
        dashboard_bp,
    )

    from app.modules.surgery.routes.surgery_http_routes import (
        surgery_http_bp,
    )

    from app.modules.radiology.routes.ris_routes import (
        radiology_bp,
    )

    from app.modules.printing.routes.printing_routes import (
        printing_bp,
    )

    from app.core.observability.operations_routes import (
        operations_bp,
    )

    from app.core.observability.failure_dashboard_routes import (
        failure_dashboard_bp,
    )

    from app.core.emergency_access.routes.emergency_access_routes import (
        emergency_access_bp,
    )

    from app.core.clinical_safety.routes.clinical_safety_routes import (
        clinical_safety_bp,
    )

    from app.modules.feedback.routes.feedback_routes import (
        feedback_bp,
    )

    app.register_blueprint(
        web_bp
    )
    from app.modules.saas_console.routes import console_bp
    app.register_blueprint(console_bp)

    app.register_blueprint(
        health_bp
    )

    app.register_blueprint(
        metrics_bp
    )

    from app.modules.blood_bank.routes.blood_bank_routes import blood_bank_bp

    from app.modules.saas_control.routes import saas_control_bp
    from app.modules.white_glove_migration.routes import wg_e2_bp

    api_blueprints = (
        wg_e2_bp,
        saas_control_bp,
        blood_bank_bp,
        auth_bp,
        password_security_bp,
        vehicle_bp,
        trip_bp,
        hie_bp,
        fhir_export_bp,
        pharmacy_bp,
        appointment_bp,
        offline_operation_bp,
        audit_bp,
        ai_bp,
        billing_bp,
        clinic_bp,
        consultation_bp,
        department_bp,
        inventory_bp,
        lab_bp,
        patient_bp,
        problem_bp,
        clinical_timeline_bp,
        unified_search_bp,
        patient_portal_bp,
        patient_portal_services_bp,
        prescription_bp,
        emar_bp,
        reports_bp,
        staff_bp,
        staff_department_bp,
        ward_bp,
        nursing_bp,
        clinical_order_bp,
        medication_reconciliation_bp,
        notification_bp,
        settings_bp,
        user_device_bp,
        asset_bp,
        profile_bp,
        access_control_bp,
        chat_bp,
        dashboard_bp,
        surgery_http_bp,
        radiology_bp,
        printing_bp,
        operations_bp,
        failure_dashboard_bp,
        emergency_access_bp,
        clinical_safety_bp,
        feedback_bp,
    )

    for blueprint in api_blueprints:
        register_api_blueprint(
            app,
            blueprint,
        )
