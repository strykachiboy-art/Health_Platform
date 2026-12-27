import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

const sharedApplicationStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_GLOBAL_NAVIGATION_UI_STAGED') &&
    bool.fromEnvironment('CSP_SHARED_APPLICATION_UI_STAGED');

/// Presentation only. The caller retains all session, source and write state.
class SharedApplicationPanel extends StatelessWidget {
  const SharedApplicationPanel({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 10),
            child: Row(
              children: [
                Icon(icon, color: colors.primary, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var index = 0; index < children.length; index++) ...[
                  if (index != 0) const SizedBox(height: 6),
                  children[index],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SharedApplicationSplit extends StatelessWidget {
  const SharedApplicationSplit({
    super.key,
    required this.primary,
    required this.secondary,
  });

  final Widget primary;
  final Widget secondary;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 960;
      final width = constraints.maxWidth;
      return Flex(
        key: const ValueKey('ui25-adaptive-split'),
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: wide ? (width - 14) * .54 : width, child: primary),
          const SizedBox(width: 14, height: 14),
          SizedBox(width: wide ? (width - 14) * .46 : width, child: secondary),
        ],
      );
    },
  );
}

/// The same list of real controls is mounted once at every breakpoint.
class SharedApplicationPage extends StatelessWidget {
  const SharedApplicationPage({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.maxWidth = 1160,
    this.legacyPadding = 16,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final double maxWidth;
  final double legacyPadding;

  @override
  Widget build(BuildContext context) {
    if (!sharedApplicationStaged) {
      return ListView(padding: EdgeInsets.all(legacyPadding), children: children);
    }
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        padding: EdgeInsets.all(constraints.maxWidth < 600 ? 12 : 22),
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: SharedApplicationPanel(
                title: title,
                icon: icon,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SharedSignInLayout extends StatelessWidget {
  const SharedSignInLayout({super.key, required this.form});
  final Widget form;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 960;
      final colors = Theme.of(context).colorScheme;
      final typography = Theme.of(context).textTheme;
      return SingleChildScrollView(
        padding: EdgeInsets.all(wide ? 32 : 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: (box.maxHeight - (wide ? 64 : 32)).clamp(0.0, double.infinity).toDouble()),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Flex(
                direction: wide ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (wide)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 44),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.health_and_safety_outlined,
                              color: colors.primary, size: 32),
                            const SizedBox(height: 18),
                            Text('Clinic System Pro', style: typography.headlineSmall),
                            const SizedBox(height: 10),
                            Text('One secure clinical workspace',
                              style: typography.titleMedium),
                            const SizedBox(height: 8),
                            Text('Sign in to open your authorized care and operational workflows.',
                              style: typography.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
                            const SizedBox(height: 20),
                            const Divider(),
                            const SizedBox(height: 10),
                            const Text('Your session and clinic access are checked before protected records open.'),
                          ],
                        ),
                      ),
                    ),
                  SizedBox(
                    width: wide ? 440 : (box.maxWidth - 32).clamp(0.0, 440.0).toDouble(),
                    child: form,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// No PHI or identity is stored here. The existing verified foreground reader
/// owns freshness and invalidates the value before a session can be changed.
class SharedUnreadScope extends InheritedWidget {
  const SharedUnreadScope({super.key, required this.count, required super.child});
  final int? count;

  static int? countOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SharedUnreadScope>()?.count;

  @override
  bool updateShouldNotify(SharedUnreadScope oldWidget) => count != oldWidget.count;
}

class SharedConnectivityScope extends InheritedWidget {
  const SharedConnectivityScope({super.key, required this.online, required super.child});
  final bool online;

  static bool available(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SharedConnectivityScope>()?.online ?? true;

  @override
  bool updateShouldNotify(SharedConnectivityScope oldWidget) => online != oldWidget.online;
}

class SharedNotificationIcon extends StatelessWidget {
  const SharedNotificationIcon({super.key});

  @override
  Widget build(BuildContext context) {
    if (!sharedApplicationStaged) return const Icon(Icons.notifications_outlined);
    final verified = SharedUnreadScope.countOf(context);
    final count = SharedConnectivityScope.available(context) ? verified : null;
    return Semantics(
      label: count == null ? 'Unread count unavailable' : '$count unread notifications',
      child: Badge(
        label: Text(count == null ? '—' : count > 99 ? '99+' : '$count'),
        child: const Icon(Icons.notifications_outlined),
      ),
    );
  }
}
