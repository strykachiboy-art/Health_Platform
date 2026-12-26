import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation only; the existing screens own all reads and clinical actions.
const medicationReconciliationWorkspaceStaged =
    premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_MEDICATION_RECONCILIATION_UI_STAGED');

Widget reconciliationTheme(Widget child) => medicationReconciliationWorkspaceStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), child)
    : child;

class ReconciliationPanel extends StatelessWidget {
  const ReconciliationPanel({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: workspaceTone(context, PremiumWorkspacePalette.panel),
      border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
      borderRadius: BorderRadius.circular(PremiumWorkspacePalette.cardRadius),
    ),
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );
}

class ReconciliationBadge extends StatelessWidget {
  const ReconciliationBadge(this.label, {super.key, this.unresolved = false, this.accent = false});

  final String label;
  final bool unresolved;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final color = unresolved
        ? workspaceTone(context, const Color(0xFFE5C17C))
        : accent ? workspaceTone(context, PremiumWorkspacePalette.mintInk) : workspaceTone(context, PremiumWorkspacePalette.secondaryInk);
    return Align(
      alignment: Alignment.centerLeft,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: workspaceTone(context, PremiumWorkspacePalette.elevated),
          border: Border.all(color: unresolved ? color : workspaceTone(context, PremiumWorkspacePalette.border)),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 8),
          child: Text(label, style: TextStyle(color: color, fontSize: 12)),
        ),
      ),
    );
  }
}

/// Panels follow content height; no artificially stretched vertical borders.
/// Medium layouts give the medication column precedence over record metadata.
class ReconciliationReviewLayout extends StatelessWidget {
  const ReconciliationReviewLayout({
    super.key,
    required this.scope,
    required this.records,
    required this.decisions,
    this.details,
  });

  final Widget scope;
  final Widget records;
  final Widget decisions;
  final Widget? details;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1260;
      final medium = constraints.maxWidth >= 820;
      final detail = details;
      return SingleChildScrollView(
        key: const ValueKey('p23g-s02-workspace'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(medium ? 20 : 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                scope,
                const SizedBox(height: 16),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 264, child: records),
                      const SizedBox(width: 16),
                      Expanded(child: decisions),
                      if (detail != null) ...[
                        const SizedBox(width: 16),
                        SizedBox(width: 276, child: detail),
                      ],
                    ],
                  )
                else if (medium)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 252, child: records),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            decisions,
                            if (detail != null) ...[
                              const SizedBox(height: 16),
                              detail,
                            ],
                          ],
                        ),
                      ),
                    ],
                  )
                else ...[
                  records,
                  const SizedBox(height: 12),
                  decisions,
                  if (detail != null) ...[
                    const SizedBox(height: 12),
                    detail,
                  ],
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// The editor and confirmation retain their existing fields and controls;
/// cap only the width of the original form when the workspace is staged.
EdgeInsets reconciliationFormPadding(BuildContext context) {
  if (!medicationReconciliationWorkspaceStaged) {
    return const EdgeInsets.all(16);
  }
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 1040 ? (width - 1000) / 2 : 16.0;
  return EdgeInsets.fromLTRB(side, 20, side, 24);
}
