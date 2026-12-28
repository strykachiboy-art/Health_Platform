import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const facilitiesWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_FACILITIES_WORKSPACE_UI_STAGED');

const facilitiesAssetActions = <Wd09cfAction>{
  Wd09cfAction.assetCreate, Wd09cfAction.assetUpdate,
  Wd09cfAction.assetAssign, Wd09cfAction.assetReturn,
  Wd09cfAction.assetRetire, Wd09cfAction.assetDispose,
};

enum FacilitiesDesk { assets, maintenance, wards, theatres, suppliers, patients }

extension FacilitiesDeskPresentation on FacilitiesDesk {
  String get label => switch (this) {
    FacilitiesDesk.assets => 'Assets & equipment',
    FacilitiesDesk.maintenance => 'Maintenance & history',
    FacilitiesDesk.wards => 'Wards & beds',
    FacilitiesDesk.theatres => 'Operating theatres',
    FacilitiesDesk.suppliers => 'Vendors & suppliers',
    FacilitiesDesk.patients => 'Patient administration',
  };
  IconData get icon => switch (this) {
    FacilitiesDesk.assets => Icons.inventory_2_outlined,
    FacilitiesDesk.maintenance => Icons.build_outlined,
    FacilitiesDesk.wards => Icons.bed_outlined,
    FacilitiesDesk.theatres => Icons.meeting_room_outlined,
    FacilitiesDesk.suppliers => Icons.local_shipping_outlined,
    FacilitiesDesk.patients => Icons.contact_page_outlined,
  };
  List<SaOperation> get operations => switch (this) {
    FacilitiesDesk.assets => const [],
    FacilitiesDesk.maintenance => const [
      SaOperation.adminAssetMaintenance, SaOperation.adminAssetMaintenanceDetail,
      SaOperation.adminMaintenanceSchedule, SaOperation.adminMaintenanceStart,
      SaOperation.adminMaintenanceComplete, SaOperation.adminMaintenanceCancel,
      SaOperation.adminAssetAssignments, SaOperation.adminAssetAssignmentsDetail,
      SaOperation.adminAssetHistory, SaOperation.adminAssetHistoryDetail,
    ],
    FacilitiesDesk.wards => const [
      SaOperation.adminReservations, SaOperation.adminReservationDetail,
      SaOperation.adminWardCreate, SaOperation.adminWardUpdate,
      SaOperation.adminBedCreate, SaOperation.adminBedMaintenance,
      SaOperation.adminBedReservation, SaOperation.adminReservationCancel,
    ],
    FacilitiesDesk.theatres => const [SaOperation.adminTheatreCreate],
    FacilitiesDesk.suppliers => const [
      SaOperation.adminSuppliers, SaOperation.adminSupplierDetail,
      SaOperation.adminSupplierCreate, SaOperation.adminSupplierUpdate,
      SaOperation.adminSupplierDeactivate, SaOperation.adminSupplierReactivate,
    ],
    FacilitiesDesk.patients => const [
      SaOperation.adminFamilyList, SaOperation.adminInsuranceList,
      SaOperation.adminFamilyCreate, SaOperation.adminFamilyUpdate,
      SaOperation.adminFamilyRemove, SaOperation.adminInsuranceCreate,
      SaOperation.adminInsuranceUpdate,
    ],
  };
}

String facilitiesRecordTitle(Map<String, dynamic> row) {
  for (final key in const ['name', 'display_name', 'full_name', 'provider_name',
    'insurance_provider', 'description', 'event_type', 'maintenance_type', 'relationship']) {
    final value = row[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  final id = row['id'];
  return id is int ? 'Record #$id' : 'Server record';
}

String facilitiesRecordSummary(Map<String, dynamic> row) {
  final fields = <String>[];
  for (final key in const ['status', 'maintenance_status', 'asset_id', 'staff_id',
    'ward_id', 'bed_id', 'patient_id', 'scheduled_date', 'created_at']) {
    final value = row[key];
    if (value is String && value.isNotEmpty || value is int) {
      fields.add('${key.replaceAll('_', ' ')}: $value');
    }
  }
  if (row.containsKey('clinic_id') && row['clinic_id'] == null) fields.add('Shared record');
  if (row['is_active'] is bool) fields.add(row['is_active'] == true ? 'Active' : 'Inactive');
  return fields.isEmpty ? 'Verified server record' : fields.join(' · ');
}

/// Same semantic colors as UI08; panel heights are bounded independently.
/// A long inspector cannot displace the worklist or its paging controls.
class FacilitiesLayout extends StatelessWidget {
  const FacilitiesLayout({super.key, required this.title, required this.subtitle,
    required this.primaryTitle, required this.secondaryTitle, required this.primary,
    required this.secondary, this.toolbar = const [], this.footer});
  final String title, subtitle, primaryTitle, secondaryTitle;
  final List<Widget> primary, secondary, toolbar;
  final Widget? footer;

  Widget _heading(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      if (toolbar.isNotEmpty) ...[const SizedBox(height: 10), Wrap(spacing: 8, runSpacing: 8, children: toolbar)],
      const SizedBox(height: 14),
    ]);
  }

  Widget _panel(BuildContext context, String label, List<Widget> children,
      {required bool bounded, required Key panelKey, required Key scrollKey, Widget? footer}) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final contents = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final child in children) Padding(padding: const EdgeInsets.only(bottom: 8), child: child),
      ]),
    );
    return Material(
      key: panelKey,
      color: colors.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: workspacePanelAxis(bounded),
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Text(label, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
        Divider(height: 1, color: colors.outlineVariant),
        if (bounded) Flexible(fit: workspacePanelFit, child: SingleChildScrollView(key: scrollKey, primary: false, child: contents))
        else contents,
        if (footer != null) ...[
          Divider(height: 1, color: colors.outlineVariant),
          Padding(padding: const EdgeInsets.all(12), child: footer),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: applyPremiumWorkspaceTheme(Theme.of(context)),
    child: LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1000 && constraints.hasBoundedHeight && constraints.maxHeight >= 400;
      final first = _panel(context, primaryTitle, primary, bounded: wide,
        panelKey: const ValueKey('facilities-worklist-panel'),
        scrollKey: const ValueKey('facilities-worklist-scroll'), footer: footer);
      final second = _panel(context, secondaryTitle, secondary, bounded: wide,
        panelKey: const ValueKey('facilities-inspector-panel'),
        scrollKey: const ValueKey('facilities-inspector-scroll'));
      if (wide) {
        return Padding(padding: const EdgeInsets.all(18), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _heading(context),
            Expanded(child: Row(key: const ValueKey('facilities-wide-panes'),
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(flex: 5, child: workspaceContentPanel(first)), const SizedBox(width: 14),
                Expanded(flex: 3, child: workspaceContentPanel(second)),
              ])),
          ]));
      }
      return SingleChildScrollView(key: const ValueKey('facilities-compact-scroll'),
        padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_heading(context), first, const SizedBox(height: 12), second]));
    }),
  );
}

class FacilitiesRow extends StatelessWidget {
  const FacilitiesRow({super.key, required this.title, required this.subtitle,
    required this.reference, required this.onTap, this.selected = false});
  final String title, subtitle, reference;
  final VoidCallback? onTap;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7),
        side: BorderSide(color: selected ? colors.primary : colors.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.all(12),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4), Text(subtitle, style: theme.textTheme.bodySmall),
            const SizedBox(height: 3), Text(reference, style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
          ])),
          if (onTap != null) Icon(Icons.chevron_right, size: 18, color: colors.onSurfaceVariant),
        ]))),
    );
  }
}

class FacilitiesEmpty extends StatelessWidget {
  const FacilitiesEmpty(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
    child: Column(children: [Icon(Icons.fact_check_outlined, size: 28, color: Theme.of(context).colorScheme.onSurfaceVariant),
      const SizedBox(height: 10), Text(message, textAlign: TextAlign.center)]));
}
