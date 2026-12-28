import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'dart:async';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/core/networking/role_gap_reception_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import 'package:clinic_system_pro/features/inventory/presentation/role_gap_procurement_workspace.dart';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import 'package:clinic_system_pro/features/billing/presentation/role_gap_finance_workspace.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/features/staff/presentation/role_gap_workforce_workspace.dart';
import 'package:clinic_system_pro/features/lab/presentation/role_gap_lab_workspace.dart';
import 'package:clinic_system_pro/features/appointments/presentation/role_gap_reception_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';

import 'package:clinic_system_pro/core/session/rel01_role_policy.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/doctor_workspace/presentation/doctor_workspace_screen.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_overview_panel.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_history.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_history_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/staff_home_layout.dart';
import 'package:clinic_system_pro/features/home/presentation/windows_workstation_shortcuts.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';
import 'package:clinic_system_pro/features/home/presentation/wd04_clinical_workflow_hub.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';
import 'package:clinic_system_pro/features/coordination/presentation/wd06_coordination_hub.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/unified_search/data/search_source.dart';
import 'package:clinic_system_pro/features/profile/data/staff_directory_remote.dart';

/// Navigation suggestions, never authorization grants. The backend enforces
/// identity, clinic and role for every requested resource.
class HomeDestination {
  const HomeDestination(this.id, this.label, this.path, this.icon);

  final String id;
  final String label;
  final String path;
  final IconData icon;
}

const _clinicalRoles = <String>{
  'doctor',
  'nurse',
  'pharmacist',
  'lab_technician',
  'paramedic',
  'emt',
};

const _notificationRoles = <String>{
  'super_admin',
  'admin',
  'doctor',
  'nurse',
  'patient',
  'pharmacist',
  'lab_technician',
  'receptionist',
  'accountant',
  'paramedic',
  'emt',
  'driver',
  'ambulance_dispatcher',
  'ambulance_coordinator',
};

const _patientDirectoryRoles = <String>{
  'admin',
  'doctor',
  'nurse',
  'receptionist',
  'pharmacist',
  'lab_technician',
  'paramedic',
  'emt',
};

/// Only routes already available in the Flutter app are advertised here.
/// A super admin must select a clinic before using clinic-scoped alerts.
List<HomeDestination> homeDestinationsFor({
  required String role,
  required int? clinicContextId,
  bool deviceRegistrationConfigured = false,
}) {
  final normalizedRole = role.trim().toLowerCase();
  if (isRetiredSystemRole(normalizedRole)) return const <HomeDestination>[];
  if (normalizedRole == 'support_staff') {
    return [
      const HomeDestination('support_profile', 'Support workspace', '/support-profile', Icons.shield_outlined),
      if (rad01F1Staged && (clinicContextId ?? 0) > 0)
        const HomeDestination('rad01_f1', 'Assigned radiology worklist', '/rad01-f1', Icons.medical_services_outlined),
    ];
  }
  final destinations = <HomeDestination>[];
  // S14: Show the patient-owned portal after any verified Patient login.
  // This is a navigation suggestion, NOT a grant of enrollment or PHI access.
  // Flask resolves and authorizes the actual patient and clinic on every read.
  if (normalizedRole == 'patient') {
    if (rad01F3Staged && (clinicContextId ?? 0) > 0) {
      destinations.add(const HomeDestination('rad01_f3_copies', 'My staged imaging copies',
         '/rad01-f3/copies', Icons.description_outlined));
    }
    destinations.insert(0, const HomeDestination(
      'patient_portal', 'My care', '/patient-portal', Icons.favorite_outline,
    ));
  }

  // P24E: account-owned device management works without a push SDK or clinic.
  // This is navigation only; the authenticated backend remains authoritative.
  if (normalizedRole != 'super_admin' &&
      _notificationRoles.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'device_management',
        'My devices',
        '/devices',
        Icons.devices_outlined,
      ),
    );
  }
  // P24D: Android-only opt-in registration. Super admin is not authorized
  // by the existing backend device routes. This is navigation, not a grant.
  if (deviceRegistrationConfigured &&
      clinicContextId != null &&
      clinicContextId > 0 &&
      normalizedRole != 'super_admin' &&
      _notificationRoles.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'device_registration',
        'Register push notifications',
        '/devices/register',
        Icons.phonelink_setup_outlined,
      ),
    );
  }
  // P24A: a selected clinic is mandatory, including for super admin.
  // Home navigation is not a backend authorization grant.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      _notificationRoles.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'notifications',
        'Notifications',
        '/notifications',
        Icons.notifications_outlined,
      ),
    );
  }
  // P23I.S09 exposes navigation only; all billing/transport authority
  // is rechecked by the backend and source-bound session guards.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      normalizedRole == 'accountant') {
    destinations.insert(
      0,
      const HomeDestination(
        'billing',
        'Billing & invoices',
        '/billing',
        Icons.receipt_long_outlined,
      ),
    );
  }
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{
        'ambulance_coordinator',
        'ambulance_dispatcher',
        'driver',
        'paramedic',
        'emt',
      }.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'ambulance',
        'Ambulance & trips',
        '/ambulance',
        Icons.emergency_outlined,
      ),
    );
  }
  if (clinicContextId != null && clinicContextId > 0 && normalizedRole == 'doctor') {
    destinations.insert(0, const HomeDestination('select01_prescriptions', 'Prescriptions', '/patients/prescription-entry', Icons.medication_outlined));
  }
  // P23H.S06A inventory entry is visible only to authorized pharmacy roles
  // with a selected clinic. Backend RBAC and session guards remain binding.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      normalizedRole == 'pharmacist') {
    destinations.insert(
      0,
      const HomeDestination(
        'pharmacy_inventory',
        'Pharmacy stock',
        '/pharmacy/stock',
        Icons.inventory_2_outlined,
      ),
    );
  }
  // The backend exposes patient/staff-scoped appointments, not a global list.
  // Only the four appointment roles with an active clinic see this entry.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      rel01AppointmentReaders.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'appointments',
        'Appointments',
        '/appointments',
        Icons.event_note_outlined,
      ),
    );
  }
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{'doctor', 'nurse'}.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'consultations',
        'Consultations',
        '/consultations',
        Icons.medical_information_outlined,
      ),
    );
  }
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{'doctor', 'nurse'}.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'clinical_orders',
        'Clinical orders',
        '/clinical-orders',
        Icons.medical_services_outlined,
      ),
    );
  }
  // Server-authorized ward status is read-only in P23E.B.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{
        'admin',
        'doctor',
        'nurse',
        'receptionist',
      }.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'wards',
        'Wards & beds',
        '/wards',
        Icons.bed_outlined,
      ),
    );
  }
  // P25: only appointment-create staff roles have a verified durable queue.
  // This navigation is not backend authorization.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      rel01AppointmentSchedulers.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'pending_work',
        'Pending Work',
        '/pending-work',
        Icons.pending_actions_outlined,
      ),
    );
  }
  // P24H: a selected clinic is required to display feedback navigation.
  // This link never grants server feedback visibility or management roles.
  if (clinicContextId != null && clinicContextId > 0) {
    destinations.insert(
      0,
      const HomeDestination(
        'feedback',
        'Feedback',
        '/feedback',
        Icons.rate_review_outlined,
      ),
    );
  }
  // CHAT-F: navigation suggestion only; the backend authorizes every read.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{'admin', 'doctor', 'nurse'}.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'chat',
        'Clinic messages',
        '/chat',
        Icons.forum_outlined,
      ),
    );
    if (chatFStaged) {
      destinations.addAll(const [
        HomeDestination('communication_calls', 'Calls and meetings', '/communications/calls', Icons.call_outlined),
        HomeDestination('communication_invitations', 'Invitations', '/communications/invitations', Icons.mail_outline),
        HomeDestination('communication_consultations', 'Patient consultations', '/communications/consultations', Icons.video_call_outlined),
      ]);
    }
  }
  // Lab technicians cannot access the unified CPOE endpoint. Give them the
  // dedicated backend-authorized blood-product order-ID lookup instead.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      normalizedRole == 'lab_technician') {
    destinations.insert(
      0,
      const HomeDestination(
        'blood_products',
        'Blood-product verification',
        '/clinical-orders/blood-products',
        Icons.bloodtype_outlined,
      ),
    );
  }
  if (_patientDirectoryRoles.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'patients',
        'Patient directory',
        '/patients',
        Icons.people_outline,
      ),
    );
  }

  if (normalizedRole == 'admin' ||
      _clinicalRoles.contains(normalizedRole) ||
      (normalizedRole == 'super_admin' &&
          clinicContextId != null &&
          clinicContextId > 0)) {
    destinations.insert(
      0,
      const HomeDestination(
        'clinical_safety',
        'Clinical alerts',
        '/clinical-safety',
        Icons.notification_important_outlined,
      ),
    );
  }

  if (_clinicalRoles.contains(normalizedRole)) {
    destinations.add(
      const HomeDestination(
        'emergency_request',
        'Request emergency access',
        '/emergency-access/request',
        Icons.emergency_outlined,
      ),
    );
  }

  // GAP-AI: navigation only. The online-only source and backend recheck
  // current tenant, selected clinic and clinical role before the POST.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{
        'admin',
        'doctor',
        'nurse',
        'pharmacist',
        'lab_technician',
      }.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'clinical_ai',
        'Clinical AI assistance',
        '/clinical-ai',
        Icons.psychology_alt_outlined,
      ),
    );
  }
  // RAD7: shared hospital printing suggestions, NEVER backend print grants.
  // RAD6_PRINTING_ENABLED remains false until a separate clinical approval.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{
        'admin',
        'accountant',
        'receptionist',
        'doctor',
        'lab_technician',
      }.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'printing',
        'Document printing (pending approval)',
        '/printing',
        Icons.print_disabled_outlined,
      ),
    );
  }
  // RAD7 RIS only permits the original ordering doctor on the server.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      normalizedRole == 'doctor') {
    destinations.insert(
      0,
      const HomeDestination(
        'radiology',
        'Radiology planning',
        '/radiology',
        Icons.medical_services_outlined,
      ),
    );
  }
  // Surgery A: navigation only; CE1 checks selected clinic, role and assignment.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      const <String>{'doctor', 'nurse'}.contains(normalizedRole)) {
    destinations.insert(
      0,
      const HomeDestination(
        'surgery',
        'Surgery worklist',
        '/surgery',
        Icons.medical_services_outlined,
      ),
    );
  }
  // WD04: group existing advanced clinical routes behind one staff-only
  // suggestion. Backend and current session remain authoritative.
  if (wd04ClinicalWorkflowLinks(
    role: normalizedRole,
    clinicContextId: clinicContextId,
  ).isNotEmpty) {
    destinations.add(
      const HomeDestination(
        'clinical_workflows',
        'Clinical workflows',
        '/clinical-workflows',
        Icons.medical_services_outlined,
      ),
    );
  }
  if (superAdminWorkspaceStaged && normalizedRole == 'super_admin' && clinicContextId == null) {
    destinations.insert(0, const HomeDestination('platform_dashboard', 'Platform dashboard',
      '/administration/platform-dashboard', Icons.dashboard_outlined));
  }
  // WD05: append administration after established P22/WD04 navigation.
  // The server, never this suggestion, grants administrative authority.
  if (wd05AdministrationLinks(
    role: normalizedRole,
    clinicContextId: clinicContextId,
  ).isNotEmpty) {
    destinations.add(
      const HomeDestination(
        'administration',
        'Hospital administration',
        '/administration',
        Icons.business_outlined,
      ),
    );
  }
  // WD06: one role-aware coordination shortcut, no second queue or metrics.
  if (wd06CoordinationLinks(
    role: normalizedRole,
    clinicContextId: clinicContextId,
  ).isNotEmpty) {
    destinations.add(
      const HomeDestination(
        'coordination',
        'Coordination and resilience',
        '/coordination',
        Icons.hub_outlined,
      ),
    );
  }
  // My care owns personal workflow entry points; standalone routes remain available
  // through contextual shortcuts and authorized deep links.
  // Append HIE without displacing established navigation destinations.
  // The shared HIE source and backend still recheck session and authority.
  if (clinicContextId != null &&
      clinicContextId > 0 &&
      hieViewRoles.contains(normalizedRole)) {
    destinations.add(
      const HomeDestination(
        'hie',
        'Health information exchange',
        '/hie',
        Icons.hub_outlined,
      ),
    );
  }
  // Staged RAD-C suggestions; backend remains authoritative. Keep LAB release last.
  if ((clinicContextId ?? 0) > 0) {
    if (normalizedRole == 'doctor') {
      destinations.add(const HomeDestination('radc_staged', 'Staged radiology',
        '/radiology-staged', Icons.medical_services_outlined));
    } else if (normalizedRole == 'patient') {
      destinations.add(const HomeDestination('radc_staged', 'My staged radiology copies',
        '/patient-radiology-copies', Icons.description_outlined));
    }
  }
  // Append to preserve all existing card positions.
  if ((clinicContextId ?? 0) > 0) {
    if (normalizedRole == 'patient') {
      destinations.add(const HomeDestination('lab_release', 'My Lab Results',
        '/patient-lab-results', Icons.science_outlined));
    } else if (const {'doctor', 'lab_technician'}.contains(normalizedRole)) {
      destinations.add(const HomeDestination('lab_release', 'Laboratory release',
        '/lab-release', Icons.science_outlined));
    }
  }
  if (clinicContextId != null && clinicContextId > 0) {
    if (const {'admin', 'doctor', 'nurse', 'lab_technician'}.contains(normalizedRole)) {
      destinations.add(const HomeDestination('blood_bank', 'Blood Bank', '/blood-bank', Icons.bloodtype_outlined));
    }
    // Patient history entry is conditional on a verified released-history read in My care.
  }
  if ((clinicContextId ?? 0) > 0 && staffDirectoryRoles.contains(normalizedRole)) {
    destinations.add(const HomeDestination('staff_directory', 'Staff directory', '/staff-directory', Icons.groups_outlined));
  }
  if (rad01F1Staged && (clinicContextId ?? 0) > 0 && normalizedRole == 'doctor') {
    destinations.add(const HomeDestination('rad01_f1', 'Radiology planning and authority', '/rad01-f1', Icons.medical_services_outlined));
  }
  if (doctorWorkspaceStaged && normalizedRole == 'doctor' && (clinicContextId ?? 0) > 0) {
    destinations.insert(0, const HomeDestination('doctor_clinical_workspace', 'Doctor workspace',
        '/doctor-workspace', Icons.space_dashboard_outlined));
  }
  return List<HomeDestination>.unmodifiable(destinations);
}

String _dashboardFamily(String role) => switch (role.trim().toLowerCase()) {
  'super_admin' => 'System administration',
  'admin' => 'Clinic management',
  'doctor' || 'nurse' => 'Clinical workspace',
  'pharmacist' => 'Pharmacy workspace',
  'lab_technician' => 'Laboratory workspace',
  'paramedic' || 'emt' => 'Emergency response workspace',
  'receptionist' ||
  'driver' ||
  'ambulance_dispatcher' ||
  'ambulance_coordinator' => 'Operations workspace',
  'support_staff' => 'Support workspace',
  'accountant' => 'Finance workspace',
  'patient' => 'Patient workspace',
  _ => 'Unrecognized role',
};

/// An authenticated landing screen. It intentionally holds no bearer token or
/// long-lived patient data. It re-reads the saved session on navigation changes.
class AuthenticatedHomeScreen extends StatefulWidget {
  const AuthenticatedHomeScreen({
    super.key,
    required this.loadSession,
    this.dashboardDataSource,
    this.statusStripBuilder,
    this.sessionNavigationGuard,
    this.deviceRegistrationConfigured = false,
    this.unifiedSearchConfigured = false,
    this.dashboardRefreshHints,
  });

  final Future<AuthSessionState> Function() loadSession;
  final DashboardRemoteDataSource? dashboardDataSource;
  final Widget Function()? statusStripBuilder;
  final SessionNavigationGuard? sessionNavigationGuard;
  final bool deviceRegistrationConfigured;
  final bool unifiedSearchConfigured;
  final Listenable? dashboardRefreshHints;

  @override
  State<AuthenticatedHomeScreen> createState() =>
      _AuthenticatedHomeScreenState();
}

class _AuthenticatedHomeScreenState extends State<AuthenticatedHomeScreen> {
  String? _role;
  int? _clinicId;
  bool _tenantBound = false;
  bool _loading = true;
  int _generation = 0;
  bool _showStaffDashboard = false;

  @override
  void initState() {
    super.initState();
    widget.sessionNavigationGuard?.addListener(_onGuardChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant AuthenticatedHomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.sessionNavigationGuard,
      widget.sessionNavigationGuard,
    )) {
      oldWidget.sessionNavigationGuard?.removeListener(_onGuardChanged);
      widget.sessionNavigationGuard?.addListener(_onGuardChanged);
    }
    if (!identical(oldWidget.loadSession, widget.loadSession) ||
        !identical(
          oldWidget.sessionNavigationGuard,
          widget.sessionNavigationGuard,
        )) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    widget.sessionNavigationGuard?.removeListener(_onGuardChanged);
    _generation++;
    _role = null;
    _clinicId = null;
    _tenantBound = false;
    super.dispose();
  }

  void _onGuardChanged() {
    _generation++;
    final guard = widget.sessionNavigationGuard;
    if (!mounted) return;
    if (guard?.canAccessProtectedRoutes == true) {
      unawaited(_load());
      return;
    }
    setState(() {
      _showStaffDashboard = false;
      _role = null;
      _clinicId = null;
      _tenantBound = false;
      _loading = false;
    });
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final guard = widget.sessionNavigationGuard;
    final revision = guard?.revision;
    if (!mounted) return;
    setState(() {
      _showStaffDashboard = false;
      _role = null;
      _clinicId = null;
      _tenantBound = false;
      _loading = true;
    });

    if (guard != null && !guard.canAccessProtectedRoutes) {
      if (!mounted || generation != _generation) return;
      setState(() => _loading = false);
      return;
    }

    try {
      final state = await widget.loadSession();
      if (!mounted ||
          generation != _generation ||
          guard?.revision != revision ||
          (guard != null && !guard.canAccessProtectedRoutes)) {
        return;
      }
      if (state.disposition != AuthSessionDisposition.ready ||
          state.session == null ||
          state.session!.userId <= 0) {
        setState(() => _loading = false);
        return;
      }
      setState(() {
        _role = state.session!.role;
        _clinicId = state.session!.clinicContextId;
        _tenantBound = state.session!.tenantId?.isNotEmpty == true;
        _loading = false;
      });
    } on Object {
      if (!mounted ||
          generation != _generation ||
          guard?.revision != revision) {
        return;
      }
      setState(() => _loading = false);
    }
  }

  bool get _dashboardSessionVerified {
    final guard = widget.sessionNavigationGuard;
    final source = widget.dashboardDataSource;
    return !_loading && guard != null && guard.canAccessProtectedRoutes &&
        source != null && identical(source.sessionNavigationGuard, guard);
  }

  bool get _platformDashboardAvailable =>
      _dashboardSessionVerified && _role?.trim().toLowerCase() == 'super_admin' &&
      _clinicId == null && superAdminWorkspaceStaged;

  void _openDestination(HomeDestination destination) {
    if (_loading ||
        _role == null ||
        widget.sessionNavigationGuard?.canAccessProtectedRoutes == false) {
      return;
    }
    if (finalWorkspacePolishStaged && destination.id == 'platform_dashboard' &&
        !_platformDashboardAvailable) {
      return;
    }
    context.push<void>(destination.path);
  }

  @override
  Widget build(BuildContext context) {
    final role = _role;
    if (role != null && (isRetiredSystemRole(role) || role.trim().toLowerCase() == 'support_staff')) {
      return Scaffold(
        appBar: AppBar(title: const Text('Support workspace')),
        body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!isRetiredSystemRole(role)) FilledButton(onPressed: () => context.go('/support-profile'), child: const Text('Open support workspace'))
          else const Text('This cached account role has been retired. Sign out and use a reviewed account.'),
          TextButton(onPressed: () => context.go('/login?session=1'), child: const Text('Session and sign out')),
        ])),
      );
    }
    final suggestedDestinations = role == null
        ? const <HomeDestination>[]
        : homeDestinationsFor(
            role: role,
            clinicContextId: _clinicId,
            deviceRegistrationConfigured: widget.deviceRegistrationConfigured,
          );
    final destinations = finalWorkspacePolishStaged
        ? suggestedDestinations.where((destination) =>
            destination.id != 'platform_dashboard' || _platformDashboardAvailable).toList()
        : suggestedDestinations;
    final wideScreen = MediaQuery.sizeOf(context).width >= 850;
    final patientLinks = destinations.where(
      (destination) => destination.id == 'patients',
    );
    final actions = <IconButton>[
            if (roleGapWorkforceStaged && !_loading && _tenantBound && (_clinicId ?? 0) > 0 && role != null && workforceRoles.contains(role.trim().toLowerCase()) && widget.dashboardDataSource != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(key: const ValueKey('role-gap-workforce-open'),tooltip: 'Workforce and payroll',icon: const Icon(Icons.badge_outlined),onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapWorkforceWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: widget.dashboardDataSource!.apiClient,loadSession: widget.loadSession,sessionNavigationGuard: widget.sessionNavigationGuard!))))),
            if (roleGapFinanceStaged && !_loading && _tenantBound && (_clinicId ?? 0) > 0 && role != null && role.trim().toLowerCase() == 'accountant' && widget.dashboardDataSource != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(key: const ValueKey('role-gap-finance-open'),tooltip: 'Finance reconciliation',icon: const Icon(Icons.account_balance_wallet_outlined),onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapFinanceWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: widget.dashboardDataSource!.apiClient,loadSession: widget.loadSession,sessionNavigationGuard: widget.sessionNavigationGuard!))))),
            if (roleGapProcurementStaged && !_loading && _tenantBound && (_clinicId ?? 0) > 0 && role != null && procurementRoles.contains(role.trim().toLowerCase()) && widget.dashboardDataSource != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(key: const ValueKey('role-gap-procurement-open'),tooltip: 'Procurement and stock controls',icon: const Icon(Icons.inventory_2_outlined),onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapProcurementWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: widget.dashboardDataSource!.apiClient,loadSession: widget.loadSession,sessionNavigationGuard: widget.sessionNavigationGuard!),onInventoryOperations: inventoryWorkspaceStaged ? () => context.push<void>('/administration/operations?scope=inventory') : null)))),
            if (roleGapLabStaged && !_loading && _tenantBound && (_clinicId ?? 0) > 0 && role != null && labGapRoles.contains(role.trim().toLowerCase()) && widget.dashboardDataSource != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(key: const ValueKey('role-gap-lab-critical-open'),tooltip: 'Critical-result communication',icon: const Icon(Icons.notifications_active_outlined),onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapLabWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: widget.dashboardDataSource!.apiClient,loadSession: widget.loadSession,sessionNavigationGuard: widget.sessionNavigationGuard!))))),
            if (roleGapReceptionStaged && !_loading && _tenantBound && (_clinicId ?? 0) > 0 && role != null && (receptionRoles.contains(role.trim().toLowerCase()) || visitorRoles.contains(role.trim().toLowerCase())) && widget.dashboardDataSource != null && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(
                key: const ValueKey('role-gap-reception-open'),
                tooltip: 'Reception and visitor operations',
                icon: const Icon(Icons.badge_outlined),
                onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapReceptionWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: widget.dashboardDataSource!.apiClient, loadSession: widget.loadSession, sessionNavigationGuard: widget.sessionNavigationGuard!)))),
              ),
            if (widget.unifiedSearchConfigured && !_loading &&
                _tenantBound && (_clinicId ?? 0) > 0 && role != null &&
                searchRoles.contains(role.trim().toLowerCase()) &&
                widget.sessionNavigationGuard?.canAccessProtectedRoutes == true)
              IconButton(
                key: const ValueKey('gap05-open-unified-search'),
                tooltip: 'Unified search',
                onPressed: () => context.push<void>('/unified-search'),
                icon: const Icon(Icons.search),
              ),
            IconButton(
              key: const ValueKey('p22-s05-open-account-home'),
              tooltip: 'Profile and clinic',
              onPressed:
                  role == null ||
                      widget.sessionNavigationGuard?.canAccessProtectedRoutes ==
                          false
                  ? null
                  : () => context.push<void>('/account'),
              icon: const Icon(Icons.person_outline),
            ),
            IconButton(
              key: const ValueKey('p22-home-session-controls'),
              tooltip: 'Session and sign out',
              onPressed: () => context.go('/login?session=1'),
              icon: const Icon(Icons.account_circle_outlined),
            ),
    ];
    if (globalNavigationStaged) {
      final available = !_loading && role != null &&
          widget.sessionNavigationGuard?.canAccessProtectedRoutes != false;
      final notifications = destinations.where((d) => d.id == 'notifications');
      final notification = notifications.isEmpty ? null : notifications.first;
      final searches = actions.where((action) =>
          action.key == const ValueKey('gap05-open-unified-search'));
      final search = searches.isEmpty ? null : searches.first;
      final entries = <GlobalNavEntry>[
        for (final destination in destinations)
          GlobalNavEntry(
            id: destination.id,
            label: destination.label,
            icon: Icon(destination.icon),
            group: globalNavGroupFor(destination.id),
            onOpen: () => _openDestination(destination),
          ),
        for (final action in actions)
          if (action.onPressed != null && action.tooltip != null)
            GlobalNavEntry(
              id: 'action-${action.tooltip}',
              label: action.tooltip!,
              icon: action.icon,
              group: GlobalNavGroup.account,
              // Keep distinct keys when an action is also shown in the header.
              itemKey: action == search || action == actions[actions.length - 2] ||
                  action == actions.last
                  ? ValueKey('csp-global-action-${action.tooltip}') : action.key,
              onOpen: action.onPressed!,
            ),
      ];
      return WindowsWorkstationShortcuts(
        onPatients: patientLinks.isEmpty ? null : () => _openDestination(patientLinks.first),
        child: GlobalNavigationShell(
          scaffoldKey: const ValueKey('p22-home-shell'),
          available: available,
          canNavigate: () => !_loading && _role != null &&
              widget.sessionNavigationGuard?.canAccessProtectedRoutes != false,
          identityEpoch: _generation,
          role: role,
          clinicId: _clinicId,
          entries: entries,
          accountAction: actions[actions.length - 2],
          sessionAction: actions.last,
          searchAction: search,
          notificationAction: notification == null ? null : IconButton(
            key: const ValueKey('csp-global-notifications'),
            tooltip: 'Notifications',
            icon: const SharedNotificationIcon(),
            onPressed: available ? () => _openDestination(notification) : null,
          ),
          statusStrip: widget.statusStripBuilder?.call(),
          child: _loading
              ? const Center(child: CircularProgressIndicator(
                  key: ValueKey('p22-home-loading')))
              : role == null
              ? const Center(child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Authenticated session unavailable. Return to sign in.',
                    key: ValueKey('p22-home-session-unavailable'))))
              : (staffHomeStaged && staffHomeRoles.contains(role.trim().toLowerCase()) ||
                    extendedHomeStaged && extendedHomeRoles.contains(role.trim().toLowerCase()))
              ? _staffHome(role, destinations, actions)
              : _overview(role, destinations, wide: wideScreen),
        ),
      );
    }
    return WindowsWorkstationShortcuts(
      onPatients: patientLinks.isEmpty
          ? null
          : () => _openDestination(patientLinks.first),
      child: Scaffold(
        key: const ValueKey('p22-home-shell'),
        appBar: AppBar(
          title: const Text('Clinic System Pro'),
          bottom: !_loading && role != null &&
                  widget.sessionNavigationGuard?.canAccessProtectedRoutes != false
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(32),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      '$role · ${(_clinicId ?? 0) > 0 ? 'Active clinic #$_clinicId' : 'No selected clinic'}',
                      key: const ValueKey('live01-active-clinic'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
              : null,
          actions: actions,
        ),
        drawer: wideScreen || destinations.isEmpty
            ? null
            : Drawer(
                child: SafeArea(
                  child: ListView(
                    children: [
                      const ListTile(title: Text('Navigate')),
                      for (final destination in destinations)
                        ListTile(
                          key: ValueKey('p22-drawer-${destination.id}'),
                          leading: Icon(destination.icon),
                          title: Text(destination.label),
                          onTap: () {
                            Navigator.of(context).pop();
                            _openDestination(destination);
                          },
                        ),
                    ],
                  ),
                ),
              ),
        body: Column(
          children: [
            if (widget.statusStripBuilder != null) widget.statusStripBuilder!(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide =
                      constraints.maxWidth >= 850 && destinations.isNotEmpty;
                  return Row(
                    children: [
                      if (wide) ...[
                        NavigationRail(
                          scrollable: true,
                          selectedIndex: 0,
                          labelType: NavigationRailLabelType.all,
                          destinations: [
                            const NavigationRailDestination(
                              icon: Icon(Icons.home_outlined),
                              label: Text('Home'),
                            ),
                            for (final destination in destinations)
                              NavigationRailDestination(
                                icon: Icon(destination.icon),
                                label: Text(destination.label),
                              ),
                          ],
                          onDestinationSelected: (index) {
                            if (index > 0) {
                              _openDestination(destinations[index - 1]);
                            }
                          },
                        ),
                        const VerticalDivider(width: 1),
                      ],
                      Expanded(
                        child: _loading
                            ? const Center(
                                child: CircularProgressIndicator(
                                  key: ValueKey('p22-home-loading'),
                                ),
                              )
                            : role == null
                            ? const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text(
                                    'Authenticated session unavailable. Return to sign in.',
                                    key: ValueKey(
                                      'p22-home-session-unavailable',
                                    ),
                                  ),
                                ),
                              )
                            : _overview(role, destinations, wide: wide),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _staffHome(
    String role,
    List<HomeDestination> destinations,
    List<IconButton> actions,
  ) {
    final normalized = role.trim().toLowerCase();
    final generation = _generation;
    final clinicId = _clinicId;
    final source = widget.dashboardDataSource;
    final guard = widget.sessionNavigationGuard;
    bool current() => mounted && !_loading && generation == _generation &&
        _role?.trim().toLowerCase() == normalized && _clinicId == clinicId &&
        guard?.canAccessProtectedRoutes != false;
    VoidCallback fenced(VoidCallback callback) => () {
      if (current()) callback();
    };
    final platformLinks = destinations.where((d) => d.id == 'platform_dashboard');
    final platform = platformLinks.isEmpty ? null : platformLinks.first;
    final extended = extendedHomeRoles.contains(normalized);
    final canDashboard = normalized == 'super_admin'
        ? clinicId == null && (!finalWorkspacePolishStaged || _platformDashboardAvailable)
        : (clinicId ?? 0) > 0 && (!(extended || finalWorkspacePolishStaged) ||
            _tenantBound && _dashboardSessionVerified);
    final canInlineDashboard = canDashboard &&
        (!finalWorkspacePolishStaged || normalized != 'super_admin');
    final VoidCallback? openDashboard = platform != null
        ? fenced(() => _openDestination(platform))
        : source != null && canInlineDashboard
        ? fenced(() {
            if (!finalWorkspacePolishStaged ||
                (_dashboardSessionVerified && _tenantBound)) {
              setState(() => _showStaffDashboard = true);
            }
          })
        : null;
    final VoidCallback? openHistory = source != null && guard != null &&
        guard.canAccessProtectedRoutes &&
        identical(source.sessionNavigationGuard, guard) &&
        historyAvailableFor(normalized, clinicId) &&
        (!extended || (canDashboard && normalized != 'patient')) &&
        (!finalWorkspacePolishStaged || canDashboard)
        ? fenced(() => unawaited(Navigator.of(context).push<void>(
            MaterialPageRoute<void>(builder: (_) => DashboardHistoryScreen(
              source: source, role: normalized, clinicId: clinicId,
              guard: guard, refreshHints: widget.dashboardRefreshHints,
            )),
          )))
        : null;
    if (_showStaffDashboard && source != null && canInlineDashboard) {
      return PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && current()) setState(() => _showStaffDashboard = false);
        },
        child: ListView(
          key: ValueKey(extended ? 'ui26b-dashboard-view' : 'ui26a-dashboard-view'),
          padding: const EdgeInsets.all(16),
          children: [
            Align(alignment: Alignment.centerLeft, child: TextButton.icon(
              key: ValueKey(extended ? 'ui26b-back-home' : 'ui26a-back-home'),
              onPressed: fenced(() => setState(() => _showStaffDashboard = false)),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back to home'),
            )),
            DashboardOverviewPanel(
              key: ValueKey('p22-dashboard-$normalized-${clinicId ?? 'none'}'),
              dataSource: source,
              expectedRole: role,
              expectedClinicId: clinicId,
              sessionNavigationGuard: guard,
              refreshHints: widget.dashboardRefreshHints,
            ),
          ],
        ),
      );
    }
    // Use the identical route suggestions provided by the authenticated home.
    // Admin shortcuts come only from the existing WD05 scoped catalogue.
    final links = <StaffHomeLink>[];
    final paths = <String>{};
    for (final destination in destinations) {
      if (destination.id == 'platform_dashboard') continue;
      if (!paths.add(destination.path)) continue;
      links.add(StaffHomeLink(
        id: destination.id, label: destination.label, icon: Icon(destination.icon),
        description: switch (destination.id) {
          'doctor_clinical_workspace' => 'Open your assigned visit worklist',
          'appointments' => 'Review appointments in the current clinic',
          'wards' => 'Open ward and bed operations',
          'pharmacy_inventory' => 'Review authorized medication stock',
          'lab_release' => 'Review laboratory release records',
          'billing' => 'Open invoices and billing workflows',
          'patients' => 'Select a verified patient record',
          'administration' => 'Open your authorized administration workspace',
          'patient_portal' => 'Open your personal care and released records',
          'ambulance' => 'Open the existing authorized trip workspace',
          _ => null,
        },
        open: fenced(() => _openDestination(destination)),
      ));
    }
    if (normalized == 'super_admin' ||
        destinations.any((destination) => destination.id == 'administration')) {
      for (final link in wd05AdministrationLinks(role: role, clinicContextId: clinicId)) {
        // Its dashboard and account links are owned by the dashboard entry
        // and the existing authenticated header, respectively.
        if (link.id == 'dashboard' || link.id == 'account' || !paths.add(link.path)) continue;
        links.add(StaffHomeLink(
          id: 'admin-${link.id}', label: link.title, icon: Icon(link.icon),
          description: link.description,
          open: fenced(() => _openDestination(HomeDestination(
            link.id, link.title, link.path, link.icon,
          ))),
        ));
      }
    }
    // Existing guarded workflow callbacks, never a new route or transport.
    for (final action in actions) {
      final key = action.key;
      if (key is ValueKey<String> && key.value.startsWith('role-gap-') &&
          action.onPressed != null && action.tooltip != null) {
        links.add(StaffHomeLink(
          id: key.value, label: action.tooltip!, icon: action.icon,
          open: fenced(action.onPressed!),
        ));
      }
    }
    return StaffHomeLayout(
      key: ValueKey('ui26a-$normalized-$generation'),
      role: normalized, clinicId: clinicId, links: links,
      onDashboard: openDashboard, onHistory: openHistory,
    );
  }

  Widget _overview(
    String role,
    List<HomeDestination> destinations, {
    required bool wide,
  }) {
    final dashboard = widget.dashboardDataSource;
    final platform = superAdminWorkspaceStaged &&
        role.trim().toLowerCase() == 'super_admin' && _clinicId == null;
    const authorityNotice = Text(
      'Navigation suggestions are not access grants. The backend '
      'verifies every request and can deny it.',
      key: ValueKey('p22-home-server-authority'),
    );
    return ListView(
      key: const ValueKey('p22-home-overview'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          _dashboardFamily(role),
          key: const ValueKey('p22-home-role-family'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        if (role.trim().toLowerCase() == 'patient' &&
            (_clinicId == null || _clinicId! <= 0))
          const Card(
            key: ValueKey('s14-patient-enrollment-notice'),
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'You are signed in, but this session has no verified clinic. '
                'Open My care to check your enrollment status. Your clinic '
                'must link your account to your clinical patient profile '
                'before personal records and appointments can be accessed.',
              ),
            ),
          ),
        if (role.trim().toLowerCase() == 'patient')
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'In My care: appointments and booking requests, clinic '
              'clinicians, prescriptions, and billing/invoices. '
              'Your clinic backend verifies access and confirms bookings.',
              key: ValueKey('s14-patient-features-summary'),
            ),
          ),
        if (platform)
          PlatformPanel(title: 'Platform command centre', children: [
            const Text('System scope · no clinic selected'),
            for (final link in wd05AdministrationLinks(role: role, clinicContextId: _clinicId))
              PlatformRecordTile(title: link.title, subtitle: link.description, icon: link.icon,
                onTap: () => _openDestination(HomeDestination(link.id, link.title, link.path, link.icon))),
          ])
        else if (dashboard == null)
          const Text(
            'Dashboard metrics will be loaded from the backend in P22.S03. '
            'This home screen does not invent counts or clinical permissions.',
          )
        else
          DashboardOverviewPanel(
            key: ValueKey(
              'p22-dashboard-${role.toLowerCase()}-${_clinicId ?? 'none'}',
            ),
            dataSource: dashboard,
            expectedRole: role,
            expectedClinicId: _clinicId,
            sessionNavigationGuard: widget.sessionNavigationGuard,
            refreshHints: widget.dashboardRefreshHints,
          ),
        if (role.trim().toLowerCase() == 'super_admin' &&
            (_clinicId == null || _clinicId! <= 0)) ...[
          const SizedBox(height: 12),
          const Text(
            'Select a clinic context before accessing clinic-scoped alerts.',
            key: ValueKey('p22-home-clinic-required'),
          ),
        ],
        const SizedBox(height: 24),
        Text(
          'Available navigation',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (wide) ...[authorityNotice, const SizedBox(height: 12)],
        for (final destination in destinations)
          if (!platform || !const {'administration', 'platform_dashboard'}.contains(destination.id)) ...[
          Card(
            child: ListTile(
              key: ValueKey('p22-home-${destination.id}'),
              leading: Icon(destination.icon),
              title: Text(destination.label),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openDestination(destination),
            ),
          ),
        ],
        if (!wide) ...[const SizedBox(height: 12), authorityNotice],
      ],
    );
  }
}
