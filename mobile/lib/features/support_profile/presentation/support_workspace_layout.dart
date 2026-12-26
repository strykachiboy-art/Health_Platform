import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const supportWorkspaceUiStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_SUPPORT_WORKSPACE_UI_STAGED');

/// The same theme and panel vocabulary used in the staged platform workspace.
/// This layout is presentation-only and never reads or writes records.
class SupportDesk extends StatelessWidget {
  const SupportDesk({
    super.key,
    required this.title,
    required this.scope,
    required this.children,
    this.navigation,
  });
  final String title;
  final String scope;
  final List<Widget> children;
  final Widget? navigation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, bounds) {
      final compact = bounds.maxWidth < 600;
      return ListView(
        key: const ValueKey('ui23-workspace-scroll'),
        padding: EdgeInsets.fromLTRB(compact ? 12 : 24, 16,
            compact ? 12 : 24, 24),
        children: [
          if (navigation != null) ...[
            navigation!,
            const SizedBox(height: 12),
          ],
          Text(title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(scope, style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          )),
          const SizedBox(height: 16),
          ...children,
        ],
      );
    });
  }
}

/// Columns are deliberately top-aligned and independently content-sized.
/// Only the surrounding desk scrolls. Narrow viewports use one reading order.
class SupportSplit extends StatelessWidget {
  const SupportSplit({super.key, required this.left, required this.right,
    this.leftWeight = 1, this.rightWeight = 1});
  final Widget left, right;
  final int leftWeight, rightWeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => bounds.maxWidth >= 920
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: leftWeight, child: left),
            const SizedBox(width: 16),
            Expanded(flex: rightWeight, child: right),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            left, const SizedBox(height: 12), right,
          ]),
  );
}

class SupportFacts extends StatelessWidget {
  const SupportFacts(this.values, {super.key});
  final Map<String, Object?> values;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, limits) {
      final width = limits.maxWidth >= 420
          ? (limits.maxWidth - 16) / 2
          : limits.maxWidth;
      return Wrap(spacing: 16, runSpacing: 12, children: [
        for (final entry in values.entries)
          SizedBox(width: width, child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.key, style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              )),
              const SizedBox(height: 4),
              Text(entry.value?.toString() ?? 'Not supplied',
                style: theme.textTheme.bodyMedium),
              const SizedBox(height: 6),
              const Divider(height: 1),
            ],
          )),
      ]);
    });
  }
}

class SupportNotice extends StatelessWidget {
  const SupportNotice(this.text, {super.key, this.warning = false});
  final String text;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: warning ? colors.errorContainer : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: warning ? colors.error : colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(warning ? Icons.warning_amber : Icons.info_outline, size: 18,
            color: warning ? colors.onErrorContainer : colors.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(
            color: warning ? colors.onErrorContainer : colors.onSurface,
          ))),
        ]),
      ),
    );
  }
}

class SupportDeviceRow extends StatelessWidget {
  const SupportDeviceRow({super.key, required this.name, required this.platform,
    required this.lastSeen, required this.active, this.onDeactivate});
  final String name, platform, lastSeen;
  final bool active;
  final VoidCallback? onDeactivate;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final details = Column(crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Text('$platform · Last seen $lastSeen',
          style: Theme.of(context).textTheme.bodySmall),
      ]);
    final actions = Wrap(spacing: 8, runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center, children: [
        DecoratedBox(decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(5),
          color: active ? colors.primaryContainer : colors.surfaceContainerHigh,
        ), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Text(active ? 'Active' : 'Inactive', style: TextStyle(
            color: active ? colors.onPrimaryContainer : colors.onSurfaceVariant,
          )))),
        if (active) OutlinedButton(onPressed: onDeactivate,
          child: const Text('Deactivate')),
      ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, bounds) => bounds.maxWidth >= 440
        ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(child: details), const SizedBox(width: 12), actions,
        ])
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          details, const SizedBox(height: 8), actions,
        ])),
      const Padding(padding: EdgeInsets.only(top: 8), child: Divider(height: 1)),
    ]);
  }
}

Widget supportPanel(String title, List<Widget> children, {Widget? action}) =>
    PlatformPanel(title: title, action: action, children: children);

class SupportFormPair extends StatelessWidget {
  const SupportFormPair({super.key, required this.first, required this.second});
  final Widget first, second;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => bounds.maxWidth >= 420
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: first), const SizedBox(width: 12),
            Expanded(child: second),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, second]),
  );
}
