import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';

/// Presentation only. Finance permissions, server values and write guards
/// remain owned by the existing scoped adapters.
const financeWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_ACCOUNTING_WORKSPACE_UI_STAGED');

Widget financeTheme(Widget child) => financeWorkspaceStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), child)
    : child;

EdgeInsets financePadding(BuildContext context) {
  if (!financeWorkspaceStaged) return const EdgeInsets.all(16);
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 1100 ? ((width - 1080) / 2).clamp(20.0, 260.0).toDouble() : 16.0;
  return EdgeInsets.fromLTRB(side, 16, side, 24);
}

List<Widget> financeSection(String title, List<Widget> children, {String? subtitle, IconData? icon}) =>
    financeWorkspaceStaged ? [
      SpecialtyPanel(child: Material(type: MaterialType.transparency, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SpecialtyHeading(title, subtitle: subtitle, icon: icon),
        const SizedBox(height: 16),
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          children[i],
        ],
      ]))),
      const SizedBox(height: 12),
    ] : children;

/// Only server-verified page bounds are used. Distant pages are represented
/// by an ellipsis; no unbounded collection or invented final page.
class FinancePagination extends StatelessWidget {
  const FinancePagination({super.key, required this.page, required this.pages,
    required this.enabled, required this.onPage});
  final int page;
  final int pages;
  final bool enabled;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    if (pages <= 1) return const SizedBox.shrink();
    final visible = <int>{1, pages, page,
      if (page > 1) page - 1, if (page < pages) page + 1}.toList()..sort();
    return Wrap(spacing: 5, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      IconButton(tooltip: 'Previous page', key: const ValueKey('finance-page-previous'),
        onPressed: enabled && page > 1 ? () => onPage(page - 1) : null,
        icon: const Icon(Icons.chevron_left)),
      for (var i = 0; i < visible.length; i++) ...[
        if (i > 0 && visible[i] - visible[i - 1] > 1) const Text('…'),
        OutlinedButton(
          key: ValueKey('finance-page-${visible[i]}'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            backgroundColor: visible[i] == page ? workspaceTone(context, PremiumWorkspacePalette.selection) : null,
            foregroundColor: visible[i] == page ? workspaceTone(context, PremiumWorkspacePalette.mintInk) : null,
            disabledBackgroundColor: visible[i] == page ? workspaceTone(context, PremiumWorkspacePalette.selection) : null,
            disabledForegroundColor: visible[i] == page ? workspaceTone(context, PremiumWorkspacePalette.mintInk) : null),
          onPressed: enabled && visible[i] != page ? () => onPage(visible[i]) : null,
          child: Text('${visible[i]}')),
      ],
      IconButton(tooltip: 'Next page', key: const ValueKey('finance-page-next'),
        onPressed: enabled && page < pages ? () => onPage(page + 1) : null,
        icon: const Icon(Icons.chevron_right)),
    ]);
  }
}

List<Widget> financeFields(List<Widget> children) => financeWorkspaceStaged
    ? [SpecialtyGrid(breakpoint: 560, children: children)]
    : children;

class FinanceStatus extends StatelessWidget {
  const FinanceStatus(this.label, {super.key});
  final String label;
  @override
  Widget build(BuildContext context) {
    final ink = switch (label.toLowerCase()) {
      'overdue' => workspaceTone(context, const Color(0xFFE5C17C)),
      'partially paid' => workspaceTone(context, PremiumWorkspacePalette.mintInk),
      _ => workspaceTone(context, PremiumWorkspacePalette.secondaryInk),
    };
    return Align(alignment: Alignment.centerLeft, widthFactor: 1, heightFactor: 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(color: workspaceTone(context, PremiumWorkspacePalette.rail),
          border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)), borderRadius: BorderRadius.circular(5)),
        child: Text(label, style: TextStyle(color: ink, fontSize: 12)),
      ));
  }
}
