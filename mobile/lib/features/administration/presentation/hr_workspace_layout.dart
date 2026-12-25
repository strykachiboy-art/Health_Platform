import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation only. The existing source/route/role gates remain authoritative.
const hrWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_HR_WORKSPACE_UI_STAGED');

/// Uses semantic colors so a future light palette need not change this layout.
class HrWorkspaceLayout extends StatelessWidget {
  const HrWorkspaceLayout({
    super.key,
    required this.title,
    required this.subtitle,
    required this.primaryTitle,
    required this.primary,
    required this.secondaryTitle,
    required this.secondary,
    this.toolbar = const [],
    this.worklistFirst = true,
  });

  final String title, subtitle, primaryTitle, secondaryTitle;
  final List<Widget> primary, secondary, toolbar;
  final bool worklistFirst;

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w600,
          )),
          const SizedBox(height: 4),
          Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          )),
          if (toolbar.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: toolbar),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: applyPremiumWorkspaceTheme(Theme.of(context)),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000 &&
            constraints.hasBoundedHeight && constraints.maxHeight >= 480;
        final first = HrPanel(title: primaryTitle, children: primary);
        final second = HrPanel(title: secondaryTitle, children: secondary);
        // Independent scrolling prevents an expanded inspector from making the
        // worklist or its pagination disappear below a long detail panel.
        if (wide) {
          return Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context),
                Expanded(
                  child: Row(
                    key: const ValueKey('hr-wide-panes'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: worklistFirst ? 5 : 3,
                        child: SingleChildScrollView(
                          key: const ValueKey('hr-primary-scroll'),
                          primary: false, child: first,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(flex: worklistFirst ? 3 : 5,
                        child: SingleChildScrollView(
                          key: const ValueKey('hr-secondary-scroll'),
                          primary: false, child: second,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return SingleChildScrollView(
          key: const ValueKey('hr-compact-scroll'),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [_header(context), first, const SizedBox(height: 12), second],
          ),
        );
      },
    ),
  );
}

class HrPanel extends StatelessWidget {
  const HrPanel({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            )),
            const SizedBox(height: 10),
            Divider(color: colors.outlineVariant, height: 1),
            const SizedBox(height: 12),
            for (final child in children)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: child),
          ],
        ),
      ),
    );
  }
}

/// A worklist row stays selectable only through its supplied, guarded callback.
class HrRecordTile extends StatelessWidget {
  const HrRecordTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.selected = false,
    this.icon = Icons.badge_outlined,
  });

  final String title, subtitle;
  final VoidCallback? onTap;
  final bool selected;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: selected ? colors.primaryContainer : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: selected ? colors.primary : colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        enabled: onTap != null,
        selected: selected,
        leading: Icon(icon, color: colors.onSurfaceVariant),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right, size: 18),
        onTap: onTap,
      ),
    );
  }
}

class HrEmpty extends StatelessWidget {
  const HrEmpty(this.message, {super.key, this.icon = Icons.fact_check_outlined});
  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 8),
      child: Column(
        children: [
          Icon(icon, size: 30, color: color),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center, style: TextStyle(color: color)),
        ],
      ),
    );
  }
}

class HrPageControls extends StatelessWidget {
  const HrPageControls({
    super.key, required this.page, required this.onPrevious, required this.onNext,
    this.previousKey, this.nextKey,
  });
  final int page;
  final VoidCallback? onPrevious, onNext;
  final Key? previousKey, nextKey;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8, runSpacing: 8, alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      OutlinedButton(
        key: previousKey,
        onPressed: onPrevious, child: const Text('Previous'),
      ),
      Text('Page $page'),
      OutlinedButton(
        key: nextKey, onPressed: onNext, child: const Text('Next'),
      ),
    ],
  );
}
