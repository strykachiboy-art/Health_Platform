import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';

/// Presentation-only gate. The caller supplies already-scoped destinations.
const staffHomeStaged = globalNavigationStaged &&
    bool.fromEnvironment('CSP_STAFF_HOME_UI_STAGED');

/// Extended role Homes are independently staged; UI26A remains the parent.
const extendedHomeStaged = staffHomeStaged &&
    bool.fromEnvironment('CSP_EXTENDED_ROLE_HOME_UI_STAGED');

const extendedHomeRoles = <String>{
  'patient', 'paramedic', 'emt', 'driver', 'ambulance_dispatcher',
  'ambulance_coordinator', 'support_staff',
};

const staffHomeRoles = <String>{
  'doctor', 'nurse', 'receptionist', 'pharmacist', 'lab_technician',
  'accountant', 'admin', 'super_admin',
};

class StaffHomeLink {
  const StaffHomeLink({
    required this.id, required this.label, required this.icon,
    required this.open, this.description,
  });
  final String id;
  final String label;
  final Widget icon;
  final VoidCallback open;
  final String? description;
}

class _HomeGroup {
  const _HomeGroup(this.title, this.ids);
  final String title;
  final List<String> ids;
}

class _HomePlan {
  const _HomePlan(this.name, this.description, this.primary, this.groups);
  final String name;
  final String description;
  final _HomeGroup primary;
  final List<_HomeGroup> groups;
}

const _plans = <String, _HomePlan>{
  'doctor': _HomePlan('Doctor home', 'Clinical care and patient-scoped workflows',
    _HomeGroup('Care delivery', ['doctor_clinical_workspace', 'appointments', 'patients', 'consultations', 'select01_prescriptions']),
    [
      _HomeGroup('Orders & procedures', ['clinical_orders', 'surgery', 'radiology', 'rad01_f1', 'radc_staged', 'clinical_workflows']),
      _HomeGroup('Clinical review', ['clinical_safety', 'lab_release', 'blood_bank', 'clinical_ai', 'hie', 'emergency_request']),
    ]),
  'nurse': _HomePlan('Nursing home', 'Ward care, bedside workflows and clinical coordination',
    _HomeGroup('Ward care', ['wards', 'clinical_workflows', 'patients', 'clinical_orders', 'consultations']),
    [
      _HomeGroup('Safety & bedside care', ['clinical_safety', 'blood_bank', 'emergency_request', 'surgery']),
      _HomeGroup('Care coordination', ['appointments', 'chat', 'staff_directory', 'clinical_ai', 'hie']),
    ]),
  'receptionist': _HomePlan('Reception home', 'Clinic-day attendance, registration and scheduling',
    _HomeGroup('Front desk', ['role-gap-reception-open', 'appointments', 'patients', 'pending_work']),
    [
      _HomeGroup('Clinic coordination', ['wards', 'staff_directory', 'notifications', 'coordination']),
      _HomeGroup('Front-office records', ['admin-reports', 'printing', 'feedback']),
    ]),
  'pharmacist': _HomePlan('Pharmacy home', 'Prescription review, dispensing and inventory',
    _HomeGroup('Pharmacy operations', ['pharmacy_inventory', 'patients', 'clinical_workflows', 'role-gap-procurement-open']),
    [
      _HomeGroup('Inventory & supply', ['admin-inventory', 'admin-operations', 'admin-reports', 'role-gap-workforce-open']),
      _HomeGroup('Clinical review', ['clinical_safety', 'clinical_ai', 'hie', 'emergency_request']),
    ]),
  'lab_technician': _HomePlan('Laboratory home', 'Patient-scoped laboratory workflows, release and verification',
    _HomeGroup('Laboratory operations', ['lab_release', 'role-gap-lab-critical-open', 'patients', 'clinical_workflows', 'blood_products']),
    [
      _HomeGroup('Clinical review', ['clinical_safety', 'blood_bank', 'clinical_ai', 'hie', 'emergency_request']),
      _HomeGroup('Records & coordination', ['admin-reports', 'printing', 'staff_directory', 'coordination']),
    ]),
  'accountant': _HomePlan('Accounting home', 'Billing, reconciliation and authorized financial operations',
    _HomeGroup('Finance operations', ['billing', 'role-gap-finance-open', 'role-gap-procurement-open', 'admin-reports']),
    [
      _HomeGroup('Business operations', ['role-gap-workforce-open', 'admin-assets', 'admin-operations']),
      _HomeGroup('Financial records & coordination', ['printing', 'staff_directory', 'administration', 'coordination']),
    ]),
  'admin': _HomePlan('Clinic administration home', 'Clinic operations, workforce, facilities and governance',
    _HomeGroup('Clinic management', ['admin-clinic_workspace', 'administration', 'role-gap-workforce-open', 'admin-facilities', 'admin-clinic_governance']),
    [
      _HomeGroup('Hospital operations', ['wards', 'admin-staff', 'admin-departments', 'admin-assets', 'admin-inventory', 'role-gap-procurement-open', 'admin-operations']),
      _HomeGroup('Governance & records', ['admin-support_administration', 'admin-document_branding', 'admin-settings', 'admin-audit', 'admin-reports']),
    ]),
  'super_admin': _HomePlan('Super admin home', 'Platform governance and explicit clinic context',
    _HomeGroup('Platform management', ['admin-sa_workspace', 'admin-clinics', 'admin-users', 'admin-support_administration']),
    [
      _HomeGroup('Governance & audit', ['admin-audit', 'admin-branding_entitlements', 'administration']),
      _HomeGroup('Selected-clinic operations', ['admin-staff', 'admin-departments', 'admin-operations', 'clinical_safety']),
    ]),
};

/// Presentation order only. Support staff retain their dedicated route and
/// compose their Home with the same panel vocabulary in that workspace.
const _extendedPlans = <String, _HomePlan>{
  'patient': _HomePlan('Patient home', 'Your care, personal records and account',
    _HomeGroup('My care', ['patient_portal', 'lab_release', 'rad01_f3_copies', 'radc_staged']),
    [
      _HomeGroup('Communication and support', ['notifications', 'feedback', 'coordination']),
      _HomeGroup('My account', ['device_management', 'device_registration']),
    ]),
  'paramedic': _HomePlan('Paramedic home', 'Assigned ambulance trips and patient-scoped care',
    _HomeGroup('Field care', ['ambulance', 'patients', 'clinical_workflows']),
    [
      _HomeGroup('Clinical safety', ['clinical_safety', 'emergency_request']),
      _HomeGroup('Team coordination', ['staff_directory', 'coordination', 'notifications']),
    ]),
  'emt': _HomePlan('EMT home', 'Emergency response and patient-scoped work',
    _HomeGroup('Response work', ['ambulance', 'patients', 'clinical_workflows']),
    [
      _HomeGroup('Safety and access', ['clinical_safety', 'emergency_request']),
      _HomeGroup('Team coordination', ['staff_directory', 'coordination', 'notifications']),
    ]),
  'driver': _HomePlan('Ambulance driver home', 'Authorized trip work and transport coordination',
    _HomeGroup('Trip operations', ['ambulance']),
    [
      _HomeGroup('Coordination', ['coordination', 'notifications', 'feedback']),
      _HomeGroup('My account', ['device_management', 'device_registration']),
    ]),
  'ambulance_dispatcher': _HomePlan('Ambulance dispatch home', 'Dispatch work and authorized trip handoffs',
    _HomeGroup('Dispatch operations', ['ambulance', 'coordination']),
    [
      _HomeGroup('Operational communication', ['notifications', 'staff_directory', 'feedback']),
      _HomeGroup('My account', ['device_management', 'device_registration']),
    ]),
  'ambulance_coordinator': _HomePlan('Ambulance coordination home', 'Trip coordination and authorized team oversight',
    _HomeGroup('Trip coordination', ['ambulance', 'coordination']),
    [
      _HomeGroup('Operational communication', ['staff_directory', 'notifications', 'feedback']),
      _HomeGroup('My account', ['device_management', 'device_registration']),
    ]),
};

/// The visual plan cannot add an action; each entry is selected exclusively
/// from the caller's already-available, identity-fenced links.
class StaffHomeLayout extends StatelessWidget {
  const StaffHomeLayout({
    super.key, required this.role, required this.clinicId,
    required this.links, required this.onDashboard, this.onHistory,
  });

  final String role;
  final int? clinicId;
  final List<StaffHomeLink> links;
  final VoidCallback? onDashboard;
  final VoidCallback? onHistory;

  @override
  Widget build(BuildContext context) {
    final plan = _plans[role] ?? (extendedHomeStaged ? _extendedPlans[role] : null);
    if (plan == null) return const SizedBox.shrink();
    final remaining = {for (final link in links) link.id: link};
    List<StaffHomeLink> take(_HomeGroup group) => [
      for (final id in group.ids)
        if (remaining.containsKey(id)) remaining.remove(id)!,
    ];
    final primary = take(plan.primary);
    final grouped = <(String, List<StaffHomeLink>)>[
      for (final group in plan.groups) (group.title, take(group)),
    ];
    final other = remaining.values.toList(growable: false);
    final account = other.where((link) =>
        globalNavGroupFor(link.id) == GlobalNavGroup.account).toList();
    final additional = other.where((link) =>
        globalNavGroupFor(link.id) != GlobalNavGroup.account).toList();
    if (additional.isNotEmpty) grouped.add(('More workflows', additional));
    if (account.isNotEmpty) grouped.add(('Communication & account', account));
    final scope = (clinicId ?? 0) > 0
        ? 'Active clinic #$clinicId'
        : role == 'super_admin' ? 'Platform scope' : 'No selected clinic';
    final colors = Theme.of(context).colorScheme;
    final typography = Theme.of(context).textTheme;
    final primaryPanel = PlatformPanel(
      title: plan.primary.title,
      children: [
        if (primary.isEmpty)
          const Text('No primary workflow is available in this session.'),
        if (primary.isNotEmpty) ...[
          _FeaturedLink(link: primary.first),
          ...primary.skip(1).map((link) => _WorkflowRow(link: link)),
        ],
      ],
    );
    final dashboardPanel = PlatformPanel(
      title: 'Dashboards',
      children: [
        if (onDashboard != null)
          _WorkflowRow(link: StaffHomeLink(
            id: 'current-dashboard', label: role == 'patient' ? 'Personal dashboard' : 'Current dashboard',
            description: role == 'patient' ? 'Your own care activity and account overview' : 'Operational overview and current performance',
            icon: const Icon(Icons.space_dashboard_outlined), open: onDashboard!,
          ))
        else
          const Text('Current dashboard unavailable in this session.'),
        if (onHistory != null)
          _WorkflowRow(link: StaffHomeLink(
            id: 'historical-dashboard', label: 'Historical dashboard',
            description: 'Reporting periods and historical comparisons',
            icon: const Icon(Icons.bar_chart_outlined), open: onHistory!,
          )),
        if (role == 'patient' && onDashboard != null)
          const Text('Historical analytics is available through the existing personal dashboard.'),
      ],
    );
    return LayoutBuilder(builder: (context, box) {
      final padding = box.maxWidth < 600 ? 12.0 : 24.0;
      final width = (box.maxWidth - padding * 2).clamp(0.0, 1520.0).toDouble();
      final wide = width >= 850;
      final panels = [
        for (final group in grouped)
          if (group.$2.isNotEmpty)
            (panel: PlatformPanel(title: group.$1, children: [
              for (final link in group.$2) _WorkflowRow(link: link),
            ]), size: group.$2.length + 1),
      ];
      // Independent content-height columns. No stretched borders, fixed-height
      // worklists or a blank area beneath a shorter dashboard panel.
      final left = <Widget>[primaryPanel];
      final right = <Widget>[dashboardPanel];
      var leftWeight = primary.length + 2;
      var rightWeight = 3;
      for (final panel in panels) {
        if (leftWeight * 2 <= rightWeight * 3) {
          left.addAll([const SizedBox(height: 16), panel.panel]);
          leftWeight += panel.size;
        } else {
          right.addAll([const SizedBox(height: 16), panel.panel]);
          rightWeight += panel.size;
        }
      }
      return ListView(
        key: const ValueKey('p22-home-overview'),
        padding: EdgeInsets.all(padding),
        children: [
          Center(child: SizedBox(width: width, child: Column(
            key: ValueKey(staffHomeRoles.contains(role) ? 'ui26a-home-$role' : 'ui26b-home-$role'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PlatformHeading(title: plan.name, subtitle: plan.description),
              const SizedBox(height: 10),
              Row(children: [
                Icon(Icons.apartment_outlined, color: colors.onSurfaceVariant, size: 16),
                const SizedBox(width: 8),
                Expanded(child: Text(scope, style: typography.bodySmall)),
              ]),
              const SizedBox(height: 20),
              if (role == 'patient' && (clinicId ?? 0) <= 0) ...[
                const PlatformPanel(title: 'Clinical enrollment', children: [
                  Text('You are signed in, but this session has no verified clinic. Open My care to check enrollment status. Your clinic must link your account before personal records can be accessed.',
                    key: ValueKey('s14-patient-enrollment-notice')),
                ]),
                const SizedBox(height: 16),
              ],
              if (wide)
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 3, child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
                ])
              else ...[
                primaryPanel, const SizedBox(height: 16), dashboardPanel,
                for (final panel in panels) ...[
                  const SizedBox(height: 16), panel.panel,
                ],
              ],
              const SizedBox(height: 12),
              Text('Access follows your current role and clinic.',
                key: const ValueKey('p22-home-server-authority'),
                style: typography.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
            ],
          ))),
        ],
      );
    });
  }
}

/// An emphasized destination, not a fabricated queue or status card.
class _FeaturedLink extends StatelessWidget {
  const _FeaturedLink({required this.link});
  final StaffHomeLink link;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.primaryContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('ui26a-link-${link.id}'),
        onTap: link.open,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            IconTheme(data: IconThemeData(color: colors.primary, size: 26), child: link.icon),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(link.label, style: theme.textTheme.titleMedium?.copyWith(
                color: colors.onPrimaryContainer)),
              if (link.description != null) ...[
                const SizedBox(height: 4),
                Text(link.description!, style: theme.textTheme.bodySmall),
              ],
            ])),
            const SizedBox(width: 8),
            Icon(Icons.arrow_forward_rounded, color: colors.primary),
          ]),
        ),
      ),
    );
  }
}

class _WorkflowRow extends StatelessWidget {
  const _WorkflowRow({required this.link});
  final StaffHomeLink link;
  @override
  Widget build(BuildContext context) => ListTile(
    key: ValueKey('ui26a-link-${link.id}'),
    contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    leading: link.icon,
    title: Text(link.label, style: Theme.of(context).textTheme.titleSmall),
    subtitle: link.description == null ? null : Text(link.description!),
    trailing: const Icon(Icons.chevron_right, size: 20),
    onTap: link.open,
  );
}
