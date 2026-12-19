from __future__ import annotations

from datetime import date, datetime, timedelta, timezone

import pytest
from cryptography.fernet import Fernet
from flask_jwt_extended import create_access_token
from sqlalchemy import event

from app import create_app
from app.extensions import db as _db
from app.extensions import socketio

from app.core.enums.notification_enums import (
    NotificationChannel,
    NotificationPriority,
    NotificationStatus,
    NotificationType,
)

from app.core.notifications.models.notification_models import (
    Notification,
)


# ============================================================================
# TEST CONSTANTS
# ============================================================================


_TEST_INTEGRATION_ENCRYPTION_KEY = Fernet.generate_key().decode("utf-8")


# ============================================================================
# APP / DATABASE / CLIENT
# ============================================================================


@pytest.fixture(scope="function")
def app():
    flask_app = create_app("testing")

    flask_app.config["INTEGRATION_ENCRYPTION_KEY"] = (
        _TEST_INTEGRATION_ENCRYPTION_KEY
    )

    with flask_app.app_context():
        if _db.engine.dialect.name == "sqlite":
            @event.listens_for(
                _db.engine,
                "connect",
            )
            def _enable_sqlite_foreign_keys(
                connection,
                connection_record,
            ):
                connection.execute(
                    "PRAGMA foreign_keys=ON"
                )

        _db.create_all()

        try:
            yield flask_app
        finally:
            _db.session.rollback()
            _db.session.remove()

            if _db.engine.dialect.name == "sqlite":
                # SQLite cannot ALTER cyclic foreign-key constraints
                # away before DROP TABLE. Keep FK enforcement enabled
                # for the entire test and disable it only on the exact
                # connection performing teardown DDL.
                with _db.engine.connect() as connection:
                    connection.exec_driver_sql(
                        "PRAGMA foreign_keys=OFF"
                    )
                    try:
                        _db.metadata.drop_all(
                            bind=connection
                        )
                    finally:
                        connection.exec_driver_sql(
                            "PRAGMA foreign_keys=ON"
                        )
            else:
                _db.drop_all()


@pytest.fixture(scope="function")
def db(app):
    return _db


@pytest.fixture(scope="function")
def db_session(app, db):
    return db.session


@pytest.fixture(scope="function")
def client(app):
    return app.test_client()


# ============================================================================
# AUTHENTICATION
# ============================================================================


# GAP-B: only these older regression MODULES need SaaS grant-aware synthetic
# users. This never applies to the GAP-B/GAP-B adversarial tests or production.
_GAPB_LEGACY_AUTH_MODULES = (
    '/modules/patient/test_patient_route.py',
    '/modules/chat/tasks/test_chat_outbox_task.py',
    '/core/security/test_chat_realtime_authorization.py',
    '/modules/printing/test_gap03_print_route_security.py',
    '/modules/radiology/test_rad1_ris_foundation.py',
    '/core/offline_operations/test_disposition_route.py',
    # PROBLEM-B: preserve legacy clinical workflow assertions using explicit
    # synthetic grants and the actual issuer, never production fallbacks.
    '/modules/patient/test_patient_portal_route.py',
    '/modules/patient/test_patient_portal_services_route.py',
    '/modules/lab/test_patient_lab_release.py',
    '/modules/hie/test_hie_staged_readiness.py',
    '/modules/radiology/test_radc_b03_reports.py',
    '/modules/clinic/test_clinic_hours_02.py',
    '/modules/ward/test_discharge_workflow_upgrade.py',
    '/modules/clinic/test_clinic_route.py',
    '/core/auth/user/test_clinic_context_routes.py',
    '/core/auth/user/test_clinic_context_service.py',
)


# GAP05-B: exact legacy read-contract cases need real tenant/clinic grants.
# Do not opt entire modules or adversarial tests into the grant fixture.
_GAP05_BOUND_READ_CASES = {
    '/modules/appointment/test_appointment_route.py': frozenset({
        'test_get_patient_appointments_accepts_pagination',
        'test_get_patient_appointments_not_found',
        'test_get_patient_appointments_rejects_invalid_pagination',
        'test_get_patient_appointments_success',
        'test_get_staff_appointments_domain_error',
        'test_get_staff_appointments_rejects_invalid_date',
        'test_get_staff_appointments_rejects_invalid_pagination',
        'test_get_staff_appointments_rejects_unknown_query_field',
        'test_get_staff_appointments_success',
        'test_get_staff_appointments_with_date_filter',
    }),
    '/modules/clinical_orders/test_unified_order_read_model.py': frozenset({
        'test_unified_route_allows_clinical_view_roles',
        'test_unified_route_supports_type_and_status_filters',
    }),
    '/modules/lab/test_lab_route.py': frozenset({
        'test_get_lab_order_maps_not_found',
        'test_get_lab_order_success',
        'test_list_orders_for_patient_forwards_pagination',
        'test_list_orders_for_patient_rejects_invalid_pagination',
        'test_list_orders_for_patient_rejects_unknown_query',
        'test_list_orders_for_patient_requires_patient_id',
        'test_list_orders_for_patient_success',
    }),
    '/modules/nursing/test_nursing_route_contract.py': frozenset({
        'test_list_routes_serialize_total_and_items',
    }),
}


# BB01 R01: four pre-SaaS route contracts require real synthetic
# organization/clinic memberships and the actual token issuer.
# No adversarial or other service tests opt in.
_BB01_BOUND_ROUTE_CASES = {
    '/modules/clinical_orders/test_blood_product_orders.py': frozenset({
        'test_route_doctor_orders_lab_verifies_and_fulfills_nurse_views',
    }),
    '/modules/clinical_orders/test_emergency_blood_request_security.py': frozenset({
        'test_route_emergency_create_and_verify_role_split',
    }),
    '/modules/clinical_orders/test_emergency_blood_unit_traceability.py': frozenset({
        'test_route_role_split_and_readback_includes_identified_issued_units',
    }),
    '/modules/clinical_orders/test_emergency_blood_lab_followup.py': frozenset({
        'test_route_role_split_and_followup_readback',
    }),
}


# CHAT-F: exact positive legacy payroll route contracts only.
_CHAT_F_BOUND_PAYROLL_CASES = {
    '/modules/staff/test_staff_route.py': frozenset({
        'test_create_payroll_success',
        'test_generate_payroll_success',
        'test_get_payroll_success',
        'test_list_payroll_for_staff_forwards_pagination',
        'test_list_payroll_for_staff_success',
        'test_list_payroll_forwards_pagination',
        'test_list_payroll_success',
        'test_mark_payroll_paid_success',
        'test_payroll_create_allows_payroll_roles',
        'test_payroll_domain_error_is_returned',
        'test_payroll_list_allows_payroll_roles',
    }),
}



# UR03-R01: only the reviewed legacy route contracts get real synthetic grants.
_UR03_R01_BOUND_CASES = {
    '/modules/asset_control/test_asset_route.py': frozenset({
        'test_assign_asset_forwards_context',
        'test_assign_asset_maps_conflict',
        'test_assign_asset_serializes_response',
        'test_cancel_maintenance_forwards_context',
        'test_cancel_maintenance_maps_conflict',
        'test_complete_maintenance_allows_missing_body',
        'test_complete_maintenance_forwards_context',
        'test_complete_maintenance_maps_not_found',
        'test_create_asset_allows_accountant',
        'test_create_asset_allows_admin',
        'test_create_asset_forwards_authenticated_context',
        'test_create_asset_serializes_response',
        'test_dispose_asset_accepts_reason_only',
        'test_dispose_asset_maps_not_found',
        'test_dispose_asset_maps_validation_error',
        'test_dispose_asset_success',
        'test_get_asset_assignment_forwards_context',
        'test_get_asset_assignment_maps_not_found',
        'test_get_asset_history_forwards_context',
        'test_get_asset_history_maps_not_found',
        'test_get_asset_maintenance_forwards_context',
        'test_get_asset_maintenance_maps_not_found',
        'test_get_asset_maps_conflict',
        'test_get_asset_maps_not_found',
        'test_get_asset_serializes_asset',
        'test_get_asset_success',
        'test_list_asset_assignments_serializes_pagination',
        'test_list_asset_assignments_verifies_asset_and_forwards_query',
        'test_list_asset_history_verifies_asset_and_forwards_query',
        'test_list_asset_maintenance_verifies_asset_and_forwards_query',
        'test_list_assets_allows_accountant',
        'test_list_assets_allows_admin',
        'test_list_assets_forwards_authenticated_clinic',
        'test_list_assets_forwards_filters',
        'test_list_assets_forwards_pagination',
        'test_list_assets_returns_empty_result',
        'test_list_assets_serializes_items_and_pagination',
        'test_response_serializes_asset_enum_values',
        'test_retire_asset_allows_empty_json_body',
        'test_retire_asset_allows_missing_body',
        'test_retire_asset_maps_conflict',
        'test_retire_asset_maps_not_found',
        'test_retire_asset_passes_schema',
        'test_retire_asset_success',
        'test_return_asset_allows_missing_body',
        'test_return_asset_forwards_context',
        'test_return_asset_maps_not_found',
        'test_schedule_maintenance_forwards_context',
        'test_schedule_maintenance_maps_conflict',
        'test_start_maintenance_allows_missing_body',
        'test_start_maintenance_forwards_context',
        'test_start_maintenance_maps_conflict',
        'test_unexpected_exception_is_not_exposed',
        'test_update_asset_allows_partial_fields',
        'test_update_asset_maps_conflict',
        'test_update_asset_maps_not_found',
        'test_update_asset_serializes_response',
        'test_update_asset_success',
    }),
    '/modules/clinical_orders/test_diet_orders.py': frozenset({
        'test_doctor_route_can_create_and_nurse_can_view',
        'test_route_cancel_allows_new_diet_afterward',
    }),
    '/modules/clinical_orders/test_nursing_orders.py': frozenset({
        'test_route_doctor_creates_nurse_executes_and_views_history',
    }),
    '/modules/clinical_orders/test_procedure_orders.py': frozenset({
        'test_doctor_route_can_create_and_nurse_can_view',
        'test_route_consent_then_complete',
    }),
    '/modules/clinical_records/test_nursing_note_finalization.py': frozenset({
        'test_get_route_reads_latest_effective_amendment',
        'test_route_amendment_returns_effective_corrected_note',
    }),
}

# UR03-R02-A: exact reviewed legacy route identities only (including parameter IDs).
# Never grant implicit membership to unrelated or adversarial tests.
_UR03_R02_BOUND_CASES = {
    '/modules/appointment/test_appointment_route.py': frozenset({
        'test_create_appointment_success',
        'test_create_appointment_domain_error',
        'test_reschedule_appointment_success',
        'test_reschedule_appointment_domain_error',
        'test_confirm_appointment_success',
        'test_confirm_appointment_domain_error',
        'test_cancel_appointment_success',
        'test_cancel_appointment_accepts_empty_payload',
        'test_cancel_appointment_domain_error',
        'test_complete_appointment_success',
        'test_complete_appointment_accepts_empty_payload',
        'test_complete_appointment_domain_error',
        'test_mark_appointment_no_show_success',
        'test_mark_appointment_no_show_domain_error',
        'test_appointment_routes_allow_configured_roles[admin]',
        'test_appointment_routes_allow_configured_roles[doctor]',
        'test_appointment_routes_allow_configured_roles[nurse]',
        'test_appointment_routes_allow_configured_roles[receptionist]',
        'test_create_appointment_forwards_idempotency_header',
    }),
    '/core/audit/test_audit_route.py': frozenset({
        'test_list_audit_logs_allows_admin',
        'test_list_audit_logs_is_tenant_scoped',
        'test_list_audit_logs_filters_user',
        'test_list_audit_logs_filters_action',
        'test_list_audit_logs_filters_entity',
        'test_list_audit_logs_paginates',
        'test_list_audit_logs_redacts_sensitive_payloads',
        'test_get_single_audit_log_returns_record',
        'test_admin_cannot_get_other_clinic_audit_log',
        'test_get_single_audit_log_returns_404_when_missing',
    }),
    '/core/notification/test_notification_route.py': frozenset({
        'test_list_notifications_success',
        'test_list_notifications_custom_pagination',
        'test_list_notifications_empty_page',
        'test_list_notifications_empty',
        'test_list_notifications_not_found',
        'test_list_notifications_allows_max_per_page',
        'test_list_unread_notifications_success',
        'test_list_unread_notifications_custom_pagination',
        'test_list_unread_notifications_empty',
        'test_list_unread_notifications_not_found',
        'test_get_notification_success',
        'test_get_notification_not_found',
        'test_get_notification_domain_error',
        'test_mark_notification_read_success',
        'test_mark_notification_read_not_found',
        'test_mark_notification_read_domain_error',
        'test_mark_all_notifications_read_success',
        'test_mark_all_notifications_read_zero',
        'test_mark_all_notifications_read_not_found',
        'test_get_notification_passes_authenticated_user_and_clinic',
        'test_list_notifications_passes_authenticated_user_and_clinic',
        'test_unread_notifications_pass_authenticated_user_and_clinic',
        'test_mark_notification_read_passes_authenticated_user_and_clinic',
        'test_mark_all_passes_authenticated_user_and_clinic',
        'test_notification_response_serializes_optional_fields',
        'test_notification_response_serializes_all_timestamps',
        'test_notification_response_serializes_failed_notification',
        'test_notification_response_serializes_read_notification',
    }),
    '/modules/billing/test_billing_route.py': frozenset({
        'test_create_invoice_success',
        'test_create_invoice_uses_authenticated_clinic',
        'test_get_outstanding_invoices_success',
        'test_get_outstanding_invoices_passes_pagination',
        'test_get_outstanding_invoices_returns_empty_page',
        'test_get_outstanding_invoices_returns_last_page',
        'test_record_payment_success',
        'test_record_payment_with_gateway_success',
        'test_record_payment_uses_authenticated_clinic',
        'test_record_payment_returns_domain_error',
        'test_record_payment_returns_not_found_error',
        'test_mark_overdue_invoices_success',
        'test_mark_overdue_invoices_returns_zero',
        'test_create_invoice_forwards_idempotency_key_and_authenticated_user',
        'test_create_invoice_rejects_blank_idempotency_key',
        'test_record_payment_forwards_idempotency_key_and_authenticated_user',
        'test_record_payment_rejects_blank_idempotency_key',
    }),
    '/modules/ai/test_ai_route.py': frozenset({
        'test_ai_roles_are_allowed[admin]',
        'test_ai_roles_are_allowed[doctor]',
        'test_ai_roles_are_allowed[nurse]',
        'test_ai_roles_are_allowed[pharmacist]',
        'test_ai_roles_are_allowed[lab_technician]',
        'test_drug_interactions_success',
        'test_drug_interactions_uses_authenticated_clinic_and_user',
        'test_drug_interactions_passes_client_ip',
        'test_triage_success',
        'test_triage_passes_authenticated_context',
        'test_lab_results_success',
        'test_lab_results_passes_authenticated_context',
        'test_lab_results_domain_error',
    }),
    '/modules/ai/test_ai_provider_http_boundary.py': frozenset({
        'test_provider_http_failures_map_to_safe_api_status[429]',
        'test_provider_http_failures_map_to_safe_api_status[500]',
        'test_provider_http_failures_map_to_safe_api_status[502]',
        'test_provider_http_failures_map_to_safe_api_status[503]',
        'test_provider_http_failures_map_to_safe_api_status[504]',
        'test_provider_user_intervention_http_failures_preserve_provider_status[400]',
        'test_provider_user_intervention_http_failures_preserve_provider_status[401]',
        'test_provider_user_intervention_http_failures_preserve_provider_status[403]',
        'test_provider_user_intervention_http_failures_preserve_provider_status[404]',
        'test_provider_user_intervention_http_failures_preserve_provider_status[409]',
    }),
    '/app/tests/modules/ambulance/test_ambulance_trip_route.py': frozenset({
        'test_create_ambulance_trip_success',
        'test_create_ambulance_trip_passes_payload_to_service',
        'test_create_ambulance_trip_maps_domain_error',
        'test_get_ambulance_trips_success',
        'test_get_ambulance_trips_supports_pagination',
        'test_get_ambulance_trips_supports_status_filter',
        'test_get_ambulance_trips_rejects_invalid_status',
        'test_get_ambulance_trips_rejects_empty_status',
        'test_ambulance_management_roles_can_create_trip[admin]',
        'test_ambulance_management_roles_can_create_trip[ambulance_coordinator]',
        'test_ambulance_view_routes_allow_view_roles[admin]',
        'test_ambulance_view_routes_allow_view_roles[ambulance_coordinator]',
        'test_ambulance_view_routes_allow_view_roles[driver]',
        'test_ambulance_view_routes_allow_view_roles[paramedic]',
        'test_ambulance_view_routes_allow_view_roles[emt]',
        'test_create_ambulance_trip_uses_authenticated_clinic',
    }),
    '/app/tests/modules/ambulance/test_ambulance_vehicle_route.py': frozenset({
        'test_create_ambulance_vehicle_success',
        'test_create_ambulance_vehicle_passes_equipment_level[bls]',
        'test_create_ambulance_vehicle_passes_equipment_level[als]',
        'test_create_ambulance_vehicle_passes_equipment_level[cct]',
        'test_create_ambulance_vehicle_domain_error',
        'test_get_ambulance_vehicles_success',
        'test_get_ambulance_vehicles_supports_pagination',
        'test_get_ambulance_vehicles_empty_page',
        'test_get_ambulance_vehicles_filters_by_status',
        'test_get_ambulance_vehicles_rejects_empty_status',
        'test_get_ambulance_vehicles_rejects_invalid_status',
        'test_get_ambulance_vehicles_domain_error',
        'test_update_ambulance_vehicle_status_success',
        'test_update_ambulance_vehicle_status_domain_error',
        'test_create_ambulance_vehicle_uses_authenticated_clinic',
        'test_get_ambulance_vehicles_uses_authenticated_clinic',
    }),
}


# UR03-R02-C: exact legacy fixture cases; no changes to production authorization.
_UR03_R02C_BOUND_CASES = {
    '/modules/chat/socket/test_chat_socket.py': frozenset({
        'test_socket_connects_authenticated_user',
        'test_socket_connection_emits_connected_event',
        'test_socket_joins_authorized_conversation',
        'test_socket_rejects_non_participant_conversation',
        'test_socket_rejects_cross_clinic_conversation',
        'test_socket_rejects_missing_conversation',
        'test_socket_rejects_non_object_join_payload[None]',
        'test_socket_rejects_non_object_join_payload[payload1]',
        'test_socket_rejects_non_object_join_payload[invalid]',
        'test_socket_rejects_non_object_join_payload[123]',
        'test_socket_rejects_non_object_join_payload[True]',
        'test_socket_rejects_invalid_conversation_id[None]',
        'test_socket_rejects_invalid_conversation_id[0]',
        'test_socket_rejects_invalid_conversation_id[-1]',
        'test_socket_rejects_invalid_conversation_id[True]',
        'test_socket_rejects_invalid_conversation_id[not-an-integer]',
        'test_socket_leaves_authorized_conversation',
        'test_socket_rejects_leave_from_unauthorized_conversation',
        'test_socket_rejects_cross_clinic_leave',
        'test_socket_rejects_non_object_leave_payload[None]',
        'test_socket_rejects_non_object_leave_payload[payload1]',
        'test_socket_rejects_non_object_leave_payload[invalid]',
        'test_socket_rejects_non_object_leave_payload[123]',
        'test_socket_rejects_non_object_leave_payload[True]',
        'test_socket_rejects_invalid_leave_conversation_id[None]',
        'test_socket_rejects_invalid_leave_conversation_id[0]',
        'test_socket_rejects_invalid_leave_conversation_id[-1]',
        'test_socket_rejects_invalid_leave_conversation_id[True]',
        'test_socket_rejects_invalid_leave_conversation_id[not-an-integer]',
        'test_socket_disconnects_cleanly',
    }),
    '/core/notification/test_notification_route.py': frozenset({
        'test_list_notifications_first_page',
        'test_list_notifications_middle_page',
        'test_list_notifications_last_page',
        'test_list_notifications_domain_error',
        'test_list_unread_notifications_domain_error',
        'test_mark_all_notifications_read_domain_error',
    }),
    '/modules/ai/test_ai_route.py': frozenset({
        'test_drug_interactions_domain_error',
        'test_drug_interactions_response_contract',
        'test_triage_response_contract',
        'test_lab_results_response_contract',
    }),
    '/modules/ai/test_ai_provider_http_boundary.py': frozenset({
        'test_provider_user_intervention_http_failures_preserve_provider_status[422]',
    }),
    '/modules/ai/test_ai_provider_unavailable_boundary.py': frozenset({
        'test_route_missing_openai_configuration_fails_closed',
    }),
    '/modules/billing/test_billing_route.py': frozenset({
        'test_create_invoice_returns_domain_error',
        'test_get_outstanding_invoices_returns_domain_error',
        'test_mark_overdue_invoices_returns_domain_error',
    }),
    '/modules/billing/test_payment_orchestration_route.py': frozenset({
        'test_payment_orchestration_requires_idempotency_key',
        'test_payment_orchestration_pending_returns_202',
        'test_payment_orchestration_failed_returns_422',
        'test_payment_orchestration_success_returns_201',
    }),
}


_UR03_R02D_BOUND_CASES = {
    '/modules/ambulance/test_ambulance_service.py': frozenset({
        'test_create_vehicle_creates_with_equipment_level',
        'test_create_vehicle_rejects_duplicate_plate',
        'test_create_vehicle_rejects_non_available_status',
        'test_request_trip_creates_emergency_trip',
        'test_request_trip_requires_admission[discharge_transport]',
        'test_request_trip_requires_admission[inter_facility_transfer]',
        'test_request_trip_uses_admission_patient',
    }),
    '/core/clinical_safety/test_clinical_safety_routes.py': frozenset({
        'test_acknowledge_alert_forwards_authenticated_user',
        'test_create_global_rule_requires_super_admin',
        'test_create_rule_forwards_authenticated_context',
        'test_get_alert_forwards_current_clinic',
        'test_list_alerts_is_clinic_scoped',
        'test_resolve_alert_forwards_authenticated_user',
    }),
    '/core/clinical_safety/test_clinical_alert_query_contract.py': frozenset({
        'test_get_route_passes_every_advertised_filter_to_service',
        'test_route_clinic_is_from_authenticated_context_not_query',
    }),
    '/modules/chat/test_p24g_engagement_contract.py': frozenset({
        'test_mentions_author_only_accepted_user_and_server_list',
        'test_mentions_disallow_nonparticipant_and_foreign_target',
        'test_reaction_authoritative_create_repeat_list_and_delete',
        'test_reaction_cross_clinic_and_pending_deny',
        'test_reaction_deleted_message_disallowed',
        'test_reaction_rejects_unknown_and_missing_membership',
    }),
    '/modules/chat/test_p24g_read_receipts_unread.py': frozenset({
        'test_backward_mark_route_conflicts_without_rewind',
        'test_unread_route_is_authoritative_and_authenticated',
        'test_unread_route_rejects_foreign_scope_and_unaccepted',
    }),
    '/modules/ai/test_ai_tenant_isolation_boundary.py': frozenset({
        'test_drug_interactions_cross_clinic_patient_fails_closed_before_provider',
        'test_lab_results_cross_clinic_order_fails_closed_before_provider',
        'test_triage_cross_clinic_patient_fails_closed_before_provider',
    }),
    '/core/emergency_access/test_emergency_access_routes.py': frozenset({
        'test_gets_visible_grant',
        'test_rejects_foreign_clinic_grant',
    }),
}


# UR03 R02E: exact worker, clinical and idempotency fixture identities only.
_UR03_R02E_BOUND_CASES = {'/tests/core/notification/providers/test_smtp_circuit_breaker.py': ['test_circuit_open_does_not_consume_notification_retry_budget',
                                                                     'test_real_provider_failure_still_consumes_retry_budget'],
 '/tests/core/notification/test_notification_ack_boundary.py': ['test_provider_success_with_local_ack_failure_retries_without_duplicate_delivery',
                                                                'test_provider_idempotency_key_is_stable_across_direct_delivery_attempts'],
 '/tests/core/notification/test_notification_provider_failure_matrix.py': ['test_notification_provider_failure_matrix_is_retryable[failure0-provider '
                                                                           'timeout]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure1-provider '
                                                                           'connection failed]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure2-HTTP '
                                                                           '503 Service Unavailable]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure3-provider '
                                                                           'internal failure]',
                                                                           'test_notification_provider_false_result_is_retryable'],
 '/tests/core/notification/test_notification_service.py': ['test_deliver_with_provider_push_uses_factory',
                                                           'test_deliver_with_provider_staff_email_uses_staff_email',
                                                           'test_deliver_with_provider_staff_email_falls_back_to_user_email',
                                                           'test_deliver_with_provider_staff_sms_uses_staff_phone',
                                                           'test_deliver_with_provider_rejects_unsupported_channel',
                                                           'test_deliver_notification_push_uses_provider',
                                                           'test_deliver_notification_push_provider_rejection_marks_failed',
                                                           'test_deliver_notification_push_provider_exception_marks_failed',
                                                           'test_deliver_notification_success',
                                                           'test_deliver_notification_provider_rejection_marks_failed',
                                                           'test_deliver_notification_provider_exception_marks_failed',
                                                           'test_deliver_notification_truncates_provider_error'],
 '/tests/core/notification/test_notification_unknown_outcome_retry.py': ['test_unknown_provider_outcome_retries_with_same_key_without_duplicate_delivery',
                                                                         'test_repeated_unknown_provider_outcome_remains_retryable'],
 '/tests/core/security/test_background_job_tenant_context.py': ['test_notification_background_job_requires_matching_clinic'],
 '/tests/e2e/test_notification_chat_combined_failure_regression.py': ['test_notification_combined_failure_chain_is_recoverable',
                                                                      'test_chat_combined_failure_chain_recovers_to_terminal_state'],
 '/tests/e2e/test_notification_chat_cross_clinic.py': ['test_chat_outbox_emits_only_to_source_clinic_recipients'],
 '/tests/e2e/test_notification_chat_terminal_idempotency.py': ['test_processed_chat_outbox_event_is_terminal_and_not_emitted_again'],
 '/tests/e2e/test_phase9_gate3_appointment_idempotency.py': ['test_gate3_appointment_idempotency_same_key_same_payload',
                                                             'test_gate3_appointment_idempotency_same_key_different_payload'],
 '/tests/e2e/test_phase9_gate3_billing_payment_idempotency.py': ['test_gate3_billing_payment_idempotency_replay_and_conflict'],
 '/tests/e2e/test_phase9_gate3_consultation_idempotency.py': ['test_gate3_consultation_idempotency_same_key_same_payload',
                                                              'test_gate3_consultation_idempotency_same_key_different_payload'],
 '/tests/e2e/test_phase9_gate3_prescription_pharmacy_idempotency.py': ['test_gate3_prescription_idempotency_replay_and_conflict',
                                                                       'test_gate3_pharmacy_dispense_idempotency_replay_and_conflict'],
 '/tests/modules/chat/tasks/test_chat_outbox_ack_boundary.py': ['test_chat_successful_emit_with_local_ack_failure_is_retried_safely',
                                                                'test_chat_local_ack_failure_does_not_mark_event_processed'],
 '/tests/modules/chat/tasks/test_chat_outbox_crash_recovery.py': ['test_recovered_chat_event_is_reprocessed_successfully'],
 '/tests/modules/chat/tasks/test_chat_outbox_failure_matrix.py': ['test_chat_outbox_socketio_failure_matrix_is_retryable[failure0-Socket.IO '
                                                                  'provider timeout]',
                                                                  'test_chat_outbox_socketio_failure_matrix_is_retryable[failure1-Socket.IO '
                                                                  'connection failed]',
                                                                  'test_chat_outbox_socketio_failure_matrix_is_retryable[failure2-Socket.IO '
                                                                  'unavailable]',
                                                                  'test_chat_outbox_socketio_retry_preserves_event_identity'],
 '/tests/modules/clinical_records/test_consultation_finalization.py': ['test_finalize_route_is_doctor_only_and_forwards_author',
                                                                       'test_nurse_cannot_finalize_consultation_route',
                                                                       'test_amend_route_forwards_full_document_and_returns_amendment']}
_UR03_R02E_DELIVERY_STAFF_CASES = {'/tests/core/notification/providers/test_smtp_circuit_breaker.py': ['test_circuit_open_does_not_consume_notification_retry_budget',
                                                                     'test_real_provider_failure_still_consumes_retry_budget'],
 '/tests/core/notification/test_notification_ack_boundary.py': ['test_provider_success_with_local_ack_failure_retries_without_duplicate_delivery',
                                                                'test_provider_idempotency_key_is_stable_across_direct_delivery_attempts'],
 '/tests/core/notification/test_notification_provider_failure_matrix.py': ['test_notification_provider_failure_matrix_is_retryable[failure0-provider '
                                                                           'timeout]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure1-provider '
                                                                           'connection failed]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure2-HTTP '
                                                                           '503 Service Unavailable]',
                                                                           'test_notification_provider_failure_matrix_is_retryable[failure3-provider '
                                                                           'internal failure]',
                                                                           'test_notification_provider_false_result_is_retryable'],
 '/tests/core/notification/test_notification_service.py': ['test_deliver_with_provider_push_uses_factory',
                                                           'test_deliver_with_provider_rejects_unsupported_channel',
                                                           'test_deliver_notification_push_uses_provider',
                                                           'test_deliver_notification_push_provider_rejection_marks_failed',
                                                           'test_deliver_notification_push_provider_exception_marks_failed',
                                                           'test_deliver_notification_success',
                                                           'test_deliver_notification_provider_rejection_marks_failed',
                                                           'test_deliver_notification_provider_exception_marks_failed',
                                                           'test_deliver_notification_truncates_provider_error'],
 '/tests/core/notification/test_notification_unknown_outcome_retry.py': ['test_unknown_provider_outcome_retries_with_same_key_without_duplicate_delivery',
                                                                         'test_repeated_unknown_provider_outcome_remains_retryable'],
 '/tests/e2e/test_notification_chat_combined_failure_regression.py': ['test_notification_combined_failure_chain_is_recoverable']}
_UR03_R02E_CLINICAL_STAFF_CASES = {'/tests/modules/clinical_records/test_consultation_finalization.py': ['test_finalize_route_is_doctor_only_and_forwards_author',
                                                                       'test_nurse_cannot_finalize_consultation_route',
                                                                       'test_amend_route_forwards_full_document_and_returns_amendment']}

def _ur03_r02e_exact(request, cases):
    path = str(request.node.path).replace('\\', '/')
    return any(path.endswith(tail) and request.node.name in names
               for tail, names in cases.items())


# UR03 R02H: exact historical workflow actors only.
# Existing factory creates genuine active grants for their assigned clinic;
# no role bypass, no cross-clinic grant, no Super Admin membership.
_UR03_R02H_BOUND_CASES = {'/tests/core/emergency_access/test_gate15_new_resource_integration.py': ['test_nursing_note_break_glass_read_surface',
                                                                          'test_care_plan_break_glass_read_surface',
                                                                          'test_medication_administration_break_glass_read_surface',
                                                                          'test_medication_reconciliation_break_glass_read_surface',
                                                                          'test_discharge_summary_break_glass_read_surface',
                                                                          'test_emergency_header_does_not_bypass_clinical_write_roles'],
 '/tests/e2e/test_ai_external_integration_e2e.py': ['test_ai_external_integration_e2e'],
 '/tests/e2e/test_audit_api_e2e.py': ['test_audit_api_e2e'],
 '/tests/e2e/test_background_notifications_e2e.py': ['test_background_notifications_e2e'],
 '/tests/e2e/test_billing_e2e.py': ['test_billing_e2e'],
 '/tests/e2e/test_chat_realtime_e2e.py': ['test_chat_realtime_e2e'],
 '/tests/e2e/test_consultation_laboratory.py': ['test_consultation_laboratory_e2e'],
 '/tests/e2e/test_consultation_prescription_pharmacy.py': ['test_consultation_prescription_pharmacy_e2e'],
 '/tests/e2e/test_emergency_access_clinical_safety_e2e.py': ['test_emergency_access_clinical_safety_e2e',
                                                             'test_emergency_access_pharmacy_dispense_reads_are_scoped_and_audited',
                                                             'test_emergency_access_patient_scoped_lists_are_scoped_and_audited',
                                                             'test_patient_read_scope_does_not_authorize_patient_clinical_lists'],
 '/tests/e2e/test_emergency_access_expiry_route_e2e.py': ['test_expired_emergency_grant_is_denied_by_patient_route'],
 '/tests/e2e/test_gate21_golden_hospital_workflow.py': ['test_gate21_golden_hospital_workflow'],
 '/tests/e2e/test_gate22_golden_negative_tests.py': ['test_gate22_unknown_patient_barcode_is_durable_fail_closed',
                                                     'test_gate22_wrong_medication_scan_cannot_authorize_administration',
                                                     'test_gate22_verification_event_cannot_be_reused_for_different_administration',
                                                     'test_gate22_verified_event_expires_outside_administration_window',
                                                     'test_gate22_emar_write_rbac_and_idempotency_header_fail_closed',
                                                     'test_gate22_cross_tenant_patient_barcode_fails_without_identity_leak',
                                                     'test_gate22_discharge_requires_reconciliation_and_doctor_role',
                                                     'test_gate22_draft_discharge_reconciliation_blocks_discharge',
                                                     'test_gate22_cross_tenant_admission_read_is_not_found_and_does_not_leak'],
 '/tests/e2e/test_hie_external_integration_e2e.py': ['test_hie_external_integration_e2e'],
 '/tests/e2e/test_hie_failure_matrix.py': ['test_hie_failure_matrix_persists_failure_semantics',
                                           'test_hie_failure_recovery_creates_one_submission_per_attempt'],
 '/tests/e2e/test_inactive_patient_policy_routes_e2e.py': ['test_inactive_patient_cannot_create_appointment_via_api',
                                                           'test_inactive_patient_cannot_start_consultation_via_api',
                                                           'test_inactive_patient_cannot_create_lab_order_via_api',
                                                           'test_inactive_patient_cannot_create_prescription_via_api',
                                                           'test_inactive_patient_profile_remains_readable_via_api',
                                                           'test_inactive_patient_appointment_history_remains_readable_via_api',
                                                           'test_inactive_patient_consultation_history_remains_readable_via_api',
                                                           'test_inactive_patient_lab_history_remains_readable_via_api',
                                                           'test_inactive_patient_prescription_history_remains_readable_via_api'],
 '/tests/e2e/test_patient_appointment_consultation.py': ['test_patient_appointment_consultation_e2e'],
 '/tests/e2e/test_phase9_gate11_cross_domain_ai_failure_e2e.py': ['test_gate11_cross_domain_ai_failure_preserves_lab_and_hie_state'],
 '/tests/e2e/test_phase9_gate11_cross_domain_billing_failure_e2e.py': ['test_gate11_cross_domain_billing_payment_failure_rolls_back_and_recovers'],
 '/tests/e2e/test_phase9_gate11_cross_domain_failure_e2e.py': ['test_gate11_cross_domain_db_failure_rolls_back_pharmacy_and_recovers'],
 '/tests/e2e/test_phase9_gate11_cross_domain_hie_failure_e2e.py': ['test_gate11_cross_domain_hie_failure_preserves_clinical_state'],
 '/tests/e2e/test_phase9_gate11_cross_domain_notification_failure_e2e.py': ['test_gate11_cross_domain_notification_provider_failure_is_retryable'],
 '/tests/e2e/test_phase9_gate11_cross_domain_unknown_outcome_e2e.py': ['test_gate11_cross_domain_unknown_outcome_replays_one_prescription'],
 '/tests/e2e/test_phase9_gate12_slice1_remote_clinic_network_chaos_e2e.py': ['test_gate12_slice1_remote_clinic_unknown_outcome_reconciles_one_consultation'],
 '/tests/e2e/test_phase9_gate12_slice2_pharmacy_network_chaos_e2e.py': ['test_gate12_slice2_pharmacy_network_unknown_outcome_reconciles_one_dispense'],
 '/tests/e2e/test_phase9_gate12_slice3_payment_timeout_unknown_outcome_e2e.py': ['test_gate12_slice3_payment_timeout_unknown_outcome_reconciles_one_settlement'],
 '/tests/e2e/test_reporting_file_storage_e2e.py': ['test_reporting_file_storage_e2e'],
 '/tests/e2e/test_security_audit_cross_domain_e2e.py': ['test_security_audit_cross_domain_e2e'],
 '/tests/e2e/test_stripe_payment_intent_unknown_outcome_recovery_e2e.py': ['test_stripe_payment_intent_unknown_outcome_recovers_one_settlement'],
 '/tests/e2e/test_ward_ambulance_e2e.py': ['test_ward_ambulance_e2e']}


# SELECT01 B1 R04: exact historical test identities; genuine existing GAP-B grants only.
_SELECT01_B1_R04_BOUND_CASES = {'/tests/modules/ward/test_ward_route.py': ['test_list_wards_route_success', 'test_list_wards_route_filters_by_type', 'test_list_wards_route_rejects_invalid_type', 'test_list_wards_route_supports_pagination', 'test_list_beds_route_success', 'test_list_beds_route_filters_status', 'test_list_beds_route_supports_pagination', 'test_list_beds_route_rejects_invalid_status', 'test_list_beds_route_missing_ward', 'test_list_reservations_route_success', 'test_list_reservations_route_filters_status', 'test_list_reservations_route_filters_patient', 'test_list_reservations_route_filters_bed', 'test_list_reservations_route_supports_pagination', 'test_list_reservations_route_rejects_invalid_status', 'test_list_patient_admissions_route_success', 'test_list_patient_admissions_route_supports_pagination', 'test_list_reservations_uses_authenticated_clinic', 'test_list_wards_uses_authenticated_clinic'], '/tests/modules/staff/test_staff_route.py': ['test_list_staff_success', 'test_list_staff_forwards_pagination', 'test_list_staff_forwards_status', 'test_list_staff_forwards_search', 'test_list_leave_requests_admin_can_filter_by_staff', 'test_list_leave_requests_forwards_pagination', 'test_list_leave_requests_non_admin_is_forced_to_own_staff', 'test_list_excuses_admin_forwards_filters', 'test_list_excuses_forwards_pagination', 'test_list_excuses_non_admin_is_forced_to_own_staff', 'test_list_my_excuses_success', 'test_list_my_excuses_forwards_pagination', 'test_staff_list_allows_view_roles[doctor]', 'test_staff_list_allows_view_roles[nurse]', 'test_staff_list_allows_view_roles[pharmacist]', 'test_staff_list_allows_view_roles[lab_technician]', 'test_staff_list_allows_view_roles[receptionist]', 'test_staff_list_allows_view_roles[paramedic]', 'test_staff_list_allows_view_roles[emt]', 'test_staff_list_allows_view_roles[driver]', 'test_staff_list_allows_view_roles[ambulance_dispatcher]', 'test_staff_list_allows_view_roles[ambulance_coordinator]', 'test_staff_list_allows_view_roles[accountant]', 'test_staff_list_allows_view_roles[other]']}


def _gapb_legacy_auth_target(request):
    path = str(request.node.path).replace('\\', '/')
    # R14: preserve real account, membership, and issuer checks in exact fixtures.
    _r14_bound_cases = {'/app/tests/modules/dashboard/services/test_d6_dashboard_tenant_auth_phi_negative.py': ['test_dashboard_route_ignores_client_controlled_role_and_clinic_selectors'], '/app/tests/modules/dashboard/services/test_d9_dashboard_api_compatibility.py': ['test_dashboard_route_preserves_envelope_filters_and_json_serialization'], '/app/tests/modules/dashboard/test_surgery_role_dashboard_integration.py': ['test_existing_dashboard_route_emits_surgery_widget'], '/app/tests/modules/emar/test_barcode_failure_security_audit_contracts.py': ['test_barcode_history_route_is_tenant_scoped_serialized_and_read_only'], '/app/tests/modules/hie/test_hie_route.py': ['test_create_integration_forbidden_for_doctor', 'test_get_integration_uses_authenticated_clinic', 'test_update_integration_forbidden_for_nurse', 'test_get_submissions_passes_filters', 'test_get_submissions_uses_authenticated_clinic'], '/app/tests/modules/staff/test_staff_service.py': ['test_create_staff_success', 'test_create_staff_rejects_duplicate_user_link']}
    if any(path.endswith(tail) and request.node.name in names for tail, names in _r14_bound_cases.items()):
        return True
    # REG-BASE R13: add only reviewed remaining node-specific synthetic grants.
    _r13_bound_cases = {
        '/app/tests/modules/billing/test_billing_route.py': (
            'test_create_invoice_forwards_idempotency_key_and_authenticated_user',
            'test_create_invoice_rejects_blank_idempotency_key',
            'test_create_invoice_rejects_invalid_item_quantity',
            'test_create_invoice_rejects_invalid_payload',
            'test_create_invoice_rejects_missing_items',
            'test_create_invoice_rejects_negative_unit_price',
            'test_create_invoice_rejects_non_object_json',
            'test_create_invoice_rejects_unknown_field',
            'test_create_invoice_returns_domain_error',
            'test_create_invoice_success',
            'test_create_invoice_uses_authenticated_clinic',
            'test_get_outstanding_invoices_passes_pagination',
            'test_get_outstanding_invoices_rejects_invalid_query[page=-1]',
            'test_get_outstanding_invoices_rejects_invalid_query[page=0]',
            'test_get_outstanding_invoices_rejects_invalid_query[page=1&unknown=value]',
            'test_get_outstanding_invoices_rejects_invalid_query[page=abc]',
            'test_get_outstanding_invoices_rejects_invalid_query[per_page=-1]',
            'test_get_outstanding_invoices_rejects_invalid_query[per_page=0]',
            'test_get_outstanding_invoices_rejects_invalid_query[per_page=501]',
            'test_get_outstanding_invoices_rejects_invalid_query[per_page=abc]',
            'test_get_outstanding_invoices_returns_domain_error',
            'test_get_outstanding_invoices_returns_empty_page',
            'test_get_outstanding_invoices_returns_last_page',
            'test_get_outstanding_invoices_success',
            'test_mark_overdue_invoices_returns_domain_error',
            'test_mark_overdue_invoices_returns_zero',
            'test_mark_overdue_invoices_success',
            'test_record_payment_forwards_idempotency_key_and_authenticated_user',
            'test_record_payment_rejects_blank_idempotency_key',
            'test_record_payment_rejects_invalid_payload',
            'test_record_payment_rejects_missing_required_fields',
            'test_record_payment_rejects_negative_amount',
            'test_record_payment_rejects_non_object_json',
            'test_record_payment_rejects_unknown_field',
            'test_record_payment_returns_domain_error',
            'test_record_payment_returns_not_found_error',
            'test_record_payment_success',
            'test_record_payment_uses_authenticated_clinic',
            'test_record_payment_with_gateway_success',
        ),
        '/app/tests/modules/billing/test_payment_orchestration_route.py': (
            'test_payment_orchestration_failed_returns_422',
            'test_payment_orchestration_pending_returns_202',
            'test_payment_orchestration_requires_idempotency_key',
            'test_payment_orchestration_success_returns_201',
        ),
        '/app/tests/modules/inventory/test_inventory_route.py': (
            'test_approve_transfer_uses_jwt_actor',
            'test_cancel_transfer_uses_jwt_actor_and_reason',
            'test_complete_transfer_uses_jwt_actor',
            'test_create_batch_uses_authenticated_clinic',
            'test_create_item_uses_authenticated_clinic_and_staff',
            'test_create_movement_uses_authenticated_actor',
            'test_create_supplier_defaults_to_authenticated_clinic',
            'test_create_transfer_uses_jwt_source_and_requester',
            'test_current_staff_uses_authenticated_user',
            'test_expiring_batches_forwards_days_and_pagination',
            'test_get_batch_success',
            'test_get_item_not_found',
            'test_get_item_success',
            'test_list_batches_forwards_pagination',
            'test_list_batches_success',
            'test_list_items_forwards_filters_and_pagination',
            'test_list_items_rejects_invalid_pagination[page=-1]',
            'test_list_items_rejects_invalid_pagination[page=0]',
            'test_list_items_rejects_invalid_pagination[per_page=0]',
            'test_list_items_rejects_invalid_pagination[per_page=501]',
            'test_list_items_rejects_unknown_query_parameter',
            'test_list_items_success',
            'test_list_movements_forwards_pagination',
            'test_list_movements_success',
            'test_list_suppliers_forwards_pagination',
            'test_list_suppliers_success',
            'test_list_transfers_forwards_status_and_pagination',
            'test_list_transfers_success',
            'test_service_errors_are_mapped[conflict-409]',
            'test_service_errors_are_mapped[notfound-404]',
            'test_service_errors_are_mapped[validation-400]',
            'test_update_item_success',
        ),
        '/app/tests/modules/lab/test_lab_route.py': (
            'test_cancel_order_allows_empty_body',
            'test_cancel_order_has_no_client_controlled_staff_identity',
            'test_cancel_order_passes_optional_reason',
            'test_cancel_order_rejects_client_actor',
            'test_cancel_order_rejects_long_reason',
            'test_cancel_order_success',
            'test_collect_sample_accepts_empty_body',
            'test_collect_sample_has_no_client_controlled_staff_identity',
            'test_collect_sample_maps_conflict',
            'test_collect_sample_rejects_client_actor',
            'test_collect_sample_success',
            'test_complete_order_success',
            'test_create_lab_order_rejects_client_actor',
            'test_create_lab_order_rejects_client_clinic',
            'test_create_lab_order_rejects_duplicate_test_ids',
            'test_create_lab_order_rejects_invalid_test_id',
            'test_create_lab_order_success',
            'test_create_lab_test_ignores_no_client_clinic_field',
            'test_create_lab_test_passes_all_schema_fields',
            'test_create_lab_test_rejects_client_clinic_id',
            'test_create_lab_test_rejects_invalid_critical_range',
            'test_create_lab_test_rejects_negative_price',
            'test_create_lab_test_rejects_unknown_field',
            'test_create_lab_test_success',
            'test_create_order_has_no_client_controlled_staff_identity',
            'test_enter_result_converts_enum_input',
            'test_enter_result_maps_conflict',
            'test_enter_result_rejects_client_actor',
            'test_enter_result_rejects_empty_value',
            'test_enter_result_rejects_unknown_field',
            'test_enter_result_success',
            'test_get_lab_order_maps_domain_errors[exception0-404]',
            'test_get_lab_order_maps_domain_errors[exception1-409]',
            'test_get_lab_order_maps_domain_errors[exception2-422]',
            'test_get_lab_test_maps_not_found',
            'test_get_lab_test_success',
            'test_link_equipment_rejects_missing_reference',
            'test_link_equipment_rejects_unknown_field',
            'test_link_equipment_success',
            'test_list_lab_tests_forwards_filters_and_pagination',
            'test_list_lab_tests_rejects_invalid_pagination[page=-1]',
            'test_list_lab_tests_rejects_invalid_pagination[page=0]',
            'test_list_lab_tests_rejects_invalid_pagination[per_page=-1]',
            'test_list_lab_tests_rejects_invalid_pagination[per_page=0]',
            'test_list_lab_tests_rejects_invalid_pagination[per_page=501]',
            'test_list_lab_tests_rejects_unknown_query',
            'test_list_lab_tests_success',
            'test_process_sample_has_no_client_controlled_staff_identity',
            'test_process_sample_rejects_client_actor',
            'test_process_sample_success',
            'test_pydantic_validation_returns_consistent_shape',
            'test_unexpected_exception_is_not_exposed',
            'test_update_lab_test_allows_partial_fields',
            'test_update_lab_test_rejects_client_clinic',
            'test_update_lab_test_success',
            'test_update_lab_test_uses_exclude_unset',
            'test_verify_results_accepts_empty_body',
            'test_verify_results_has_no_client_controlled_staff_identity',
            'test_verify_results_rejects_client_actor',
            'test_verify_results_success',
        ),
        '/app/tests/modules/nursing/test_care_team_routes.py': (
            'test_admin_assigns_both_roles_and_clinicians_can_read',
            'test_assignment_route_creates_one_scoped_case_chat_for_primary_doctor',
            'test_cross_tenant_context_is_not_disclosed',
            'test_discharged_admission_not_reported_as_current_responsibility',
            'test_explicit_end_keeps_history_and_removes_current_owner',
            'test_inactive_primary_clinician_makes_responsibility_unconfirmed',
            'test_invalid_clinician_role_rejected_by_service',
            'test_stale_replace_is_denied_and_successful_replace_retains_history',
            'test_strict_payload_validation_rejects_unknown_and_string_ids',
            'test_unassigned_response_is_explicit_and_never_inferred',
        ),
        '/app/tests/modules/nursing/test_ct4a2_route_tenant_negative_matrix.py': (
            'test_acknowledgement_route_replay_preserves_one_assignment_transfer',
            'test_clinic_admin_is_not_implicitly_a_case_chat_participant',
            'test_discharged_admission_blocks_handoff_at_http_boundary',
            'test_foreign_admin_cannot_write_local_primary_assignment',
            'test_foreign_nurse_cannot_acknowledge_local_ready_handoff',
            'test_foreign_tenant_cannot_read_admission_responsibility[care-team/assignment-history]',
            'test_foreign_tenant_cannot_read_admission_responsibility[care-team]',
            'test_foreign_tenant_cannot_read_nursing_handoff[/summary]',
            'test_foreign_tenant_cannot_read_nursing_handoff[]',
            'test_foreign_user_cannot_read_local_case_conversation',
            'test_missing_active_primary_nurse_blocks_handoff_at_http_boundary',
            'test_ready_but_not_yet_acknowledged_nurse_cannot_read_case_chat',
            'test_removed_primary_nurse_cannot_access_chat_while_sync_is_pending[GET]',
            'test_removed_primary_nurse_cannot_access_chat_while_sync_is_pending[POST]',
            'test_route_rejects_unexpected_handoff_id_without_write',
            'test_stale_clinician_chat_denied_on_discharge_without_sync',
            'test_stale_manually_accepted_staff_still_denied_at_chat_http_guard',
            'test_wrong_nurse_jwt_cannot_acknowledge_other_nurses_handoff',
        ),
        '/app/tests/modules/nursing/test_nursing_route_contract.py': (
            'test_cancel_task_requires_reason_and_maps_it',
            'test_create_care_plan_maps_only_authoritative_context',
            'test_create_task_maps_assignee_priority_and_due_at',
            'test_doctor_can_read_but_cannot_write_nursing_api',
            'test_handoff_create_ready_acknowledge_contract',
            'test_note_create_update_and_sign_routes_map_service_calls',
        ),
        '/app/tests/modules/pharmacy/test_pharmacy_route.py': (
            'test_activate_drug_success',
            'test_cancel_dispense_record_is_tenant_scoped',
            'test_cancel_dispense_record_rejects_unknown_fields',
            'test_cancel_dispense_record_success',
            'test_cancel_dispense_rejects_non_object_json',
            'test_create_batch_rejects_client_clinic_id',
            'test_create_batch_rejects_invalid_payload[payload0]',
            'test_create_batch_rejects_invalid_payload[payload1]',
            'test_create_batch_rejects_invalid_payload[payload2]',
            'test_create_batch_rejects_invalid_payload[payload3]',
            'test_create_batch_rejects_invalid_payload[payload4]',
            'test_create_batch_rejects_invalid_payload[payload5]',
            'test_create_batch_rejects_invalid_payload[payload6]',
            'test_create_batch_rejects_non_object_json',
            'test_create_batch_success',
            'test_create_dispense_record_derives_actor_from_auth',
            'test_create_dispense_record_rejects_client_actor',
            'test_create_dispense_record_rejects_client_clinic_id',
            'test_create_dispense_record_rejects_invalid_payload[payload0]',
            'test_create_dispense_record_rejects_invalid_payload[payload1]',
            'test_create_dispense_record_rejects_invalid_payload[payload2]',
            'test_create_dispense_record_rejects_invalid_payload[payload3]',
            'test_create_dispense_record_rejects_invalid_payload[payload4]',
            'test_create_dispense_record_rejects_invalid_payload[payload5]',
            'test_create_dispense_record_rejects_unknown_fields',
            'test_create_dispense_record_success',
            'test_create_dispense_rejects_non_object_json',
            'test_create_drug_rejects_client_clinic_id',
            'test_create_drug_rejects_invalid_payload[payload0]',
            'test_create_drug_rejects_invalid_payload[payload1]',
            'test_create_drug_rejects_invalid_payload[payload2]',
            'test_create_drug_rejects_invalid_payload[payload3]',
            'test_create_drug_rejects_invalid_payload[payload4]',
            'test_create_drug_rejects_invalid_payload[payload5]',
            'test_create_drug_rejects_invalid_payload[payload6]',
            'test_create_drug_rejects_non_object_json',
            'test_create_drug_rejects_unknown_fields',
            'test_create_drug_success',
            'test_deactivate_drug_success',
            'test_dispense_response_has_expected_shape',
            'test_expiring_batches_response_has_paginated_shape',
            'test_get_batch_maps_domain_errors[exception0-404]',
            'test_get_batch_maps_domain_errors[exception1-409]',
            'test_get_batch_maps_domain_errors[exception2-422]',
            'test_get_batch_response_has_expected_shape',
            'test_get_batch_success',
            'test_get_dispense_record_is_tenant_scoped',
            'test_get_dispense_record_maps_domain_errors[exception0-404]',
            'test_get_dispense_record_maps_domain_errors[exception1-409]',
            'test_get_dispense_record_maps_domain_errors[exception2-422]',
            'test_get_dispense_record_success',
            'test_get_drug_forwards_authenticated_clinic',
            'test_get_drug_maps_domain_errors[exception0-404]',
            'test_get_drug_maps_domain_errors[exception1-409]',
            'test_get_drug_maps_domain_errors[exception2-422]',
            'test_get_drug_response_has_expected_shape',
            'test_get_drug_success',
            'test_get_stock_summary_success',
            'test_list_batches_can_exclude_expired',
            'test_list_batches_forwards_pagination',
            'test_list_batches_rejects_invalid_pagination[page=-1]',
            'test_list_batches_rejects_invalid_pagination[page=0]',
            'test_list_batches_rejects_invalid_pagination[per_page=-1]',
            'test_list_batches_rejects_invalid_pagination[per_page=0]',
            'test_list_batches_rejects_invalid_pagination[per_page=501]',
            'test_list_batches_response_has_paginated_shape',
            'test_list_batches_success',
            'test_list_dispense_records_for_prescription_forwards_pagination',
            'test_list_dispense_records_for_prescription_success',
            'test_list_dispense_records_rejects_invalid_pagination[page=-1]',
            'test_list_dispense_records_rejects_invalid_pagination[page=0]',
            'test_list_dispense_records_rejects_invalid_pagination[per_page=-1]',
            'test_list_dispense_records_rejects_invalid_pagination[per_page=0]',
            'test_list_dispense_records_rejects_invalid_pagination[per_page=501]',
            'test_list_dispense_records_response_has_paginated_shape',
            'test_list_drugs_default_excludes_inactive',
            'test_list_drugs_forwards_pagination',
            'test_list_drugs_include_inactive_true',
            'test_list_drugs_rejects_invalid_pagination[page=-1]',
            'test_list_drugs_rejects_invalid_pagination[page=0]',
            'test_list_drugs_rejects_invalid_pagination[per_page=-1]',
            'test_list_drugs_rejects_invalid_pagination[per_page=0]',
            'test_list_drugs_rejects_invalid_pagination[per_page=501]',
            'test_list_drugs_response_has_paginated_shape',
            'test_list_drugs_success',
            'test_list_expiring_batches_forwards_days',
            'test_list_expiring_batches_forwards_pagination',
            'test_list_expiring_batches_rejects_invalid_days[-10]',
            'test_list_expiring_batches_rejects_invalid_days[-1]',
            'test_list_expiring_batches_rejects_invalid_days[abc]',
            'test_list_expiring_batches_rejects_invalid_pagination[page=-1]',
            'test_list_expiring_batches_rejects_invalid_pagination[page=0]',
            'test_list_expiring_batches_rejects_invalid_pagination[per_page=-1]',
            'test_list_expiring_batches_rejects_invalid_pagination[per_page=0]',
            'test_list_expiring_batches_rejects_invalid_pagination[per_page=501]',
            'test_list_expiring_batches_success',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/batches/1]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/batches/expiring]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/dispense/1]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/drugs/1/batches]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/drugs/1/stock-summary]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/drugs/1]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/drugs]',
            'test_pharmacist_can_read_pharmacy_resources[/api/v1/pharmacy/prescriptions/1/dispense-records]',
            'test_stock_summary_response_has_expected_shape',
            'test_unexpected_exception_does_not_expose_secret',
            'test_update_drug_rejects_client_clinic_id',
            'test_update_drug_rejects_non_object_json',
            'test_update_drug_rejects_unknown_fields',
            'test_update_drug_success',
        ),
        '/app/tests/modules/prescription/test_structured_medication_order_route_contract.py': (
            'test_legacy_create_route_preserves_old_item_payload_shape',
            'test_route_accepts_valid_prn_contract',
            'test_route_rejects_client_controlled_ordered_at',
            'test_route_rejects_prn_without_reason',
            'test_structured_create_route_forwards_and_serializes_contract',
        ),
        '/app/tests/modules/staff/test_staff_suspension_enforcement.py': (
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/ambulance/trips?page=1&per_page=50-paramedic]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/appointments/patient/{patient_id}-doctor]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/consultations/patient/{patient_id}-doctor]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/lab/tests-doctor]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/patients/{patient_id}-doctor]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/pharmacy/drugs-pharmacist]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/prescriptions/patients/{patient_id}-doctor]',
            'test_active_staff_can_still_access_clinical_read_routes[/api/v1/wards-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/ambulance/trips?page=1&per_page=50-None-paramedic]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/lab/tests-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/patients/{patient_id}-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/pharmacy/drugs-None-pharmacist]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/prescriptions/patients/{patient_id}-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-GET-/api/v1/wards-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-POST-/api/v1/appointments/-json_body2-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[suspended-POST-/api/v1/consultations/-json_body1-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/ambulance/trips?page=1&per_page=50-None-paramedic]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/lab/tests-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/patients/{patient_id}-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/pharmacy/drugs-None-pharmacist]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/prescriptions/patients/{patient_id}-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-GET-/api/v1/wards-None-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-POST-/api/v1/appointments/-json_body2-doctor]',
            'test_inactive_staff_with_fresh_jwt_cannot_access_clinical_routes[terminated-POST-/api/v1/consultations/-json_body1-doctor]',
            'test_user_without_linked_staff_record_keeps_existing_role_access',
        ),
        '/app/tests/modules/surgery/test_legacy_surgery_procedure_safety.py': (
            'test_non_surgical_cancel_http_preserved',
            'test_non_surgical_consent_and_completion_http_preserved',
            'test_surgical_case_cannot_be_orphaned_by_legacy_cancel',
            'test_surgical_legacy_complete_route_fails_closed',
            'test_surgical_legacy_consent_route_fails_closed',
        ),
        '/app/tests/modules/surgery/test_surgery_b_http_contracts.py': (
            'test_checklist_reconciliation_does_not_enable_signout',
            'test_consent_bytes_transient_canonical_and_actor_bound',
            'test_doctor_booking_uses_authenticated_staff_and_clinic',
            'test_idempotency_header_rejected_without_claiming_safe_replay',
            'test_only_admin_may_record_professional_privilege',
            'test_preanesthesia_actor_is_not_request_supplied',
            'test_reconciliation_get_requires_case_scope_and_hides_narratives',
            'test_reconciliation_status_lists_require_case_scope',
            'test_report_signatures_reconciles_after_scope_check',
            'test_report_signing_requires_service_and_strict_version',
            'test_reschedule_strict_input_rejected_before_service[invalid0]',
            'test_reschedule_strict_input_rejected_before_service[invalid1]',
            'test_reschedule_strict_input_rejected_before_service[invalid2]',
            'test_signout_not_exposed_and_phase_role_bound',
        ),
        '/app/tests/modules/surgery/test_surgery_read_only_dashboard.py': (
            'test_assigned_anesthetist_can_view',
            'test_assigned_counting_nurse_can_view',
            'test_case_before_journal_is_visible_to_creator',
            'test_case_detail_is_pure_read_without_surgical_case_version_change',
            'test_case_without_journal_displays_incomplete_documentation',
            'test_clinic_admin_can_view_case_detail',
            'test_clinic_admin_can_view_clinic_dashboard',
            'test_clinical_reference_count_uses_existing_s10_source',
            'test_dashboard_is_read_only_and_does_not_complete_surgery',
            'test_doctor_dashboard_exposes_documentation_not_execution',
            'test_foreign_clinic_admin_cannot_read_patient_case',
            'test_foreign_clinic_admin_sees_only_own_empty_dashboard',
            'test_invalid_dashboard_limit_rejected[?limit=-1]',
            'test_invalid_dashboard_limit_rejected[?limit=0]',
            'test_invalid_dashboard_limit_rejected[?limit=51]',
            'test_invalid_dashboard_limit_rejected[?limit=9999]',
            'test_invalid_dashboard_offset_rejected[?offset=-1]',
            'test_invalid_dashboard_offset_rejected[?offset=1.5]',
            'test_invalid_dashboard_offset_rejected[?offset=5001]',
            'test_invalid_dashboard_offset_rejected[?offset=xyz]',
            'test_limit_one_and_offset_zero',
            'test_new_unassigned_clinic_nurse_cannot_read_detail',
            'test_pagination_does_not_expose_extra_cases',
            'test_receiving_pacu_nurse_can_view',
            'test_surgeon_case_detail_is_correctly_scoped',
            'test_tampered_journal_fails_closed',
            'test_tampered_operative_report_fails_closed',
            'test_tampered_pacu_packet_fails_closed',
            'test_unassigned_same_clinic_doctor_cannot_read_detail',
            'test_unassigned_same_clinic_doctor_sees_no_case',
            'test_unknown_case_is_not_exposed',
        ),
        '/app/tests/modules/ward/test_ward_route.py': (
            'test_admission_response_contains_expected_fields',
            'test_admit_from_reservation_route_missing_reservation',
            'test_admit_from_reservation_route_rejects_invalid_payload',
            'test_admit_from_reservation_route_success',
            'test_admit_patient_route_rejects_client_staff_override',
            'test_admit_patient_route_success',
            'test_cancel_reservation_route_rejects_invalid_payload',
            'test_cancel_reservation_route_success',
            'test_current_patient_admission_route_success',
            'test_discharge_patient_route_allows_no_reason',
            'test_discharge_patient_route_missing_admission',
            'test_discharge_patient_route_rejects_invalid_payload',
            'test_discharge_patient_route_success',
            'test_get_admission_route_success',
            'test_get_bed_active_reservation_route_success',
            'test_get_patient_active_reservation_route_success',
            'test_get_reservation_route_success',
            'test_reservation_response_contains_expected_fields',
            'test_reserve_bed_route_maps_service_conflict',
            'test_reserve_bed_route_rejects_unknown_fields',
            'test_reserve_bed_route_success',
            'test_transfer_bed_route_rejects_invalid_payload',
            'test_transfer_bed_route_rejects_unknown_fields',
            'test_transfer_bed_route_success',
        ),
    }
    if any(path.endswith(tail) and request.node.name in names for tail, names in _r13_bound_cases.items()):
        return True
    # REG-BASE R12: existing issuer and FK-linked grants, exact outstanding test identities only.
    _r12_bound_cases = {'/app/tests/modules/department/test_department_route.py': ('test_create_department_route', 'test_department_route_enforces_tenant_isolation', 'test_department_route_rejects_duplicate_code', 'test_department_status_route', 'test_list_departments_route', 'test_update_department_route'), '/app/tests/modules/hie/test_hie_route.py': ('test_clinical_data_query_allowed_for_hie_view_roles[admin]', 'test_clinical_data_query_allowed_for_hie_view_roles[doctor]', 'test_clinical_data_query_allowed_for_hie_view_roles[lab_technician]', 'test_clinical_data_query_allowed_for_hie_view_roles[nurse]', 'test_clinical_data_query_allowed_for_hie_view_roles[pharmacist]', 'test_clinical_data_query_uses_authenticated_user_context', 'test_create_integration_success', 'test_create_integration_uses_authenticated_clinic', 'test_domain_validation_error_is_handled', 'test_get_integration_allowed_for_hie_view_roles[doctor]', 'test_get_integration_allowed_for_hie_view_roles[lab_technician]', 'test_get_integration_allowed_for_hie_view_roles[nurse]', 'test_get_integration_allowed_for_hie_view_roles[pharmacist]', 'test_get_integration_success', 'test_get_submissions_accepts_maximum_per_page', 'test_get_submissions_serializes_submission_fields', 'test_get_submissions_success', 'test_patient_query_allowed_for_hie_view_roles[admin]', 'test_patient_query_allowed_for_hie_view_roles[doctor]', 'test_patient_query_allowed_for_hie_view_roles[lab_technician]', 'test_patient_query_allowed_for_hie_view_roles[nurse]', 'test_patient_query_allowed_for_hie_view_roles[pharmacist]', 'test_patient_query_passes_explicit_integration_id', 'test_patient_query_uses_authenticated_user_context', 'test_update_integration_normalizes_provider', 'test_update_integration_success'), '/app/tests/modules/reports/test_reports_route.py': ('test_create_report_accepts_date_filters', 'test_create_report_accepts_empty_json_body_as_validation_failure', 'test_create_report_defaults_format_to_csv', 'test_create_report_does_not_leak_internal_exception', 'test_create_report_handles_domain_error', 'test_create_report_handles_unexpected_service_error', 'test_create_report_passes_filters_to_service', 'test_create_report_rejects_invalid_active_only', 'test_create_report_rejects_invalid_report_format[]', 'test_create_report_rejects_invalid_report_format[docx]', 'test_create_report_rejects_invalid_report_format[invalid]', 'test_create_report_rejects_invalid_report_format[json]', 'test_create_report_rejects_invalid_report_type[]', 'test_create_report_rejects_invalid_report_type[does_not_exist]', 'test_create_report_rejects_invalid_report_type[invalid]', 'test_create_report_rejects_non_object_json', 'test_create_report_rejects_reversed_filter_dates', 'test_create_report_rejects_unknown_fields', 'test_create_report_rejects_unknown_filter', 'test_create_report_requires_report_type', 'test_create_report_success', 'test_create_report_uses_authenticated_clinic', 'test_generation_role_is_allowed[accountant]', 'test_generation_role_is_allowed[admin]', 'test_generation_role_is_allowed[doctor]', 'test_generation_role_is_allowed[lab_technician]', 'test_generation_role_is_allowed[nurse]', 'test_generation_role_is_allowed[pharmacist]', 'test_generation_role_is_allowed[receptionist]', 'test_get_reports_handles_domain_error', 'test_get_reports_handles_unexpected_service_error', 'test_get_reports_non_admin_is_scoped_to_authenticated_clinic', 'test_get_reports_passes_query_filters', 'test_get_reports_success', 'test_get_single_report_handles_domain_error', 'test_get_single_report_handles_not_found', 'test_get_single_report_handles_unexpected_service_error', 'test_get_single_report_passes_path_id_to_service[10]', 'test_get_single_report_passes_path_id_to_service[1]', 'test_get_single_report_passes_path_id_to_service[999999]', 'test_get_single_report_success', 'test_view_role_can_access_single_report_route[accountant]', 'test_view_role_can_access_single_report_route[admin]', 'test_view_role_can_access_single_report_route[doctor]', 'test_view_role_can_access_single_report_route[lab_technician]', 'test_view_role_can_access_single_report_route[nurse]', 'test_view_role_can_access_single_report_route[pharmacist]', 'test_view_role_can_access_single_report_route[receptionist]', 'test_view_role_is_allowed[accountant]', 'test_view_role_is_allowed[admin]', 'test_view_role_is_allowed[doctor]', 'test_view_role_is_allowed[lab_technician]', 'test_view_role_is_allowed[nurse]', 'test_view_role_is_allowed[pharmacist]', 'test_view_role_is_allowed[receptionist]'), '/app/tests/modules/settings/test_clinic_settings_route.py': ('test_admin_can_create_integration', 'test_admin_can_create_settings', 'test_client_cannot_choose_another_clinic', 'test_client_cannot_choose_another_clinic_for_integration', 'test_create_integration_rejects_duplicate_provider', 'test_create_integration_rejects_invalid_payload', 'test_create_integration_success', 'test_delete_integration_success', 'test_disable_integration_success', 'test_enable_integration_success', 'test_get_integration_by_id_prevents_cross_clinic_access', 'test_get_integration_by_id_success', 'test_get_integration_by_provider_success', 'test_integration_routes_are_scoped_to_authenticated_clinic', 'test_list_integrations_empty_returns_zero_pages', 'test_list_integrations_include_disabled', 'test_list_integrations_out_of_range_page_returns_empty', 'test_list_integrations_pagination_second_page', 'test_list_integrations_provider_filter', 'test_list_integrations_provider_filter_with_pagination', 'test_list_integrations_rejects_invalid_page', 'test_list_integrations_rejects_invalid_per_page', 'test_list_integrations_rejects_invalid_provider', 'test_list_integrations_rejects_per_page_above_maximum', 'test_list_integrations_returns_pagination_metadata', 'test_list_integrations_scoped_to_authenticated_clinic', 'test_list_integrations_success', 'test_rotate_integration_credentials_success', 'test_rotate_integration_rejects_missing_credentials', 'test_settings_are_scoped_to_authenticated_users_clinic', 'test_update_integration_credentials_are_not_returned', 'test_update_integration_success', 'test_view_role_can_get_settings', 'test_view_role_can_list_integrations'), '/app/tests/modules/staff/test_staff_department_route.py': ('test_update_staff_department_assigns_department', 'test_update_staff_department_can_clear', 'test_update_staff_department_rejects_invalid_department', 'test_update_staff_department_switches_primary_membership'), '/app/tests/modules/staff/test_staff_department_routes.py': ('test_assign_staff_department_route', 'test_list_department_staff_route', 'test_list_staff_departments_can_include_ended', 'test_list_staff_departments_route', 'test_remove_staff_department_route_ends_membership', 'test_set_primary_department_route', 'test_staff_department_route_enforces_tenant_isolation'), '/app/tests/modules/staff/test_staff_route.py': ('test_approve_excuse_does_not_require_json_body', 'test_approve_excuse_domain_error_is_returned', 'test_approve_excuse_success', 'test_approve_leave_success', 'test_change_staff_status_success', 'test_create_excuse_success', 'test_create_excuse_with_document_url', 'test_create_excuse_with_leave_request', 'test_create_staff_cannot_override_authenticated_clinic', 'test_create_staff_forwards_user_id', 'test_create_staff_success', 'test_excuse_domain_error_is_returned', 'test_get_foreign_excuse_is_hidden_from_non_admin', 'test_get_foreign_leave_request_is_hidden_from_non_admin', 'test_get_own_excuse_success', 'test_get_own_leave_request_success', 'test_get_staff_success', 'test_get_staff_uses_authenticated_clinic', 'test_leave_domain_error_is_returned', 'test_reject_excuse_domain_error_is_returned', 'test_reject_excuse_null_reason_is_accepted', 'test_reject_excuse_success', 'test_reject_leave_blank_reason_is_accepted_by_schema', 'test_reject_leave_success', 'test_request_leave_success', 'test_staff_domain_errors_are_returned[change_staff_status-patch-/api/v1/staff/1/status-json2]', 'test_staff_domain_errors_are_returned[create_staff-post-/api/v1/staff-json0]', 'test_staff_domain_errors_are_returned[update_staff-patch-/api/v1/staff/1-json1]', 'test_update_staff_success', 'test_update_staff_uses_exclude_unset'), '/app/tests/modules/ward/test_ward_route.py': ('test_add_bed_route_maps_conflict_error', 'test_add_bed_route_missing_ward', 'test_add_bed_route_success', 'test_cancel_reservation_route_missing', 'test_create_ward_route_maps_domain_error', 'test_create_ward_route_rejects_client_clinic_override', 'test_create_ward_route_rejects_invalid_payload', 'test_create_ward_route_success', 'test_current_patient_admission_route_returns_404_when_missing', 'test_get_admission_route_missing', 'test_get_admission_route_rejects_foreign_admission', 'test_get_bed_active_reservation_route_returns_404_when_missing', 'test_get_bed_route_missing', 'test_get_bed_route_rejects_foreign_bed', 'test_get_bed_route_success', 'test_get_patient_active_reservation_route_returns_404_when_missing', 'test_get_reservation_route_missing', 'test_get_ward_occupancy_route_missing_ward', 'test_get_ward_occupancy_route_success', 'test_get_ward_route_enforces_clinic_isolation', 'test_get_ward_route_maps_not_found_error', 'test_get_ward_route_maps_validation_error', 'test_get_ward_route_missing', 'test_get_ward_route_success', 'test_receptionist_can_view_wards', 'test_reservation_route_requires_linked_staff', 'test_set_bed_maintenance_route_restores_bed', 'test_set_bed_maintenance_route_success', 'test_transfer_bed_route_missing_admission', 'test_update_ward_route_maps_domain_error', 'test_update_ward_route_missing', 'test_update_ward_route_rejects_duplicate_name', 'test_update_ward_route_success')}
    if any(path.endswith(tail) and request.node.name in names for tail, names in _r12_bound_cases.items()):
        return True
    if any(path.endswith(tail) and request.node.name in names for tail, names in _SELECT01_B1_R04_BOUND_CASES.items()):
        return True
    if any(path.endswith(tail) and request.node.name in names
           for tail, names in (*_UR03_R02_BOUND_CASES.items(), *_UR03_R02C_BOUND_CASES.items(), *_UR03_R02D_BOUND_CASES.items(), *_UR03_R02E_BOUND_CASES.items(), *_UR03_R02H_BOUND_CASES.items())):
        return True
    if any(path.endswith(tail) for tail in _GAPB_LEGACY_AUTH_MODULES):
        return True
    name = request.node.name.split('[', 1)[0]
    return any(
        path.endswith(tail) and name in names
        for tail, names in (*_GAP05_BOUND_READ_CASES.items(), *_BB01_BOUND_ROUTE_CASES.items(), *_CHAT_F_BOUND_PAYROLL_CASES.items(), *_UR03_R01_BOUND_CASES.items())
    )


@pytest.fixture()
def auth_headers_for(app, request):
    def _make(user, role=None, clinic_context_id=None):
        claim_role = (
            role
            if role is not None
            else user.role
        )

        if hasattr(claim_role, "value"):
            claim_role = claim_role.value

        if (
            _gapb_legacy_auth_target(request)
            and user.role.value != "super_admin"
            and user.clinic_id is not None
            and claim_role == user.role.value
            and (clinic_context_id is None or clinic_context_id == user.clinic_id)
        ):
            # This path uses the real GAP-B issuer and verifies explicit
            # server-side grants, never a hand-crafted trusted JWT claim.
            from app.core.auth.user.services.user_service import issue_auth_tokens
            with app.test_request_context():
                pair = issue_auth_tokens(user, clinic_context_id=user.clinic_id)
            return {"Authorization": "Bearer " + pair["access_token"]}

        claims = {
            "role": claim_role,
            "token_version": user.token_version,
        }
        if _gapb_legacy_auth_target(request) and user.clinic_id is not None and user.role.value != "super_admin":
            # Foreign or forged clinic-context claims remain invalid at JWT
            # verification, rather than silently receiving a clinic grant.
            from app.modules.clinic.models.clinic_model import Clinic
            from app.extensions import db as _gapb_db
            actual_clinic = _gapb_db.session.get(Clinic, user.clinic_id)
            if actual_clinic is not None:
                claims["tenant_id"] = str(actual_clinic.organization_id)

        if clinic_context_id is not None:
            claims["clinic_context_id"] = clinic_context_id

        with app.test_request_context():
            token = create_access_token(
                identity=str(user.id),
                additional_claims=claims,
            )

        return {
            "Authorization": f"Bearer {token}",
        }

    return _make


@pytest.fixture()
def make_auth_headers(auth_headers_for):
    def _make(user, role=None):
        return auth_headers_for(
            user,
            role=role,
        )

    return _make


# ============================================================================
# CLINIC
# ============================================================================


@pytest.fixture()
def make_clinic(db):
    from app.core.enums.clinic_enums import ClinicStatus
    from app.modules.clinic.models.clinic_model import Clinic

    counter = {"n": 0}

    synthetic_owner = {"id": None}

    def _make(**overrides):
        counter["n"] += 1

        if "organization_id" not in overrides:
            if synthetic_owner["id"] is None:
                from uuid import uuid4
                from app.modules.clinic.models.organization_model import HospitalOrganization
                owner = HospitalOrganization(
                    id=uuid4(), name="Legacy fixture owned test organization",
                )
                db.session.add(owner)
                db.session.flush()
                synthetic_owner["id"] = owner.id
            overrides["organization_id"] = synthetic_owner["id"]

        overrides.setdefault(
            "name",
            f"Test Clinic {counter['n']}",
        )

        overrides.setdefault(
            "ai_credits",
            5,
        )

        overrides.setdefault(
            "status",
            ClinicStatus.ACTIVE,
        )

        clinic = Clinic(**overrides)

        db.session.add(clinic)
        db.session.flush()

        return clinic

    return _make


@pytest.fixture()
def clinic(make_clinic):
    return make_clinic()


@pytest.fixture()
def suspended_clinic(make_clinic):
    from app.core.enums.clinic_enums import ClinicStatus

    return make_clinic(
        name="Suspended Clinic",
        status=ClinicStatus.SUSPENDED,
    )


# ============================================================================
# USER
# ============================================================================


@pytest.fixture()
def make_user(db, request):
    from app.core.auth.user.models.user_model import User
    from app.core.enums.role_enums import Role

    counter = {"n": 0}

    def _make(
        clinic=None,
        role=Role.ADMIN,
        is_active=True,
        password="supersecret",
        **overrides,
    ):
        counter["n"] += 1

        overrides.setdefault(
            "email",
            f"user{counter['n']}@test.com",
        )

        user = User(
            clinic_id=(
                clinic.id
                if clinic is not None
                else None
            ),
            role=role,
            is_active=is_active,
            **overrides,
        )

        user.set_password(password)

        db.session.add(user)
        db.session.flush()

        if (
            _gapb_legacy_auth_target(request)
            and clinic is not None and user.is_active
            and user.role.value != "super_admin"
            and clinic.organization_id is not None
        ):
            # Provision BOTH genuine GAP-B FK-linked grants. Never provision
            # implicit access for production, other test modules, or users
            # without an assigned clinic.
            from app.modules.clinic.models.organization_model import (
                TenantMembership, ClinicMembership,
            )
            tenant = db.session.execute(db.select(TenantMembership).where(
                TenantMembership.user_id == user.id,
                TenantMembership.organization_id == clinic.organization_id,
            )).scalar_one_or_none()
            if tenant is None:
                db.session.add(TenantMembership(
                    user_id=user.id, organization_id=clinic.organization_id,
                    role='member', is_active=True, status='active',
                ))
                db.session.flush()  # Composite parent MUST exist first.
            grant = db.session.execute(db.select(ClinicMembership).where(
                ClinicMembership.user_id == user.id,
                ClinicMembership.clinic_id == clinic.id,
            )).scalar_one_or_none()
            if grant is None:
                db.session.add(ClinicMembership(
                    user_id=user.id, organization_id=clinic.organization_id,
                    clinic_id=clinic.id, role=user.role.value, is_active=True,
                ))
                db.session.flush()

        return user

    return _make


@pytest.fixture()
def user(make_user, clinic, request):
    from app.core.enums.role_enums import Role

    # Worker delivery requires both real memberships and an active linked
    # staff profile. Only the exact reviewed recipient cases use this actor.
    if _ur03_r02e_exact(request, _UR03_R02E_DELIVERY_STAFF_CASES):
        make_staff = request.getfixturevalue('make_staff')
        return make_staff(clinic, role=Role.ADMIN,
                          user_overrides={'email': 'admin@test.com'}).user

    return make_user(
        clinic,
        role=Role.ADMIN,
        email="admin@test.com",
    )


# ============================================================================
# SETTINGS
# ============================================================================


@pytest.fixture()
def make_clinic_settings(db_session):
    from app.modules.settings.models.clinic_settings import (
        ClinicSettings,
    )

    def _make(
        clinic,
        language="en",
        date_format="YYYY-MM-DD",
        time_format="24h",
        notification_preferences=None,
        feature_flags=None,
        operational_preferences=None,
        security_preferences=None,
        system_preferences=None,
        is_enabled=True,
        version=1,
        **overrides,
    ):
        settings = ClinicSettings(
            clinic_id=clinic.id,
            language=language,
            date_format=date_format,
            time_format=time_format,
            notification_preferences=(
                {}
                if notification_preferences is None
                else notification_preferences
            ),
            feature_flags=(
                {}
                if feature_flags is None
                else feature_flags
            ),
            operational_preferences=(
                {}
                if operational_preferences is None
                else operational_preferences
            ),
            security_preferences=(
                {}
                if security_preferences is None
                else security_preferences
            ),
            system_preferences=(
                {}
                if system_preferences is None
                else system_preferences
            ),
            is_enabled=is_enabled,
            version=version,
            **overrides,
        )

        db_session.add(settings)
        db_session.flush()

        return settings

    return _make


@pytest.fixture()
def clinic_settings(
    make_clinic_settings,
    clinic,
):
    return make_clinic_settings(clinic)


@pytest.fixture()
def disabled_clinic_settings(
    make_clinic_settings,
    clinic,
):
    return make_clinic_settings(
        clinic,
        is_enabled=False,
    )


# ============================================================================
# NOTIFICATION
# ============================================================================


@pytest.fixture()
def make_notification(db_session):
    def _make_notification(
        *,
        clinic_id,
        user_id,
        title="Test Notification",
        message="This is a test notification.",
        notification_type=NotificationType.SYSTEM,
        priority=NotificationPriority.NORMAL,
        channel=NotificationChannel.IN_APP,
        status=NotificationStatus.PENDING,
        reference_type=None,
        reference_id=None,
        is_read=False,
        read_at=None,
        sent_at=None,
        delivered_at=None,
        failed_at=None,
        error_message=None,
        retry_count=0,
        created_at=None,
        updated_at=None,
    ):
        notification = Notification(
            clinic_id=clinic_id,
            user_id=user_id,
            title=title,
            message=message,
            notification_type=notification_type,
            priority=priority,
            channel=channel,
            status=status,
            reference_type=reference_type,
            reference_id=reference_id,
            is_read=is_read,
            read_at=read_at,
            sent_at=sent_at,
            delivered_at=delivered_at,
            failed_at=failed_at,
            error_message=error_message,
            retry_count=retry_count,
            created_at=created_at,
            updated_at=updated_at,
        )

        db_session.add(notification)
        db_session.flush()

        return notification

    return _make_notification


@pytest.fixture()
def notification(
    make_notification,
    clinic,
    user,
):
    return make_notification(
        clinic_id=clinic.id,
        user_id=user.id,
    )


# ============================================================================
# STAFF
# ============================================================================


@pytest.fixture()
def make_staff(db, make_user):
    from app.core.enums.role_enums import Role
    from app.core.enums.staff_enums import StaffStatus
    from app.modules.staff.models.staff_model import Staff

    counter = {"n": 0}

    def _make(
        clinic,
        role=Role.ADMIN,
        status=StaffStatus.ACTIVE,
        first_name="Test",
        last_name="Staff",
        user_is_active=True,
        user_overrides=None,
        **overrides,
    ):
        counter["n"] += 1

        user_overrides = dict(
            user_overrides or {}
        )

        linked_user = make_user(
            clinic,
            role=role,
            is_active=user_is_active,
            **user_overrides,
        )

        staff = Staff(
            clinic_id=clinic.id,
            user_id=linked_user.id,
            first_name=first_name,
            last_name=last_name,
            status=status,
            **overrides,
        )

        db.session.add(staff)
        db.session.flush()

        return staff

    return _make


@pytest.fixture()
def staff(make_staff, clinic, request):
    if _ur03_r02e_exact(request, _UR03_R02E_CLINICAL_STAFF_CASES):
        from app.core.enums.role_enums import Role
        role = Role.NURSE if request.node.name == 'test_nurse_cannot_finalize_consultation_route' else Role.DOCTOR
        return make_staff(clinic, role=role)
    return make_staff(clinic)


@pytest.fixture()
def make_authenticated_staff(
    make_staff,
    auth_headers_for,
):
    def _make(clinic, role, **overrides):
        staff_obj = make_staff(
            clinic,
            role=role,
            **overrides,
        )

        headers = auth_headers_for(
            staff_obj.user,
            role=role,
        )

        return staff_obj, headers

    return _make


# ============================================================================
# PATIENT
# ============================================================================


@pytest.fixture()
def make_patient(db):
    from app.modules.patient.models.patient_model import Patient

    counter = {"n": 0}

    def _make(clinic, **overrides):
        counter["n"] += 1

        overrides.setdefault(
            "first_name",
            "Jane",
        )

        overrides.setdefault(
            "last_name",
            "Doe",
        )

        overrides.setdefault(
            "patient_number",
            f"MRN-{counter['n']}",
        )

        patient = Patient(
            clinic_id=clinic.id,
            **overrides,
        )

        db.session.add(patient)
        db.session.flush()

        return patient

    return _make


@pytest.fixture()
def patient(make_patient, clinic):
    return make_patient(clinic)


# ============================================================================
# ASSET CONTROL
# ============================================================================


@pytest.fixture()
def make_asset(db):
    from app.core.enums.asset_enums import (
        AssetCategory,
        AssetCondition,
        AssetOwnership,
        AssetStatus,
        MaintenanceStatus,
    )

    from app.modules.asset_control.models.asset_model import Asset

    counter = {"n": 0}

    def _make(
        clinic,
        asset_tag=None,
        name=None,
        category=AssetCategory.MEDICAL_EQUIPMENT,
        status=AssetStatus.ACTIVE,
        condition=AssetCondition.GOOD,
        ownership=AssetOwnership.CLINIC,
        is_active=True,
        **overrides,
    ):
        counter["n"] += 1

        if asset_tag is None:
            asset_tag = f"AST-{counter['n']:04d}"

        if name is None:
            name = f"Test Asset {counter['n']}"

        overrides.setdefault(
            "maintenance_status",
            MaintenanceStatus.NOT_REQUIRED,
        )

        asset = Asset(
            clinic_id=clinic.id,
            asset_tag=asset_tag,
            name=name,
            category=category,
            status=status,
            condition=condition,
            ownership=ownership,
            is_active=is_active,
            **overrides,
        )

        db.session.add(asset)
        db.session.flush()

        return asset

    return _make


@pytest.fixture()
def asset(make_asset, clinic):
    return make_asset(clinic)


# ============================================================================
# APPOINTMENT
# ============================================================================


@pytest.fixture()
def make_appointment(db):
    from app.core.enums.appointment_enums import (
        AppointmentStatus,
        AppointmentType,
    )

    from app.modules.appointment.models.appointment_model import (
        Appointment,
    )

    counter = {"n": 0}

    def _make(
        clinic,
        patient,
        staff,
        status=AppointmentStatus.SCHEDULED,
        appointment_type=AppointmentType.IN_PERSON,
        scheduled_start=None,
        scheduled_end=None,
        **overrides,
    ):
        counter["n"] += 1

        if scheduled_start is None:
            scheduled_start = (
                datetime.now(timezone.utc)
                + timedelta(days=counter["n"])
            )

        if scheduled_end is None:
            scheduled_end = (
                scheduled_start
                + timedelta(hours=1)
            )

        appointment = Appointment(
            clinic_id=clinic.id,
            patient_id=patient.id,
            staff_id=staff.id,
            scheduled_start=scheduled_start,
            scheduled_end=scheduled_end,
            status=status,
            appointment_type=appointment_type,
            **overrides,
        )

        db.session.add(appointment)
        db.session.flush()

        return appointment

    return _make


# ============================================================================
# CONSULTATION
# ============================================================================


@pytest.fixture()
def make_consultation(db):
    from app.core.enums.consultation_enums import (
        ConsultationStatus,
        ConsultationType,
    )

    from app.modules.consultation.models.consultation_model import (
        Consultation,
    )

    def _make(
        clinic,
        patient,
        staff,
        appointment=None,
        consultation_type=ConsultationType.GENERAL,
        status=ConsultationStatus.IN_PROGRESS,
        template=None,
        **overrides,
    ):
        consultation = Consultation(
            clinic_id=clinic.id,
            patient_id=patient.id,
            staff_id=staff.id,
            appointment_id=(
                appointment.id
                if appointment is not None
                else None
            ),
            consultation_type=consultation_type,
            status=status,
            template_id=(
                template.id
                if template is not None
                else None
            ),
            **overrides,
        )

        db.session.add(consultation)
        db.session.flush()

        return consultation

    return _make


@pytest.fixture()
def make_template(db):
    from app.modules.consultation.models.consultation_model import (
        ConsultationTemplate,
    )

    counter = {"n": 0}

    def _make(
        clinic=None,
        name=None,
        specialty=None,
        structure=None,
        is_active=True,
        **overrides,
    ):
        counter["n"] += 1

        if name is None:
            name = (
                "Test Consultation Template "
                f"{counter['n']}"
            )

        if structure is None:
            structure = {
                "sections": [
                    "chief_complaint",
                    "symptoms",
                    "diagnosis",
                    "treatment_plan",
                ]
            }

        template = ConsultationTemplate(
            clinic_id=(
                clinic.id
                if clinic is not None
                else None
            ),
            name=name,
            specialty=specialty,
            structure=structure,
            is_active=is_active,
            **overrides,
        )

        db.session.add(template)
        db.session.flush()

        return template

    return _make


# ============================================================================
# PHARMACY
# ============================================================================


@pytest.fixture()
def make_drug(db):
    from app.modules.pharmacy.models.pharmacy_model import Drug

    counter = {"n": 0}

    def _make(clinic=None, **overrides):
        counter["n"] += 1

        overrides.setdefault(
            "name",
            f"Test Drug {counter['n']}",
        )

        overrides.setdefault(
            "is_active",
            True,
        )

        drug = Drug(
            clinic_id=(
                clinic.id
                if clinic is not None
                else None
            ),
            **overrides,
        )

        db.session.add(drug)
        db.session.flush()

        return drug

    return _make


@pytest.fixture()
def make_drug_batch(db):
    from app.modules.pharmacy.models.pharmacy_model import DrugBatch

    counter = {"n": 0}

    def _make(clinic, drug, **overrides):
        counter["n"] += 1

        overrides.setdefault(
            "batch_number",
            f"BATCH-{counter['n']}",
        )

        overrides.setdefault(
            "quantity_on_hand",
            100,
        )

        overrides.setdefault(
            "reorder_level",
            20,
        )

        overrides.setdefault(
            "expiry_date",
            date.today() + timedelta(days=90),
        )

        batch = DrugBatch(
            clinic_id=clinic.id,
            drug_id=drug.id,
            **overrides,
        )

        db.session.add(batch)
        db.session.flush()

        return batch

    return _make


# ============================================================================
# PRESCRIPTION
# ============================================================================


@pytest.fixture()
def make_prescription(db):
    from app.core.enums.prescription_enums import (
        PrescriptionStatus,
    )

    from app.modules.prescription.models.prescription_model import (
        Prescription,
    )

    def _make(
        clinic,
        patient,
        staff,
        status=PrescriptionStatus.ACTIVE,
        **overrides,
    ):
        prescription = Prescription(
            clinic_id=clinic.id,
            patient_id=patient.id,
            prescribed_by_id=staff.id,
            status=status,
            **overrides,
        )

        db.session.add(prescription)
        db.session.flush()

        return prescription

    return _make


@pytest.fixture()
def make_prescription_item(db):
    from app.modules.prescription.models.prescription_model import (
        PrescriptionItem,
    )

    def _make(
        prescription,
        drug,
        quantity=30,
        **overrides,
    ):
        item = PrescriptionItem(
            prescription_id=prescription.id,
            drug_id=drug.id,
            quantity=quantity,
            **overrides,
        )

        db.session.add(item)
        db.session.flush()

        return item

    return _make


# ============================================================================
# WARD
# ============================================================================


@pytest.fixture()
def make_ward(db):
    from app.modules.ward.models.ward_model import Ward

    counter = {"n": 0}

    def _make(
        clinic,
        capacity=5,
        **overrides,
    ):
        counter["n"] += 1

        overrides.setdefault(
            "name",
            f"Test Ward {counter['n']}",
        )

        ward = Ward(
            clinic_id=clinic.id,
            capacity=capacity,
            **overrides,
        )

        db.session.add(ward)
        db.session.flush()

        return ward

    return _make


@pytest.fixture()
def make_bed(db):
    from app.modules.ward.models.ward_model import Bed

    counter = {"n": 0}

    def _make(
        ward,
        **overrides,
    ):
        counter["n"] += 1

        overrides.setdefault(
            "bed_number",
            f"B{counter['n']}",
        )

        bed = Bed(
            ward_id=ward.id,
            **overrides,
        )

        db.session.add(bed)
        db.session.flush()

        return bed

    return _make


# ============================================================================
# LAB
# ============================================================================


@pytest.fixture()
def make_lab_test(db):
    from app.modules.lab.models.lab_model import LabTest

    counter = {"n": 0}

    def _make(clinic=None, **overrides):
        counter["n"] += 1

        overrides.setdefault(
            "name",
            f"Test Lab Test {counter['n']}",
        )

        test = LabTest(
            clinic_id=(
                clinic.id
                if clinic is not None
                else None
            ),
            **overrides,
        )

        db.session.add(test)
        db.session.flush()

        return test

    return _make


@pytest.fixture()
def make_lab_order(db):
    from app.core.enums.lab_enums import LabOrderStatus

    from app.modules.lab.models.lab_model import (
        LabOrder,
        LabOrderItem,
    )

    counter = {"n": 0}

    def _make(
        clinic,
        patient,
        staff,
        tests,
        status=LabOrderStatus.ORDERED,
        **overrides,
    ):
        counter["n"] += 1

        overrides.setdefault(
            "qr_code",
            f"LAB-TEST-{counter['n']}",
        )

        order = LabOrder(
            clinic_id=clinic.id,
            patient_id=patient.id,
            ordered_by_id=staff.id,
            status=status,
            **overrides,
        )

        db.session.add(order)
        db.session.flush()

        for test in tests:
            db.session.add(
                LabOrderItem(
                    order_id=order.id,
                    test_id=test.id,
                )
            )

        db.session.flush()

        return order

    return _make


# ============================================================================
# AUDIT
# ============================================================================


@pytest.fixture()
def make_audit_log(db):
    from app.core.audit.models.audit_model import AuditLog
    from app.core.enums.audit_enums import AuditAction

    counter = {"n": 0}

    def _make(
        user=None,
        user_id=None,
        action=AuditAction.CREATE,
        entity_type="Patient",
        entity_id=None,
        description="Test audit log",
        old_value=None,
        new_value=None,
        ip_address=None,
        **overrides,
    ):
        counter["n"] += 1

        if entity_id is None:
            entity_id = counter["n"]

        if user is not None:
            user_id = user.id

        log = AuditLog(
            user_id=user_id,
            action=action,
            entity_type=entity_type,
            entity_id=entity_id,
            description=description,
            old_value=old_value,
            new_value=new_value,
            ip_address=ip_address,
            **overrides,
        )

        db.session.add(log)
        db.session.flush()

        return log

    return _make


# ============================================================================
# AI
# ============================================================================


@pytest.fixture()
def mock_ai_provider(monkeypatch):
    import app.modules.ai.services.ai_service as ai_service

    state = {
        "response": {},
        "last_call": None,
    }

    def _fake_call_openai(
        feature,
        payload,
    ):
        state["last_call"] = {
            "feature": feature,
            "payload": payload,
        }

        return state["response"]

    monkeypatch.setattr(
        ai_service,
        "_call_openai",
        _fake_call_openai,
    )

    class Controller:
        def set_response(self, value):
            state["response"] = value

        @property
        def last_call(self):
            return state["last_call"]

    return Controller()


# ============================================================================
# RESPONSE ASSERTION HELPERS
# ============================================================================


@pytest.fixture()
def assert_domain_error():
    def _assert(
        response,
        status_code,
    ):
        body = response.get_json()

        assert response.status_code == status_code, body
        assert body["success"] is False
        assert "error" in body

        return body

    return _assert


@pytest.fixture()
def assert_forbidden():
    def _assert(response):
        body = response.get_json()

        assert response.status_code == 403, body
        assert body["error"] == "Insufficient permissions"

        return body

    return _assert


@pytest.fixture()
def assert_unauthorized():
    def _assert(response):
        body = response.get_json()

        assert response.status_code in (
            401,
            422,
        ), body

        assert "msg" in body

        return body

    return _assert


# ============================================================================
# DATABASE HELPERS
# ============================================================================


@pytest.fixture()
def get_by_id(db_session):
    def _get(
        model,
        object_id,
    ):
        return db_session.get(
            model,
            object_id,
        )

    return _get


@pytest.fixture()
def commit_db(db_session):
    def _commit():
        db_session.commit()

    return _commit


@pytest.fixture()
def rollback_db(db_session):
    def _rollback():
        db_session.rollback()

    return _rollback


# ============================================================================
# CHAT FIXTURES
# ============================================================================


@pytest.fixture()
def make_chat_usage(db_session):
    from app.modules.chat.models.chat_usage_model import ChatUsage

    def _make(
        clinic,
        user,
        usage_date=None,
        direct_created=0,
        group_created=0,
        department_created=0,
        team_created=0,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "user_id": user.id,
            "usage_date": (
                date.today()
                if usage_date is None
                else usage_date
            ),
            "direct_created": direct_created,
            "group_created": group_created,
            "department_created": department_created,
            "team_created": team_created,
            **overrides,
        }

        usage = ChatUsage(**values)
        db_session.add(usage)
        db_session.flush()

        return usage

    return _make


@pytest.fixture()
def make_conversation(db_session):
    from app.modules.chat.models.conversation_model import Conversation
    from app.core.enums.chat_enums import (
        ConversationStatus,
        ConversationType,
    )

    def _make(
        clinic,
        created_by,
        conversation_type=ConversationType.DIRECT,
        status=ConversationStatus.ACTIVE,
        direct_key=None,
        title=None,
        description=None,
        avatar_storage_key=None,
        patient=None,
        appointment=None,
        consultation=None,
        last_message_at=None,
        archived_at=None,
        closed_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "conversation_type": conversation_type,
            "status": status,
            "direct_key": direct_key,
            "title": title,
            "description": description,
            "avatar_storage_key": avatar_storage_key,
            "created_by_id": created_by.id,
            "patient_id": (
                patient.id
                if patient is not None
                else None
            ),
            "appointment_id": (
                appointment.id
                if appointment is not None
                else None
            ),
            "consultation_id": (
                consultation.id
                if consultation is not None
                else None
            ),
            "last_message_at": last_message_at,
            "archived_at": archived_at,
            "closed_at": closed_at,
            **overrides,
        }

        conversation = Conversation(**values)
        db_session.add(conversation)
        db_session.flush()

        return conversation

    return _make


@pytest.fixture()
def conversation(
    db_session,
    clinic,
    user,
    make_conversation,
):
    return make_conversation(
        clinic=clinic,
        created_by=user,
    )


@pytest.fixture()
def make_conversation_participant(db_session):
    from app.modules.chat.models.conversation_participant_model import (
        ConversationParticipant,
    )
    from app.core.enums.chat_enums import (
        ParticipantRole,
        ParticipantStatus,
    )

    def _make(
        clinic,
        conversation,
        user,
        role=ParticipantRole.MEMBER,
        status=ParticipantStatus.PENDING,
        joined_at=None,
        left_at=None,
        removed_at=None,
        last_read_message=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "conversation_id": conversation.id,
            "user_id": user.id,
            "role": role,
            "status": status,
            "joined_at": joined_at,
            "left_at": left_at,
            "removed_at": removed_at,
            "last_read_message_id": (
                last_read_message.id
                if last_read_message is not None
                else None
            ),
            **overrides,
        }

        participant = ConversationParticipant(**values)
        db_session.add(participant)
        db_session.flush()

        return participant

    return _make


@pytest.fixture()
def conversation_participant(
    db_session,
    clinic,
    conversation,
    user,
    make_conversation_participant,
):
    return make_conversation_participant(
        clinic=clinic,
        conversation=conversation,
        user=user,
    )


@pytest.fixture()
def make_message(db_session):
    from app.modules.chat.models.message_model import Message
    from app.core.enums.chat_enums import (
        MessagePriority,
        MessageStatus,
        MessageType,
    )

    def _make(
        clinic,
        conversation,
        sender,
        message_type=MessageType.TEXT,
        content="Test clinical chat message",
        reply_to_message=None,
        status=MessageStatus.PENDING,
        priority=MessagePriority.NORMAL,
        created_at=None,
        updated_at=None,
        edited_at=None,
        deleted_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "conversation_id": conversation.id,
            "sender_id": sender.id,
            "message_type": message_type,
            "content": content,
            "reply_to_message_id": (
                reply_to_message.id
                if reply_to_message is not None
                else None
            ),
            "status": status,
            "priority": priority,
            "edited_at": edited_at,
            "deleted_at": deleted_at,
            **overrides,
        }

        if created_at is not None:
            values["created_at"] = created_at

        if updated_at is not None:
            values["updated_at"] = updated_at

        message = Message(**values)
        db_session.add(message)
        db_session.flush()

        return message

    return _make


@pytest.fixture()
def message(
    db_session,
    clinic,
    conversation,
    user,
    make_message,
):
    return make_message(
        clinic=clinic,
        conversation=conversation,
        sender=user,
    )


@pytest.fixture()
def make_message_attachment(db_session):
    from app.modules.chat.models.message_attachment_model import (
        MessageAttachment,
    )
    from app.core.enums.chat_enums import AttachmentType

    def _make(
        clinic,
        message,
        attachment_type=None,
        file_name="test-file.txt",
        mime_type="text/plain",
        file_size_bytes=128,
        storage_key=None,
        checksum=None,
        created_at=None,
        updated_at=None,
        **overrides,
    ):
        if attachment_type is None:
            attachment_type = next(iter(AttachmentType))

        if storage_key is None:
            storage_key = (
                f"test/chat/{message.id}/attachment.txt"
            )

        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "attachment_type": attachment_type,
            "file_name": file_name,
            "mime_type": mime_type,
            "file_size_bytes": file_size_bytes,
            "storage_key": storage_key,
            "checksum": checksum,
            **overrides,
        }

        if created_at is not None:
            values["created_at"] = created_at

        if updated_at is not None:
            values["updated_at"] = updated_at

        attachment = MessageAttachment(**values)
        db_session.add(attachment)
        db_session.flush()

        return attachment

    return _make


@pytest.fixture()
def message_attachment(
    db_session,
    clinic,
    message,
    make_message_attachment,
):
    return make_message_attachment(
        clinic=clinic,
        message=message,
    )


@pytest.fixture()
def make_message_mention(db_session):
    from app.modules.chat.models.message_mention_model import MessageMention
    from app.core.enums.chat_enums import MentionType

    def _make(
        clinic,
        message,
        mention_type,
        mentioned_user=None,
        mentioned_patient=None,
        mentioned_conversation=None,
        position_start=None,
        position_end=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "mention_type": mention_type,
            "mentioned_user_id": (
                mentioned_user.id
                if mentioned_user is not None
                else None
            ),
            "mentioned_patient_id": (
                mentioned_patient.id
                if mentioned_patient is not None
                else None
            ),
            "mentioned_conversation_id": (
                mentioned_conversation.id
                if mentioned_conversation is not None
                else None
            ),
            "position_start": position_start,
            "position_end": position_end,
            **overrides,
        }

        mention = MessageMention(**values)
        db_session.add(mention)
        db_session.flush()

        return mention

    return _make


@pytest.fixture()
def message_mention_user(
    db_session,
    clinic,
    message,
    user,
    make_message_mention,
):
    from app.core.enums.chat_enums import MentionType

    return make_message_mention(
        clinic=clinic,
        message=message,
        mention_type=MentionType.USER,
        mentioned_user=user,
    )


@pytest.fixture()
def make_message_pin(db_session):
    from app.modules.chat.models.message_pin_model import MessagePin
    from app.core.enums.chat_enums import PinStatus

    def _make(
        clinic,
        message,
        pinned_by,
        status=PinStatus.PINNED,
        pinned_at=None,
        expires_at=None,
        unpinned_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "pinned_by_id": pinned_by.id,
            "status": status,
            "expires_at": expires_at,
            "unpinned_at": unpinned_at,
            **overrides,
        }

        if pinned_at is not None:
            values["pinned_at"] = pinned_at

        pin = MessagePin(**values)
        db_session.add(pin)
        db_session.flush()

        return pin

    return _make


@pytest.fixture()
def message_pin(
    db_session,
    clinic,
    message,
    user,
    make_message_pin,
):
    return make_message_pin(
        clinic=clinic,
        message=message,
        pinned_by=user,
    )


@pytest.fixture()
def make_message_reaction(db_session):
    from app.modules.chat.models.message_reaction_model import MessageReaction

    def _make(
        clinic,
        message,
        user,
        reaction="👍",
        created_at=None,
        updated_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "user_id": user.id,
            "reaction": reaction,
            **overrides,
        }

        if created_at is not None:
            values["created_at"] = created_at

        if updated_at is not None:
            values["updated_at"] = updated_at

        reaction_obj = MessageReaction(**values)
        db_session.add(reaction_obj)
        db_session.flush()

        return reaction_obj

    return _make


@pytest.fixture()
def message_reaction(
    db_session,
    clinic,
    message,
    user,
    make_message_reaction,
):
    return make_message_reaction(
        clinic=clinic,
        message=message,
        user=user,
    )


@pytest.fixture()
def make_message_read_receipt(db_session):
    from app.modules.chat.models.message_read_receipt_model import (
        MessageReadReceipt,
    )
    from app.core.enums.chat_enums import ReadReceiptStatus

    def _make(
        clinic,
        message,
        user,
        status=ReadReceiptStatus.DELIVERED,
        delivered_at=None,
        read_at=None,
        created_at=None,
        updated_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "user_id": user.id,
            "status": status,
            "delivered_at": delivered_at,
            "read_at": read_at,
            **overrides,
        }

        if created_at is not None:
            values["created_at"] = created_at

        if updated_at is not None:
            values["updated_at"] = updated_at

        receipt = MessageReadReceipt(**values)
        db_session.add(receipt)
        db_session.flush()

        return receipt

    return _make


@pytest.fixture()
def message_read_receipt(
    db_session,
    clinic,
    message,
    user,
    make_message_read_receipt,
):
    return make_message_read_receipt(
        clinic=clinic,
        message=message,
        user=user,
    )


@pytest.fixture()
def make_message_revision(db_session):
    from app.modules.chat.models.message_revision_model import MessageRevision

    def _make(
        clinic,
        message,
        edited_by,
        revision_number=1,
        previous_content="Original message content",
        previous_message_type="text",
        created_at=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": message.id,
            "edited_by_id": edited_by.id,
            "revision_number": revision_number,
            "previous_content": previous_content,
            "previous_message_type": previous_message_type,
            **overrides,
        }

        if created_at is not None:
            values["created_at"] = created_at

        revision = MessageRevision(**values)
        db_session.add(revision)
        db_session.flush()

        return revision

    return _make


@pytest.fixture()
def message_revision(
    db_session,
    clinic,
    message,
    user,
    make_message_revision,
):
    return make_message_revision(
        clinic=clinic,
        message=message,
        edited_by=user,
    )


@pytest.fixture()
def make_chat_outbox(db_session):
    from app.modules.chat.models.chat_outbox_model import ChatOutbox

    def _make(
        clinic,
        message=None,
        event_type="message.created",
        payload=None,
        status="pending",
        attempts=0,
        available_at=None,
        processed_at=None,
        last_error=None,
        **overrides,
    ):
        values = {
            "clinic_id": clinic.id,
            "message_id": (
                message.id
                if message is not None
                else None
            ),
            "event_type": event_type,
            "payload": (
                {}
                if payload is None
                else payload
            ),
            "status": status,
            "attempts": attempts,
            "processed_at": processed_at,
            "last_error": last_error,
            **overrides,
        }

        if available_at is not None:
            values["available_at"] = available_at

        outbox = ChatOutbox(**values)
        db_session.add(outbox)
        db_session.flush()

        return outbox

    return _make


@pytest.fixture()
def chat_outbox(
    db_session,
    clinic,
    message,
    make_chat_outbox,
):
    return make_chat_outbox(
        clinic=clinic,
        message=message,
    )


@pytest.fixture()
def no_audit(monkeypatch):
    monkeypatch.setattr(
        "app.modules.chat.services.conversation_service.create_audit_log",
        lambda *args, **kwargs: None,
    )


# ============================================================================
# SOCKETIO
# ============================================================================


@pytest.fixture()
def chat_socket_client_for(app, request):
    def _make(
        user=None,
        *,
        token=None,
        auth=None,
        namespace="/chat",
    ):
        if auth is None:
            if token is not None:
                auth = {
                    "access_token": token,
                }

            elif user is not None:
                if _gapb_legacy_auth_target(request) and user.clinic_id is not None:
                    from app.core.auth.user.services.user_service import issue_auth_tokens
                    with app.test_request_context():
                        pair = issue_auth_tokens(user, clinic_context_id=user.clinic_id)
                    auth = {"access_token": pair["access_token"]}
                    return socketio.test_client(
                        app, namespace=namespace, auth=auth,
                    )
                claim_role = user.role

                if hasattr(claim_role, "value"):
                    claim_role = claim_role.value

                with app.test_request_context():
                    token = create_access_token(
                        identity=str(user.id),
                        additional_claims={
                            "role": claim_role,
                            "token_version": user.token_version,
                        },
                    )

                auth = {
                    "access_token": token,
                }

        return socketio.test_client(
            app,
            namespace=namespace,
            auth=auth,
        )

    return _make



# ============================================================================
# DASHBOARD SUPPORT FIXTURES
# ============================================================================


@pytest.fixture()
def make_inventory_item(db):
    from app.core.enums.inventory_enums import InventoryCategory
    from app.modules.inventory.models.inventory_model import InventoryItem

    counter = {"n": 0}

    def _make(
        clinic,
        name=None,
        category=InventoryCategory.MEDICAL_SUPPLY,
        sku=None,
        barcode=None,
        unit="pcs",
        quantity_on_hand=100,
        reorder_level=10,
        is_active=True,
        **overrides,
    ):
        counter["n"] += 1

        if name is None:
            name = f"Test Inventory Item {counter['n']}"

        if sku is None:
            sku = f"SKU-{counter['n']:06d}"

        if barcode is None:
            barcode = f"BAR-{counter['n']:06d}"

        item = InventoryItem(
            clinic_id=clinic.id,
            name=name,
            category=category,
            sku=sku,
            barcode=barcode,
            unit=unit,
            quantity_on_hand=quantity_on_hand,
            reorder_level=reorder_level,
            is_active=is_active,
            **overrides,
        )

        db.session.add(item)
        db.session.flush()

        return item

    return _make


@pytest.fixture()
def make_invoice(db):
    from decimal import Decimal

    from app.core.enums.billing_enums import InvoiceStatus
    from app.modules.billing.models.billing_model import Invoice

    counter = {"n": 0}

    def _make(
        clinic,
        patient,
        appointment=None,
        invoice_number=None,
        total_amount=Decimal("100.00"),
        amount_paid=Decimal("0.00"),
        status=InvoiceStatus.ISSUED,
        due_date=None,
        is_insurance_claim=False,
        insurance_provider=None,
        created_at=None,
        updated_at=None,
        **overrides,
    ):
        counter["n"] += 1

        if invoice_number is None:
            invoice_number = f"INV-{counter['n']:06d}"

        invoice = Invoice(
            clinic_id=clinic.id,
            patient_id=patient.id,
            appointment_id=(
                appointment.id
                if appointment is not None
                else None
            ),
            invoice_number=invoice_number,
            total_amount=total_amount,
            amount_paid=amount_paid,
            status=status,
            due_date=due_date,
            is_insurance_claim=is_insurance_claim,
            insurance_provider=insurance_provider,
            **overrides,
        )

        if created_at is not None:
            invoice.created_at = created_at

        if updated_at is not None:
            invoice.updated_at = updated_at

        db.session.add(invoice)
        db.session.flush()

        return invoice

    return _make


@pytest.fixture()
def make_payment(db):
    from decimal import Decimal

    from app.core.enums.billing_enums import (
        PaymentMethod,
        PaymentStatus,
    )
    from app.modules.billing.models.billing_model import Payment

    counter = {"n": 0}

    def _make(
        invoice,
        amount=Decimal("25.00"),
        method=PaymentMethod.CASH,
        status=PaymentStatus.SUCCESSFUL,
        gateway=None,
        reference=None,
        gateway_transaction_id=None,
        failure_reason=None,
        created_at=None,
        updated_at=None,
        paid_at=None,
        **overrides,
    ):
        counter["n"] += 1

        if reference is None:
            reference = f"PAY-{counter['n']:06d}"

        payment = Payment(
            invoice_id=invoice.id,
            amount=amount,
            method=method,
            status=status,
            gateway=gateway,
            reference=reference,
            gateway_transaction_id=gateway_transaction_id,
            failure_reason=failure_reason,
            paid_at=paid_at,
            **overrides,
        )

        if created_at is not None:
            payment.created_at = created_at

        if updated_at is not None:
            payment.updated_at = updated_at

        db.session.add(payment)
        db.session.flush()

        return payment

    return _make


@pytest.fixture()
def make_ambulance_vehicle(db):
    from app.core.enums.ambulance_enums import (
        EquipmentLevel,
        VehicleStatus,
    )
    from app.modules.ambulance.models.ambulance_model import AmbulanceVehicle

    counter = {"n": 0}

    def _make(
        clinic,
        plate_number=None,
        equipment_level=EquipmentLevel.BLS,
        capacity=1,
        status=VehicleStatus.AVAILABLE,
        last_service_date=None,
        **overrides,
    ):
        counter["n"] += 1

        if plate_number is None:
            plate_number = f"AMB-{counter['n']:04d}"

        vehicle = AmbulanceVehicle(
            clinic_id=clinic.id,
            plate_number=plate_number,
            equipment_level=equipment_level,
            capacity=capacity,
            status=status,
            last_service_date=last_service_date,
            **overrides,
        )

        db.session.add(vehicle)
        db.session.flush()

        return vehicle

    return _make


@pytest.fixture()
def make_ambulance_trip(db):
    from app.core.enums.ambulance_enums import (
        TripStatus,
        TripType,
    )
    from app.modules.ambulance.models.ambulance_model import AmbulanceTrip

    def _make(
        clinic,
        trip_type=TripType.NON_EMERGENCY,
        status=TripStatus.REQUESTED,
        vehicle=None,
        patient=None,
        driver=None,
        paramedic=None,
        admission=None,
        invoice=None,
        pickup_address=None,
        pickup_lat=None,
        pickup_lng=None,
        destination_address=None,
        destination_lat=None,
        destination_lng=None,
        created_at=None,
        updated_at=None,
        requested_at=None,
        dispatched_at=None,
        pickup_at=None,
        completed_at=None,
        cancelled_at=None,
        cancellation_reason=None,
        notes=None,
        **overrides,
    ):
        trip = AmbulanceTrip(
            clinic_id=clinic.id,
            vehicle_id=(
                vehicle.id
                if vehicle is not None
                else None
            ),
            patient_id=(
                patient.id
                if patient is not None
                else None
            ),
            driver_id=(
                driver.id
                if driver is not None
                else None
            ),
            paramedic_id=(
                paramedic.id
                if paramedic is not None
                else None
            ),
            admission_id=(
                admission.id
                if admission is not None
                else None
            ),
            invoice_id=(
                invoice.id
                if invoice is not None
                else None
            ),
            trip_type=trip_type,
            status=status,
            pickup_address=pickup_address,
            pickup_lat=pickup_lat,
            pickup_lng=pickup_lng,
            destination_address=destination_address,
            destination_lat=destination_lat,
            destination_lng=destination_lng,
            cancellation_reason=cancellation_reason,
            notes=notes,
            **overrides,
        )

        if created_at is not None:
            trip.created_at = created_at

        if updated_at is not None:
            trip.updated_at = updated_at

        if requested_at is not None:
            trip.requested_at = requested_at

        if dispatched_at is not None:
            trip.dispatched_at = dispatched_at

        if pickup_at is not None:
            trip.pickup_at = pickup_at

        if completed_at is not None:
            trip.completed_at = completed_at

        if cancelled_at is not None:
            trip.cancelled_at = cancelled_at

        db.session.add(trip)
        db.session.flush()

        return trip

    return _make


@pytest.fixture()
def make_ai_log(db):
    from decimal import Decimal

    from app.core.enums.ai_enums import (
        AIFeature,
        AIApprovalStatus,
        AIRiskLevel,
    )
    from app.modules.ai.models.ai_model import AILog

    counter = {"n": 0}

    def _make(
        clinic,
        patient=None,
        user=None,
        feature_used=AIFeature.DRUG_INTERACTION_CHECK,
        risk_level=AIRiskLevel.LOW,
        model="test-model",
        model_version="test-v1",
        input_context_version="v1",
        generated_by_system=True,
        input_data=None,
        output_data=None,
        approval_status=AIApprovalStatus.PENDING,
        credits_used=1,
        input_tokens=10,
        output_tokens=20,
        total_tokens=30,
        estimated_cost=Decimal("0.010000"),
        cost_currency="USD",
        created_at=None,
        updated_at=None,
        **overrides,
    ):
        counter["n"] += 1

        log = AILog(
            clinic_id=clinic.id,
            patient_id=(
                patient.id
                if patient is not None
                else None
            ),
            user_id=(
                user.id
                if user is not None
                else None
            ),
            feature_used=feature_used,
            risk_level=risk_level,
            model=model,
            model_version=model_version,
            input_context_version=input_context_version,
            generated_by_system=generated_by_system,
            input_data=(
                {}
                if input_data is None
                else input_data
            ),
            output_data=(
                {}
                if output_data is None
                else output_data
            ),
            approval_status=approval_status,
            credits_used=credits_used,
            input_tokens=input_tokens,
            output_tokens=output_tokens,
            total_tokens=total_tokens,
            estimated_cost=estimated_cost,
            cost_currency=cost_currency,
            **overrides,
        )

        if created_at is not None:
            log.created_at = created_at

        if updated_at is not None:
            log.updated_at = updated_at

        db.session.add(log)
        db.session.flush()

        return log

    return _make
