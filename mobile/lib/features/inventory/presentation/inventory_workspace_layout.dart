import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';

/// Presentation-only gate; existing role and transport gates remain authoritative.
const inventoryWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_INVENTORY_WORKSPACE_UI_STAGED');

String inventoryLabel(String value) {
  final label = value.replaceAll('_', ' ');
  return label.isEmpty ? label : label[0].toUpperCase() + label.substring(1);
}

class InventoryStatus extends StatelessWidget {
  const InventoryStatus(this.value, {super.key});
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = switch (value) {
      'rejected' || 'written_off' || 'expired' || 'damaged' => colors.error,
      'requested' || 'quarantined' => workspaceTone(context, const Color(0xFFD7B47C)),
      'approved' || 'part_received' || 'received' || 'released' ||
      'active' || 'reconciled' => colors.primary,
      _ => colors.onSurfaceVariant,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .08),
        border: Border.all(color: color.withValues(alpha: .4)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(inventoryLabel(value),
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      ),
    );
  }
}

class InventoryPanel extends StatelessWidget {
  const InventoryPanel({super.key, required this.children, this.title});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface, border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(title!, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
          ],
          ...children,
        ],
      ),
    );
  }
}

class InventoryFact extends StatelessWidget {
  const InventoryFact(this.label, this.value, {super.key});
  final String label, value;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 142,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: 4),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]),
  );
}

class InventoryEmpty extends StatelessWidget {
  const InventoryEmpty(this.message, {super.key, this.icon = Icons.inventory_2_outlined});
  final String message;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 30, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(message, textAlign: TextAlign.center),
      ]),
    ),
  );
}

class InventoryPager extends StatelessWidget {
  const InventoryPager({super.key, required this.page, required this.caption,
    this.previous, this.next});
  final int page;
  final String caption;
  final VoidCallback? previous, next;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Wrap(
      spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(caption, style: Theme.of(context).textTheme.bodySmall),
        IconButton(tooltip: 'Previous page', onPressed: previous,
          icon: const Icon(Icons.chevron_left)),
        Text('Page $page'),
        IconButton(tooltip: 'Next page', onPressed: next,
          icon: const Icon(Icons.chevron_right)),
      ],
    ),
  );
}

/// Bounded, independently scrollable worklist and detail; small screens use an
/// explicit back affordance instead of squeezing desktop columns.
class InventorySplit extends StatelessWidget {
  const InventorySplit({super.key, required this.worklist, required this.detail,
    required this.hasDetail, this.onBack, this.toolbar, this.footer});
  final Widget worklist, detail;
  final bool hasDetail;
  final VoidCallback? onBack;
  final Widget? toolbar, footer;

  Widget _panel(BuildContext context, Widget child) => Material(
    color: Theme.of(context).colorScheme.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  Widget _body(Widget child) => finalWorkspacePolishStaged && child is InventoryEmpty
      ? SingleChildScrollView(primary: false, child: child)
      : child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final wide = constraints.maxWidth >= 980;
    final list = workspaceContentPanel(_panel(context, Column(
      mainAxisSize: workspacePanelAxis(true),
      children: [
      ?toolbar,
      Flexible(fit: workspacePanelFit, child: _body(worklist)),
      if (footer != null) ...[const Divider(height: 1), footer!],
    ])));
    final selected = workspaceContentPanel(_panel(context, Column(
      mainAxisSize: workspacePanelAxis(true),
      children: [
      if (!wide && hasDetail)
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(
          onPressed: onBack, icon: const Icon(Icons.arrow_back),
          label: const Text('Back to worklist'))),
      Flexible(fit: workspacePanelFit, child: _body(detail)),
    ])));
    if (!wide) return hasDetail ? selected : list;
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(flex: 57, child: list),
      const SizedBox(width: 14),
      Expanded(flex: 43, child: selected),
    ]);
  });
}
