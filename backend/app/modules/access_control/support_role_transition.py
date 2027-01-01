"""Explicit, audited OTHER -> SUPPORT_STAFF transition. No inherited grants."""
from datetime import datetime, timezone
import sqlalchemy as sa
from flask import current_app, has_request_context, request
from app.core.exceptions import DomainError, ValidationError

class TransitionDenied(DomainError):
    status_code = 403


def register_conversion_table(metadata):
    return sa.Table('support_role_conversions', metadata,
        sa.Column('user_id', sa.Integer, sa.ForeignKey('users.id'), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('actor_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False),
        sa.Column('previous_version', sa.Integer, nullable=False),
        sa.Column('converted_version', sa.Integer, nullable=False),
        sa.Column('reason', sa.String(1000), nullable=False),
        sa.Column('created_at', sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint('user_id <> actor_id', name='ck_src_no_self'),
        sa.CheckConstraint('previous_version >= 0 AND converted_version = previous_version + 1', name='ck_src_version'),
        sa.CheckConstraint('length(trim(reason)) BETWEEN 1 AND 1000', name='ck_src_reason'))

# Deny unknown HTTP, websocket and background authentication consumers. No
# legacy role permissions inherited. Auth refresh/logout are identity lifecycle.
SUPPORT_ENDPOINTS = frozenset({
    ('GET','access_control.support_workspace_route'),
    ('GET','access_control.support_record_route'),
    ('POST','auth.refresh'), ('POST','auth.logout'),
    ('GET','access_control.support_own_profile_route'),
    ('GET','access_control.support_own_notifications_route'),
    ('GET','access_control.support_own_devices_route'),
    ('POST','access_control.support_deactivate_device_route'),
})


def permitted_endpoint(method, endpoint):
    return (method, endpoint) in SUPPORT_ENDPOINTS


def support_session_allowed(user):
    from app.extensions import db
    if not has_request_context() or request.headers.get('X-Emergency-Access-ID') is not None:
        return False
    # Separate provider-only SaaS endpoints, no implicit tenant/staff grant.
    # Existing JWT validation, revocation and service scope remain mandatory.
    saas_enabled = current_app.testing and current_app.config.get('SAAS_S1B_CONTROL_STAGED_ENABLED') is True
    endpoint = (request.method, request.endpoint)
    if saas_enabled and endpoint in {
        ('GET','saas_control.provider_list'), ('GET','saas_control.provider_detail'),
        ('GET','saas_control.provider_region'),
    }:
        from app.modules.saas_control.service import provider_session_allowed
        return provider_session_allowed(user)
    s3_enabled = saas_enabled and all(current_app.config.get(k) is True for k in (
        'SAAS_S2A_CATALOG_STAGED_ENABLED','SAAS_S2B_COMMITMENT_STAGED_ENABLED',
        'SAAS_S2C_USAGE_STAGED_ENABLED','SAAS_S3A_SUPPORT_STAGED_ENABLED'))
    if s3_enabled and endpoint in {
        ('GET','saas_control.support_provider_queue'), ('GET','saas_control.support_provider_case'),
        ('POST','saas_control.support_provider_message'), ('POST','saas_control.support_provider_transition'),
    }:
        from app.modules.saas_control.service import provider_session_allowed
        return provider_session_allowed(user)
    s3b_enabled = s3_enabled and current_app.config.get('SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED') is True
    if s3b_enabled and endpoint in {
        ('POST','saas_control.support_provider_upload'), ('GET','saas_control.support_provider_files'),
        ('POST','saas_control.support_provider_access'), ('POST','saas_control.support_provider_read'),
        ('POST','saas_control.support_provider_withdraw'), ('GET','saas_control.support_provider_inbox'),
        ('POST','saas_control.support_provider_notice_read'),
    }:
        from app.modules.saas_control.service import provider_session_allowed
        return provider_session_allowed(user)
    s3c_enabled = s3b_enabled and current_app.config.get('SAAS_S3C_SUCCESS_STAGED_ENABLED') is True
    if s3c_enabled and endpoint in {
        ('POST','saas_control.success_propose'), ('GET','saas_control.success_provider_relationship'),
    }:
        from app.modules.saas_control.service import provider_session_allowed
        return provider_session_allowed(user)
    if s3c_enabled and current_app.config.get('SAAS_S3D_MANAGEMENT_STAGED_ENABLED') is True and endpoint == ('GET','saas_control.management_provider_console'):
        from app.modules.saas_control.service import provider_session_allowed
        return provider_session_allowed(user)
    if endpoint == ('GET', 'saas_control.console_entry'):
        from app.modules.saas_console.service import enabled
        from app.modules.saas_control.service import provider_session_allowed
        return enabled() and provider_session_allowed(user)
    if current_app.config.get('RBAC_SUPPORT_PROFILE_ENABLED') is not True:
        return False
    saas_customer = saas_enabled and endpoint in {
        ('POST','saas_control.create_ticket'), ('GET','saas_control.list_tickets'),
        ('GET','saas_control.ticket_detail'),
    }
    saas_customer = saas_customer or (s3_enabled and endpoint in {
        ('GET','saas_control.support_customer_queue'), ('GET','saas_control.support_customer_case'),
        ('POST','saas_control.support_customer_message'), ('POST','saas_control.support_customer_transition'),
    })
    saas_customer = saas_customer or (s3b_enabled and endpoint in {
        ('POST','saas_control.support_customer_upload'), ('GET','saas_control.support_customer_files'),
        ('POST','saas_control.support_customer_access'), ('POST','saas_control.support_customer_read'),
        ('POST','saas_control.support_customer_withdraw'), ('GET','saas_control.support_customer_inbox'),
        ('POST','saas_control.support_customer_notice_read'),
    })
    saas_customer = saas_customer or (s3c_enabled and endpoint == ('GET','saas_control.success_customer_board'))
    if not permitted_endpoint(request.method, request.endpoint) and not saas_customer:
        # RAD01 B2: narrow, test-only admission to three acquisition-facing
        # endpoints. The existing profile flag, onboarding/conversion receipt,
        # JWT revocation, tenant membership and per-exam grant checks remain.
        if (not current_app.testing
                or current_app.config.get('RAD01_B2_INTEGRATED_STAGED_ENABLED') is not True
                or (request.method, request.endpoint) not in {
                    ('POST', 'radiology.rad01_b2_action'),
                    ('GET', 'radiology.rad01_b2_worklist'),
                    ('GET', 'radiology.rad01_f2_operation_state'),
                }):
            return False
    if request.headers.get('X-Emergency-Access-ID') is not None:
        return False
    t = db.metadata.tables['support_role_conversions']
    receipt = db.session.execute(sa.select(t).where(t.c.user_id == user.id, t.c.clinic_id == user.clinic_id)).mappings().one_or_none()
    if receipt is not None:
        return user.token_version >= receipt['converted_version']
    from app.modules.access_control.support_onboarding import onboarding_receipt
    return onboarding_receipt(user.id,user.clinic_id)
