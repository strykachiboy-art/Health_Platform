import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/clinic_governance_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'dart:async';

import 'package:clinic_system_pro/core/session/rel01_role_policy.dart';

import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

/// A link is a suggestion only. It never grants backend access.
class Wd05AdministrationLink {
  const Wd05AdministrationLink({
    required this.id,
    required this.title,
    required this.path,
    required this.description,
    required this.icon,
  });

  final String id;
  final String title;
  final String path;
  final String description;
  final IconData icon;
}

/// Backend-role-aligned navigation only; no Flutter link grants authority.
/// Patient uses the patient portal, and Super Admin system links never
/// require a selected clinic. Clinic operations require an explicit context.
List<Wd05AdministrationLink> wd05AdministrationLinks({
  required String role,
  required int? clinicContextId,
}) {
  final normalized = role.trim().toLowerCase();
  final selected = clinicContextId != null && clinicContextId > 0;
  if (normalized == 'super_admin') {
    final links = <Wd05AdministrationLink>[
      Wd05AdministrationLink(
        id: 'dashboard',
        title: 'System dashboard',
        path: superAdminWorkspaceStaged && !selected
            ? '/administration/platform-dashboard' : '/home',
        description: 'Backend system overview',
        icon: Icons.dashboard_outlined,
      ),
      const Wd05AdministrationLink(
        id: 'account',
        title: 'My account and clinic context',
        path: '/account',
        description: 'Authenticated profile and clinic selection',
        icon: Icons.manage_accounts_outlined,
      ),
      const Wd05AdministrationLink(
        id: 'audit',
        title: 'System audit logs',
        path: '/administration/audit-logs',
        description: 'Flask-authorized system audit trail',
        icon: Icons.history_outlined,
      ),
      const Wd05AdministrationLink(
        id: 'users',
        title: 'User access directory',
        path: '/administration/users',
        description:
            'Read users and explicitly manage backend-authorized access',
        icon: Icons.admin_panel_settings_outlined,
      ),
      const Wd05AdministrationLink(
        id: 'clinics',
        title: 'Root clinic registry',
        path: '/administration/clinics',
        description: 'Super Admin clinic list and gated root creation',
        icon: Icons.local_hospital_outlined,
      ),
      const Wd05AdministrationLink(
        id: 'sa_workspace',
        title: 'Super Admin workspace',
        path: '/administration/sa-workspace',
        description:
            'Platform rules, observability and selected-clinic staff reviews',
        icon: Icons.admin_panel_settings_outlined,
      ),
    ];
    links.add(const Wd05AdministrationLink(id: 'support_administration', title: 'Support account administration', path: '/support-administration', description: 'Reviewed support onboarding and reconciliation census', icon: Icons.shield_outlined));
    if (brandingStaged && !selected) {
      links.add(
        const Wd05AdministrationLink(
          id: 'branding_entitlements',
          title: 'Branding entitlements',
          path: '/administration/branding-entitlements',
          description: 'Staged platform entitlement only; no logo access',
          icon: Icons.verified_user_outlined,
        ),
      );
    }
    if (selected) {
      links.addAll(const <Wd05AdministrationLink>[
        Wd05AdministrationLink(
          id: 'staff',
          title: 'Selected-clinic staff',
          path: '/administration/staff',
          description: 'Assigned-clinic staff records; Flask checks context',
          icon: Icons.people_outline,
        ),
        Wd05AdministrationLink(
          id: 'departments',
          title: 'Selected-clinic departments',
          path: '/administration/departments',
          description: 'Read departments in the selected clinic',
          icon: Icons.apartment_outlined,
        ),
        Wd05AdministrationLink(
          id: 'operations',
          title: 'Selected-clinic operations',
          path: '/administration/operations',
          description:
              'Explicit verified staff, department, report and payroll actions',
          icon: Icons.fact_check_outlined,
        ),
      ]);
    }
    return List<Wd05AdministrationLink>.unmodifiable(links);
  }
  if (brandingStaged && !selected && normalized == 'admin') {
    return const [
      Wd05AdministrationLink(
        id: 'document_branding',
        title: 'Document branding',
        path: '/administration/document-branding',
        description: 'Server-confirmed organisation permissions',
        icon: Icons.palette_outlined,
      ),
    ];
  }
  if (!selected ||
      !const <String>{
        'admin',
        'doctor',
        'nurse',
        'pharmacist',
        'lab_technician',
        'receptionist',
        'accountant',
        'paramedic',
        'emt',
        'driver',
        'ambulance_dispatcher',
        'ambulance_coordinator',
      }.contains(normalized)) {
    return const <Wd05AdministrationLink>[];
  }
  final links = <Wd05AdministrationLink>[
    const Wd05AdministrationLink(
      id: 'dashboard',
      title: 'My role dashboard',
      path: '/home',
      description: 'Authenticated backend dashboard',
      icon: Icons.dashboard_outlined,
    ),
    const Wd05AdministrationLink(
      id: 'account',
      title: 'My account and clinic context',
      path: '/account',
      description: 'Existing account and clinic selection',
      icon: Icons.manage_accounts_outlined,
    ),
  ];
  if (normalized == 'doctor') {
    links.add(
      const Wd05AdministrationLink(
        id: 'doctor_workspace',
        title: 'Clinic resources and personal records',
        path: '/administration/doctor-workspace',
        description: 'Authorized shared clinic resources, patient contacts, personal leave and ward workflows',
        icon: Icons.fact_check_outlined,
      ),
    );
  }
  if (normalized == 'admin') {
    links.add(const Wd05AdministrationLink(id: 'support_administration', title: 'Support account administration', path: '/support-administration', description: 'Review designation and explicit record grants', icon: Icons.shield_outlined));
    if (brandingStaged) {
      links.add(
        const Wd05AdministrationLink(
          id: 'document_branding',
          title: 'Document branding',
          path: '/administration/document-branding',
          description: 'Server-authorized organisation and clinic branding',
          icon: Icons.palette_outlined,
        ),
      );
    }
    if (clinicGovernanceStaged) {
      links.add(const Wd05AdministrationLink(
        id: 'clinic_governance',
        title: 'Clinic configuration & governance',
        path: '/administration/clinic-workspace?scope=governance',
        description: 'Clinic settings, branding, communication, integration metadata, storage, reports and lab prices',
        icon: Icons.tune_outlined,
      ));
    }
    if (facilitiesWorkspaceStaged) {
      links.add(const Wd05AdministrationLink(
        id: 'facilities',
        title: 'Hospital facilities & assets',
        path: '/administration/clinic-workspace?scope=facilities',
        description: 'Assets, maintenance, wards, theatres, suppliers and patient administration',
        icon: Icons.domain_outlined,
      ));
    }
    links.add(
      const Wd05AdministrationLink(
        id: 'clinic_workspace',
        title: 'Clinic administration workspace',
        path: '/administration/clinic-workspace',
        description: 'Clinic resources, inventory, assets, staff, patient administration and settings',
        icon: Icons.groups_outlined,
      ),
    );
  }
  if (normalized == 'accountant') {
    links.add(
      const Wd05AdministrationLink(
        id: 'billing',
        title: 'Billing and invoices',
        path: '/billing',
        description: 'Existing backend-authorized billing workspace',
        icon: Icons.receipt_long_outlined,
      ),
    );
  }
  if (normalized == 'pharmacist') {
    links.add(const Wd05AdministrationLink(id: 'pharmacy_stock', title: 'Pharmacy stock', path: '/pharmacy/stock', description: 'Verified pharmacy inventory', icon: Icons.inventory_2_outlined));
  }
  if (normalized == 'admin' || normalized == 'pharmacist') {
    links.addAll(const <Wd05AdministrationLink>[
      Wd05AdministrationLink(
        id: 'inventory',
        title: 'Hospital supplies inventory',
        path: '/administration/inventory',
        description: 'Backend-authorized current-clinic inventory',
        icon: Icons.inventory_outlined,
      ),
    ]);
  }
  if (rel01ReportTypesFor(normalized).isNotEmpty) {
    links.add(
      const Wd05AdministrationLink(
        id: 'reports',
        title: 'Reports and exports',
        path: '/reports',
        description: 'Server-authorized report generation and protected downloads',
        icon: Icons.assessment_outlined,
      ),
    );
  }
  if (brandingStaged &&
      const {
        'admin',
        'accountant',
        'doctor',
        'receptionist',
        'lab_technician',
      }.contains(normalized)) {
    links.add(
      const Wd05AdministrationLink(
        id: 'print_tools',
        title: 'Document verification and thermal proof',
        path: '/administration/print-tools',
        description: 'Historical issuance and staged stream validation; no silent dispatch',
        icon: Icons.fact_check_outlined,
      ),
    );
  }
  links.addAll(const <Wd05AdministrationLink>[
    Wd05AdministrationLink(
      id: 'staff',
      title: 'Staff records (administration)',
      path: '/administration/staff',
      description: 'Administrative staff records. Use Staff directory for profile discovery.',
      icon: Icons.people_outline,
    ),
    Wd05AdministrationLink(
      id: 'departments',
      title: 'Departments',
      path: '/administration/departments',
      description: 'Read current-clinic departments via Flask',
      icon: Icons.apartment_outlined,
    ),
  ]);
  if (normalized == 'admin' || normalized == 'accountant') {
    links.add(
      const Wd05AdministrationLink(
        id: 'assets',
        title: 'Hospital assets',
        path: '/administration/assets',
        description: 'Current-clinic asset register',
        icon: Icons.precision_manufacturing_outlined,
      ),
    );
  }
  if (const <String>{
    'admin',
    'doctor',
    'nurse',
    'receptionist',
    'accountant',
    'pharmacist',
    'lab_technician',
  }.contains(normalized)) {
    links.add(
      const Wd05AdministrationLink(
        id: 'settings',
        title: 'Clinic display settings',
        path: '/administration/settings',
        description: 'Approved display fields; secrets excluded',
        icon: Icons.settings_outlined,
      ),
    );
  }
  links.add(
    const Wd05AdministrationLink(
      id: 'operations',
      title: 'Authorized operations',
      path: '/administration/operations',
      description: 'Explicit, confirmation-gated Flask actions for this role',
      icon: Icons.fact_check_outlined,
    ),
  );
  if (normalized == 'admin') {
    links.add(
      const Wd05AdministrationLink(
        id: 'audit',
        title: 'Clinic audit logs',
        path: '/administration/audit-logs',
        description: 'Assigned-clinic audit events',
        icon: Icons.history_outlined,
      ),
    );
  }
  return List<Wd05AdministrationLink>.unmodifiable(links);
}

const wd05PendingAdministrationCapabilities = <String>[
  'Protected report file downloads/exports require release proof',
  'Integration secrets and credential rotation are not exposed here',
  'Asset maintenance history and cross-clinic movements require separate proof',
  'Payroll batch generation, ledger settlement and full accounting reconciliation remain gated',
];

/// Pure router entry which checks the real session before navigating. No
/// additional token store, backend, queue or privileged mode is introduced.
class Wd05AdministrationHub extends StatefulWidget {
  const Wd05AdministrationHub({
    super.key,
    required this.loadSession,
    required this.sessionNavigationGuard,
    required this.onOpen,
    this.onOpenWorkforce,
  });

  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard sessionNavigationGuard;
  final ValueChanged<String> onOpen;
  final VoidCallback? onOpenWorkforce;

  @override
  State<Wd05AdministrationHub> createState() => _Wd05AdministrationHubState();
}

class _Wd05AdministrationHubState extends State<Wd05AdministrationHub> {
  AuthTokenResponse? _session;
  int? _verifiedRevision;
  bool _loading = true;
  bool _opening = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.sessionNavigationGuard.addListener(_onGuardChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant Wd05AdministrationHub oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.sessionNavigationGuard,
      widget.sessionNavigationGuard,
    )) {
      oldWidget.sessionNavigationGuard.removeListener(_onGuardChanged);
      widget.sessionNavigationGuard.addListener(_onGuardChanged);
    }
    if (!identical(
          oldWidget.sessionNavigationGuard,
          widget.sessionNavigationGuard,
        ) ||
        !identical(oldWidget.loadSession, widget.loadSession)) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    widget.sessionNavigationGuard.removeListener(_onGuardChanged);
    _generation++;
    super.dispose();
  }

  void _onGuardChanged() {
    if (!mounted) return;
    if (!widget.sessionNavigationGuard.canAccessProtectedRoutes) {
      _generation++;
      setState(() {
        _session = null;
        _verifiedRevision = null;
        _loading = false;
        _opening = false;
      });
    } else {
      unawaited(_load());
    }
  }

  static AuthTokenResponse? _valid(AuthSessionState state) {
    final session = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        session == null ||
        session.userId <= 0 ||
        session.accessToken.isEmpty ||
        session.accessToken.trim() != session.accessToken ||
        wd05AdministrationLinks(
          role: session.role,
          clinicContextId: session.clinicContextId,
        ).isEmpty) {
      return null;
    }
    return session;
  }

  static bool _same(AuthTokenResponse a, AuthTokenResponse b) =>
      a.userId == b.userId &&
      a.tenantId == b.tenantId &&
      a.clinicContextId == b.clinicContextId &&
      a.role.toLowerCase() == b.role.toLowerCase() &&
      a.accessToken == b.accessToken &&
      a.refreshToken == b.refreshToken;

  Future<void> _load() async {
    final generation = ++_generation;
    final revision = widget.sessionNavigationGuard.revision;
    setState(() {
      _session = null;
      _verifiedRevision = null;
      _loading = true;
      _opening = false;
    });
    if (!widget.sessionNavigationGuard.canAccessProtectedRoutes) {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
      return;
    }
    AuthTokenResponse? session;
    try {
      session = _valid(await widget.loadSession());
    } on Object {
      session = null;
    }
    if (!mounted ||
        generation != _generation ||
        !widget.sessionNavigationGuard.canAccessProtectedRoutes ||
        widget.sessionNavigationGuard.revision != revision) {
      return;
    }
    setState(() {
      _session = session;
      _verifiedRevision = session == null ? null : revision;
      _loading = false;
    });
  }

  Future<void> _open(Wd05AdministrationLink link) async {
    final current = _session;
    final revision = _verifiedRevision;
    if (_opening ||
        _loading ||
        current == null ||
        revision == null ||
        !widget.sessionNavigationGuard.canAccessProtectedRoutes ||
        widget.sessionNavigationGuard.revision != revision ||
        !wd05AdministrationLinks(
          role: current.role,
          clinicContextId: current.clinicContextId,
        ).any(
          (allowed) => allowed.id == link.id && allowed.path == link.path,
        )) {
      return;
    }
    await _openVerified(current, revision, () => widget.onOpen(link.path));
  }

  bool _workforceAvailable(AuthTokenResponse actor) =>
      hrWorkspaceStaged && roleGapWorkforceStaged &&
      widget.onOpenWorkforce != null &&
      actor.role.trim().toLowerCase() == 'admin' &&
      (actor.clinicContextId ?? 0) > 0 &&
      (actor.tenantId?.trim().isNotEmpty ?? false);

  Future<void> _openWorkforce() async {
    final current = _session;
    final revision = _verifiedRevision;
    if (_opening || _loading || current == null || revision == null ||
        !_workforceAvailable(current) ||
        !widget.sessionNavigationGuard.canAccessProtectedRoutes ||
        widget.sessionNavigationGuard.revision != revision) {
      return;
    }
    await _openVerified(current, revision, () {
      if (_workforceAvailable(current)) widget.onOpenWorkforce?.call();
    });
  }

  Future<void> _openVerified(AuthTokenResponse current, int revision, VoidCallback open) async {
    final generation = _generation;
    setState(() => _opening = true);
    try {
      final verified = _valid(await widget.loadSession());
      if (verified == null ||
          !_same(current, verified) ||
          !mounted ||
          generation != _generation ||
          widget.sessionNavigationGuard.revision != revision ||
          !widget.sessionNavigationGuard.canAccessProtectedRoutes) {
        return;
      }
      open();
    } on Object {
      // A failed session restore is never permission to open an admin screen.
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(key: ValueKey('wd05-admin-loading')),
      );
    }
    if (session == null ||
        _verifiedRevision != widget.sessionNavigationGuard.revision ||
        !widget.sessionNavigationGuard.canAccessProtectedRoutes) {
      return const Center(
        child: Text(
          'Administration session unavailable. Sign in with an authorized clinic role.',
          key: ValueKey('wd05-admin-unavailable'),
        ),
      );
    }
    final links = wd05AdministrationLinks(
      role: session.role,
      clinicContextId: session.clinicContextId,
    );
    if (superAdminWorkspaceStaged && session.role.trim().toLowerCase() == 'super_admin') {
      return PlatformDesk(
        key: const ValueKey('ui19-platform-hub'),
        title: 'Super Admin', subtitle: session.clinicContextId == null
            ? 'Platform scope · all clinics' : 'Selected clinic #${session.clinicContextId}',
        primaryTitle: 'Platform operations', secondaryTitle: 'Access and governance',
        primary: [
          for (final link in links.where((l) => const {'dashboard', 'clinics', 'sa_workspace',
            'staff', 'departments', 'operations'}.contains(l.id)))
            PlatformRecordTile(key: ValueKey('wd05-admin-${link.id}'), title: link.title,
              subtitle: link.description, icon: link.icon,
              onTap: _opening ? null : () => unawaited(_open(link))),
        ],
        secondary: [
          for (final link in links.where((l) => !const {'dashboard', 'clinics', 'sa_workspace',
            'staff', 'departments', 'operations'}.contains(l.id)))
            PlatformRecordTile(key: ValueKey('wd05-admin-${link.id}'), title: link.title,
              subtitle: link.description, icon: link.icon,
              onTap: _opening ? null : () => unawaited(_open(link))),
        ],
      );
    }
    if (hrWorkspaceStaged && session.role.trim().toLowerCase() == 'admin' &&
        (session.clinicContextId ?? 0) > 0) {
      const hrIds = {'staff', 'departments', 'clinic_workspace', 'operations'};
      Widget linkTile(Wd05AdministrationLink link) => HrRecordTile(
        key: ValueKey('wd05-admin-${link.id}'),
        title: link.title,
        subtitle: link.description,
        icon: link.icon,
        onTap: _opening ? null : () => unawaited(_open(link)),
      );
      return HrWorkspaceLayout(
        key: const ValueKey('hr-administration-entry'),
        title: 'Hospital administration',
        subtitle: 'Selected clinic · server-authorized navigation',
        primaryTitle: 'Human resources',
        secondaryTitle: 'Other hospital administration',
        primary: [
          for (final link in links.where((link) => hrIds.contains(link.id)))
            linkTile(link),
          if (_workforceAvailable(session))
            HrRecordTile(
              key: const ValueKey('hr-open-workforce'),
              title: 'Workforce & attendance',
              subtitle: 'Shift schedule, attendance review and payroll evidence',
              icon: Icons.calendar_today_outlined,
              onTap: _opening ? null : () => unawaited(_openWorkforce()),
            ),
        ],
        secondary: [
          for (final link in links.where((link) => !hrIds.contains(link.id)))
            linkTile(link),
          ExpansionTile(
            title: const Text('Windows workflows pending verification'),
            children: [
              for (final item in wd05PendingAdministrationCapabilities)
                ListTile(leading: const Icon(Icons.lock_outline),
                  title: Text(item), enabled: false),
            ],
          ),
        ],
      );
    }
    return ListView(
      key: const ValueKey('wd05-admin-workspace'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          'Hospital administration',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        const Text(
          'Authenticated online navigation only. Each action and report is '
          'authorized again by Flask. No automatic export, payment, asset '
          'mutation or organization-wide grant.',
          key: ValueKey('wd05-admin-authority'),
        ),
        for (final link in links)
          Card(
            child: ListTile(
              key: ValueKey('wd05-admin-${link.id}'),
              leading: Icon(link.icon),
              title: Text(link.title),
              subtitle: Text(link.description),
              trailing: const Icon(Icons.chevron_right),
              onTap: _opening ? null : () => unawaited(_open(link)),
            ),
          ),
        const Divider(),
        Text(
          'Windows workflows pending verification',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        for (final item in wd05PendingAdministrationCapabilities)
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(item),
            enabled: false,
          ),
      ],
    );
  }
}
