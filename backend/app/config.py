from __future__ import annotations

import os
from datetime import timedelta

from dotenv import load_dotenv


load_dotenv()


basedir = os.path.abspath(
    os.path.dirname(__file__)
)


class Config:
    SECRET_KEY = os.environ.get(
        "SECRET_KEY",
        "dev-secret-change-me",
    )

    SQLALCHEMY_DATABASE_URI = os.environ.get(
        "DATABASE_URL",
        "sqlite:///"
        + os.path.join(
            basedir,
            "..",
            "clinic.db",
        ),
    )

    SQLALCHEMY_TRACK_MODIFICATIONS = False

    # Staged: enable only AFTER approved clinic-hours constraint migration.
    CLINIC_EXTENDED_OPERATING_HOURS_ENABLED = (
        os.environ.get("CLINIC_EXTENDED_OPERATING_HOURS_ENABLED", "false").lower() == "true"
    )

    # Staged commercial/support contracts; toggling is a separate release action.
    SAAS_S2B_COMMITMENT_STAGED_ENABLED = False  # Synthetic-only, never a live payment gate.
    SAAS_S3G_CONSOLE_STAGED_ENABLED = False  # Isolated web console; never production activated.
    WG_E3C_STAGED_ENABLED = False  # Synthetic-only medication history archive.
    WG_E3E_STAGED_ENABLED = False  # Synthetic-only historical invoice balance archive.
    WG_E3D_STAGED_ENABLED = False  # Synthetic-only laboratory history archive.
    WG_E3B_STAGED_ENABLED = False  # Owned synthetic historical archive only.
    WG_E3A_STAGED_ENABLED = False  # Synthetic clinical review only; no live import.
    WG_E2_STAGED_ENABLED = False  # Synthetic-only migration API; never production activation.
    SAAS_S3F_LIFECYCLE_STAGED_ENABLED = False  # Commercial export and controlled lifecycle review.
    SAAS_S3F_EXPORT_FERNET_KEY = None
    SAAS_S3F_EXPORT_LEGACY_KEYS = "{}"
    SAAS_S3E_GOVERNANCE_STAGED_ENABLED = False  # Discretionary purchase caps and customer governance.
    SAAS_S3D_MANAGEMENT_STAGED_ENABLED = False  # Staged management contracts and optional resource budgets.
    SAAS_S3C_SUCCESS_STAGED_ENABLED = False  # Synthetic, moderated product and relationship stage.
    SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED = False  # Support media and notices: synthetic stage only.
    SAAS_S3A_SUPPORT_STAGED_ENABLED = False  # Private synthetic ticket lifecycle; no production activation.
    SAAS_S2C_USAGE_STAGED_ENABLED = False  # Synthetic accounting; never live activation.
    SAAS_S2A_CATALOG_STAGED_ENABLED = False  # Separate test-only gate.
    SAAS_S1B_CONTROL_STAGED_ENABLED = (
        os.environ.get("SAAS_S1B_CONTROL_STAGED_ENABLED", "false").lower() == "true"
    )

    # Dedicated billing-only identity selector; never enables the patient directory.
    BILLING_PATIENT_SELECTION_STAGED_ENABLED = (
        os.environ.get("BILLING_PATIENT_SELECTION_STAGED_ENABLED", "false").lower() == "true"
    )

    # Staged longitudinal problem list; requires both migration histories and
    # explicit tenant-bound clinical sessions. Never enabled by deployment here.
    PATIENT_PROBLEM_LIST_ENABLED = (
        os.environ.get("PATIENT_PROBLEM_LIST_ENABLED", "false").lower() == "true"
    )

    # Staged, read-only patient journey. The route also requires TestingConfig.
    PATIENT_CLINICAL_TIMELINE_ENABLED = (
        os.environ.get("PATIENT_CLINICAL_TIMELINE_ENABLED", "false").lower() == "true"
    )

    # Staged search requires testing mode and an explicit enable flag.
    UNIFIED_CLINICAL_SEARCH_ENABLED = (
        os.environ.get("UNIFIED_CLINICAL_SEARCH_ENABLED", "false").lower() == "true"
    )

    # Patient result release is a separate, disabled-by-default feature.
    PATIENT_LAB_RELEASE_ENABLED = (
        os.environ.get("PATIENT_LAB_RELEASE_ENABLED", "false").lower() == "true"
    )

    # Separate staged booking enforcement; never enabled by the display flag alone.
    CLINIC_BOOKING_HOURS_ENFORCEMENT_ENABLED = (
        os.environ.get("CLINIC_BOOKING_HOURS_ENFORCEMENT_ENABLED", "false").lower() == "true"
    )

    JWT_SECRET_KEY = os.environ.get(
        "JWT_SECRET_KEY",
        "dev-jwt-secret-change-me",
    )

    JWT_ACCESS_TOKEN_EXPIRES = timedelta(
        hours=1
    )

    JWT_REFRESH_TOKEN_EXPIRES = timedelta(
        days=30
    )

    GOOGLE_CLIENT_ID = os.environ.get(
        "GOOGLE_CLIENT_ID"
    )

    GOOGLE_CLIENT_SECRET = os.environ.get(
        "GOOGLE_CLIENT_SECRET"
    )

    GOOGLE_WINDOWS_CLIENT_ID = os.environ.get("GOOGLE_WINDOWS_CLIENT_ID", "")
    GOOGLE_WINDOWS_CLIENT_SECRET = os.environ.get("GOOGLE_WINDOWS_CLIENT_SECRET", "")

    GOOGLE_REDIRECT_URI = os.environ.get(
        "GOOGLE_REDIRECT_URI",
        "http://localhost:5000/api/v1/auth/google/callback",
    )

    # ------------------------------------------------------------------
    # Redis
    # ------------------------------------------------------------------

    REDIS_URL = os.environ.get(
        "REDIS_URL",
        "redis://localhost:6379/0",
    )

    CELERY_BROKER_URL = REDIS_URL

    CELERY_RESULT_BACKEND = REDIS_URL

    # ------------------------------------------------------------------
    # Distributed Circuit Breaker
    # ------------------------------------------------------------------

    CIRCUIT_BREAKER_ENABLED = os.environ.get(
        "CIRCUIT_BREAKER_ENABLED",
        "true",
    )

    CIRCUIT_BREAKER_FAILURE_THRESHOLD = int(
        os.environ.get(
            "CIRCUIT_BREAKER_FAILURE_THRESHOLD",
            "5",
        )
    )

    CIRCUIT_BREAKER_OPEN_SECONDS = float(
        os.environ.get(
            "CIRCUIT_BREAKER_OPEN_SECONDS",
            "30",
        )
    )

    # Keep the recovery lease longer than normal outbound provider
    # timeouts so a still-running HALF_OPEN probe is not overlapped.
    CIRCUIT_BREAKER_PROBE_LEASE_SECONDS = float(
        os.environ.get(
            "CIRCUIT_BREAKER_PROBE_LEASE_SECONDS",
            "60",
        )
    )

    CIRCUIT_BREAKER_STATE_TTL_SECONDS = int(
        os.environ.get(
            "CIRCUIT_BREAKER_STATE_TTL_SECONDS",
            "3600",
        )
    )

    # ------------------------------------------------------------------
    # Prometheus-compatible metrics export
    # ------------------------------------------------------------------

    OBSERVABILITY_METRICS_TOKEN = os.environ.get(
        "OBSERVABILITY_METRICS_TOKEN"
    )

    # ------------------------------------------------------------------
    # Upload / Storage
    # ------------------------------------------------------------------

    MAX_CONTENT_LENGTH = (
        16 * 1024 * 1024
    )

    UPLOAD_FOLDER = os.environ.get(
        "UPLOAD_FOLDER",
        "uploads",
    )

    STORAGE_ROOT = os.environ.get(
        "STORAGE_ROOT"
    )

    STORAGE_PUBLIC_BASE_URL = os.environ.get(
        "STORAGE_PUBLIC_BASE_URL"
    )

    MAX_PROFILE_IMAGE_SIZE_BYTES = (
        5 * 1024 * 1024
    )

    # ------------------------------------------------------------------
    # Backup & Disaster Recovery
    # ------------------------------------------------------------------

    BACKUP_ROOT = os.environ.get(
        "BACKUP_ROOT"
    )

    BACKUP_RETENTION_DAYS = int(
        os.environ.get(
            "BACKUP_RETENTION_DAYS",
            "30",
        )
    )

    BACKUP_MIN_RECOVERY_POINTS = int(
        os.environ.get(
            "BACKUP_MIN_RECOVERY_POINTS",
            "1",
        )
    )

    BACKUP_ENCRYPTION_KEY = os.environ.get(
        "BACKUP_ENCRYPTION_KEY"
    )

    BACKUP_ENCRYPTION_KEY_VERSION = os.environ.get(
        "BACKUP_ENCRYPTION_KEY_VERSION",
        "1",
    )

    # ------------------------------------------------------------------
    # Flask-Limiter
    # ------------------------------------------------------------------

    RATELIMIT_STORAGE_URI = REDIS_URL

    RATELIMIT_HEADERS_ENABLED = True
    # Configurable per-IP ceiling for the public payment-provider webhook.
    # Tune against observed provider delivery bursts before deployment.
    PAYMENT_WEBHOOK_RATE_LIMIT = os.environ.get(
        "PAYMENT_WEBHOOK_RATE_LIMIT",
        "300 per minute",
    )

    # ------------------------------------------------------------------
    # HTTP Security
    # ------------------------------------------------------------------

    CORS_ALLOWED_ORIGINS = os.environ.get(
        "CORS_ALLOWED_ORIGINS",
        "*",
    )

    SECURITY_HEADERS_ENABLED = True

    SECURITY_HSTS_ENABLED = False

    TRUSTED_PROXY_HOPS = 0

    # ------------------------------------------------------------------
    # Authentication Abuse Protection
    # ------------------------------------------------------------------

    AUTH_REGISTER_RATE_LIMIT = (
        "10 per minute"
    )

    AUTH_LOGIN_RATE_LIMIT = (
        "5 per minute"
    )

    # Privileged login MFA is deliberately disabled until the schema is
    # deployed, real enrollments exist, and operational recovery is approved.
    # Only backend deployment configuration can enable this policy.
    AUTH_SUPER_ADMIN_LOGIN_MFA_POLICY = os.environ.get(
        "AUTH_SUPER_ADMIN_LOGIN_MFA_POLICY", "disabled"
    )
    AUTH_SUPER_ADMIN_LOGIN_MFA_CHALLENGE_TTL_SECONDS = 300
    # Staged enrollment needs explicit deployment approval and schema readiness.
    AUTH_SUPER_ADMIN_MFA_ENROLLMENT_ENABLED = (
        os.environ.get("AUTH_SUPER_ADMIN_MFA_ENROLLMENT_ENABLED", "false").lower()
        == "true"
    )
    AUTH_SUPER_ADMIN_LOGIN_MFA_COMPLETE_RATE_LIMIT = "5 per minute"

    AUTH_GOOGLE_RATE_LIMIT = (
        "10 per minute"
    )

    AUTH_REFRESH_RATE_LIMIT = (
        "20 per minute"
    )

    AUTH_LOGOUT_RATE_LIMIT = (
        "20 per minute"
    )

    AUTH_CHANGE_PASSWORD_RATE_LIMIT = os.environ.get(
        "AUTH_CHANGE_PASSWORD_RATE_LIMIT",
        "5 per minute",
    )

    AUTH_PASSWORD_RESET_REQUEST_RATE_LIMIT = os.environ.get(
        "AUTH_PASSWORD_RESET_REQUEST_RATE_LIMIT",
        "5 per minute",
    )

    AUTH_PASSWORD_RESET_CONFIRM_RATE_LIMIT = os.environ.get(
        "AUTH_PASSWORD_RESET_CONFIRM_RATE_LIMIT",
        "10 per minute",
    )

    AUTH_PASSWORD_CHANGE_FAILURE_WINDOW_SECONDS = int(
        os.environ.get(
            "AUTH_PASSWORD_CHANGE_FAILURE_WINDOW_SECONDS",
            "900",
        )
    )

    AUTH_PASSWORD_CHANGE_MAX_FAILURES = int(
        os.environ.get(
            "AUTH_PASSWORD_CHANGE_MAX_FAILURES",
            "5",
        )
    )

    AUTH_PASSWORD_RESET_TOKEN_TTL_SECONDS = int(
        os.environ.get(
            "AUTH_PASSWORD_RESET_TOKEN_TTL_SECONDS",
            "900",
        )
    )

    AUTH_PASSWORD_RESET_REQUEST_COOLDOWN_SECONDS = int(
        os.environ.get(
            "AUTH_PASSWORD_RESET_REQUEST_COOLDOWN_SECONDS",
            "60",
        )
    )

    AUTH_PASSWORD_RESET_REQUEST_MAX_PER_HOUR = int(
        os.environ.get(
            "AUTH_PASSWORD_RESET_REQUEST_MAX_PER_HOUR",
            "3",
        )
    )

    AUTH_PASSWORD_RESET_REQUEST_MAX_PER_DAY = int(
        os.environ.get(
            "AUTH_PASSWORD_RESET_REQUEST_MAX_PER_DAY",
            "8",
        )
    )

    AUTH_PASSWORD_RESET_CLAIM_TTL_SECONDS = int(
        os.environ.get(
            "AUTH_PASSWORD_RESET_CLAIM_TTL_SECONDS",
            "60",
        )
    )

    AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_POLICY = os.environ.get(
        "AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_POLICY",
        "disabled",
    )

    # Deliberately no default, derivation, or fallback to the JWT/Flask key.
    # Required by the actual provider only when operator-enabled.
    SUPER_ADMIN_MFA_RECOVERY_PEPPER = os.environ.get(
        "SUPER_ADMIN_MFA_RECOVERY_PEPPER"
    )

    AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_MAX_FAILURES = int(
        os.environ.get(
            "AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_MAX_FAILURES",
            "5",
        )
    )

    PASSWORD_RESET_PUBLIC_URL = os.environ.get(
        "PASSWORD_RESET_PUBLIC_URL"
    )

    PLATFORM_EMAIL_HOST = os.environ.get(
        "PLATFORM_EMAIL_HOST"
    )
    PLATFORM_EMAIL_PORT = int(
        os.environ.get(
            "PLATFORM_EMAIL_PORT",
            "587",
        )
    )
    PLATFORM_EMAIL_USERNAME = os.environ.get(
        "PLATFORM_EMAIL_USERNAME"
    )
    PLATFORM_EMAIL_PASSWORD = os.environ.get(
        "PLATFORM_EMAIL_PASSWORD"
    )
    PLATFORM_EMAIL_FROM_EMAIL = os.environ.get(
        "PLATFORM_EMAIL_FROM_EMAIL"
    )
    PLATFORM_EMAIL_USE_TLS = os.environ.get(
        "PLATFORM_EMAIL_USE_TLS",
        "true",
    )
    PLATFORM_EMAIL_USE_SSL = os.environ.get(
        "PLATFORM_EMAIL_USE_SSL",
        "false",
    )

    # ------------------------------------------------------------------
    # AI
    # ------------------------------------------------------------------

    OPENAI_API_KEY = os.environ.get(
        "OPENAI_API_KEY"
    )

    OPENAI_MODEL = "gpt-4o-mini"
    AI_PROVIDER_TIMEOUT_SECONDS = 30

    AI_PROVIDER = "openai"

    AI_LOAD_TEST_MODE = False

    AI_LOAD_TEST_RATE_LIMIT = (
        "1000 per second"
    )

    # ------------------------------------------------------------------
    # SMTP Outbound Destination Policy
    # ------------------------------------------------------------------
    # Comma-separated exact DNS hostnames and ports; empty fails closed.
    SMTP_ALLOWED_HOSTS = os.environ.get(
        "SMTP_ALLOWED_HOSTS",
        "",
    )
    SMTP_ALLOWED_PORTS = os.environ.get(
        "SMTP_ALLOWED_PORTS",
        "",
    )

    # ------------------------------------------------------------------
    # HIE Endpoint Policy
    # ------------------------------------------------------------------
    # Comma-separated operator-approved DNS hostnames. Empty fails closed.
    # No approved partner adapter exists at this checkpoint. This hold is not
    # an environment switch. The synthetic testing profile alone can exercise
    # the preserved legacy provider contract.
    HIE_PARTNER_RELEASE_HOLD = True

    HIE_ALLOWED_ENDPOINT_HOSTS = os.environ.get(
        "HIE_ALLOWED_ENDPOINT_HOSTS",
        "",
    )

    # ------------------------------------------------------------------
    # Integration Encryption
    # ------------------------------------------------------------------

    INTEGRATION_ENCRYPTION_KEY = os.environ.get(
        "INTEGRATION_ENCRYPTION_KEY"
    )

    INTEGRATION_ENCRYPTION_KEY_VERSION = os.environ.get(
        "INTEGRATION_ENCRYPTION_KEY_VERSION",
        "1",
    )

    INTEGRATION_ENCRYPTION_LEGACY_KEYS = os.environ.get(
        "INTEGRATION_ENCRYPTION_LEGACY_KEYS",
        "{}",
    )


class DevelopmentConfig(Config):
    DEBUG = True


class ProductionConfig(Config):
    SECRET_KEY = os.environ.get(
        "SECRET_KEY"
    )

    JWT_SECRET_KEY = os.environ.get(
        "JWT_SECRET_KEY"
    )

    SQLALCHEMY_DATABASE_URI = os.environ.get(
        "DATABASE_URL"
    )

    REDIS_URL = os.environ.get(
        "REDIS_URL"
    )

    CELERY_BROKER_URL = REDIS_URL

    CELERY_RESULT_BACKEND = REDIS_URL

    CELERY_TASK_ACKS_LATE = True
    CELERY_TASK_REJECT_ON_WORKER_LOST = True
    CELERY_WORKER_PREFETCH_MULTIPLIER = 1

    RATELIMIT_STORAGE_URI = REDIS_URL

    CORS_ALLOWED_ORIGINS = os.environ.get(
        "CORS_ALLOWED_ORIGINS"
    )

    SECURITY_HEADERS_ENABLED = True

    SECURITY_HSTS_ENABLED = True

    TRUSTED_PROXY_HOPS = os.environ.get(
        "TRUSTED_PROXY_HOPS", "0"
    )

    # Provisional two-replica database budget. Recalculate before increasing
    # replicas, worker concurrency, pool size, or overflow.
    SQLALCHEMY_ENGINE_OPTIONS = {
        "pool_size": int(os.environ.get("SQLALCHEMY_POOL_SIZE", "3")),
        "max_overflow": int(os.environ.get("SQLALCHEMY_MAX_OVERFLOW", "2")),
        "pool_timeout": float(
            os.environ.get("SQLALCHEMY_POOL_TIMEOUT_SECONDS", "5")
        ),
        "pool_recycle": int(
            os.environ.get("SQLALCHEMY_POOL_RECYCLE_SECONDS", "1800")
        ),
        "pool_pre_ping": True,
    }

    DEBUG = False


class TestingConfig(Config):
    TESTING = True

    # Existing deterministic provider tests exercise the original contract.
    # New readiness tests explicitly set the hold to True. Never a production
    # activation path: the runtime hold also checks Flask's testing profile.
    HIE_PARTNER_RELEASE_HOLD = False

    # Synthetic destinations for deterministic outbound-policy tests only.
    SMTP_ALLOWED_HOSTS = ("smtp.example.com",)
    SMTP_ALLOWED_PORTS = (465, 587)

    # Synthetic hosts used by deterministic HIE tests only.
    HIE_ALLOWED_ENDPOINT_HOSTS = (
        "fhir.partnerhealth.org",
        "api.epic.com",
    )

    JWT_SECRET_KEY = os.environ.get(
        "TEST_JWT_SECRET_KEY",
        "clinic-system-pro-test-jwt-secret-2026",
    )

    # ------------------------------------------------------------------
    # Isolated Test Database
    # ------------------------------------------------------------------

    SQLALCHEMY_DATABASE_URI = (
        "sqlite:///:memory:"
    )

    # ------------------------------------------------------------------
    # Isolated Test Redis
    # ------------------------------------------------------------------

    REDIS_URL = os.environ.get(
        "TEST_REDIS_URL",
        "redis://localhost:6379/15",
    )

    CELERY_BROKER_URL = REDIS_URL

    CELERY_RESULT_BACKEND = REDIS_URL

    RATELIMIT_STORAGE_URI = REDIS_URL

    RATELIMIT_ENABLED = False

    AUTH_SUPER_ADMIN_PASSWORD_RESET_MFA_POLICY = (
        "disabled"
    )
    AUTH_SUPER_ADMIN_LOGIN_MFA_POLICY = "disabled"

    PASSWORD_RESET_PUBLIC_URL = (
        "https://app.example.com/reset-password"
    )

    PLATFORM_EMAIL_HOST = (
        "smtp.example.com"
    )
    PLATFORM_EMAIL_PORT = 587
    PLATFORM_EMAIL_USERNAME = (
        "security@example.com"
    )
    PLATFORM_EMAIL_PASSWORD = (
        "test-password"
    )
    PLATFORM_EMAIL_FROM_EMAIL = (
        "security@example.com"
    )
    PLATFORM_EMAIL_USE_TLS = True
    PLATFORM_EMAIL_USE_SSL = False

    # ------------------------------------------------------------------
    # Test Encryption Key
    # ------------------------------------------------------------------

    INTEGRATION_ENCRYPTION_KEY = (
        "YOUR_VALID_FERNET_TEST_KEY_HERE"
    )

    MAX_PROFILE_IMAGE_SIZE_BYTES = (
        5 * 1024 * 1024
    )


config_by_name = {
    "development": DevelopmentConfig,
    "production": ProductionConfig,
    "testing": TestingConfig,
}
