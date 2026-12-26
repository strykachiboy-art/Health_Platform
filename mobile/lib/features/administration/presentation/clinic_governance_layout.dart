import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const clinicGovernanceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_CLINIC_GOVERNANCE_UI_STAGED');

enum GovernanceDesk { settings, branding, communication, integrations, storage, reports, lab }

extension GovernanceDeskPresentation on GovernanceDesk {
  String get label => switch (this) {
    GovernanceDesk.settings => 'Clinic settings',
    GovernanceDesk.branding => 'Document branding',
    GovernanceDesk.communication => 'Communication & booking',
    GovernanceDesk.integrations => 'Integrations',
    GovernanceDesk.storage => 'Storage intelligence',
    GovernanceDesk.reports => 'Reports & audit',
    GovernanceDesk.lab => 'Laboratory catalogue',
  };
  IconData get icon => switch (this) {
    GovernanceDesk.settings => Icons.tune_outlined,
    GovernanceDesk.branding => Icons.palette_outlined,
    GovernanceDesk.communication => Icons.forum_outlined,
    GovernanceDesk.integrations => Icons.hub_outlined,
    GovernanceDesk.storage => Icons.storage_outlined,
    GovernanceDesk.reports => Icons.assessment_outlined,
    GovernanceDesk.lab => Icons.science_outlined,
  };
  String get description => switch (this) {
    GovernanceDesk.settings => 'Registry, profile and settings lifecycle',
    GovernanceDesk.branding => 'Organization defaults and clinic overrides',
    GovernanceDesk.communication => 'Chat policy and in-person booking eligibility',
    GovernanceDesk.integrations => 'Verified metadata and enable / disable',
    GovernanceDesk.storage => 'Recorded measurements, coverage and pilot allocation',
    GovernanceDesk.reports => 'Authorized generation, history and audit review',
    GovernanceDesk.lab => 'Select a verified clinic test and review its exact price',
  };
  List<SaOperation> get operations => switch (this) {
    GovernanceDesk.settings => const [
      SaOperation.adminClinics, SaOperation.adminClinicDetail,
      SaOperation.adminClinicBranches, SaOperation.adminClinicProfile,
      SaOperation.adminSettingsInitialize, SaOperation.adminSettingsEnable,
      SaOperation.adminSettingsDisable,
    ],
    GovernanceDesk.integrations => const [
      SaOperation.adminIntegrations, SaOperation.adminIntegrationById,
      SaOperation.adminIntegrationDetail, SaOperation.adminIntegrationEnable,
      SaOperation.adminIntegrationDisable,
    ],
    GovernanceDesk.lab => const [SaOperation.adminLabCatalogPrice],
    _ => const [],
  };
}

class GovernancePanel extends StatelessWidget {
  const GovernancePanel({super.key, required this.title, required this.children, this.subtitle});
  final String title;
  final String? subtitle;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!clinicGovernanceStaged) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    }
    return Material(
      color: theme.colorScheme.surfaceContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: theme.colorScheme.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 12),
          ...children,
        ])),
    );
  }
}

/// Non-expanding columns; one scroll owner and no forced equal card heights.
/// Form groups remain readable with enlarged text or compact viewports.
class GovernanceColumns extends StatelessWidget {
  const GovernanceColumns({super.key, required this.primary, required this.secondary, this.breakpoint = 780});
  final List<Widget> primary, secondary;
  final double breakpoint;
  Widget _column(List<Widget> widgets) => Column(crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [for (final child in widgets) Padding(padding: const EdgeInsets.only(bottom: 12), child: child)]);
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    if (!clinicGovernanceStaged) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...primary, ...secondary]);
    }
    if (constraints.maxWidth < breakpoint || !constraints.hasBoundedWidth) {
      return _column([...primary, ...secondary]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(flex: 5, child: _column(primary)), const SizedBox(width: 14),
      Expanded(flex: 4, child: _column(secondary)),
    ]);
  });
}

class GovernanceAction extends StatelessWidget {
  const GovernanceAction({super.key, required this.title, required this.detail, required this.icon, required this.onTap});
  final String title, detail;
  final IconData icon;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: colors.outlineVariant)),
      clipBehavior: Clip.antiAlias, child: InkWell(onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(14), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: onTap == null ? colors.onSurfaceVariant : colors.primary),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 5), Text(detail, style: Theme.of(context).textTheme.bodySmall),
          ])),
          const SizedBox(width: 8), Icon(onTap == null ? Icons.lock_outline : Icons.arrow_forward, size: 18, color: colors.onSurfaceVariant),
        ]))));
  }
}
