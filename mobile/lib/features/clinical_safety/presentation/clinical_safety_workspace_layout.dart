import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/clinical_safety/data/models/clinical_alert.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation-only gate. It does not grant clinical access.
const clinicalSafetyWorkspaceStaged =
    premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_CLINICAL_SAFETY_UI_STAGED');

Widget clinicalSafetyTheme(Widget child) => clinicalSafetyWorkspaceStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), child)
    : child;

EdgeInsets clinicalSafetyFormPadding(BuildContext context) {
  if (!clinicalSafetyWorkspaceStaged) {
    return const EdgeInsets.all(16);
  }
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 1240 ? (width - 1200) / 2 : 16.0;
  return EdgeInsets.fromLTRB(side, 20, side, 24);
}

Color clinicalSeverityColor(ClinicalAlertSeverity severity) => switch (severity) {
  ClinicalAlertSeverity.critical => const Color(0xFFF3A5A5),
  ClinicalAlertSeverity.high => const Color(0xFFE9B08A),
  ClinicalAlertSeverity.moderate => const Color(0xFFE5C17C),
  ClinicalAlertSeverity.low || ClinicalAlertSeverity.info =>
    PremiumWorkspacePalette.secondaryInk,
};

class SafetyPanel extends StatelessWidget {
  const SafetyPanel({
    super.key, required this.title, required this.children,
  });
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: workspaceTone(context, PremiumWorkspacePalette.panel),
      border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
      borderRadius: BorderRadius.circular(8),
    ),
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

class SafetyTag extends StatelessWidget {
  const SafetyTag(this.label, {super.key, this.color});
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: workspaceTone(context, PremiumWorkspacePalette.rail),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: Text(label, style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: color == null ? workspaceTone(context, PremiumWorkspacePalette.secondaryInk) : workspaceTone(context, color!),
      )),
    ),
  );
}

class SafetyNotice extends StatelessWidget {
  const SafetyNotice({super.key, required this.text, this.critical = false});
  final String text;
  final bool critical;

  @override
  Widget build(BuildContext context) {
    final color = critical ? workspaceTone(context, const Color(0xFFF3A5A5)) : workspaceTone(context, const Color(0xFFE5C17C));
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: critical ? workspaceTone(context, const Color(0xFF35272B)) : workspaceTone(context, const Color(0xFF302B24)),
        border: Border.all(color: color.withAlpha(110)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(critical ? Icons.shield_outlined : Icons.info_outline,
              color: color, size: 19),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: TextStyle(color: color))),
        ],
      ),
    );
  }
}

/// Content-led three-column composition: one wide worklist/inspector shell,
/// with the inspector's evidence and review controls laid out separately.
/// All children keep their normal scroll and session lifetimes.
class SafetyWorkspaceSplit extends StatelessWidget {
  const SafetyWorkspaceSplit({super.key, required this.inbox, required this.detail});
  final Widget inbox;
  final Widget detail;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: constraints.maxWidth >= 1400 ? 370 : 325, child: inbox),
          const SizedBox(width: 16),
          Expanded(child: detail),
        ],
      ),
    ),
  );
}
