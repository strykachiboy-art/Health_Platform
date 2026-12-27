import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const specialistWorkspaceStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_SPECIALIST_WORKSPACE_UI_STAGED');

/// Layout only: all authorization, source identity and actions belong to
/// the existing screen. No repository, networking or role logic here.
class SpecialistPanel extends StatelessWidget {
  const SpecialistPanel({
    super.key,
    required this.title,
    required this.icon,
    this.caption,
    required this.children,
  });

  final String title;
  final IconData icon;
  final String? caption;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: colors.primary),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleSmall),
                      if (caption != null) ...[
                        const SizedBox(height: 3),
                        Text(caption!, style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        )),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.outlineVariant),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i != 0) const SizedBox(height: 9),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SpecialistSplit extends StatelessWidget {
  const SpecialistSplit({
    super.key,
    required this.primary,
    required this.secondary,
    this.primaryShare = 0.42,
  });

  final Widget primary;
  final Widget secondary;
  final double primaryShare;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 920;
      final available = box.maxWidth - 14;
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: wide ? available * primaryShare : box.maxWidth,
            child: primary,
          ),
          const SizedBox(width: 14, height: 14),
          SizedBox(
            width: wide ? available * (1 - primaryShare) : box.maxWidth,
            child: secondary,
          ),
        ],
      );
    },
  );
}

class SpecialistPage extends StatelessWidget {
  const SpecialistPage({
    super.key,
    required this.contextLabel,
    required this.description,
    required this.children,
  });

  final String contextLabel;
  final Widget description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => workspaceThemeBoundary(
    applyPremiumWorkspaceTheme(Theme.of(context)),
    LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        key: const ValueKey('ui24-specialist-scroll'),
        padding: EdgeInsets.all(box.maxWidth < 600 ? 12 : 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SpecialistContext(label: contextLabel, child: description),
            for (final child in children) ...[
              const SizedBox(height: 14),
              child,
            ],
          ],
        ),
      ),
    ),
  );
}

class SpecialistContext extends StatelessWidget {
  const SpecialistContext({super.key, required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.shield_outlined, color: theme.colorScheme.primary, size: 18),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: theme.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  DefaultTextStyle.merge(
                    style: theme.textTheme.bodySmall,
                    child: child,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SpecialistRecord extends StatelessWidget {
  const SpecialistRecord({
    super.key,
    required this.title,
    required this.detail,
    this.icon = Icons.description_outlined,
  });

  final String title;
  final String detail;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 3),
                  Text(detail, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A compact ledger on wide displays, and label/value rows at smaller widths.
/// Values are supplied by the caller, never synthesized by the layout.
class SpecialistLedger extends StatelessWidget {
  const SpecialistLedger({
    super.key,
    required this.headers,
    required this.rows,
  });
  final List<String> headers;
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rule = BorderSide(color: theme.colorScheme.outlineVariant);
    final label = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= headers.length * 111) {
          return Table(
            border: TableBorder(horizontalInside: rule),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              TableRow(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHigh,
                ),
                children: [
                  for (final header in headers)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(header, style: label),
                    ),
                ],
              ),
              for (final row in rows)
                TableRow(
                  children: [
                    for (final value in row)
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(value, style: theme.textTheme.bodySmall),
                      ),
                  ],
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final row in rows)
              DecoratedBox(
                decoration: BoxDecoration(border: Border(bottom: rule)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < headers.length; i++)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 2,
                                child: Text(headers[i], style: label),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 3,
                                child: Text(row[i], style: theme.textTheme.bodySmall),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Two precise field columns when there is room; the same controls remain
/// mounted in reading order when the viewport becomes compact.
class SpecialistFields extends StatelessWidget {
  const SpecialistFields({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth >= 660 ? (box.maxWidth - 12) / 2 : box.maxWidth;
      return Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}
