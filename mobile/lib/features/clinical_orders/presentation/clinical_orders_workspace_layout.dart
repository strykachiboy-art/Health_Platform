import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Default-off presentation gate; grants no read, navigation or write authority.
const clinicalOrdersWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_CLINICAL_ORDERS_WORKSPACE_UI_STAGED');

Widget clinicalOrdersTheme(Widget child) => clinicalOrdersWorkspaceStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), child)
    : child;

/// Forms retain ordinary ListView semantics, with a sensible desktop measure.
EdgeInsets clinicalOrdersFormPadding(BuildContext context, {double legacy = 16}) {
  if (!clinicalOrdersWorkspaceStaged) {
    return EdgeInsets.all(legacy);
  }
  final width = MediaQuery.sizeOf(context).width;
  final horizontal = width > 1200 ? ((width - 1120) / 2).clamp(16.0, 400.0).toDouble() : 16.0;
  return EdgeInsets.fromLTRB(horizontal, 20, horizontal, 24);
}

class ClinicalOrderPanel extends StatelessWidget {
  const ClinicalOrderPanel({super.key, required this.children, this.title, this.padding = const EdgeInsets.all(16), this.expand = false});
  final List<Widget> children;
  final String? title;
  final EdgeInsets padding;
  final bool expand;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: workspaceTone(context, PremiumWorkspacePalette.panel),
      border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
      borderRadius: BorderRadius.circular(8),
    ),
    padding: padding,
    // Ink from ListTile and CheckboxListTile must paint above the panel's
    // colored decoration, not on a Material hidden behind that decoration.
    // Transparency preserves the existing panel color, border, and measure.
    child: Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          if (title != null) ...[
            Text(title!, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
          ],
          ...children,
        ],
      ),
    ),
  );
}

/// The legacy flag-off path uses the very same controls in their original order.
List<Widget> clinicalOrderSection(String title, List<Widget> children) =>
    clinicalOrdersWorkspaceStaged
        ? [ClinicalOrderPanel(title: title, children: children), const SizedBox(height: 12)]
        : children;

/// A desktop pair becomes a single-column form on compact screens. The
/// original fields and their controllers are retained, including flag-off.
List<Widget> clinicalOrderPair(Widget first, Widget second) =>
    clinicalOrdersWorkspaceStaged
        ? [
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: LayoutBuilder(builder: (context, constraints) {
                final width = constraints.maxWidth;
                final fieldWidth = width >= 620 ? (width - 12) / 2 : width;
                return Wrap(spacing: 12, runSpacing: 10, children: [
                  SizedBox(width: fieldWidth, child: first),
                  SizedBox(width: fieldWidth, child: second),
                ]);
              }),
            ),
          ]
        : [first, second];

class ClinicalOrderTag extends StatelessWidget {
  const ClinicalOrderTag(this.label, {super.key, this.emphasis = false});
  final String label;
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    final normalized = label.toLowerCase().replaceAll(' ', '_');
    final color = switch (normalized) {
      'stat' => workspaceTone(context, const Color(0xFFF3A5A5)),
      'urgent' || 'on_hold' || 'pending' => workspaceTone(context, const Color(0xFFE5C17C)),
      'active' || 'in_progress' => workspaceTone(context, PremiumWorkspacePalette.mintInk),
      _ => emphasis ? workspaceTone(context, PremiumWorkspacePalette.ink) : workspaceTone(context, PremiumWorkspacePalette.secondaryInk),
    };
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: workspaceTone(context, PremiumWorkspacePalette.rail),
          border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w500)),
        ),
      ),
    );
  }
}

class ClinicalOrderField extends StatelessWidget {
  const ClinicalOrderField(this.label, this.value, {super.key});
  final String label;
  final String? value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 12, color: workspaceTone(context, PremiumWorkspacePalette.muted))),
      const SizedBox(height: 3),
      Text(value?.isNotEmpty == true ? value! : 'Not supplied'),
    ]),
  );
}
