import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_overview_panel.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/features/staff/presentation/role_gap_workforce_workspace.dart';
import 'package:clinic_system_pro/features/patients/presentation/prescription_entry_screen.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/doctor_workspace/presentation/doctor_workspace_screen.dart';
import 'package:clinic_system_pro/features/blood_bank/data/blood_bank_source.dart';
import 'package:clinic_system_pro/core/sync/run2_blood_bank_fence.dart';
import 'package:clinic_system_pro/features/blood_bank/presentation/blood_bank_workspace.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';
import 'package:clinic_system_pro/features/clinical_timeline/data/timeline_source.dart';
import 'package:clinic_system_pro/features/unified_search/data/search_source.dart';
import 'package:clinic_system_pro/features/unified_search/presentation/search_screen.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/core/session/rel01_role_policy.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_profile_screen.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/presentation/password_recovery_screens.dart';
import 'package:clinic_system_pro/features/auth/data/clinic_context_switch_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/authenticated_sign_out_coordinator.dart';
import 'package:clinic_system_pro/features/profile/data/profile_remote_data_source.dart';
import 'package:clinic_system_pro/features/profile/presentation/account_clinic_screen.dart';
import 'package:clinic_system_pro/features/profile/data/staff_directory_remote.dart';
import 'package:clinic_system_pro/features/profile/presentation/staff_directory_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/wd04_clinical_workflow_hub.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';
import 'package:clinic_system_pro/features/branding/presentation/branding_screen.dart';
import 'package:clinic_system_pro/features/printing/data/print_tools_remote.dart';
import 'package:clinic_system_pro/features/printing/presentation/print_tools_screen.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/presentation/sa_workspace_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd13_clinic_management_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd13_clinic_management_screen.dart';
import 'package:clinic_system_pro/features/coordination/presentation/wd06_coordination_hub.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_read_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_administration_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_generated_reports_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_report_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/data/wd09_privileged_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09_privileged_read_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd09b_access_control_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09b_access_control_mutation_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09cf_operations_screen.dart';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_feature_frame.dart';

import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/backend_health/presentation/backend_health_screen.dart';
import 'package:clinic_system_pro/features/clinical_safety/data/clinical_safety_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_alert_inbox_screen.dart';
import 'package:clinic_system_pro/features/clinical_safety/presentation/clinical_alert_detail_screen.dart';
import 'package:clinic_system_pro/features/emergency_access/data/emergency_access_context.dart';
import 'package:clinic_system_pro/features/emergency_access/data/emergency_access_remote_data_source.dart';
import 'package:clinic_system_pro/features/emergency_access/presentation/emergency_access_request_screen.dart';
import 'package:clinic_system_pro/features/emergency_access/presentation/emergency_access_review_screen.dart';
import 'package:clinic_system_pro/features/appointments/data/appointment_remote_data_source.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_templates.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_templates_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/clinical_orders_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/imaging_procedure_orders_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/diet_nursing_orders_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/presentation/blood_product_orders_screen.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_start_screen.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_detail_screen.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_clinical_note_screen.dart';
import 'package:clinic_system_pro/core/sync/appointment_create_queue_producer.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_create_screen.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_entry_screen.dart';
import 'package:clinic_system_pro/features/appointments/presentation/c8_appointment_workspace_screen.dart';
import 'package:clinic_system_pro/core/config/integration_profile.dart' as c8_profile;
import 'package:clinic_system_pro/features/appointments/presentation/appointment_list_screen.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_mutation_screen.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_create_sync_status_panel.dart';
import 'package:clinic_system_pro/features/appointments/presentation/appointment_create_sync_status_route.dart';
import 'package:clinic_system_pro/features/appointments/data/appointment_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/appointments/data/models/appointment_record.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_screen.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_layout.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_section_screen.dart';
import 'package:clinic_system_pro/features/patients/data/patient_allergy_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/doctor_observation_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/doctor_directory_screen.dart';
import 'package:clinic_system_pro/features/patients/data/patient_vitals_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_admission_remote_data_source.dart';
import 'package:clinic_system_pro/features/emar/presentation/emar_patient_route_screen.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/presentation/medication_reconciliation_patient_route_screen.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/presentation/chat_f_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/presentation/clinic_chat_inbox_screen.dart';
import 'package:clinic_system_pro/features/pending_work/data/pending_work_source.dart';
import 'package:clinic_system_pro/features/pending_work/presentation/pending_work_center_screen.dart';
import 'package:clinic_system_pro/features/feedback/data/feedback_remote_data_source.dart';
import 'package:clinic_system_pro/features/feedback/presentation/feedback_workspace_screen.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_read_actions.dart';
import 'package:clinic_system_pro/features/notifications/presentation/notification_inbox_screen.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_deep_link_contract.dart';
import 'package:clinic_system_pro/core/networking/device_connectivity_source.dart';
import 'package:clinic_system_pro/features/devices/data/device_registration_coordinator.dart';
import 'package:clinic_system_pro/features/devices/data/device_registration_remote_data_source.dart';
import 'package:clinic_system_pro/features/devices/data/device_token_provider.dart';
import 'package:clinic_system_pro/features/devices/presentation/device_registration_screen.dart';
import 'package:clinic_system_pro/features/devices/data/device_management_remote_data_source.dart';
import 'package:clinic_system_pro/features/devices/presentation/device_management_screen.dart';
import 'package:clinic_system_pro/features/auth/presentation/session_security_screen.dart';
import 'package:clinic_system_pro/features/auth/presentation/super_admin_mfa_enrollment_screen.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/ward_dashboard_screen.dart';
import 'package:clinic_system_pro/features/patients/data/patient_consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_detail_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_stock_screen.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_patient_orders_screen.dart';
import 'package:clinic_system_pro/features/p23h_navigation/p23h_clinical_action_hub.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_invoice_create_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_dispatch_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_lifecycle_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_invoice_link_remote_data_source.dart';
import 'package:clinic_system_pro/features/p23i_navigation/p23i_workspaces.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_mutation_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_dispense_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispense_screen.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_order_mutation_screen.dart';
import 'package:clinic_system_pro/features/lab/data/lab_technician_lifecycle_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_technician_lifecycle_screen.dart';
import 'package:clinic_system_pro/features/lab/data/lab_result_finalization_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_result_finalization_screen.dart';
import 'package:clinic_system_pro/features/patients/data/patient_clinical_alert_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_detail_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_workspace_layout.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_registration_screen.dart';
import 'package:clinic_system_pro/features/surgery/data/surgery_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/surgery/presentation/surgery_read_screens.dart';
import 'package:clinic_system_pro/features/surgery/data/surgery_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/surgery/presentation/surgery_action_screen.dart';
import 'package:clinic_system_pro/features/radiology/data/rad7_ris_remote_data_source.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad7_radiology_screen.dart';
import 'package:clinic_system_pro/features/radiology/data/radc_staged_remote_data_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_radiology_navigation.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f1_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f3_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/radc_workspace_screen.dart';
import 'package:clinic_system_pro/features/printing/presentation/rad7_printing_screen.dart';
import 'package:clinic_system_pro/features/auth/presentation/tenant_context_screen.dart';
import 'package:clinic_system_pro/features/clinical_ai/data/clinical_ai_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_ai/presentation/clinical_ai_workspace_screen.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/hie_workspace_screen.dart';
import 'package:clinic_system_pro/features/lab/data/lab_release_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_release_workspace_screen.dart';

GoRouter createAppRouter({
  required BackendHealthRemoteDataSource healthDataSource,
  required Widget loginScreen,
  Future<AuthSessionState> Function()? loadHomeSession,
  DashboardRemoteDataSource? dashboardDataSource,
  ProfileRemoteDataSource? profileDataSource,
  AuthRemoteDataSource? authRemoteDataSource,
  ClinicContextSwitchCoordinator? clinicContextSwitcher,
  AuthenticatedSignOutCoordinator? signOutCoordinator,
  Widget Function()? statusStripBuilder,
  AppointmentRemoteDataSource? appointmentDataSource,
  ConsultationRemoteDataSource? consultationDataSource,
  ClinicalOrdersRemoteDataSource? clinicalOrdersDataSource,
  AppointmentCreateSyncPageLoader? appointmentCreateSyncPageLoader,
  PendingWorkAccess? pendingWorkSource,
  Run2BloodBankFence? bloodBankFence,
  PatientRemoteDataSource? patientDataSource,
  PatientAllergyRemoteDataSource? patientAllergyDataSource,
  PatientVitalsRemoteDataSource? patientVitalsDataSource,
  PatientAdmissionRemoteDataSource? patientAdmissionDataSource,
  PatientConsultationRemoteDataSource? patientConsultationDataSource,
  PatientPrescriptionRemoteDataSource? patientPrescriptionDataSource,
  PatientClinicalAlertRemoteDataSource? patientClinicalAlertDataSource,
  EmergencyAccessRemoteDataSource? emergencyAccessDataSource,
  ClinicalSafetyRemoteDataSource? clinicalSafetyDataSource,
  EmergencyAccessContext? emergencyAccessContext,
  SessionNavigationGuard? sessionNavigationGuard,
  DeviceTokenProvider? deviceTokenProvider,
  DeviceConnectivitySource? deviceRegistrationConnectivitySource,
  void Function()? onNotificationRead,
  Listenable? notificationInboxHints,
}) {
  final SearchSource? searchSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? SearchSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
        )
      : null;
  final TimelineSource? timelineSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? TimelineSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
        )
      : null;
  // One online problem writer for the router lifetime. Backend remains authoritative.
  final ProblemSource? problemSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? ProblemSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
          connectivity: ConnectivityPlusDeviceConnectivitySource(),
        )
      : null;
  // Keep one source per router lifetime, preserving uncertain-write protection.
  final HieRemoteDataSource? hieSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? HieRemoteDataSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
        )
      : null;
  // One release writer for the router lifetime; never recreate on route visits.
  final LabReleaseRemoteDataSource? labReleaseSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? LabReleaseRemoteDataSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
        )
      : null;
  // RAD01-F1 uses a separate staged writer and immutable session binding.
  final Rad01F1Source? rad01F1Source =
      rad01F1Staged && dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(dashboardDataSource.sessionNavigationGuard, sessionNavigationGuard)
      ? Rad01F1Source(
          api: dashboardDataSource.apiClient,
          guard: sessionNavigationGuard,
          loadSession: dashboardDataSource.loadSession,
          connectivity: ConnectivityPlusDeviceConnectivitySource(),
        )
      : null;
  // One staged writer for the router lifetime; no replay on route revisits.
  final RadcSource? radcSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? RadcSource(
          apiClient: dashboardDataSource.apiClient,
          loadSession: dashboardDataSource.loadSession,
          guard: sessionNavigationGuard,
          connectivity: ConnectivityPlusDeviceConnectivitySource(),
        )
      : null;
  // P23H.S06A reuses the already-injected authenticated client/session.
  // GET-only readers still recheck role, clinic, patient and session authority.
  final p23hReader = patientPrescriptionDataSource;
  final PatientPortalDataSource? patientPortalSource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? BackendPatientPortalDataSource(dashboardDataSource)
      : null;
  final p23hGuard = sessionNavigationGuard;
  final p23hSourceReady =
      p23hReader != null &&
      p23hGuard != null &&
      identical(p23hReader.sessionNavigationGuard, p23hGuard);
  final PharmacyInventoryRemoteDataSource? pharmacyInventorySource;
  final LabOrderReadRemoteDataSource? labReadSource;
  if (p23hReader != null &&
      p23hGuard != null &&
      identical(p23hReader.sessionNavigationGuard, p23hGuard)) {
    pharmacyInventorySource = PharmacyInventoryRemoteDataSource(
      apiClient: p23hReader.apiClient,
      loadSession: p23hReader.loadSession,
      sessionNavigationGuard: p23hGuard,
    );
    labReadSource = LabOrderReadRemoteDataSource(
      apiClient: p23hReader.apiClient,
      loadSession: p23hReader.loadSession,
      sessionNavigationGuard: p23hGuard,
    );
  } else {
    pharmacyInventorySource = null;
    labReadSource = null;
  }
  // BB02 shares the existing authenticated client and guard for its entire lifetime.
  final bbReader = clinicalOrdersDataSource;
  final bbGuard = sessionNavigationGuard;
  final bbSource =
      bbReader != null &&
          bbGuard != null &&
          identical(bbReader.sessionNavigationGuard, bbGuard)
      ? BloodBankSource(
          api: bbReader.apiClient,
          loadSession: bbReader.loadSession,
          guard: bbGuard,
          admissions: patientAdmissionDataSource,
          fence: bloodBankFence,
        )
      : null;
  Widget bbWorkspace(GoRouterState state) {
    final source = bbSource;
    if (source == null || !source.guard.canAccessProtectedRoutes) {
      return const Scaffold(
        body: Center(child: Text('Blood Bank unavailable.')),
      );
    }
    int? id(String key) => int.tryParse(state.pathParameters[key] ?? '');
    for (final name in const ['patientId', 'orderId', 'transfusionId']) {
      if (state.pathParameters.containsKey(name) &&
          ((id(name) ?? 0) <= 0 || id(name)! > 2147483647)) {
        return const Scaffold(
          body: Center(child: Text('Invalid Blood Bank record.')),
        );
      }
    }
    return BloodBankWorkspace(
      key: ValueKey(state.uri.path),
      source: source,
      patientId: id('patientId'),
      orderId: id('orderId'),
      transfusionId: id('transfusionId'),
    );
  }

  // Retain one-shot clinical adapters for the router lifetime, keyed by exact
  // patient/record/action. Route revisits cannot manufacture another POST.
  final p23hActionAdapters = <String, Object>{};
  // P23I.S09 shares the authenticated P23H HTTP client and session guard.
  // No additional transport, token store, or backend grant is created here.
  final BillingOutstandingRemoteDataSource? p23iBillingReader;
  final AmbulanceReadRemoteDataSource? p23iAmbulanceReader;
  if (p23hSourceReady) {
    p23iBillingReader = BillingOutstandingRemoteDataSource(
      apiClient: p23hReader.apiClient,
      loadSession: p23hReader.loadSession,
      sessionNavigationGuard: p23hGuard,
    );
    p23iAmbulanceReader = AmbulanceReadRemoteDataSource(
      apiClient: p23hReader.apiClient,
      loadSession: p23hReader.loadSession,
      sessionNavigationGuard: p23hGuard,
    );
  } else {
    p23iBillingReader = null;
    p23iAmbulanceReader = null;
  }
  // Retain each P23I one-shot writer across route revisits. Closing a screen
  // cannot manufacture a fresh attempt after an uncertain financial/dispatch POST.
  final p23iActionAdapters = <String, Object>{};
  // WD09B: one attempt per actor/target/action across route revisits.
  final wd09bOneShotGate = Wd09bOneShotGate();
  final wd09cfOneShotGate = Wd09cfOneShotGate();
  final observationReader = patientAllergyDataSource;
  final doctorObservationSource =
      observationReader == null ||
          sessionNavigationGuard == null ||
          !identical(
            observationReader.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? null
      : DoctorObservationSource(
          observationReader,
          deviceRegistrationConnectivitySource ??
              ConnectivityPlusDeviceConnectivitySource(),
          wd09cfOneShotGate,
        );
  Widget p23iWorkspace(P23IWorkspaceMode mode) {
    final guard = sessionNavigationGuard;
    final billing = p23iBillingReader;
    final ambulance = p23iAmbulanceReader;
    if (guard == null ||
        !guard.canAccessProtectedRoutes ||
        billing == null ||
        ambulance == null) {
      return Scaffold(
        body: Center(
          child: Text(
            mode == P23IWorkspaceMode.billing
                ? 'Billing navigation unavailable.'
                : 'Ambulance navigation unavailable.',
          ),
        ),
      );
    }
    return P23IWorkspaceScreen(
      key: ValueKey('p23i-workspace-route-${mode.name}'),
      mode: mode,
      guard: guard,
      loadSession: billing.loadSession,
      billingReader: billing,
      ambulanceReader: ambulance,
      invoiceCreationSource: (patientId) => p23iActionAdapters.putIfAbsent(
        'invoice-create/${guard.revision}/$patientId',
        () => BillingInvoiceCreateRemoteDataSource(reader: billing),
      ) as BillingInvoiceCreateRemoteDataSource,
      paymentSource: (invoiceId) => p23iActionAdapters.putIfAbsent(
        'payment/${guard.revision}/$invoiceId',
        () => BillingPaymentRemoteDataSource(reader: billing),
      ) as BillingPaymentRemoteDataSource,
      dispatchSource: () => p23iActionAdapters.putIfAbsent(
        'dispatch/${guard.revision}',
        () => AmbulanceDispatchRemoteDataSource(reader: ambulance),
      ) as AmbulanceDispatchRemoteDataSource,
      lifecycleSource: () => p23iActionAdapters.putIfAbsent(
        'lifecycle/${guard.revision}',
        () => AmbulanceLifecycleRemoteDataSource(reader: ambulance),
      ) as AmbulanceLifecycleRemoteDataSource,
      invoiceLinkSource: () => p23iActionAdapters.putIfAbsent(
        'invoice-link/${guard.revision}',
        () => AmbulanceInvoiceLinkRemoteDataSource(ambulanceReader: ambulance),
      ) as AmbulanceInvoiceLinkRemoteDataSource,
    );
  }

  // Router lifetime, not route lifetime. An uncertain mutation stays locked
  // when the user leaves and revisits the screen during this session.
  final mutationSource =
      appointmentDataSource != null &&
          sessionNavigationGuard != null &&
          loadHomeSession != null &&
          identical(
            appointmentDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? AppointmentMutationRemoteDataSource(
          apiClient: appointmentDataSource.apiClient,
          loadSession: loadHomeSession,
          sessionNavigationGuard: sessionNavigationGuard,
        )
      : null;
  // P24A reuses the already-injected authenticated admission transport.
  // The reader and one-shot action gate live for the router lifetime.
  final admissionsForNotifications = patientAdmissionDataSource;
  final notificationGuard = sessionNavigationGuard;
  final NotificationRemoteDataSource? notificationSource =
      admissionsForNotifications != null &&
          notificationGuard != null &&
          identical(
            admissionsForNotifications.sessionNavigationGuard,
            notificationGuard,
          )
      ? NotificationRemoteDataSource(
          apiClient: admissionsForNotifications.apiClient,
          loadSession: admissionsForNotifications.loadSession,
          sessionNavigationGuard: notificationGuard,
        )
      : null;
  // P24H reuses the authenticated admission HTTP/session scope.
  // This one writer survives route revisits to retain unknown-outcome locks.
  final FeedbackRemoteDataSource? feedbackSource =
      admissionsForNotifications != null &&
          notificationGuard != null &&
          identical(
            admissionsForNotifications.sessionNavigationGuard,
            notificationGuard,
          )
      ? FeedbackRemoteDataSource(
          apiClient: admissionsForNotifications.apiClient,
          loadSession: admissionsForNotifications.loadSession,
          sessionNavigationGuard: notificationGuard,
        )
      : null;
  final NotificationReadActions? notificationActions =
      notificationSource == null
      ? null
      : NotificationReadActions(notificationSource, onConfirmedRead: onNotificationRead);
  // P24B: no push SDK is installed. P24D supplies the verified provider.
  // Keep registration one-shot state alive across route revisits.
  final DeviceRegistrationCoordinator? registrationCoordinator =
      deviceTokenProvider != null &&
          admissionsForNotifications != null &&
          notificationGuard != null &&
          identical(
            admissionsForNotifications.sessionNavigationGuard,
            notificationGuard,
          )
      ? DeviceRegistrationCoordinator(
          source: DeviceRegistrationRemoteDataSource(
            apiClient: admissionsForNotifications.apiClient,
            loadSession: admissionsForNotifications.loadSession,
            sessionNavigationGuard: notificationGuard,
            connectivity:
                deviceRegistrationConnectivitySource ??
                ConnectivityPlusDeviceConnectivitySource(),
          ),
          provider: deviceTokenProvider,
        )
      : null;
  // P24E: device list is usable even if push registration is not configured.
  // It shares the existing JWT-owner/session-revision guard, not a new auth stack.
  final DeviceManagementRemoteDataSource? managementSource =
      admissionsForNotifications != null &&
          notificationGuard != null &&
          identical(
            admissionsForNotifications.sessionNavigationGuard,
            notificationGuard,
          )
      ? DeviceManagementRemoteDataSource(
          registrationScope:
              registrationCoordinator?.source ??
              DeviceRegistrationRemoteDataSource(
                apiClient: admissionsForNotifications.apiClient,
                loadSession: admissionsForNotifications.loadSession,
                sessionNavigationGuard: notificationGuard,
                connectivity:
                    deviceRegistrationConnectivitySource ??
                    ConnectivityPlusDeviceConnectivitySource(),
              ),
          registrationCoordinator: registrationCoordinator,
        )
      : null;
  // Surgery A uses the existing dashboard API/session/guard; never a new client.
  final SurgeryReadRemoteDataSource? surgerySource =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? SurgeryReadRemoteDataSource(dashboardSource: dashboardDataSource)
      : null;
  // Surgery C: one writer per router, preserved across route revisits.
  // It never queues or retries Surgery B mutations.
  final SurgeryMutationRemoteDataSource? surgeryWriter = surgerySource == null
      ? null
      : SurgeryMutationRemoteDataSource(
          reader: surgerySource,
          connectivity: ConnectivityPlusDeviceConnectivitySource(),
        );
  // RAD7 retains its one-shot writer for the router lifetime, including
  // route revisits. Neither RAD1 nor RAD6 has a replay-safe write contract.
  final Rad7RisRemoteDataSource? rad7Source =
      dashboardDataSource != null &&
          sessionNavigationGuard != null &&
          identical(
            dashboardDataSource.sessionNavigationGuard,
            sessionNavigationGuard,
          )
      ? Rad7RisRemoteDataSource(
          dashboard: dashboardDataSource,
          guard: sessionNavigationGuard,
          connectivity: ConnectivityPlusDeviceConnectivitySource(),
        )
      : null;
  final wd13RootClinicAttemptGate = Wd13RootClinicAttemptGate();
  final SupportProfileSource? supportSource = dashboardDataSource != null && sessionNavigationGuard != null &&
      identical(dashboardDataSource.sessionNavigationGuard, sessionNavigationGuard)
      ? SupportProfileSource(dashboardDataSource.apiClient, dashboardDataSource.loadSession, sessionNavigationGuard)
      : null;
  Widget buildPatientChart(BuildContext context, int patientId, {bool embedded = false}) {
    final source = patientDataSource;
    if (source == null) return const _PatientRouteUnavailableScreen();
    return patientWorkspaceTheme(
      PatientDetailScreen(
        key: ValueKey('patient-detail-route-$patientId'),
        problemSource: problemSource,
        timelineSource: timelineSource,
        hieSource: hieSource,
        labSummarySource: labReadSource,
        orderSummarySource: clinicalOrdersDataSource,
        dataSource: source,
        patientId: patientId,
        allergyDataSource: patientAllergyDataSource,
        doctorObservationSource: doctorObservationSource,
        vitalsDataSource: patientVitalsDataSource,
        admissionDataSource: patientAdmissionDataSource,
        consultationDataSource: patientConsultationDataSource,
        prescriptionDataSource: patientPrescriptionDataSource,
        clinicalAlertDataSource: patientClinicalAlertDataSource,
        onEmarRequested:
            patientAdmissionDataSource == null ||
                sessionNavigationGuard == null
            ? null
            : () => context.push<void>('/emar/patient/$patientId'),
        onMedicationReconciliationRequested:
            patientAdmissionDataSource == null ||
                sessionNavigationGuard == null
            ? null
            : () => context.push<void>(
                '/patients/$patientId/medication-reconciliation',
              ),
        onPrescriptionDetailRequested:
            p23hSourceReady && patientPrescriptionDataSource != null
            ? (id) => context.push<void>(
                '/patients/$patientId/prescriptions/$id',
              )
            : null,
        onLabOrdersRequested: labReadSource == null
            ? null
            : () =>
                  context.push<void>('/patients/$patientId/lab-orders'),
        onPharmacyStockRequested: pharmacyInventorySource == null
            ? null
            : () => context.push<void>('/pharmacy/stock'),
        onClinicalActionsRequested:
            p23hSourceReady && labReadSource != null
            ? () => context.push<void>(
                '/patients/$patientId/clinical-actions',
              )
            : null,
        workspaceEmbedded: embedded,
        emergencyAccessContext: embedded ? null : emergencyAccessContext,
      ),
    );
  }

  return GoRouter(
    initialLocation: '/login',
    refreshListenable: sessionNavigationGuard,
    redirect: (context, state) async {
      final path = state.uri.path;
      if (path == '/doctor-workspace' &&
          (sessionNavigationGuard?.canAccessProtectedRoutes != true || loadHomeSession == null)) {
        return '/login';
      }
      if (path == '/administration/platform-dashboard' &&
          (sessionNavigationGuard?.canAccessProtectedRoutes != true || loadHomeSession == null)) {
        return '/login';
      }
      final supportPath = path == '/support-profile' || path == '/support-administration';
      final guard = sessionNavigationGuard;
      final loader = loadHomeSession;
      if (supportPath && (guard?.canAccessProtectedRoutes != true || loader == null)) return '/login';
      final communicationPath = path.startsWith('/communications/');
      if (communicationPath && (guard?.canAccessProtectedRoutes != true || loader == null)) return '/login';
      // Check restored roles before mounting any existing authenticated feature.
      // The explicit session-control route is always available for sign-out.
      if (guard != null && loader != null && guard.canAccessProtectedRoutes && path != '/login') {
        final revision = guard.revision;
        try {
          final current = await loader();
          final actor = current.session;
          if (!guard.canAccessProtectedRoutes || guard.revision != revision || current.disposition != AuthSessionDisposition.ready || actor == null) return '/login';
          final role = actor.role.trim().toLowerCase();
          // Accountants use the billing-only selector, never the clinical
          // patient directory or its deep links. This mirrors backend RBAC.
          if (role == 'accountant' &&
              (path == '/patients' || path.startsWith('/patients/'))) {
            return '/home';
          }
          if (path == '/doctor-workspace' &&
              (!doctorWorkspaceStaged || role != 'doctor' || (actor.clinicContextId ?? 0) <= 0)) {
            return '/home';
          }
          if (path == '/administration/platform-dashboard' &&
              (!superAdminWorkspaceStaged || role != 'super_admin' || actor.clinicContextId != null)) {
            return '/home';
          }
          if (isRetiredSystemRole(role)) return '/login?session=1';
          if (role == supportRole && path != '/support-profile' &&
              (rad01F1Source == null ||
                  !supportAssignedRadiologyAllowed(
                    actor: actor, uri: state.uri,
                    sessionReady: guard.canAccessProtectedRoutes &&
                        guard.revision == revision,
                  ))) {
            return '/support-profile';
          }
          if (path == '/support-profile' && role != supportRole) return '/home';
          if (path == '/support-administration' && !const {'admin','super_admin'}.contains(role)) return '/home';
          if (communicationPath && (!chatFStaged || (actor.clinicContextId ?? 0) <= 0 ||
              (path == '/communications/my-consultations' ? role != 'patient' : !const {'admin', 'doctor', 'nurse'}.contains(role)))) {
            return '/home';
          }
        } on Object {
          return '/login?session=1';
        }
      }
      final authRedirect = sessionNavigationGuard?.redirect(
        state.matchedLocation,
      );
      if (authRedirect != null) return authRedirect;
      if ((state.uri.path == '/blood-bank' ||
              state.uri.path.startsWith('/blood-bank/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if (state.uri.path == '/unified-search' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // This project's default guard protects /patients only. Do not let
      // /pharmacy/stock bypass session redirection on direct/deep links.
      if (state.matchedLocation == '/pharmacy/stock' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // S12/S15: patient portal and section deep links require a live session.
      // The section screen separately enforces Patient role and session stamp.
      if ((state.matchedLocation == '/patient-portal' ||
              state.uri.path.startsWith('/patient-care/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P23I destinations lie outside the default /patients route guard.
      if ((state.matchedLocation == '/billing' ||
              state.matchedLocation == '/ambulance') &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P24C: both inbox and ID-only deep links are session protected.
      // The target itself still checks role, selected clinic, and owner.
      if ((state.uri.path == '/notifications' ||
              state.uri.path.startsWith('/notifications/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P24E device management and P24B registration are always guarded,
      // including in tests that use the default /patients-only guard.
      if ((state.matchedLocation == '/devices' ||
              state.matchedLocation == '/devices/register') &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // Surgery A direct links must be protected even with default test guard.
      if ((state.uri.path == '/surgery' ||
              state.uri.path.startsWith('/surgery/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // GAP-B and GAP-AI remain protected even with default test guards.
      if ((state.uri.path == '/account/tenant' ||
              state.uri.path == '/clinical-ai') &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if (state.uri.path.startsWith('/rad01-f3/') && sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if ((state.uri.path == '/rad01-f1' || state.uri.path.startsWith('/rad01-f1/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // RAD7 direct links are protected under the default /patients-only
      // navigation guard. The backend still rechecks role and clinic.
      if ((state.uri.path == '/radiology' || state.uri.path == '/printing') &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if ((state.uri.path == '/hie' || state.uri.path.startsWith('/hie/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if ((state.uri.path == '/radiology-staged' ||
              state.uri.path.startsWith('/radiology-staged/') ||
              state.uri.path == '/patient-radiology-copies' ||
              state.uri.path.startsWith('/patient-radiology-copies/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      if ((state.uri.path == '/lab-release' ||
              state.uri.path.startsWith('/lab-release/') ||
              state.uri.path == '/patient-lab-results' ||
              state.uri.path.startsWith('/patient-lab-results/')) &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // WD06 coordination deep links require an available signed-in session.
      // This does not grant clinic permissions or a backend-authenticated role.
      if (state.matchedLocation == '/coordination' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // WD05 administrative routes also fail closed with the default
      // /patients-only test guard. Backend roles/clinic are still authoritative.
      if ((state.matchedLocation == '/administration' ||
              state.uri.path.startsWith('/administration/') ||
              state.matchedLocation == '/reports') &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // WD04 clinical workflow entry is never reachable from a signed-out link.
      if (state.matchedLocation == '/clinical-workflows' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P25 pending-work is guarded even under the default /patients-only policy.
      if (state.matchedLocation == '/pending-work' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P24H is guarded even when the default navigation guard protects only /patients.
      if (state.matchedLocation == '/feedback' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      // P24F is a separate privileged route even under a default
      // /patients-only test guard; URLs are not authentication grants.
      if (state.matchedLocation == '/account/security' &&
          sessionNavigationGuard?.canAccessProtectedRoutes != true) {
        return '/login';
      }
      final requestedPath = state.uri.path;
      final restrictedAdminPath = const ['appointments', 'billing', 'surgery', 'consultations', 'clinical-orders', 'reports', 'pending-work'].any((segment) => requestedPath == '/$segment' || requestedPath.startsWith('/$segment/'));
      final clinicalGuard = sessionNavigationGuard;
      final clinicalLoader = loadHomeSession;
      if (restrictedAdminPath &&
          clinicalGuard != null &&
          clinicalLoader != null &&
          clinicalGuard.canAccessProtectedRoutes) {
        return await () async {
          final revision = clinicalGuard.revision;
          try {
            final current = await clinicalLoader();
            final actor = current.session;
            if (!clinicalGuard.canAccessProtectedRoutes ||
                clinicalGuard.revision != revision ||
                current.disposition != AuthSessionDisposition.ready ||
                actor == null) {
              return '/login';
            }
            return rel01AllowsRoute(requestedPath, actor.role) ? null : '/home';
          } on Object {
            return '/login';
          }
        }();
      }
      // Login and saved-session restoration use the existing guard. Once
      // ready, land on home without requiring a second manual button tap.
      // The explicit session route remains reachable for logout/recovery.
      if (loadHomeSession != null &&
          sessionNavigationGuard?.canAccessProtectedRoutes == true &&
          state.matchedLocation == '/login' &&
          state.uri.queryParameters['session'] != '1') {
        return '/home';
      }
      return null;
    },
    routes: [
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => loginScreen,
      ),
      GoRoute(
        path: '/forgot-password',
        name: 'forgot-password',
        builder: (context, state) {
          final source = authRemoteDataSource;
          if (source == null) {
            return const Scaffold(
              body: Center(child: Text('Password recovery unavailable.')),
            );
          }
          return ForgotPasswordScreen(authRemoteDataSource: source);
        },
      ),
      GoRoute(
        path: '/reset-password',
        name: 'reset-password',
        builder: (context, state) {
          final source = authRemoteDataSource;
          if (source == null) {
            return const Scaffold(
              body: Center(child: Text('Password recovery unavailable.')),
            );
          }
          // No token-bearing route arguments. Use paste-only credential input
          // until an approved verified HTTPS Android App Link is deployed.
          return ResetPasswordScreen(authRemoteDataSource: source);
        },
      ),
      GoRoute(
        path: '/support-profile',
        builder: (context, state) {
          final source = supportSource;
          return source == null ? const Scaffold(body: Center(child: Text('Support workspace unavailable.'))) : SupportProfileScreen(source: source, administrative: false,
            assignedRadiologyConfigured: rad01F1Source != null &&
                identical(rad01F1Source.guard, source.guard));
        },
      ),
      GoRoute(
        path: '/support-administration',
        builder: (context, state) {
          final source = supportSource;
          return source == null ? const Scaffold(body: Center(child: Text('Support administration unavailable.'))) : SupportProfileScreen(source: source, administrative: true);
        },
      ),
      GoRoute(
        path: '/home',
        name: 'home',
        builder: (context, state) {
          final loader = loadHomeSession;
          if (loader == null) return const _HomeRouteUnavailableScreen();
          return AuthenticatedHomeScreen(
            loadSession: loader,
            dashboardDataSource: dashboardDataSource,
            statusStripBuilder: statusStripBuilder,
            sessionNavigationGuard: sessionNavigationGuard,
            deviceRegistrationConfigured: registrationCoordinator != null,
            unifiedSearchConfigured: searchSource != null,
            dashboardRefreshHints: notificationInboxHints,
          );
        },
      ),
      ShellRoute(
        builder: (context, state, child) {
          final loader = loadHomeSession;
          // Keep the old router test seams unchanged when no home loader
          // is configured; production always injects the session loader.
          if (loader == null) return child;
          return AuthenticatedFeatureFrame(
            location: state.uri.path,
            loadSession: loader,
            sessionNavigationGuard: sessionNavigationGuard,
            statusStripBuilder: statusStripBuilder,
            child: child,
          );
        },
        routes: [
          GoRoute(
            path: '/unified-search',
            name: 'gap05-unified-search',
            builder: (context, state) {
              final source = searchSource;
              if (source == null || !source.guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Unified search unavailable.')),
                );
              }
              return UnifiedSearchScreen(source: source);
            },
          ),
          GoRoute(
            path: '/patient-portal',
            name: 'wd07b-s12-patient-portal',
            builder: (context, state) {
              final source = patientPortalSource;
              if (source == null ||
                  sessionNavigationGuard?.canAccessProtectedRoutes != true) {
                return const Scaffold(
                  body: Center(child: Text('Patient portal unavailable.')),
                );
              }
              return PatientPortalScreen(
                source: source,
                onOpenNotifications: patientPortalWorkspaceStaged &&
                    notificationSource != null && notificationActions != null
                    ? () { if (context.mounted && sessionNavigationGuard?.canAccessProtectedRoutes == true) { context.push<void>('/notifications'); } }
                    : null,
                onOpenAccount: patientPortalWorkspaceStaged
                    ? () { if (context.mounted && sessionNavigationGuard?.canAccessProtectedRoutes == true) { context.push<void>('/account'); } }
                    : null,
                onOpenAppHome: patientPortalWorkspaceStaged
                    ? () { if (context.mounted && sessionNavigationGuard?.canAccessProtectedRoutes == true) { context.go('/home'); } }
                    : null,
                onOpenSession: patientPortalWorkspaceStaged
                    ? () { if (context.mounted && sessionNavigationGuard?.canAccessProtectedRoutes == true) { context.go('/login?session=1'); } }
                    : null,
                onOpenIntegratedRadiology: patientPortalWorkspaceStaged &&
                    rad01F3Staged && rad01F1Source != null
                    ? () async {
                        if (context.mounted && sessionNavigationGuard?.canAccessProtectedRoutes == true &&
                            rad01F1Source.guard.canAccessProtectedRoutes) {
                          await context.push<void>('/rad01-f3/copies');
                        }
                      }
                    : null,
                transfusionSource: bbSource,
                onOpenTransfusions: bbSource == null ? null : () async {
                  await context.push<void>('/blood-bank');
                },
                onOpenAppointmentWorkspace: () async { await context.push<void>('/patient-care/appointments'); },
                onOpenSection: (section) async { await context.push<void>('/patient-care/$section'); },
                onOpenConsultations:
                    !chatFStaged ||
                        dashboardDataSource == null ||
                        sessionNavigationGuard == null
                    ? null
                    : () async {
                        if (!context.mounted ||
                            !sessionNavigationGuard.canAccessProtectedRoutes) {
                          return;
                        }
                        await context.push<void>('/communications/my-consultations');
                      },
                onOpenRadiologyCopies: radcSource == null
                    ? null
                    : () async {
                        try {
                          final actor = await radcSource.connect();
                          await actor.check();
                          if (actor.role == 'patient' &&
                              context.mounted &&
                              radcSource.guard.revision == actor.revision) {
                            await context.push<void>(
                              '/patient-radiology-copies',
                            );
                          }
                        } on Object {
                          /* Fail closed without navigation. */
                        }
                      },
                onOpenLabResults: labReleaseSource == null
                    ? null
                    : () async {
                        final revision = labReleaseSource.guard.revision;
                        try {
                          final actor = await labReleaseSource.connect();
                          await actor.check();
                          if (actor.role == 'patient' &&
                              context.mounted &&
                              labReleaseSource.guard.revision == revision) {
                            await context.push<void>('/patient-lab-results');
                          }
                        } on Object {
                          // No clinical data or navigation on an unavailable session.
                        }
                      },
              );
            },
          ),
          // S15: standalone read-only Patient sections, without new endpoints.
          GoRoute(
            path: '/patient-care/:section',
            name: 's15-patient-care-section',
            builder: (context, state) {
              final section = PatientWorkspaceSection.fromRoute(
                state.pathParameters['section'] ?? '',
              );
              final source = patientPortalSource;
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              if (section == null ||
                  source == null ||
                  guard == null ||
                  loader == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Patient section unavailable.')),
                );
              }
              if (c8_profile.isClinicIntegrationProfile && section == PatientWorkspaceSection.appointments && dashboardDataSource != null) {
                return C8AppointmentWorkspaceScreen(key: ValueKey('c8-patient-${state.uri}'), api: dashboardDataSource.apiClient, loadSession: loader, guard: guard, doctor: false,
                  initialAppointmentId: int.tryParse(state.uri.queryParameters['appointment_id'] ?? ''),
                  initialView: state.uri.queryParameters['view'],
                  onFullCare: () => context.push<void>('/patient-portal'));
              }
              return PatientSectionScreen(
                section: section,
                source: source,
                loadSession: loader,
                sessionNavigationGuard: guard,
              );
            },
          ),
          for (final path in const ['/rad01-f3/copies','/rad01-f3/patient/:patientId',
              '/rad01-f3/patient/:patientId/order/:orderId','/rad01-f3/meeting/:meetingId'])
            GoRoute(path:path, builder:(context,state) {
              final source = rad01F1Source;
              final args = state.pathParameters;
              int? key(String name) {
                final raw = args[name];
                if (raw == null || !RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(raw)) { return null; }
                final value = int.parse(raw);
                return value <= 2147483647 ? value : null;
              }
              if (!rad01F3Staged || source == null || !source.guard.canAccessProtectedRoutes ||
                  state.uri.hasQuery || state.uri.hasFragment || (path.contains('meeting') && !chatFStaged) ||
                  ['patientId','orderId','meetingId'].any((n) => path.contains(':$n') && key(n) == null)) {
                return const Scaffold(body:Center(child:Text('Staged imaging unavailable.')));
              }
              return Rad01F3Workspace(key:ValueKey(state.uri.path), source:source,
                patientId:key('patientId'), orderId:key('orderId'), meetingId:key('meetingId'));
            }),
          GoRoute(
            path: '/rad01-f1',
            name: 'rad01-f1-planning',
            builder: (context, state) {
              final source = rad01F1Source;
              if (source == null || !source.guard.canAccessProtectedRoutes) {
                return const Scaffold(body: Center(child: Text('Staged radiology unavailable.')));
              }
              return Rad01F1Workspace(source: source);
            },
          ),
          GoRoute(
            path: '/rad01-f1/consultation/:patientId/:consultationId',
            name: 'rad01-f1-outpatient-planning',
            builder: (context, state) {
              final source = rad01F1Source;
              final consultations = consultationDataSource;
              final patientRaw = state.pathParameters['patientId'];
              final consultationRaw = state.pathParameters['consultationId'];
              final patient = int.tryParse(patientRaw ?? '');
              final consultation = int.tryParse(consultationRaw ?? '');
              if (source == null || consultations == null ||
                  !source.guard.canAccessProtectedRoutes ||
                  !identical(consultations.sessionNavigationGuard, source.guard) ||
                  !identical(consultations.apiClient, source.api) ||
                  patient == null || patient <= 0 || patient > 2147483647 || '$patient' != patientRaw ||
                  consultation == null || consultation <= 0 || consultation > 2147483647 || '$consultation' != consultationRaw) {
                return const Scaffold(body: Center(child: Text('Outpatient radiology unavailable.')));
              }
              return Rad01F1Workspace(
                key: ValueKey('rad01-f1-outpatient-$patient-$consultation'),
                source: source, consultations: consultations,
                patientId: patient, consultationId: consultation,
              );
            },
          ),
          GoRoute(
            path: '/radiology',
            name: 'rad7-radiology-ris',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final source = rad7Source;
              if (guard == null ||
                  source == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Radiology unavailable.')),
                );
              }
              return Rad7RadiologyScreen(
                source: source,
                guard: guard,
                onOpenStaged: radcSource == null
                    ? null
                    : (examId) async {
                        final actor = await radcSource.connect();
                        await actor.check();
                        if (actor.role == 'doctor' &&
                            context.mounted &&
                            radcSource.guard.revision == actor.revision) {
                          await context.push<void>('/radiology-staged/$examId');
                        }
                      },
              );
            },
          ),
          GoRoute(
            path: '/clinical-ai',
            name: 'gapai-clinical-advisory',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              final connectivity = deviceRegistrationConnectivitySource;
              if (guard == null ||
                  dashboard == null ||
                  connectivity == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Clinical AI unavailable.')),
                );
              }
              return ClinicalAiWorkspaceScreen(
                source: ClinicalAiRemoteDataSource(
                  dashboard: dashboard,
                  guard: guard,
                  connectivity: connectivity,
                ),
                guard: guard,
              );
            },
          ),
          GoRoute(
            path: '/printing',
            name: 'rad7-shared-hospital-printing',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final source = dashboardDataSource;
              if (guard == null ||
                  source == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Printing unavailable.')),
                );
              }
              return Rad7PrintingScreen(dashboard: source, guard: guard);
            },
          ),
          GoRoute(
            path: '/surgery',
            name: 'surgery-a-worklist',
            builder: (context, state) {
              final source = surgerySource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !source.canOpen ||
                  !identical(
                    source.dashboardSource.sessionNavigationGuard,
                    guard,
                  )) {
                return const Scaffold(
                  body: Center(child: Text('Surgery worklist unavailable.')),
                );
              }
              return SurgeryWorklistScreen(source: source, guard: guard);
            },
          ),
          GoRoute(
            path: '/surgery/cases/:caseId/actions',
            name: 'surgery-c-documentation-actions',
            builder: (context, state) {
              final source = surgerySource;
              final writer = surgeryWriter;
              final guard = sessionNavigationGuard;
              final textId = state.pathParameters['caseId'];
              final caseId = int.tryParse(textId ?? '');
              if (source == null ||
                  writer == null ||
                  guard == null ||
                  !source.canOpen ||
                  !identical(
                    source.dashboardSource.sessionNavigationGuard,
                    guard,
                  ) ||
                  caseId == null ||
                  caseId <= 0 ||
                  textId != caseId.toString()) {
                return const Scaffold(
                  body: Center(child: Text('Surgery actions unavailable.')),
                );
              }
              return SurgeryActionScreen(
                caseId: caseId,
                reader: source,
                writer: writer,
                guard: guard,
              );
            },
          ),
          GoRoute(
            path: '/surgery/cases/:caseId',
            name: 'surgery-a-case-detail',
            builder: (context, state) {
              final source = surgerySource;
              final guard = sessionNavigationGuard;
              final textId = state.pathParameters['caseId'];
              final caseId = int.tryParse(textId ?? '');
              if (source == null ||
                  guard == null ||
                  !source.canOpen ||
                  !identical(
                    source.dashboardSource.sessionNavigationGuard,
                    guard,
                  ) ||
                  caseId == null ||
                  caseId <= 0 ||
                  textId != caseId.toString()) {
                return const Scaffold(
                  body: Center(child: Text('Surgery case unavailable.')),
                );
              }
              return SurgeryCaseDetailScreen(
                source: source,
                guard: guard,
                caseId: caseId,
              );
            },
          ),
          GoRoute(
            path: '/billing',
            name: 'p23i-billing-workspace',
            builder: (context, state) =>
                p23iWorkspace(P23IWorkspaceMode.billing),
          ),
          GoRoute(
            path: '/ambulance',
            name: 'p23i-ambulance-workspace',
            builder: (context, state) =>
                p23iWorkspace(P23IWorkspaceMode.ambulance),
          ),
          GoRoute(
            path: '/staff-directory',
            name: 'staff-workspace-directory',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null || dashboard == null || !guard.canAccessProtectedRoutes || !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(body: Center(child: Text('Staff directory unavailable.')));
              }
              final raw = state.uri.queryParameters['staff_id'];
              final id = raw == null ? null : int.tryParse(raw);
              if (raw != null && (id == null || !StaffDirectoryRemote.validId(id))) {
                return const Scaffold(body: Center(child: Text('Invalid staff reference.')));
              }
              return StaffDirectoryScreen(key: ValueKey('staff-directory-$id'), source: StaffDirectoryRemote(dashboard.apiClient,dashboard.loadSession,guard),initialStaffId:id);
            },
          ),
          GoRoute(
            path: '/account',
            name: 'account-clinic',
            builder: (context, state) {
              final profile = profileDataSource;
              final auth = authRemoteDataSource;
              final switcher = clinicContextSwitcher;
              final loader = loadHomeSession;
              if (profile == null ||
                  auth == null ||
                  switcher == null ||
                  loader == null) {
                return const Scaffold(
                  body: Center(child: Text('Account is not configured.')),
                );
              }
              return AccountClinicScreen(
                loadSession: loader,
                profileDataSource: profile,
                authRemoteDataSource: auth,
                clinicContextSwitcher: switcher,
                signOutCoordinator: signOutCoordinator,
                sessionNavigationGuard: sessionNavigationGuard,
              );
            },
          ),
          GoRoute(
            path: '/account/tenant',
            name: 'gapb-tenant-context',
            builder: (context, state) {
              final loader = loadHomeSession;
              final remote = authRemoteDataSource;
              final switcher = clinicContextSwitcher;
              final guard = sessionNavigationGuard;
              if (loader == null ||
                  remote == null ||
                  switcher == null ||
                  guard == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Hospital context unavailable.')),
                );
              }
              return TenantContextScreen(
                loadSession: loader,
                remote: remote,
                switcher: switcher,
                guard: guard,
              );
            },
          ),
          GoRoute(
            path: '/account/security',
            name: 'p24f-session-security',
            builder: (context, state) {
              final loader = loadHomeSession;
              final guard = sessionNavigationGuard;
              final signOut = signOutCoordinator;
              if (loader == null ||
                  guard == null ||
                  signOut == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Session security unavailable.')),
                );
              }
              return SessionSecurityScreen(
                loadSession: loader,
                sessionNavigationGuard: guard,
                performSignOut: signOut.signOut,
                deviceManagementConfigured: managementSource != null,
                mfaEnrollmentConfigured: authRemoteDataSource != null,
              );
            },
          ),
          GoRoute(
            path: '/account/security/mfa',
            name: 'g05-super-admin-mfa-enrollment',
            builder: (context, state) {
              final loader = loadHomeSession;
              final guard = sessionNavigationGuard;
              final signOut = signOutCoordinator;
              final remote = authRemoteDataSource;
              if (loader == null ||
                  guard == null ||
                  signOut == null ||
                  remote == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(
                    child: Text('Authenticator enrollment unavailable.'),
                  ),
                );
              }
              return SuperAdminMfaEnrollmentScreen(
                remote: remote,
                loadSession: loader,
                guard: guard,
                onEnrollmentConfirmed: () async {
                  await signOut.signOut();
                },
              );
            },
          ),
          GoRoute(
            path: '/notifications',
            name: 'p24a-notification-inbox',
            builder: (context, state) {
              final source = notificationSource;
              final actions = notificationActions;
              if (source == null ||
                  actions == null ||
                  !source.sessionNavigationGuard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Notification inbox unavailable.')),
                );
              }
              return NotificationInboxScreen(
                enableCategoryFilter: chatFStaged || sharedApplicationStaged,
                refreshHints: notificationInboxHints,
                source: source,
                actions: actions,
                onOpenLink: (id) async {
                  await context.push<void>(NotificationDeepLink.pathForId(id));
                },
              );
            },
          ),
          GoRoute(
            path: '/devices',
            name: 'p24e-device-management',
            builder: (context, state) {
              final source = managementSource;
              if (source == null ||
                  !source
                      .registrationScope
                      .sessionNavigationGuard
                      .canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Device management unavailable.')),
                );
              }
              return DeviceManagementScreen(source: source);
            },
          ),
          GoRoute(
            path: '/devices/register',
            name: 'p24b-device-registration',
            builder: (context, state) {
              final coordinator = registrationCoordinator;
              if (coordinator == null ||
                  !coordinator
                      .source
                      .sessionNavigationGuard
                      .canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(
                    child: Text(
                      'Device registration unavailable: provider not configured.',
                    ),
                  ),
                );
              }
              return DeviceRegistrationScreen(coordinator: coordinator);
            },
          ),
          GoRoute(
            path: '/notifications/:notificationId',
            name: 'p24c-notification-deep-link',
            builder: (context, state) {
              // No ID, clinic, token, content or reference in a query.
              final link = NotificationDeepLink.parse(state.uri.toString());
              if (link == null ||
                  state.pathParameters['notificationId'] !=
                      link.notificationId.toString()) {
                return const Scaffold(
                  body: Center(
                    child: Text('Invalid or unsupported notification link.'),
                  ),
                );
              }
              final source = notificationSource;
              final actions = notificationActions;
              if (source == null ||
                  actions == null ||
                  !source.sessionNavigationGuard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Notification link unavailable.')),
                );
              }
              // Detail always re-fetches and verifies role, user and clinic.
              // Its reference fields never authorize a clinical route.
              return NotificationDetailScreen(
                key: ValueKey('notification-${link.notificationId}'),
                id: link.notificationId,
                source: source,
                actions: actions,
                onOpenAppointment: !c8_profile.isClinicIntegrationProfile ? null : (id) async {
                  final guard = source.sessionNavigationGuard;
                  final revision = guard.revision;
                  try {
                    final target = await source.appointmentTarget(id);
                    if (!context.mounted || target == null || !guard.canAccessProtectedRoutes || guard.revision != revision) {
                      return false;
                    }
                    await context.push<void>(target);
                    return guard.canAccessProtectedRoutes && guard.revision == revision;
                  } on Object {
                    return false;
                  }
                },
                onOpenStagedRadiology:
                    radcSource == null ||
                        !identical(
                          source.sessionNavigationGuard,
                          radcSource.guard,
                        )
                    ? null
                    : (id) async {
                        final identity = await source.requireSession();
                        final target = await source.stagedRadiologyTarget(
                          id,
                          expected: identity,
                        );
                        if (target == null) {
                          return false;
                        }
                        final actor = await radcSource.connect();
                        if (actor.role != 'patient' ||
                            actor.revision != identity.guardRevision ||
                            !actor.matches(identity.session)) {
                          return false;
                        }
                        // Recheck actual ownership/release before opening a detail route.
                        await actor.patientDetail(target);
                        await actor.check();
                        if (!context.mounted ||
                            radcSource.guard.revision != actor.revision) {
                          return false;
                        }
                        await context.push<void>(
                          '/patient-radiology-copies/$target',
                        );
                        return true;
                      },
                onOpenReleasedLab:
                    labReleaseSource == null ||
                        !identical(
                          source.sessionNavigationGuard,
                          labReleaseSource.guard,
                        )
                    ? null
                    : (id) async {
                        final revision = labReleaseSource.guard.revision;
                        final identity = await source.requireSession();
                        final target = await source.releasedLabTarget(
                          id,
                          expected: identity,
                        );
                        if (target == null) return false;
                        final actor = await labReleaseSource.connect();
                        await actor.check();
                        final current = await labReleaseSource.loadSession();
                        final user = current.session;
                        final expected = identity.session;
                        if (actor.role != 'patient' ||
                            !context.mounted ||
                            labReleaseSource.guard.revision != revision ||
                            identity.guardRevision != revision ||
                            current.disposition !=
                                AuthSessionDisposition.ready ||
                            user == null ||
                            user.userId != expected.userId ||
                            user.role != expected.role ||
                            user.clinicContextId != expected.clinicContextId ||
                            user.tenantId != expected.tenantId ||
                            user.accessToken != expected.accessToken ||
                            user.refreshToken != expected.refreshToken) {
                          return false;
                        }
                        await context.push<void>(
                          '/patient-lab-results/$target',
                        );
                        return true;
                      },
              );
            },
          ),
          GoRoute(
            path: '/pending-work',
            name: 'p25-pending-work-center',
            builder: (context, state) {
              final source = pendingWorkSource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !identical(source.guard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Pending work unavailable.')),
                );
              }
              return PendingWorkCenterScreen(source: source);
            },
          ),
          GoRoute(
            path: '/feedback',
            name: 'p24h-feedback-workspace',
            builder: (context, state) {
              final source = feedbackSource;
              if (source == null ||
                  !source.sessionNavigationGuard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Feedback unavailable.')),
                );
              }
              return FeedbackWorkspaceScreen(source: source);
            },
          ),
          GoRoute(
            path: '/chat',
            name: 'clinic-chat-inbox',
            builder: (context, state) {
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              if (admissions == null ||
                  guard == null ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Clinic messages unavailable.')),
                );
              }
              return ClinicChatInboxScreen(
                dataSource: ClinicChatReadRemoteDataSource(
                  apiClient: admissions.apiClient,
                  loadSession: admissions.loadSession,
                  sessionNavigationGuard: guard,
                ),
              );
            },
          ),
          for (final entry in const {
            'calls': 'sessions',
            'invitations': 'invitations',
            'consultations': 'patient',
            'my-consultations': 'patient',
          }.entries)
            GoRoute(
              path: '/communications/${entry.key}',
              builder: (context, state) {
                final guard = sessionNavigationGuard;
                final dashboard = dashboardDataSource;
                if (!chatFStaged || guard == null || dashboard == null ||
                    !guard.canAccessProtectedRoutes || !identical(dashboard.sessionNavigationGuard, guard)) {
                  return const Scaffold(body: Center(child: Text('Communication unavailable.')));
                }
                return ChatFWorkspace(
                  key: ValueKey('communication-${entry.key}'),
                  read: ClinicChatReadRemoteDataSource(apiClient: dashboard.apiClient,
                    loadSession: dashboard.loadSession, sessionNavigationGuard: guard),
                  patientOnly: entry.key == 'my-consultations', fixedSection: entry.value,
                );
              },
            ),
          // WD06: one coordination entry to existing, backend-authorized UIs.
          GoRoute(
            path: '/coordination',
            name: 'wd06-coordination',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              if (guard == null ||
                  loader == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Coordination unavailable.')),
                );
              }
              return Wd06CoordinationHub(
                loadSession: loader,
                sessionNavigationGuard: guard,
                apiClient: dashboardDataSource?.apiClient,
                connectivity:
                    deviceRegistrationConnectivitySource ??
                    ConnectivityPlusDeviceConnectivitySource(),
                onOpen: (path) => context.push<void>(path),
              );
            },
          ),
          GoRoute(
            path: '/hie',
            name: 'hie-staged-workspace',
            builder: (context, state) {
              final source = hieSource;
              if (source == null || !source.guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('HIE workspace unavailable.')),
                );
              }
              return HieWorkspaceScreen(source: source);
            },
          ),
          // Older HIE links resolve to the canonical, server-scoped chart.
          // This does not grant access or export approval. The chart renders
          // its existing FHIR panel only after a verified patient read.
          GoRoute(
            path: '/hie/patient/:patientId',
            name: 'hie-patient-chart-alias',
            redirect: (context, state) async {
              final source = hieSource;
              final guard = sessionNavigationGuard;
              final raw = state.pathParameters['patientId'];
              final id = int.tryParse(raw ?? '');
              if (guard == null || !guard.canAccessProtectedRoutes) {
                return '/login';
              }
              if (source == null ||
                  !identical(source.guard, guard) ||
                  state.uri.hasQuery ||
                  state.uri.hasFragment ||
                  id == null ||
                  id <= 0 ||
                  id > 2147483647 ||
                  id.toString() != raw ||
                  (patientDataSource != null &&
                      !identical(
                        patientDataSource.sessionNavigationGuard,
                        guard,
                      ))) {
                return '/hie';
              }
              final revision = guard.revision;
              try {
                final role = await source.role();
                if (!guard.canAccessProtectedRoutes ||
                    guard.revision != revision) {
                  return '/login';
                }
                return hieViewRoles.contains(role) ? '/patients/$id' : '/hie';
              } on Object {
                return guard.canAccessProtectedRoutes &&
                        guard.revision == revision
                    ? '/hie'
                    : '/login';
              }
            },
          ),
          for (final path in [
            '/radiology-staged',
            '/radiology-staged/:examId',
            '/patient-radiology-copies',
            '/patient-radiology-copies/:examId',
          ])
            GoRoute(
              path: path,
              builder: (context, state) {
                final source = radcSource;
                final raw = state.pathParameters['examId'];
                final id = raw == null ? null : int.tryParse(raw);
                final patientOnly = path.startsWith(
                  '/patient-radiology-copies',
                );
                if (source == null ||
                    !source.guard.canAccessProtectedRoutes ||
                    state.uri.hasQuery ||
                    state.uri.hasFragment ||
                    (raw != null &&
                        (id == null ||
                            id <= 0 ||
                            id > 2147483647 ||
                            '$id' != raw))) {
                  return const Scaffold(
                    body: Center(
                      child: Text('Staged radiology navigation unavailable.'),
                    ),
                  );
                }
                return RadcWorkspaceScreen(
                  key: ValueKey('radc-$patientOnly-$id'),
                  source: source,
                  patientOnly: patientOnly,
                  initialExamId: id,
                );
              },
            ),
          for (final path in [
            '/lab-release',
            '/lab-release/:orderId',
            '/patient-lab-results',
            '/patient-lab-results/:orderId',
          ])
            GoRoute(
              path: path,
              builder: (context, state) {
                final source = labReleaseSource;
                final patientOnly = path.startsWith('/patient-lab-results');
                final raw = state.pathParameters['orderId'];
                final id = raw == null ? null : int.tryParse(raw);
                if (source == null ||
                    !source.guard.canAccessProtectedRoutes ||
                    state.uri.hasQuery ||
                    state.uri.hasFragment ||
                    (raw != null &&
                        (id == null ||
                            id <= 0 ||
                            id > 2147483647 ||
                            '$id' != raw))) {
                  return const Scaffold(
                    body: Center(
                      child: Text('Laboratory release navigation unavailable.'),
                    ),
                  );
                }
                return LabReleaseWorkspaceScreen(
                  key: ValueKey('lab-release-$patientOnly-$id'),
                  source: source,
                  initialOrderId: id,
                  patientOnly: patientOnly,
                );
              },
            ),
          GoRoute(
            path: '/administration/print-tools',
            name: 'l05-document-tools',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (!brandingStaged ||
                  guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Document tools unavailable.')),
                );
              }
              return PrintToolsScreen(
                source: PrintToolsRemote(
                  api: dashboard.apiClient,
                  guard: guard,
                  loadSession: dashboard.loadSession,
                ),
              );
            },
          ),
          for (final platform in [false, true])
            GoRoute(
              path: platform
                  ? '/administration/branding-entitlements'
                  : '/administration/document-branding',
              name: platform
                  ? 'l05-branding-entitlements'
                  : 'l05-document-branding',
              builder: (context, state) {
                final guard = sessionNavigationGuard;
                final dashboard = dashboardDataSource;
                if (!brandingStaged ||
                    guard == null ||
                    dashboard == null ||
                    !guard.canAccessProtectedRoutes ||
                    !identical(dashboard.sessionNavigationGuard, guard)) {
                  return const Scaffold(
                    body: Center(child: Text('Branding unavailable.')),
                  );
                }
                return BrandingScreen(
                  key: ValueKey('l05-branding-$platform'),
                  platform: platform,
                  onSwitchBranch: platform || clinicContextSwitcher == null ? null : (id) async {
                    await clinicContextSwitcher.selectMemberClinic(id);
                  },
                  source: BrandingRemote(
                    api: dashboard.apiClient,
                    loadSession: dashboard.loadSession,
                    guard: guard,
                  ),
                );
              },
            ),
          GoRoute(
            path: '/administration/platform-dashboard',
            name: 'ui19-platform-dashboard',
            builder: (context, state) {
              final source = dashboardDataSource;
              final guard = sessionNavigationGuard;
              if (!superAdminWorkspaceStaged || source == null || guard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const Center(child: Text('Platform dashboard unavailable.'));
              }
              return ListView(
                key: const ValueKey('ui19-platform-dashboard'),
                padding: const EdgeInsets.all(16),
                children: [
                  const PlatformHeading(title: 'Platform overview',
                    subtitle: 'All clinics · system scope'),
                  const SizedBox(height: 16),
                  DashboardOverviewPanel(dataSource: source, expectedRole: 'super_admin',
                    expectedClinicId: null, sessionNavigationGuard: guard,
                    refreshHints: notificationInboxHints),
                ],
              );
            },
          ),
          // WD13 system-level clinic registry: Flask remains authoritative.
          // Root POST is compile-time locked until entitlement enforcement.
          GoRoute(
            path: '/administration/clinics',
            name: 'wd13-superadmin-root-clinics',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Clinic registry unavailable.')),
                );
              }
              return Wd13ClinicManagementScreen(
                source: Wd13ClinicManagementRemoteDataSource(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  sessionNavigationGuard: guard,
                  createGate: wd13RootClinicAttemptGate,
                ),
              );
            },
          ),
          // Missing-only Super Admin workspace. Shared session and one-shot gate.
          GoRoute(
            path: '/administration/sa-workspace',
            name: 'sa-workspace',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Administration unavailable.')),
                );
              }
              return SaWorkspaceScreen(
                source: SaWorkspaceRemote(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  guard: guard,
                  gate: wd09cfOneShotGate,
                  staging: const bool.fromEnvironment(
                    'CSP_SA_STAGING_WRITES',
                    defaultValue: true,
                  ),
                ),
              );
            },
          ),
          // Clinic Admin mode: same workspace and one-shot gate; no platform operations.
          GoRoute(
            path: '/administration/clinic-workspace',
            name: 'clinic-workspace',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Administration unavailable.')),
                );
              }
              final source = SaWorkspaceRemote(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  guard: guard,
                  gate: wd09cfOneShotGate,
                  adminMode: true,
                  staging: const bool.fromEnvironment(
                    'CSP_ADMIN_STAGING_WRITES',
                    defaultValue: true,
                  ),
                );
              if (state.uri.queryParameters['scope'] == 'governance') {
                return clinicGovernanceStaged
                    ? ClinicGovernanceScreen(source: source, onOpen: (path) async {
                        if (context.mounted && guard.canAccessProtectedRoutes) await context.push<void>(path);
                      })
                    : const Scaffold(body: Center(child: Text('Clinic configuration unavailable.')));
              }
              if (state.uri.queryParameters['scope'] == 'facilities') {
                return facilitiesWorkspaceStaged
                    ? FacilitiesWorkspaceScreen(source: source)
                    : const Scaffold(body: Center(child: Text('Facilities workspace unavailable.')));
              }
              return SaWorkspaceScreen(source: source);
            },
          ),
          GoRoute(
            path: '/doctor-workspace',
            name: 'doctor-clinical-workspace',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              if (!doctorWorkspaceStaged || source == null || guard == null ||
                  loader == null || !guard.canAccessProtectedRoutes ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const Scaffold(body: Center(child: Text('Doctor workspace unavailable.')));
              }
              final patientReader = identical(patientDataSource?.sessionNavigationGuard, guard)
                  ? patientDataSource : null;
              final vitalsReader = identical(patientVitalsDataSource?.sessionNavigationGuard, guard)
                  ? patientVitalsDataSource : null;
              return DoctorWorkspaceScreen(
                api: source.apiClient, loadSession: loader, guard: guard,
                patientSource: patientReader, vitalsSource: vitalsReader,
                onVisit: (id) async {
                  if (context.mounted && guard.canAccessProtectedRoutes) {
                    await context.push<void>('/appointments?appointment_id=$id');
                  }
                },
                onChart: patientReader == null ? null : (id) async {
                  if (context.mounted && guard.canAccessProtectedRoutes) {
                    await context.push<void>('/patients/$id');
                  }
                },
                onAlerts: clinicalSafetyDataSource == null ? null : () async {
                  if (context.mounted && guard.canAccessProtectedRoutes) {
                    await context.push<void>('/clinical-safety');
                  }
                },
              );
            },
          ),
          // Doctor-specific allowlist; never open the Admin workspace.
          GoRoute(
            path: '/administration/doctor-workspace',
            name: 'doctor-workspace',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Doctor workspace unavailable.')),
                );
              }
              return SaWorkspaceScreen(
                source: SaWorkspaceRemote(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  guard: guard,
                  gate: wd09cfOneShotGate,
                  doctorMode: true,
                ),
              );
            },
          ),
          // WD05 admin/reporting: verified session and existing backend only.
          GoRoute(
            path: '/administration',
            name: 'wd05-administration',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              if (guard == null ||
                  loader == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Administration unavailable.')),
                );
              }
              final dashboard = dashboardDataSource;
              return Wd05AdministrationHub(
                loadSession: loader,
                sessionNavigationGuard: guard,
                onOpen: (path) => context.push<void>(path),
                onOpenWorkforce: hrWorkspaceStaged && roleGapWorkforceStaged &&
                    dashboard != null && identical(dashboard.sessionNavigationGuard, guard)
                    ? () {
                        if (!context.mounted || !guard.canAccessProtectedRoutes) {
                          return;
                        }
                        Navigator.of(context).push<void>(MaterialPageRoute<void>(
                          builder: (_) => RoleGapWorkforceWorkspace(
                            read: ClinicChatReadRemoteDataSource(
                              apiClient: dashboard.apiClient,
                              loadSession: loader,
                              sessionNavigationGuard: guard,
                            ),
                          ),
                        ));
                      }
                    : null,
              );
            },
          ),
          for (final section in Wd05AdministrationSection.values)
            GoRoute(
              path: '/administration/${section.name}',
              name: 'wd05-${section.name}-read-only',
              builder: (context, state) {
                final guard = sessionNavigationGuard;
                final dashboard = dashboardDataSource;
                if (guard == null ||
                    dashboard == null ||
                    !guard.canAccessProtectedRoutes ||
                    !identical(dashboard.sessionNavigationGuard, guard)) {
                  return const Scaffold(
                    body: Center(
                      child: Text('Administration reader unavailable.'),
                    ),
                  );
                }
                return Wd05AdministrationReadScreen(
                  section: section,
                  source: Wd05AdministrationReadRemoteDataSource(
                    apiClient: dashboard.apiClient,
                    loadSession: dashboard.loadSession,
                    sessionNavigationGuard: guard,
                  ),
                );
              },
            ),
          // WD09A: privileged server-backed read paths; roles are checked
          // again before and after every HTTP request. No mutation is exposed.
          for (final kind in Wd09ReadKind.values)
            GoRoute(
              path: kind == Wd09ReadKind.auditLogs
                  ? '/administration/audit-logs'
                  : '/administration/users',
              name: kind == Wd09ReadKind.auditLogs
                  ? 'wd09-audit-logs'
                  : 'wd09-access-control-users',
              builder: (context, state) {
                final guard = sessionNavigationGuard;
                final dashboard = dashboardDataSource;
                if (guard == null ||
                    dashboard == null ||
                    !guard.canAccessProtectedRoutes ||
                    !identical(dashboard.sessionNavigationGuard, guard)) {
                  return const Scaffold(
                    body: Center(
                      child: Text('Privileged administration unavailable.'),
                    ),
                  );
                }
                return Wd09PrivilegedReadScreen(
                  kind: kind,
                  onManageUser: kind == Wd09ReadKind.users
                      ? (userId) => context.push<void>(
                          '/administration/users/$userId/manage',
                        )
                      : null,
                  source: Wd09PrivilegedReadRemoteDataSource(
                    apiClient: dashboard.apiClient,
                    loadSession: dashboard.loadSession,
                    sessionNavigationGuard: guard,
                  ),
                );
              },
            ),
          // WD09B: privileged mutations use the pinned Flask contract.
          // Direct links require a real session and Super Admin role, checked
          // again before every GET and PATCH by the source and backend.
          GoRoute(
            path: '/administration/users/:userId/manage',
            name: 'wd09b-user-management',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              final userId = int.tryParse(state.pathParameters['userId'] ?? '');
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard) ||
                  userId == null ||
                  userId <= 0 ||
                  userId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('User management unavailable.')),
                );
              }
              return Wd09bAccessControlMutationScreen(
                userId: userId,
                source: Wd09bAccessControlMutationRemoteDataSource(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  sessionNavigationGuard: guard,
                  oneShotGate: wd09bOneShotGate,
                ),
              );
            },
          ),
          // WD09C-F: backend-authorized operations, one-shot online writes.
          // Session, clinic and role are checked again by the remote source.
          GoRoute(
            path: '/administration/operations',
            name: 'wd09cf-operations',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Hospital operations unavailable.')),
                );
              }
              return Wd09cfOperationsScreen(
                inventoryOnly: inventoryWorkspaceStaged && state.uri.queryParameters['scope'] == 'inventory',
                source: Wd09cfOperationsRemoteDataSource(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  sessionNavigationGuard: guard,
                  gate: wd09cfOneShotGate,
                ),
              );
            },
          ),
          GoRoute(
            path: '/reports',
            name: 'wd05-generated-reports-read-only',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final dashboard = dashboardDataSource;
              if (guard == null ||
                  dashboard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(dashboard.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Reports unavailable.')),
                );
              }
              return Wd05GeneratedReportsScreen(
                source: Wd05ReportReadRemoteDataSource(
                  apiClient: dashboard.apiClient,
                  loadSession: dashboard.loadSession,
                  sessionNavigationGuard: guard,
                ),
              );
            },
          ),
          GoRoute(
            path: '/clinical-workflows',
            name: 'wd04-clinical-workflows',
            builder: (context, state) {
              final loader = loadHomeSession;
              final guard = sessionNavigationGuard;
              if (loader == null ||
                  guard == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Clinical workflows unavailable.')),
                );
              }
              return Wd04ClinicalWorkflowHub(
                loadSession: loader,
                sessionNavigationGuard: guard,
                onOpen: (path) => context.go(path),
              );
            },
          ),
          GoRoute(
            path: '/wards',
            name: 'p23e-b-wards',
            builder: (context, state) {
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              if (admissions == null ||
                  guard == null ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Ward dashboard unavailable.')),
                );
              }
              return WardDashboardScreen(
                problemSource: problemSource,
                adminSource: SaWorkspaceRemote(
                  apiClient: admissions.apiClient,
                  loadSession: admissions.loadSession,
                  guard: guard,
                  gate: wd09cfOneShotGate,
                  adminMode: true,
                  staging: const bool.fromEnvironment('CSP_ADMIN_STAGING_WRITES'),
                ),
                dataSource: WardDashboardRemoteDataSource(
                  apiClient: admissions.apiClient,
                  loadSession: admissions.loadSession,
                  sessionNavigationGuard: guard,
                ),
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders',
            name: 'clinical-orders-workspace',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(child: Text('Clinical orders unavailable.')),
                );
              }
              return ClinicalOrdersWorkspaceScreen(
                dataSource: source,
                onPatientSelected: (id) =>
                    context.push<void>('/clinical-orders/patient/$id'),
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId/imaging',
            name: 'p23d-imaging-orders',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  admissions == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('Imaging order route unavailable.')),
                );
              }
              return ImagingProcedureOrdersScreen(
                key: ValueKey('p23d-b-imaging-$patientId'),
                unifiedSource: source,
                admissionDataSource: admissions,
                patientId: patientId,
                kind: 'imaging',
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId/procedures',
            name: 'p23d-procedure-orders',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  admissions == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text('Procedure order route unavailable.'),
                  ),
                );
              }
              return ImagingProcedureOrdersScreen(
                key: ValueKey('p23d-b-procedures-$patientId'),
                unifiedSource: source,
                admissionDataSource: admissions,
                patientId: patientId,
                kind: 'procedures',
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId/diets',
            name: 'p23d-diet-orders',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  admissions == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('Diet order route unavailable.')),
                );
              }
              return DietNursingOrdersScreen(
                key: ValueKey('p23d-c-diets-$patientId'),
                unifiedSource: source,
                admissionDataSource: admissions,
                patientId: patientId,
                kind: 'diets',
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId/nursing-orders',
            name: 'p23d-nursing-orders',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  admissions == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('Nursing order route unavailable.')),
                );
              }
              return DietNursingOrdersScreen(
                key: ValueKey('p23d-c-nursing-$patientId'),
                unifiedSource: source,
                admissionDataSource: admissions,
                patientId: patientId,
                kind: 'nursing-orders',
              );
            },
          ),
          for (final path in const [
            '/blood-bank',
            '/blood-bank/order/:orderId',
            '/blood-bank/patient/:patientId',
            '/blood-bank/patient/:patientId/order/:orderId',
            '/blood-bank/patient/:patientId/transfusion/:transfusionId',
          ])
            GoRoute(
              path: path,
              builder: (context, state) => bbWorkspace(state),
            ),
          GoRoute(
            path: '/clinical-orders/blood-products',
            name: 'p23d-d-blood-lookup',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(
                    child: Text('Blood-product orders unavailable.'),
                  ),
                );
              }
              return BloodProductOrdersScreen(
                key: const ValueKey('p23d-d-blood-lookup'),
                onOpenBloodBank: () => context.push<void>('/blood-bank'),
                onOpenInventoryOrder: (order) =>
                    context.push<void>('/blood-bank/order/${order.id}'),
                unifiedSource: source,
                admissionDataSource: patientAdmissionDataSource,
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId/blood-products',
            name: 'p23d-d-blood-patient',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  admissions == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text('Blood-product orders unavailable.'),
                  ),
                );
              }
              return BloodProductOrdersScreen(
                key: ValueKey('p23d-d-blood-patient-$patientId'),
                onOpenBloodBank: () =>
                    context.push<void>('/blood-bank/patient/$patientId'),
                onOpenInventoryOrder: (order) => context.push<void>(
                  '/blood-bank/patient/$patientId/order/${order.id}',
                ),
                unifiedSource: source,
                admissionDataSource: admissions,
                patientId: patientId,
              );
            },
          ),
          GoRoute(
            path: '/clinical-orders/patient/:patientId',
            name: 'clinical-orders-patient',
            builder: (context, state) {
              final source = clinicalOrdersDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('Clinical orders unavailable.')),
                );
              }
              return ClinicalOrdersWorkspaceScreen(
                key: ValueKey('p23d-orders-patient-$patientId'),
                dataSource: source,
                patientId: patientId,
                onPatientSelected: (id) =>
                    context.push<void>('/clinical-orders/patient/$id'),
                onConsultationSelected: (patient, consultation) =>
                    context.push<void>(
                      '/consultations/patient/$patient/$consultation',
                    ),
                onImagingRequested: (id) =>
                    context.push<void>('/clinical-orders/patient/$id/imaging'),
                onProcedureRequested: (id) => context.push<void>(
                  '/clinical-orders/patient/$id/procedures',
                ),
                onDietRequested: (id) =>
                    context.push<void>('/clinical-orders/patient/$id/diets'),
                onNursingRequested: (id) => context.push<void>(
                  '/clinical-orders/patient/$id/nursing-orders',
                ),
                onBloodRequested: (id) => context.push<void>(
                  '/clinical-orders/patient/$id/blood-products',
                ),
              );
            },
          ),
          GoRoute(
            path: '/consultations/my-workspace',
            name: 'doctor-consultation-history',
            builder: (context, state) {
              final source = doctorObservationSource;
              if (source == null) {
                return const Scaffold(
                  body: Center(child: Text('Doctor workspace unavailable.')),
                );
              }
              return DoctorDirectoryScreen(source: source, initialStaffId: int.tryParse(state.uri.queryParameters['staff_id'] ?? ''));
            },
          ),
          GoRoute(
            path: '/account/doctor-profile',
            name: 'doctor-own-profile',
            builder: (context, state) {
              final source = doctorObservationSource;
              if (source == null) {
                return const Scaffold(
                  body: Center(child: Text('Doctor profile unavailable.')),
                );
              }
              return DoctorDirectoryScreen(source: source, profileOnly: true);
            },
          ),
          GoRoute(
            path: '/consultations/templates',
            name: 'consultation-templates',
            builder: (context, state) {
              final source = consultationDataSource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !guard.canAccessProtectedRoutes ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(
                    child: Text('Consultation templates unavailable.'),
                  ),
                );
              }
              return ConsultationTemplatesScreen(
                source: ConsultationTemplateSource(source, wd09cfOneShotGate),
              );
            },
          ),
          GoRoute(
            path: '/consultations',
            name: 'consultations-start',
            builder: (context, state) {
              final source = consultationDataSource;
              final guard = sessionNavigationGuard;
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const Scaffold(
                  body: Center(child: Text('Consultations unavailable.')),
                );
              }
              return ConsultationStartScreen(
                dataSource: source,
                onCreated: (patientId, consultationId) => context.go(
                  '/consultations/patient/$patientId/$consultationId',
                ),
              );
            },
          ),

          GoRoute(
            path: '/consultations/patient/:patientId/:consultationId/note',
            name: 'consultation-clinical-note-lifecycle',
            builder: (context, state) {
              final source = consultationDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              final consultationId = int.tryParse(
                state.pathParameters['consultationId'] ?? '',
              );
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  patientId == null ||
                  patientId <= 0 ||
                  consultationId == null ||
                  consultationId <= 0) {
                return const Scaffold(
                  body: Center(child: Text('Clinical note unavailable.')),
                );
              }
              return ConsultationClinicalNoteScreen(
                key: ValueKey('p23c-note-route-$patientId-$consultationId'),
                problemSource: problemSource,
                consultationDataSource: source,
                patientId: patientId,
                consultationId: consultationId,
                prescriptionReader: patientPrescriptionDataSource,
                onReadRecord: () => context.push<void>(
                  '/consultations/patient/$patientId/$consultationId',
                ),
                onPatientChart: patientDataSource == null
                    ? null
                    : () => context.push<void>('/patients/$patientId'),
                onClinicalOrders: clinicalOrdersDataSource == null ||
                        !identical(clinicalOrdersDataSource.sessionNavigationGuard, guard)
                    ? null
                    : () => context.push<void>(
                        '/clinical-orders/patient/$patientId',
                      ),
                onPatientOrders: labReadSource == null
                    ? null
                    : () => context.push<void>(
                        '/patients/$patientId/lab-orders',
                      ),
                onTemplates: () => context.push<void>('/consultations/templates'),
              );
            },
          ),
          GoRoute(
            path: '/consultations/patient/:patientId/:consultationId',
            name: 'consultation-detail',
            builder: (context, state) {
              final source = consultationDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              final consultationId = int.tryParse(
                state.pathParameters['consultationId'] ?? '',
              );
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  patientId == null ||
                  patientId <= 0 ||
                  consultationId == null ||
                  consultationId <= 0) {
                return const Scaffold(
                  body: Center(child: Text('Consultation record unavailable.')),
                );
              }
              return ConsultationDetailScreen(
                key: ValueKey('p23c-consultation-$patientId-$consultationId'),
                prescriptionReader: patientPrescriptionDataSource,
                problemSource: problemSource,
                dataSource: source,
                patientId: patientId,
                consultationId: consultationId,
                onClinicalActionsRequested: () => context.push<void>(
                  '/consultations/patient/$patientId/$consultationId/note',
                ),
                onRad01Planning: rad01F1Source == null
                    ? null
                    : () => context.push<void>('/rad01-f1/consultation/$patientId/$consultationId'),
              );
            },
          ), // Only the existing encrypted queue can submit an appointment-create
          // intent. Route availability is not proof of backend authorization.
          GoRoute(
            path: '/appointments/create',
            name: 'appointments-create',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              final queueScope = context
                  .dependOnInheritedWidgetOfExactType<
                    AppointmentCreateQueueScope
                  >();
              if (source == null ||
                  guard == null ||
                  loader == null ||
                  queueScope == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentCreateScreen(
                key: const ValueKey('appointment-create-route'),
                selectionApiClient: source.apiClient,
                loadSession: loader,
                sessionNavigationGuard: guard,
                enqueue: queueScope.producer.enqueue,
              );
            },
          ),
          // A bookmarked URL alone cannot supply a verified appointment row.
          // This route does not GET by ID (the backend has no such endpoint).
          GoRoute(
            path: '/appointments/change',
            name: 'appointments-change',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final mutations = mutationSource;
              final grant = state.extra;
              if (source == null ||
                  guard == null ||
                  mutations == null ||
                  grant is! _AppointmentChangeGrant ||
                  grant.guardRevision != guard.revision ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  grant.record.id <= 0 ||
                  grant.record.clinicId <= 0 ||
                  grant.record.patientId <= 0 ||
                  grant.record.staffId <= 0 ||
                  (grant.record.status != AppointmentRecordStatus.scheduled &&
                      grant.record.status !=
                          AppointmentRecordStatus.confirmed)) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentMutationScreen(
                key: ValueKey('appointment-change-route-${grant.record.id}'),
                appointment: grant.record,
                mutationDataSource: mutations,
                readDataSource: source,
              );
            },
          ),
          // A direct URL does not itself authorize reading local queue metadata.
          // Production must inject a reader bound to the active user, clinic,
          // and navigation revision. No reader means no route availability.
          GoRoute(
            path: '/appointments/sync',
            name: 'appointments-create-sync-status',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final loadSession = loadHomeSession;
              final readPage = appointmentCreateSyncPageLoader;
              if (source == null ||
                  guard == null ||
                  loadSession == null ||
                  readPage == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentCreateSyncStatusRoute(
                key: const ValueKey('appointment-sync-status-route'),
                sessionNavigationGuard: guard,
                loadSession: loadSession,
                loadPage: readPage,
              );
            },
          ),
          // Discoverable entry does not assume a user ID is a staff ID.
          GoRoute(
            path: '/appointments',
            name: 'appointments-entry',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final loader = loadHomeSession;
              if (source == null ||
                  guard == null ||
                  loader == null ||
                  !identical(source.sessionNavigationGuard, guard)) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentEntryScreen(
                assignedWorkspace: c8_profile.isClinicIntegrationProfile ? (_) => C8AppointmentWorkspaceScreen(
                  key: ValueKey('c8-doctor-${state.uri}'),
                  api: source.apiClient, loadSession: loader, guard: guard, doctor: true,
                  initialAppointmentId: int.tryParse(state.uri.queryParameters['appointment_id'] ?? ''),
                  initialView: state.uri.queryParameters['view'],
                  onConsultation: consultationDataSource == null ? null : (patientId, consultationId) async {
                    if (context.mounted && guard.canAccessProtectedRoutes) {
                      await context.push<void>('/consultations/patient/$patientId/$consultationId');
                    }
                  },
                  onCreate: context.dependOnInheritedWidgetOfExactType<AppointmentCreateQueueScope>() == null ? null : () => context.push<void>('/appointments/create'),
                ) : null,
                selectionApiClient: source.apiClient,
                loadSession: loader,
                sessionNavigationGuard: guard,
                onPatientSelected: (patientId) =>
                    context.push<void>('/appointments/patient/$patientId'),
                onSyncStatusRequested: appointmentCreateSyncPageLoader == null
                    ? null
                    : () => context.push<void>('/appointments/sync'),
                onCreateRequested:
                    context
                            .dependOnInheritedWidgetOfExactType<
                              AppointmentCreateQueueScope
                            >() ==
                        null
                    ? null
                    : () => context.push<void>('/appointments/create'),
                onStaffSelected: (staffId) =>
                    context.push<void>('/appointments/staff/$staffId'),
              );
            },
          ), // Read-only appointment views require numeric scope IDs and a
          // data source bound to this exact navigation guard.
          GoRoute(
            path: '/appointments/patient/:patientId',
            name: 'appointments-patient-history',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  patientId == null ||
                  patientId <= 0) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentListScreen(
                key: ValueKey('appointment-patient-route-$patientId'),
                dataSource: source,
                onChangeRequested: mutationSource == null
                    ? null
                    : (record) => context.push<void>(
                        '/appointments/change',
                        extra: _AppointmentChangeGrant(record, guard.revision),
                      ),
                patientId: patientId,
              );
            },
          ),
          GoRoute(
            path: '/appointments/staff/:staffId',
            name: 'appointments-staff-schedule',
            builder: (context, state) {
              final source = appointmentDataSource;
              final guard = sessionNavigationGuard;
              final staffId = int.tryParse(
                state.pathParameters['staffId'] ?? '',
              );
              if (source == null ||
                  guard == null ||
                  !identical(source.sessionNavigationGuard, guard) ||
                  staffId == null ||
                  staffId <= 0) {
                return const _AppointmentRouteUnavailableScreen();
              }
              return AppointmentListScreen(
                key: ValueKey('appointment-staff-route-$staffId'),
                dataSource: source,
                onChangeRequested: mutationSource == null
                    ? null
                    : (record) => context.push<void>(
                        '/appointments/change',
                        extra: _AppointmentChangeGrant(record, guard.revision),
                      ),
                staffId: staffId,
              );
            },
          ),
          // Server-scoped eMAR entry; a URL does not grant medication access.
          GoRoute(
            path: '/emar/patient/:patientId',
            name: 'p23f-s03c-emar-patient',
            builder: (context, state) {
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (admissions == null ||
                  guard == null ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(child: Text('eMAR navigation unavailable.')),
                );
              }
              return EmarPatientRouteScreen(
                key: ValueKey('p23f-s03c-emar-$patientId'),
                admissions: admissions,
                patientId: patientId,
              );
            },
          ),
          // P23G: authenticated patient scope plus server-confirmed current
          // admission. A URL alone never authorizes a medication read/write.
          GoRoute(
            path: '/patients/:patientId/medication-reconciliation',
            name: 'p23g-medrec-patient',
            builder: (context, state) {
              final admissions = patientAdmissionDataSource;
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (admissions == null ||
                  guard == null ||
                  !identical(admissions.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text(
                      'Medication reconciliation navigation unavailable.',
                    ),
                  ),
                );
              }
              return MedicationReconciliationPatientRouteScreen(
                key: ValueKey('p23g-route-patient-$patientId'),
                problemSource: problemSource,
                admissions: admissions,
                patientId: patientId,
              );
            },
          ),
          // P23H.S06A: no clinical writes or privileges are granted by paths.
          // Source readers reauthenticate and enforce backend role/clinic scope.
          GoRoute(
            path: '/patients/:patientId/prescriptions/:prescriptionId',
            name: 'p23h-prescription-detail-read',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final reader = patientPrescriptionDataSource;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              final prescriptionId = int.tryParse(
                state.pathParameters['prescriptionId'] ?? '',
              );
              if (guard == null ||
                  reader == null ||
                  !identical(reader.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647 ||
                  prescriptionId == null ||
                  prescriptionId <= 0 ||
                  prescriptionId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text('Prescription detail navigation unavailable.'),
                  ),
                );
              }
              return PatientPrescriptionDetailScreen(
                key: ValueKey(
                  'p23h-route-prescription-$patientId-$prescriptionId',
                ),
                dataSource: reader,
                patientId: patientId,
                prescriptionId: prescriptionId,
              );
            },
          ),
          GoRoute(
            path: '/patients/:patientId/lab-orders',
            name: 'p23h-patient-lab-orders-read',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (guard == null ||
                  labReadSource == null ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text('Laboratory navigation unavailable.'),
                  ),
                );
              }
              return LabPatientOrdersScreen(
                key: ValueKey('p23h-route-lab-orders-$patientId'),
                patientId: patientId,
                dataSource: labReadSource,
                onClinicalAction: laboratoryWorkspaceUiStaged
                    ? (intent) async {
                        if (!context.mounted ||
                            !guard.canAccessProtectedRoutes ||
                            !intent.isValid ||
                            intent.patientId != patientId ||
                            !const {
                              P23HClinicalActionKind.collectSample,
                              P23HClinicalActionKind.linkEquipment,
                              P23HClinicalActionKind.processSample,
                              P23HClinicalActionKind.enterResult,
                              P23HClinicalActionKind.verifyResults,
                              P23HClinicalActionKind.completeLabOrder,
                            }.contains(intent.kind)) {
                          return;
                        }
                        final revision = guard.revision;
                        try {
                          final laboratoryReader = labReadSource;
                          if (laboratoryReader == null) {
                            return;
                          }
                          final state = await laboratoryReader.loadSession();
                          final actor = state.session;
                          if (state.disposition != AuthSessionDisposition.ready ||
                              actor == null ||
                              actor.role.trim().toLowerCase() != 'lab_technician' ||
                              actor.clinicContextId == null ||
                              !context.mounted ||
                              !guard.canAccessProtectedRoutes ||
                              guard.revision != revision) {
                            return;
                          }
                          await context.push<void>(
                            '/patients/$patientId/clinical-action',
                            extra: _P23HMutationNavigationGrant(intent, revision),
                          );
                        } on Object {
                          // No grant on a changed or unavailable session.
                        }
                      }
                    : null,
                onOpenRelease: labReleaseSource == null
                    ? null
                    : (id) async {
                        final revision = labReleaseSource.guard.revision;
                        try {
                          final actor = await labReleaseSource.connect();
                          await actor.check();
                          if (const {
                                'doctor',
                                'lab_technician',
                              }.contains(actor.role) &&
                              context.mounted &&
                              labReleaseSource.guard.revision == revision) {
                            await context.push<void>('/lab-release/$id');
                          }
                        } on Object {
                          // Backend remains authoritative; no stale navigation.
                        }
                      },
              );
            },
          ),
          GoRoute(
            path: '/patients/prescription-entry',
            name: 'select01-prescription-entry',
            builder: (context, state) {
              final reader = patientPrescriptionDataSource;
              final guard = sessionNavigationGuard;
              if (reader == null || guard == null || !identical(reader.sessionNavigationGuard, guard) || !guard.canAccessProtectedRoutes) {
                return const Scaffold(body: Center(child: Text('Prescription access unavailable.')));
              }
              return PrescriptionEntryScreen(reader: reader);
            },
          ),
          GoRoute(
            path: '/pharmacy/stock',
            name: 'p23h-pharmacy-stock-read',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              if (guard == null ||
                  pharmacyInventorySource == null ||
                  !guard.canAccessProtectedRoutes) {
                return const Scaffold(
                  body: Center(
                    child: Text('Pharmacy inventory navigation unavailable.'),
                  ),
                );
              }
              return PharmacyStockScreen(
                key: const ValueKey('p23h-route-pharmacy-stock'),
                dataSource: pharmacyInventorySource,
              );
            },
          ),
          // S06B: Clinical action entry exists only inside a verified patient
          // chart. This hub performs GETs only and never grants RBAC by URL.
          GoRoute(
            path: '/patients/:patientId/clinical-actions',
            name: 'p23h-patient-clinical-action-hub',
            builder: (context, state) {
              final guard = sessionNavigationGuard;
              final reader = patientPrescriptionDataSource;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (guard == null ||
                  reader == null ||
                  labReadSource == null ||
                  !identical(reader.sessionNavigationGuard, guard) ||
                  !guard.canAccessProtectedRoutes ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647) {
                return const Scaffold(
                  body: Center(
                    child: Text('Clinical action navigation unavailable.'),
                  ),
                );
              }
              return P23HClinicalActionHub(
                key: ValueKey('p23h-clinical-hub-$patientId'),
                patientId: patientId,
                prescriptionReader: reader,
                labReader: labReadSource,
                onActionRequested: (intent) {
                  if (!guard.canAccessProtectedRoutes ||
                      !intent.isValid ||
                      intent.patientId != patientId) {
                    return;
                  }
                  context.push<void>(
                    '/patients/$patientId/clinical-action',
                    extra: _P23HMutationNavigationGrant(intent, guard.revision),
                  );
                },
              );
            },
          ),
          // No URL can create a clinical write grant. The user must select an
          // existing server-scoped action from the in-app hub. The destination
          // screen then rechecks backend scope and obtains explicit consent.
          GoRoute(
            path: '/patients/:patientId/clinical-action',
            name: 'p23h-granted-clinical-action',
            builder: (context, state) {
              const unavailable = Scaffold(
                body: Center(child: Text('Clinical action grant unavailable.')),
              );
              final guard = sessionNavigationGuard;
              final grant = state.extra;
              final patientId = int.tryParse(
                state.pathParameters['patientId'] ?? '',
              );
              if (guard == null ||
                  !guard.canAccessProtectedRoutes ||
                  grant is! _P23HMutationNavigationGrant ||
                  grant.revision != guard.revision ||
                  !grant.intent.isValid ||
                  patientId == null ||
                  patientId <= 0 ||
                  patientId > 2147483647 ||
                  grant.intent.patientId != patientId ||
                  patientPrescriptionDataSource == null ||
                  labReadSource == null ||
                  pharmacyInventorySource == null) {
                return unavailable;
              }
              final intent = grant.intent;
              final key =
                  '${intent.kind.name}/$patientId/'
                  '${intent.prescriptionId ?? 0}/${intent.orderId ?? 0}/'
                  '${intent.orderItemId ?? 0}';
              if (intent.kind == P23HClinicalActionKind.prescribe ||
                  intent.kind == P23HClinicalActionKind.cancelPrescription ||
                  intent.kind == P23HClinicalActionKind.completePrescription) {
                final action = switch (intent.kind) {
                  P23HClinicalActionKind.prescribe =>
                    PrescriptionMutationAction.create,
                  P23HClinicalActionKind.cancelPrescription =>
                    PrescriptionMutationAction.cancel,
                  _ => PrescriptionMutationAction.complete,
                };
                final source = p23hActionAdapters.putIfAbsent(
                  key,
                  () => PatientPrescriptionMutationRemoteDataSource(
                    reader: patientPrescriptionDataSource,
                  ),
                ) as PatientPrescriptionMutationRemoteDataSource;
                return PatientPrescriptionMutationScreen(
                  key: ValueKey('p23h-clinical-$key'),
                  source: source,
                  patientId: patientId,
                  action: action,
                  prescriptionId: intent.prescriptionId,
                );
              }
              if (intent.kind == P23HClinicalActionKind.dispense) {
                final source = p23hActionAdapters.putIfAbsent(
                  key,
                  () => PharmacyDispenseRemoteDataSource(
                    inventory: pharmacyInventorySource!,
                  ),
                ) as PharmacyDispenseRemoteDataSource;
                return PharmacyDispenseScreen(
                  key: ValueKey('p23h-clinical-$key'),
                  source: source,
                  patientId: patientId,
                  prescriptionId: intent.prescriptionId!,
                );
              }
              if (intent.kind == P23HClinicalActionKind.labCreateOrCancel) {
                final source = p23hActionAdapters.putIfAbsent(
                  key,
                  () =>
                      LabOrderMutationRemoteDataSource(reader: labReadSource!),
                ) as LabOrderMutationRemoteDataSource;
                return LabOrderMutationScreen(
                  key: ValueKey('p23h-clinical-$key'),
                  patientId: patientId,
                  dataSource: source,
                );
              }
              if (intent.kind == P23HClinicalActionKind.collectSample ||
                  intent.kind == P23HClinicalActionKind.linkEquipment ||
                  intent.kind == P23HClinicalActionKind.processSample) {
                final action = switch (intent.kind) {
                  P23HClinicalActionKind.collectSample =>
                    LabTechnicianAction.collect,
                  P23HClinicalActionKind.linkEquipment =>
                    LabTechnicianAction.linkEquipment,
                  _ => LabTechnicianAction.process,
                };
                final source = p23hActionAdapters.putIfAbsent(
                  key,
                  () => LabTechnicianLifecycleRemoteDataSource(
                    reader: labReadSource!,
                  ),
                ) as LabTechnicianLifecycleRemoteDataSource;
                return LabTechnicianLifecycleScreen(
                  key: ValueKey('p23h-clinical-$key'),
                  dataSource: source,
                  patientId: patientId,
                  orderId: intent.orderId!,
                  action: action,
                );
              }
              final action = switch (intent.kind) {
                P23HClinicalActionKind.enterResult =>
                  LabResultAction.enterResult,
                P23HClinicalActionKind.verifyResults => LabResultAction.verify,
                P23HClinicalActionKind.completeLabOrder =>
                  LabResultAction.complete,
                _ => null,
              };
              if (action == null) {
                return unavailable;
              }
              final source = p23hActionAdapters.putIfAbsent(
                key,
                () => LabResultFinalizationRemoteDataSource(
                  reader: labReadSource!,
                ),
              ) as LabResultFinalizationRemoteDataSource;
              return LabResultFinalizationScreen(
                key: ValueKey('p23h-clinical-$key'),
                dataSource: source,
                patientId: patientId,
                orderId: intent.orderId!,
                orderItemId: intent.orderItemId,
                action: action,
              );
            },
          ),
          GoRoute(
            path: '/patients',
            name: 'patients',
            builder: (context, state) {
              final source = patientDataSource;
              if (source == null) return const _PatientRouteUnavailableScreen();
              return patientWorkspaceTheme(PatientDirectoryScreen(
                dataSource: source,
                canPreviewPatient: (patientId) =>
                    emergencyAccessContext?.emergencyAccessIdForPatient(patientId) == null,
                selectedChartBuilder: patientWorkspaceUiStaged
                    ? (context, patientId) => buildPatientChart(
                        context, patientId, embedded: true,
                      )
                    : null,
              ));
            },
          ),
          GoRoute(
            path: '/patients/register',
            name: 'patient-registration',
            builder: (context, state) {
              final source = patientDataSource;
              if (source == null) return const _PatientRouteUnavailableScreen();
              return PatientRegistrationScreen(dataSource: source);
            },
          ),
          GoRoute(
            path: '/patients/:patientId',
            name: 'patient-detail',
            builder: (context, state) {
              final source = patientDataSource;
              if (source == null) return const _PatientRouteUnavailableScreen();
              final patientId =
                  int.tryParse(state.pathParameters['patientId'] ?? '') ?? 0;
              return buildPatientChart(context, patientId);
            },
          ),
          GoRoute(
            path: '/emergency-access/request',
            name: 'emergency-access-request',
            builder: (context, state) {
              final source = emergencyAccessDataSource;
              if (source == null) {
                return const _EmergencyAccessRouteUnavailableScreen();
              }
              return EmergencyAccessRequestScreen(dataSource: source);
            },
          ),
          GoRoute(
            path: '/emergency-access/requests/:emergencyAccessId',
            name: 'emergency-access-review',
            builder: (context, state) {
              final source = emergencyAccessDataSource;
              if (source == null) {
                return const _EmergencyAccessRouteUnavailableScreen();
              }

              final emergencyAccessId = int.tryParse(
                state.pathParameters['emergencyAccessId'] ?? '',
              );

              if (emergencyAccessId == null || emergencyAccessId <= 0) {
                return const _EmergencyAccessRouteUnavailableScreen();
              }

              return EmergencyAccessReviewScreen(
                dataSource: source,
                emergencyAccessId: emergencyAccessId,
                emergencyAccessContext: emergencyAccessContext,
              );
            },
          ),
          GoRoute(
            path: '/clinical-safety',
            name: 'clinical-alert-inbox',
            builder: (context, state) {
              final source = clinicalSafetyDataSource;
              if (source == null) {
                return const _ClinicalSafetyRouteUnavailableScreen();
              }
              return ClinicalAlertInboxScreen(
                dataSource: source,
                sessionNavigationGuard: sessionNavigationGuard,
                onAlertSelected: (alertId) =>
                    context.push<void>('/clinical-safety/alerts/$alertId'),
              );
            },
          ),
          GoRoute(
            path: '/clinical-safety/alerts/:alertId',
            name: 'clinical-alert-detail',
            builder: (context, state) {
              final source = clinicalSafetyDataSource;
              final alertId = int.tryParse(
                state.pathParameters['alertId'] ?? '',
              );
              if (source == null || alertId == null || alertId <= 0) {
                return const _ClinicalSafetyRouteUnavailableScreen();
              }
              return ClinicalAlertDetailScreen(
                dataSource: source,
                alertId: alertId,
                sessionNavigationGuard: sessionNavigationGuard,
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: '/health',
        name: 'health',
        builder: (context, state) {
          return BackendHealthScreen(dataSource: healthDataSource);
        },
      ),
    ],
  );
}

class _HomeRouteUnavailableScreen extends StatelessWidget {
  const _HomeRouteUnavailableScreen();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text('Home is not configured.')));
}

class _PatientRouteUnavailableScreen extends StatelessWidget {
  const _PatientRouteUnavailableScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Patients')),
      body: const Center(child: Text('Patient directory is not configured.')),
    );
  }
}

class _EmergencyAccessRouteUnavailableScreen extends StatelessWidget {
  const _EmergencyAccessRouteUnavailableScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Emergency access')),
      body: const Center(child: Text('Emergency access is not configured.')),
    );
  }
}

class _ClinicalSafetyRouteUnavailableScreen extends StatelessWidget {
  const _ClinicalSafetyRouteUnavailableScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Clinical safety')),
      body: const Center(child: Text('Clinical safety route is unavailable.')),
    );
  }
}

class _AppointmentRouteUnavailableScreen extends StatelessWidget {
  const _AppointmentRouteUnavailableScreen();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Center(child: Text('Appointment route is unavailable.')),
  );
}

// Only this router can issue a navigation grant from a loaded appointment row.
// Direct URLs or arbitrary extras cannot forge this private capability.
class _AppointmentChangeGrant {
  const _AppointmentChangeGrant(this.record, this.guardRevision);
  final AppointmentRecord record;
  final int guardRevision;
}

// Private, revision-bound navigation token. Deep links do not carry this
// object and cannot open clinical mutation screens directly.
class _P23HMutationNavigationGrant {
  const _P23HMutationNavigationGrant(this.intent, this.revision);
  final P23HClinicalActionIntent intent;
  final int revision;
}
