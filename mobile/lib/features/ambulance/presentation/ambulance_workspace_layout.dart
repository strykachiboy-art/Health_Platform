import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const ambulanceWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_AMBULANCE_WORKSPACE_UI_STAGED');

String ambulanceWorkspaceLabel(String value) =>
    value.replaceAll('_', ' ');

bool ambulancePageMatches(String query, Iterable<String> fields) {
  final term = query.trim().toLowerCase();
  return term.isEmpty || fields.any((v) => v.toLowerCase().contains(term));
}

class AmbulancePanel extends StatelessWidget {
  const AmbulancePanel({super.key, required this.title, required this.children,
    this.subtitle});
  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final description = subtitle;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: theme.textTheme.titleMedium),
          if (description != null) ...[
            const SizedBox(height: 4),
            Text(description, style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 14),
          for (final child in children)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: child),
        ]),
      ),
    );
  }
}

class AmbulanceDesk extends StatelessWidget {
  const AmbulanceDesk({super.key, required this.title, required this.subtitle,
    required this.primary, this.secondary, this.toolbar = const []});
  final String title, subtitle;
  final Widget primary;
  final Widget? secondary;
  final List<Widget> toolbar;

  @override
  Widget build(BuildContext context) => Theme(
    data: workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context))),
    child: LayoutBuilder(builder: (context, bounds) {
      final theme = Theme.of(context);
      final side = secondary;
      final wide = bounds.maxWidth >= 1000;
      return SingleChildScrollView(
        key: const ValueKey('ui20-desk-scroll'),
        padding: EdgeInsets.all(bounds.maxWidth < 600 ? 12 : 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant)),
          if (toolbar.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: toolbar),
          ],
          const SizedBox(height: 18),
          if (side == null)
            primary
          else if (wide)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: primary),
              const SizedBox(width: 16),
              Expanded(flex: 2, child: side),
            ])
          else ...[primary, const SizedBox(height: 16), side],
        ]),
      );
    }),
  );
}

class AmbulancePageNavigation extends StatelessWidget {
  const AmbulancePageNavigation({super.key, required this.page,
    required this.total, required this.shown, required this.hasPrevious,
    required this.hasNext, this.onPrevious, this.onNext, this.pages, this.totalLabel = 'server records'});
  final int page, total, shown;
  final int? pages;
  final String totalLabel;
  final bool hasPrevious, hasNext;
  final VoidCallback? onPrevious, onNext;

  @override
  Widget build(BuildContext context) {
    final last = pages;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Page $page${last == null || last == 0 ? '' : ' of $last'}'),
        Text('$shown shown · $total $totalLabel',
          style: Theme.of(context).textTheme.bodySmall),
        OutlinedButton.icon(
          key: const ValueKey('ui20-page-previous'),
          onPressed: hasPrevious ? onPrevious : null,
          icon: const Icon(Icons.chevron_left, size: 18),
          label: const Text('Previous')),
        OutlinedButton.icon(
          key: const ValueKey('ui20-page-next'),
          onPressed: hasNext ? onNext : null,
          icon: const Icon(Icons.chevron_right, size: 18),
          label: const Text('Next')),
      ],
    );
  }
}

class AmbulanceRecordTile extends StatelessWidget {
  const AmbulanceRecordTile({super.key, required this.title, required this.subtitle,
    required this.status, required this.icon, this.selected = false, this.onTap});
  final String title, subtitle, status;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final urgent = const {'out_of_service', 'cancelled'}.contains(status);
    final positive = const {'available', 'completed'}.contains(status);
    final tone = urgent ? colors.error : positive ? colors.primary : colors.onSurfaceVariant;
    return Material(
      color: selected ? colors.primaryContainer : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: selected ? colors.primary : colors.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 20, color: colors.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: theme.textTheme.titleSmall),
              const SizedBox(height: 3),
              Text(subtitle, style: theme.textTheme.bodySmall),
              const SizedBox(height: 5),
              Text(ambulanceWorkspaceLabel(status),
                style: theme.textTheme.labelMedium?.copyWith(color: tone)),
            ])),
            if (onTap != null) const Icon(Icons.chevron_right, size: 20),
          ]),
        ),
      ),
    );
  }
}

class AmbulanceFormBody extends StatelessWidget {
  const AmbulanceFormBody({super.key, required this.title, required this.subtitle,
    required this.form, required this.review, this.toolbar = const []});
  final String title, subtitle;
  final List<Widget> form, review, toolbar;
  @override
  Widget build(BuildContext context) => AmbulanceDesk(
    title: title, subtitle: subtitle, toolbar: toolbar,
    primary: AmbulancePanel(title: 'Operation details', children: form),
    secondary: AmbulancePanel(title: 'Review and confirmation', children: review),
  );
}
