import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const superAdminWorkspaceStaged =
    premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_SUPER_ADMIN_WORKSPACE_UI_STAGED');

/// Visual-only building blocks. No read, mutation, role or session grants.
class PlatformPanel extends StatelessWidget {
  const PlatformPanel({super.key, required this.title, required this.children,
    this.action});
  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
            ?action,
          ]),
          const SizedBox(height: 14),
          for (final child in children)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: child),
        ]),
      ),
    );
  }
}

class PlatformHeading extends StatelessWidget {
  const PlatformHeading({super.key, required this.title, required this.subtitle});
  final String title;
  final String subtitle;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 6),
      Text(subtitle, style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant)),
    ],
  );
}

/// Bounded page layout; narrow screens have one reading order, never a
/// fixed-width navigation rail. Both columns retain their own content height.
class PlatformDesk extends StatelessWidget {
  const PlatformDesk({super.key, required this.title, required this.subtitle,
    required this.primaryTitle, required this.secondaryTitle,
    required this.primary, required this.secondary, this.toolbar = const [],
    this.footer, this.primaryWeight = 3, this.secondaryWeight = 2});
  final String title, subtitle, primaryTitle, secondaryTitle;
  final List<Widget> primary, secondary, toolbar;
  final Widget? footer;
  final int primaryWeight, secondaryWeight;
  @override
  Widget build(BuildContext context) => Theme(
    data: applyPremiumWorkspaceTheme(Theme.of(context)),
    child: LayoutBuilder(builder: (context, box) {
      final left = PlatformPanel(title: primaryTitle, children: primary);
      final right = PlatformPanel(title: secondaryTitle, children: secondary);
      return ListView(
        key: const ValueKey('ui19-platform-desk-scroll'),
        padding: EdgeInsets.all(box.maxWidth < 600 ? 12 : 24),
        children: [
          PlatformHeading(title: title, subtitle: subtitle),
          if (toolbar.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: toolbar),
          ],
          const SizedBox(height: 20),
          if (box.maxWidth >= 1000)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: primaryWeight, child: left),
              const SizedBox(width: 16),
              Expanded(flex: secondaryWeight, child: right),
            ])
          else ...[left, const SizedBox(height: 16), right],
          if (footer != null) ...[const SizedBox(height: 16), footer!],
        ],
      );
    }),
  );
}

class PlatformEmpty extends StatelessWidget {
  const PlatformEmpty(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(children: [
      Icon(Icons.inbox_outlined, size: 32,
        color: Theme.of(context).colorScheme.onSurfaceVariant),
      const SizedBox(height: 12),
      Text(message, textAlign: TextAlign.center),
    ]),
  );
}

class PlatformRecordTile extends StatelessWidget {
  const PlatformRecordTile({super.key, required this.title,
    required this.subtitle, this.icon = Icons.description_outlined,
    this.selected = false, this.onTap});
  final String title, subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: selected ? colors.primaryContainer : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: selected ? colors.primary : colors.outlineVariant),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        leading: Icon(icon, color: colors.onSurfaceVariant),
        title: Text(title, style: Theme.of(context).textTheme.titleSmall),
        subtitle: Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
        trailing: onTap == null ? null : const Icon(Icons.chevron_right),
        onTap: onTap,
        selected: selected,
      ),
    );
  }
}

/// Local presentation paging only, for an already returned server collection.
/// It never fabricates a total, fetches more records or changes server filters.
class PlatformLoadedPage extends StatefulWidget {
  const PlatformLoadedPage({super.key, required this.rows, this.onPageChanged, this.enabled = true});
  final List<Widget> rows;
  final VoidCallback? onPageChanged;
  final bool enabled;
  @override
  State<PlatformLoadedPage> createState() => _PlatformLoadedPageState();
}
class _PlatformLoadedPageState extends State<PlatformLoadedPage> {
  static const _size = 8;
  int _page = 0;
  @override
  Widget build(BuildContext context) {
    final pages = (widget.rows.length + _size - 1) ~/ _size;
    final page = pages == 0 ? 0 : _page.clamp(0, pages - 1).toInt();
    if (pages == 0) return const PlatformEmpty('No records returned.');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final row in widget.rows.skip(page * _size).take(_size))
        Padding(padding: const EdgeInsets.only(bottom: 6), child: row),
      if (pages > 1)
        Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              key: const ValueKey('ui19-loaded-previous'),
              onPressed: !widget.enabled || page == 0 ? null : () {
                setState(() => _page = page - 1);
                widget.onPageChanged?.call();
              }, child: const Text('Previous')),
            Text('Loaded page ${page + 1} of $pages'),
            OutlinedButton(
              key: const ValueKey('ui19-loaded-next'),
              onPressed: !widget.enabled || page + 1 >= pages ? null : () {
                setState(() => _page = page + 1);
                widget.onPageChanged?.call();
              }, child: const Text('Next')),
          ]),
    ]);
  }
}
