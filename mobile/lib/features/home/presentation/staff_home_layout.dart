import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/clinical_desktop_theme.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';

/// Presentation-only gate. The caller supplies already-scoped destinations.
const staffHomeStaged = globalNavigationStaged &&
    bool.fromEnvironment('CSP_STAFF_HOME_UI_STAGED');

/// Extended role Homes are independently staged; UI26A remains the parent.
const extendedHomeStaged = staffHomeStaged &&
    bool.fromEnvironment('CSP_EXTENDED_ROLE_HOME_UI_STAGED');

/// Independent doctor-only presentation trial. No route or access expansion.
const doctorHomeReconstructionStaged = staffHomeStaged &&
    clinicalDesktopStaged && bool.fromEnvironment('CSP_DOCTOR_HOME_RECON_UI_STAGED');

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
      if (doctorHomeReconstructionStaged && role == 'doctor' &&
          (clinicId ?? 0) > 0) {
        return _DoctorHomeReconstruction(
          scope: scope, links: links, dashboard: onDashboard, history: onHistory,
        );
      }
      if (role == 'doctor' && clinicalDesktop(context) && width >= 740) {
        return _DoctorHomeDesktop(
          scope: scope, primary: primary, grouped: grouped,
          dashboard: onDashboard, history: onHistory,
        );
      }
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

/// The Home remains a destination hub. Live appointment counts only belong
/// in the verified Care queue, and analytics stay in their existing routes.
class _DoctorHomeDesktop extends StatelessWidget {
  const _DoctorHomeDesktop({required this.scope, required this.primary,
    required this.grouped, required this.dashboard, required this.history});
  final String scope;
  final List<StaffHomeLink> primary;
  final List<(String, List<StaffHomeLink>)> grouped;
  final VoidCallback? dashboard;
  final VoidCallback? history;

  @override
  Widget build(BuildContext context) {
    final d = DeskInk(context);
    final all = {for (final item in [...primary, ...grouped.expand((g) => g.$2)]) item.id: item};
    List<StaffHomeLink> pick(List<String> ids) => [
      for (final id in ids) if (all.containsKey(id)) all.remove(id)!,
    ];
    final queue = all.remove('doctor_clinical_workspace');
    final visits = pick(['patients', 'consultations', 'select01_prescriptions', 'appointments']);
    final orders = pick(['clinical_orders', 'surgery', 'radiology', 'clinical_workflows']);
    final checks = pick(['clinical_safety', 'lab_release', 'clinical_ai']);
    final extra = [
      for (final group in grouped)
        (group.$1, group.$2.where((e) => all.containsKey(e.id)).toList()),
      ('Additional care', primary.where((e) => all.containsKey(e.id)).toList()),
    ];
    const gap = 12.0;
    Widget reports(String id, String title, IconData icon, VoidCallback? open) =>
      OutlinedButton.icon(key: ValueKey('ui26a-link-$id'), onPressed: open,
        style: OutlinedButton.styleFrom(foregroundColor: d.secondary,
          backgroundColor: d.paper, side: BorderSide(color: d.line),
          textStyle: d.type(13, weight: FontWeight.w500),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
        icon: Icon(icon, size: 16), label: Text(title, style: TextStyle(
          fontFamily: d.fontFamily, fontFamilyFallback: d.fontFallback)));
    Widget row(StaffHomeLink link, {bool description = false}) {
      final info = switch(link.id) {
        'patients' => ('Patient directory', 'Find patients and open charts', Icons.people_outline),
        'consultations' => ('Consultations', 'Review consultation records', Icons.assignment_outlined),
        'select01_prescriptions' => ('Prescriptions', 'History and new prescriptions', Icons.medication_outlined),
        'clinical_orders' => ('Clinical orders', 'View the order worklist', Icons.fact_check_outlined),
        'surgery' => ('Surgery worklist', 'Review assigned cases', Icons.medical_services_outlined),
        'radiology' => (link.label, 'Plan imaging requests', Icons.monitor_heart_outlined),
        'clinical_workflows' => ('Clinical workflows', 'Wards, laboratory and more', Icons.account_tree_outlined),
        'appointments' => ('Appointments', 'Review assigned appointments', Icons.calendar_today_outlined),
        'clinical_safety' => ('Clinical alerts', 'Review authorized clinical alerts', Icons.notifications_active_outlined),
        'lab_release' => ('Laboratory release', 'Review release status', Icons.science_outlined),
        'clinical_ai' => ('Clinical AI', 'Open clinical assistance', Icons.auto_awesome_outlined),
        _ => (link.label, '', Icons.arrow_outward),
      };
      return InkWell(key: ValueKey('ui26a-link-${link.id}'), onTap: link.open,
        hoverColor: d.wash(d.accent, .06),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          child: Row(children: [
            if (description) Icon(info.$3, size: 18, color: d.accent)
            else IconTheme(data: IconThemeData(color: d.secondary, size: 18), child: link.icon),
            const SizedBox(width: 11),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(info.$1, style: d.type(14, weight: FontWeight.w600)),
              if (description && info.$2.isNotEmpty) ...[
                const SizedBox(height: 2), Text(info.$2, style: d.type(12, color: d.muted)),
              ],
            ])),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, color: d.muted, size: 17),
          ])));
    }
    Widget section(String id, String title, IconData icon, List<StaffHomeLink> items) =>
      SizedBox(key: ValueKey('doctor-home-$id'), child: d.panel(
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(color: d.soft, padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
            child: Row(children: [
              Icon(icon, size: 18, color: d.secondary), const SizedBox(width: 8),
              Expanded(child: Text(title, style: d.type(15, weight: FontWeight.w600))),
            ])),
          d.rule(),
          for (final link in items) ...[
            if (link != items.first) d.rule(),
            row(link, description: true),
          ],
        ])));
    final sections = [
      if (visits.isNotEmpty) section('care', 'Patient care', Icons.person_outline, visits),
      if (orders.isNotEmpty) section('orders', 'Orders & procedures', Icons.fact_check_outlined, orders),
      if (checks.isNotEmpty) section('review', 'Clinical review', Icons.shield_outlined, checks),
    ];
    return ColoredBox(color: d.canvas, child: ListView(
      key: const ValueKey('p22-home-overview'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1480),
        child: Column(key: const ValueKey('ui26a-home-doctor'),
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12, runSpacing: 8, children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Doctor home', style: d.type(27, weight: FontWeight.w600, spacing: -.5)),
                  const SizedBox(height: 3), Text(scope, style: d.meta),
                ]),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  if (dashboard != null) reports('current-dashboard', 'Current dashboard',
                    Icons.space_dashboard_outlined, dashboard),
                  if (history != null) reports('historical-dashboard', 'Historical dashboard',
                    Icons.insights_outlined, history),
                ]),
              ]),
            if (queue != null) ...[
              const SizedBox(height: 16),
              SizedBox(key: const ValueKey('doctor-home-queue-strip'), child: d.panel(
                Container(decoration: BoxDecoration(border: Border(left: BorderSide(color: d.accent, width: 3))),
                  padding: const EdgeInsets.fromLTRB(15, 12, 14, 12),
                  child: Row(children: [
                    d.iconTile(Icons.event_available_outlined, size: 38),
                    const SizedBox(width: 12),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Assigned visits', style: d.type(18, weight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Text('Review the care queue and open a verified visit.', style: d.meta),
                    ])),
                    const SizedBox(width: 12),
                    d.primary('Open care queue', Icons.arrow_forward, queue.open,
                      key: const ValueKey('ui26a-link-doctor_clinical_workspace')),
                  ])), fill: d.wash(d.accent, .045))),
            ],
            if (sections.isNotEmpty) ...[
              const SizedBox(height: 16),
              LayoutBuilder(builder: (context, bounds) {
                if (bounds.maxWidth >= 930) {
                  return IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final section in sections) ...[
                        if (section != sections.first) const SizedBox(width: gap),
                        Expanded(child: section),
                      ],
                    ]));
                }
                final width = (bounds.maxWidth - gap) / 2;
                return Wrap(spacing: gap, runSpacing: gap, children: [
                  for (final item in sections) SizedBox(width: width, child: item),
                ]);
              }),
            ],
            if (all.isNotEmpty) ...[
              const SizedBox(height: 18), Text('More workspaces', style: d.title),
              const SizedBox(height: 8),
              LayoutBuilder(builder: (context, bounds) {
                final groups = extra.where((g) => g.$2.isNotEmpty).toList();
                final width = bounds.maxWidth >= 720 ? (bounds.maxWidth - gap) / 2 : bounds.maxWidth;
                return Wrap(spacing: gap, runSpacing: 8, children: [
                  for (final g in groups)
                    SizedBox(width: width, child: d.panel(ExpansionTile(
                      key: PageStorageKey('desk-group-${g.$1}'),
                      dense: true, tilePadding: const EdgeInsets.symmetric(horizontal: 13),
                      textColor: d.accent, collapsedTextColor: d.ink, iconColor: d.accent,
                      collapsedIconColor: d.muted, shape: const Border(),
                      title: Text(g.$1, style: d.type(14, weight: FontWeight.w600)),
                      children: [for (final entry in g.$2) row(entry)]))),
                ]);
              }),
            ],
          ])))],
    ));
  }
}

/// Doctor Home is a launchpad to the existing patient-scoped workspaces.
/// The work queue, alert counts and analytics retain their existing owners.
/// Every action (including the optional reports) is passed in by the
/// authenticated, identity-fenced caller; this widget never reads a record.
class _DoctorHomeReconstruction extends StatelessWidget {
  const _DoctorHomeReconstruction({
    required this.scope, required this.links,
    required this.dashboard, required this.history,
  });
  final String scope;
  final List<StaffHomeLink> links;
  final VoidCallback? dashboard;
  final VoidCallback? history;

  static const _descriptions = <String, String>{
    'patients': 'Find a verified patient chart',
    'consultations': 'Document and review encounters',
    'select01_prescriptions': 'Prescription entry and history',
    'appointments': 'Assigned visits and scheduling',
    'clinical_orders': 'Review the order worklist',
    'radiology': 'Plan imaging requests',
    'surgery': 'Review assigned surgical cases',
    'clinical_workflows': 'Ward, lab and bedside workflows',
    'clinical_safety': 'Review the clinical alert inbox',
    'lab_release': 'Review result release',
    'blood_bank': 'Check availability',
    'clinical_ai': 'Advisory clinical assistance',
    'emergency_request': 'Audited access request',
    'chat': 'Open clinic conversations',
    'staff_directory': 'Find clinic colleagues',
    'communication_consultations': 'Open consultation sessions',
    'communication_calls': 'Review meeting sessions',
    'wards': 'Review ward and bed operations',
    'pending_work': 'Review local appointment work',
    'notifications': 'Review account notifications',
  };

  static const _titles = <String, String>{
    'clinical_safety': 'Clinical alerts',
    'chat': 'Clinic messages',
    'clinical_ai': 'Clinical AI assistance',
    'blood_bank': 'Blood bank',
  };

  @override
  Widget build(BuildContext context) {
    final d = DeskInk(context);
    final remaining = {for (final link in links) link.id: link};
    List<StaffHomeLink> take(List<String> ids) => [
      for (final id in ids)
        if (remaining.containsKey(id)) remaining.remove(id)!,
    ];
    final queue = remaining.remove('doctor_clinical_workspace');
    final care = take(['patients', 'consultations', 'select01_prescriptions']);
    final appointments = remaining.remove('appointments');
    final alerts = remaining.remove('clinical_safety');
    final review = take(['lab_release', 'blood_bank', 'clinical_ai', 'emergency_request']);
    final orders = take(['clinical_orders', 'radiology', 'surgery', 'clinical_workflows']);
    final team = take(['chat', 'staff_directory', 'communication_consultations', 'communication_calls']);
    final specialty = take(['rad01_f1', 'radc_staged', 'hie', 'wards', 'printing']);
    final account = remaining.values.where(
      (entry) => globalNavGroupFor(entry.id) == GlobalNavGroup.account,
    ).toList();
    for (final entry in account) {
      remaining.remove(entry.id);
    }
    final operations = remaining.values.toList(growable: false);
    final extra = <(String, IconData, List<StaffHomeLink>)>[
      if (specialty.isNotEmpty) ('Specialty & records', Icons.folder_open_outlined, specialty),
      if (operations.isNotEmpty) ('Clinic operations', Icons.apartment_outlined, operations),
      if (account.isNotEmpty) ('Account & support', Icons.manage_accounts_outlined, account),
    ];
    final hasReports = dashboard != null || history != null;
    const gap = 14.0;
    return LayoutBuilder(builder: (context, bounds) {
      final inset = bounds.maxWidth >= 1100 ? 26.0
          : bounds.maxWidth >= 660 ? 18.0 : 12.0;
      final room = bounds.maxWidth - inset * 2;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final split = room >= 900 && scale <= 1.22;
      final reportsInHeader = room >= 600;
      final title = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Doctor home', style: d.type(28, weight: FontWeight.w600, spacing: -.7)),
          const SizedBox(height: 5),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.apartment_outlined, color: d.secondary, size: 15),
            const SizedBox(width: 6),
            Flexible(child: Text(scope, style: d.meta)),
          ]),
        ],
      );
      final reports = Wrap(spacing: 8, runSpacing: 7, children: [
        if (dashboard != null) _DoctorHomeReport(d: d, id: 'current-dashboard',
          label: 'Current dashboard', icon: Icons.space_dashboard_outlined, open: dashboard!),
        if (history != null) _DoctorHomeReport(d: d, id: 'historical-dashboard',
          label: 'Historical dashboard', icon: Icons.insights_outlined, open: history!),
      ]);
      Widget matrix(List<StaffHomeLink> items, {bool grid = false, bool compact = false,
          double gridMin = 520, double compactBelow = 0}) =>
        LayoutBuilder(builder: (context, panelBounds) => _DoctorHomeLinkMatrix(
          d: d, entries: items, grid: grid, titles: _titles,
          descriptions: _descriptions,
          compact: compact || panelBounds.maxWidth < compactBelow,
          gridMin: gridMin,
        ));
      Widget bodyPanel(String id, String title, IconData icon, List<Widget> parts) => SizedBox(
        key: ValueKey('doctor-home-$id'),
        child: d.panel(Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _DoctorHomeSectionHeader(d: d, title: title, icon: icon),
            for (final part in parts) ...[d.rule(), part],
          ],
        ), radius: 9),
      );
      final carePanel = bodyPanel('care', 'Care delivery', Icons.medical_services_outlined, [
        if (queue != null) _DoctorHomeQueue(d: d, link: queue),
        if (care.isNotEmpty) _DoctorHomeCarePath(d: d, entries: care,
          titles: _titles, descriptions: _descriptions),
        if (appointments != null) matrix([appointments], compact: true),
      ]);
      final reviewPanel = bodyPanel('review', 'Clinical review', Icons.shield_outlined, [
        if (alerts != null) matrix([alerts]),
        if (review.isNotEmpty) matrix(review, grid: true, gridMin: 440, compactBelow: 440),
      ]);
      final ordersPanel = bodyPanel('orders', 'Orders & procedures', Icons.fact_check_outlined, [
        matrix(orders, grid: true),
      ]);
      final teamPanel = bodyPanel('team', 'Care team & communication', Icons.groups_outlined, [
        matrix(team, grid: true, gridMin: 390, compactBelow: 440),
      ]);
      final showCare = queue != null || care.isNotEmpty || appointments != null;
      final showReview = alerts != null || review.isNotEmpty;
      Widget pair(Widget? a, Widget? b) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (a != null) Expanded(flex: 6, child: a),
          if (a != null && b != null) const SizedBox(width: gap),
          if (b != null) Expanded(flex: 4, child: b),
        ],
      );
      Widget stack(List<Widget> items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i != 0) const SizedBox(height: gap),
            items[i],
          ],
        ],
      );
      return ColoredBox(
        color: d.canvas,
        child: ListView(
          key: const ValueKey('p22-home-overview'),
          padding: EdgeInsets.fromLTRB(inset, room >= 600 ? 18 : 14, inset, 24),
          children: [
            Center(child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1680),
              child: Column(
                key: const ValueKey('ui26a-home-doctor'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (room >= 760 && scale <= 1.22)
                    Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      Expanded(child: title),
                      if (hasReports) reports,
                    ])
                  else ...[
                    title,
                    if (hasReports && reportsInHeader) ...[const SizedBox(height: 12), reports],
                  ],
                  const SizedBox(height: 18),
                  if (split) ...[
                    if (showCare || showReview)
                      pair(showCare ? carePanel : null, showReview ? reviewPanel : null),
                    if ((showCare || showReview) && (orders.isNotEmpty || team.isNotEmpty))
                      const SizedBox(height: gap),
                    if (orders.isNotEmpty || team.isNotEmpty)
                      pair(orders.isNotEmpty ? ordersPanel : null, team.isNotEmpty ? teamPanel : null),
                  ] else
                    stack([
                      if (showCare) carePanel,
                      if (showReview) reviewPanel,
                      if (orders.isNotEmpty) ordersPanel,
                      if (team.isNotEmpty) teamPanel,
                    ]),
                  if (!showCare && orders.isEmpty && !showReview && team.isEmpty && extra.isEmpty)
                    Text('No workflow is available in this session.', style: d.meta),
                  if (hasReports && !reportsInHeader) ...[
                    const SizedBox(height: 18),
                    Text('Dashboards', style: d.title),
                    const SizedBox(height: 8),
                    reports,
                  ],
                  if (extra.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    Text('More workspaces', style: d.title),
                    const SizedBox(height: 9),
                    LayoutBuilder(builder: (context, inner) {
                      final count = scale > 1.22 || inner.maxWidth < 670 ? 1
                          : inner.maxWidth >= 1120 ? 3 : 2;
                      final width = (inner.maxWidth - (count - 1) * gap) / count;
                      return Wrap(spacing: gap, runSpacing: gap, children: [
                        for (final (name, icon, entries) in extra)
                          SizedBox(width: width, child: d.panel(
                            ExpansionTile(
                              key: PageStorageKey('doctor-recon-extra-$name'),
                              initiallyExpanded: inner.maxWidth >= 1120 && scale <= 1.22,
                              tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                              childrenPadding: EdgeInsets.zero,
                              shape: const Border(),
                              collapsedShape: const Border(),
                              collapsedIconColor: d.muted,
                              iconColor: d.accent,
                              leading: Icon(icon, color: d.secondary, size: 19),
                              title: Text(name, style: d.type(14, weight: FontWeight.w600)),
                              children: [
                                d.rule(),
                                _DoctorHomeLinkMatrix(
                                  d: d, entries: entries, grid: false,
                                  titles: _titles, descriptions: _descriptions,
                                  compact: true,
                                ),
                              ],
                            ), radius: 8,
                          )),
                      ]);
                    }),
                  ],
                  const SizedBox(height: 15),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.verified_user_outlined, color: d.muted, size: 15),
                    const SizedBox(width: 7),
                    Expanded(child: Text('Access follows your current role and clinic.',
                      key: const ValueKey('p22-home-server-authority'),
                      style: d.type(12, color: d.muted))),
                  ]),
                ],
              ),
            )),
          ],
        ),
      );
    });
  }
}

class _DoctorHomeSectionHeader extends StatelessWidget {
  const _DoctorHomeSectionHeader({required this.d, required this.title, required this.icon});
  final DeskInk d;
  final String title;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
    child: Row(children: [
      Icon(icon, size: 18, color: d.secondary),
      const SizedBox(width: 9),
      Expanded(child: Text(title, style: d.type(16, weight: FontWeight.w600, spacing: -.2))),
    ]),
  );
}

class _DoctorHomeQueue extends StatelessWidget {
  const _DoctorHomeQueue({required this.d, required this.link});
  final DeskInk d;
  final StaffHomeLink link;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final horizontal = box.maxWidth >= 470 &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
    final heading = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        d.iconTile(Icons.event_available_outlined, size: 42),
        const SizedBox(width: 13),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Assigned visits', style: d.type(21, weight: FontWeight.w600, spacing: -.5)),
            const SizedBox(height: 3),
            Text('Review your worklist and open a verified visit.', style: d.meta),
          ],
        )),
      ],
    );
    final action = d.primary('Open care queue', Icons.arrow_forward_rounded, link.open,
      key: const ValueKey('ui26a-link-doctor_clinical_workspace'));
    return Container(
      key: const ValueKey('doctor-home-queue-strip'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: d.wash(d.accent, d.dark ? .075 : .055),
        border: Border(left: BorderSide(color: d.accent, width: 3)),
      ),
      child: horizontal
          ? Row(children: [Expanded(child: heading), const SizedBox(width: 14), action])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              heading, const SizedBox(height: 12), action,
            ]),
    );
  });
}

class _DoctorHomeReport extends StatelessWidget {
  const _DoctorHomeReport({
    required this.d, required this.id, required this.label,
    required this.icon, required this.open,
  });
  final DeskInk d;
  final String id;
  final String label;
  final IconData icon;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: ValueKey('ui26a-link-$id'),
    onPressed: open,
    icon: Icon(icon, size: 16),
    label: Text(label, style: TextStyle(fontFamily: d.fontFamily, fontFamilyFallback: d.fontFallback)),
    style: OutlinedButton.styleFrom(
      foregroundColor: d.secondary, backgroundColor: d.paper,
      side: BorderSide(color: d.line),
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      textStyle: d.type(13, weight: FontWeight.w500),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    ),
  );
}

/// An adaptive two-column action matrix with readable labels and real callbacks.
class _DoctorHomeLinkMatrix extends StatelessWidget {
  const _DoctorHomeLinkMatrix({
    required this.d, required this.entries, required this.grid,
    required this.titles, required this.descriptions, this.compact = false,
    this.gridMin = 520,
  });
  final DeskInk d;
  final List<StaffHomeLink> entries;
  final bool grid;
  final Map<String, String> titles;
  final Map<String, String> descriptions;
  final bool compact;
  final double gridMin;

  Widget tile(StaffHomeLink item) {
    final description = descriptions[item.id] ?? item.description;
    return InkWell(
      key: ValueKey('ui26a-link-${item.id}'),
      onTap: item.open,
      hoverColor: d.wash(d.accent, .07),
      focusColor: d.wash(d.accent, .10),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 44 : 59),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 15, vertical: compact ? 9 : 10),
          child: Row(children: [
            Container(
              width: compact ? 24 : 32,
              height: compact ? 24 : 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: compact ? Colors.transparent : d.soft,
                borderRadius: BorderRadius.circular(6),
              ),
              child: IconTheme(
                data: IconThemeData(color: d.secondary, size: compact ? 17 : 18),
                child: _DoctorHomeIcons.forLink(item),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(titles[item.id] ?? item.label, style: d.type(14, weight: FontWeight.w600)),
                if (!compact && description != null && description.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(description, style: d.type(12.5, color: d.muted)),
                ],
              ],
            )),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: d.muted, size: 17),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final two = grid && box.maxWidth >= gridMin &&
        MediaQuery.textScalerOf(context).scale(14) <= 17;
    final columns = two ? 2 : 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < entries.length; i += columns) ...[
          if (i != 0) d.rule(),
          if (!two)
            tile(entries[i])
          else
            IntrinsicHeight(child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: tile(entries[i])),
                Container(width: 1, color: d.line),
                Expanded(child: i + 1 < entries.length
                  ? tile(entries[i + 1]) : const SizedBox.shrink()),
              ],
            )),
        ],
      ],
    );
  });
}

class _DoctorHomeIcons {
  static Widget forLink(StaffHomeLink link) => switch (link.id) {
    'clinical_orders' => const Icon(Icons.fact_check_outlined),
    'radiology' => const Icon(Icons.monitor_heart_outlined),
    'surgery' => const Icon(Icons.medical_services_outlined),
    'clinical_workflows' => const Icon(Icons.account_tree_outlined),
    'consultations' => const Icon(Icons.assignment_outlined),
    'clinical_safety' => const Icon(Icons.notifications_active_outlined),
    _ => link.icon,
  };
}

/// A compact reading-order path through existing care destinations. These
/// shortcuts do not assert completion or imply authorization to an encounter.
class _DoctorHomeCarePath extends StatelessWidget {
  const _DoctorHomeCarePath({
    required this.d, required this.entries,
    required this.titles, required this.descriptions,
  });
  final DeskInk d;
  final List<StaffHomeLink> entries;
  final Map<String, String> titles;
  final Map<String, String> descriptions;

  Widget step(StaffHomeLink item) => InkWell(
    key: ValueKey('ui26a-link-${item.id}'),
    onTap: item.open,
    hoverColor: d.wash(d.accent, .07),
    focusColor: d.wash(d.accent, .10),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Container(
              width: 30, height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: d.soft, borderRadius: BorderRadius.circular(6)),
              child: IconTheme(data: IconThemeData(color: d.accent, size: 18),
                child: _DoctorHomeIcons.forLink(item)),
            ),
            const Spacer(),
            Icon(Icons.chevron_right_rounded, size: 16, color: d.muted),
          ]),
          const SizedBox(height: 8),
          Text(titles[item.id] ?? item.label, style: d.type(14, weight: FontWeight.w600)),
          const SizedBox(height: 3),
          Text(descriptions[item.id] ?? '', style: d.type(12.5, color: d.muted)),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, bounds) {
    if (bounds.maxWidth < 510 || MediaQuery.textScalerOf(context).scale(14) > 17) {
      return _DoctorHomeLinkMatrix(d: d, entries: entries, grid: false,
        titles: titles, descriptions: descriptions);
    }
    return IntrinsicHeight(child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < entries.length; i++) ...[
          if (i != 0) Container(width: 1, color: d.line),
          Expanded(child: step(entries[i])),
        ],
      ],
    ));
  });
}
