import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// A presentation-only gate. Existing transport and action contracts are the
/// only authorities; no clinical or session decision depends on this flag.
const specialtyWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_SURGERY_BLOOD_BANK_WORKSPACE_UI_STAGED');

Widget specialtyTheme(Widget child) => specialtyWorkspaceStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), child)
    : child;

String specialtyLabel(String value) => value.replaceAll('_', ' ');

EdgeInsets specialtyFormPadding(BuildContext context, {double legacy = 16}) {
  if (!specialtyWorkspaceStaged) return EdgeInsets.all(legacy);
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 1200 ? ((width - 1160) / 2).clamp(16.0, 280.0).toDouble() : 16.0;
  return EdgeInsets.fromLTRB(side, 16, side, 24);
}

class SpecialtyPanel extends StatelessWidget {
  const SpecialtyPanel({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: workspaceTone(context, PremiumWorkspacePalette.panel),
      border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
      borderRadius: BorderRadius.circular(8),
    ),
    padding: padding,
    child: child,
  );
}

class SpecialtyHeading extends StatelessWidget {
  const SpecialtyHeading(this.title, {super.key, this.subtitle, this.icon});
  final String title;
  final String? subtitle;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 20, color: workspaceTone(context, PremiumWorkspacePalette.mintInk)),
        const SizedBox(width: 10),
      ],
      Expanded(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted), fontSize: 13)),
          ],
        ],
      )),
    ],
  );
}

class SpecialtyTag extends StatelessWidget {
  const SpecialtyTag(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    final state = label.toLowerCase().replaceAll(' ', '_');
    final ink = switch (state) {
      'on_hold' || 'pending' || 'urgent' || 'quarantined' || 'returned_quarantine' || 'emergency_release' => workspaceTone(context, const Color(0xFFE5C17C)),
      'stat' || 'recalled' || 'stopped_reaction' || 'cancelled' => workspaceTone(context, const Color(0xFFF3A5A5)),
      'available' || 'active' || 'compatible' || 'dual_signed' || 'verified' => workspaceTone(context, PremiumWorkspacePalette.mintInk),
      _ => workspaceTone(context, PremiumWorkspacePalette.secondaryInk),
    };
    return Align(
      alignment: Alignment.centerLeft, widthFactor: 1, heightFactor: 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: workspaceTone(context, PremiumWorkspacePalette.rail),
          border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(specialtyLabel(label), style: TextStyle(fontSize: 12, color: ink)),
      ),
    );
  }
}

class SpecialtyField extends StatelessWidget {
  const SpecialtyField(this.label, this.value, {super.key, this.status = false});
  final String label;
  final String value;
  final bool status;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: workspaceTone(context, PremiumWorkspacePalette.muted))),
        const SizedBox(height: 4),
        if (status) SpecialtyTag(value) else Text(value, style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.ink))),
      ],
    ),
  );
}

/// Uses a single column when constrained; fields never receive a negative width.
class SpecialtyGrid extends StatelessWidget {
  const SpecialtyGrid({super.key, required this.children, this.breakpoint = 540, this.columns = 2});
  final List<Widget> children;
  final double breakpoint;
  final int columns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final count = constraints.maxWidth >= breakpoint ? columns : 1;
    final width = (constraints.maxWidth - (count - 1) * 12) / count;
    return Wrap(spacing: 12, runSpacing: 8, children: [
      for (final child in children) SizedBox(width: width, child: child),
    ]);
  });
}

List<Widget> specialtySection(String title, List<Widget> children, {String? subtitle, IconData? icon}) =>
    specialtyWorkspaceStaged
    ? [
        SpecialtyPanel(child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SpecialtyHeading(title, subtitle: subtitle, icon: icon),
            const SizedBox(height: 12),
            ...children,
          ],
        )),
        const SizedBox(height: 12),
      ]
    : children;

class SpecialtyEmpty extends StatelessWidget {
  const SpecialtyEmpty(this.title, this.message, {super.key, this.icon = Icons.list_alt_outlined});
  final String title, message;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 30, color: workspaceTone(context, PremiumWorkspacePalette.muted)),
          const SizedBox(height: 10),
          Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(message, textAlign: TextAlign.center, style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
        ],
      ),
    ),
  );
}
