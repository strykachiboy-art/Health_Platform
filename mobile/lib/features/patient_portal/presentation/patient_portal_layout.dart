import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation only. Existing patient and clinic authorization remains in force.
const patientPortalWorkspaceStaged =
    premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_PATIENT_PORTAL_WORKSPACE_UI_STAGED');

enum PatientCareArea {
  home('Home', Icons.home_outlined),
  visits('Visits', Icons.calendar_month_outlined),
  records('Records', Icons.folder_open_outlined),
  billing('Billing', Icons.receipt_long_outlined),
  messages('Messages', Icons.forum_outlined);

  const PatientCareArea(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// A single patient-specific navigation surface; no separate desktop demo bar.
class PatientCareShell extends StatelessWidget {
  const PatientCareShell({
    super.key,
    required this.area,
    required this.onArea,
    required this.body,
    required this.busy,
    required this.onRefresh,
    this.onNotifications,
    this.onAccount,
    this.onAppHome,
    this.onSession,
  });

  final PatientCareArea area;
  final ValueChanged<PatientCareArea> onArea;
  final Widget body;
  final bool busy;
  final VoidCallback onRefresh;
  final VoidCallback? onNotifications, onAccount, onAppHome, onSession;

  @override
  Widget build(BuildContext context) => Theme(
    data: workspaceThemeFor(context, applyPremiumWorkspaceTheme(Theme.of(context))),
    child: LayoutBuilder(builder: (context, constraints) {
      final theme = Theme.of(context);
      final wide = constraints.maxWidth >= 1000;
      final scheme = theme.colorScheme;
      Widget nav({required bool desktop}) => Semantics(
        container: true,
        label: 'My care navigation',
        child: Row(
          key: ValueKey(desktop ? 'ui22-desktop-navigation' : 'ui22-mobile-navigation'),
          mainAxisSize: desktop ? MainAxisSize.min : MainAxisSize.max,
          children: [
            for (final item in PatientCareArea.values)
              if (desktop)
                _CareDestination(
                  item: item, active: item == area, enabled: !busy,
                  desktop: true, onTap: () => onArea(item),
                )
              else
                Expanded(child: _CareDestination(
                  item: item, active: item == area, enabled: !busy,
                  desktop: false, onTap: () => onArea(item),
                )),
          ],
        ),
      );
      return Scaffold(
        key: const ValueKey('ui22-patient-shell'),
        appBar: AppBar(
          automaticallyImplyLeading: false,
          toolbarHeight: wide ? 64 : 60,
          titleSpacing: wide ? 24 : 14,
          title: Row(children: [
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(Icons.health_and_safety_outlined,
                size: 19, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text('My care', maxLines: 1,
              overflow: TextOverflow.ellipsis, style: theme.textTheme.titleLarge)),
          ]),
          actions: [
            if (wide) nav(desktop: true),
            if (wide) const SizedBox(width: 12),
            IconButton(
              tooltip: 'Refresh my records',
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
            if (onNotifications != null)
              IconButton(
                key: const ValueKey('csp-global-notifications'),
                tooltip: 'Notifications',
                onPressed: busy ? null : onNotifications,
                icon: const SharedNotificationIcon(),
              ),
            if (onAccount != null || onAppHome != null || onSession != null)
              PopupMenuButton<String>(
                tooltip: 'Account and session',
                enabled: !busy,
                icon: const Icon(Icons.account_circle_outlined),
                onSelected: (value) {
                  switch (value) {
                    case 'account': onAccount?.call();
                    case 'home': onAppHome?.call();
                    case 'session': onSession?.call();
                  }
                },
                itemBuilder: (_) => [
                  if (onAccount != null)
                    const PopupMenuItem(value: 'account', child: Text('Profile and clinic')),
                  if (onAppHome != null)
                    const PopupMenuItem(value: 'home', child: Text('App home')),
                  if (onSession != null)
                    const PopupMenuItem(value: 'session', child: Text('Session and sign out')),
                ],
              ),
            const SizedBox(width: 8),
          ],
          shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
        ),
        body: body,
        bottomNavigationBar: wide ? null : Material(
          color: scheme.surface,
          child: SafeArea(
            top: false,
            child: Container(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: scheme.outlineVariant))),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: nav(desktop: false),
            ),
          ),
        ),
      );
    }),
  );
}

class _CareDestination extends StatelessWidget {
  const _CareDestination({required this.item, required this.active,
    required this.enabled, required this.desktop, required this.onTap});
  final PatientCareArea item;
  final bool active, enabled, desktop;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true, selected: active, label: item.label,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: desktop ? 3 : 1, vertical: 2),
        child: Ink(
          decoration: BoxDecoration(
            color: active ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(desktop ? 6 : 12),
          ),
          child: InkWell(
            key: ValueKey('ui22-nav-${item.name}'),
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(desktop ? 6 : 12),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: desktop ? 12 : 2, vertical: 9),
              child: desktop
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(item.icon, size: 16, color: active ? scheme.primary : scheme.onSurfaceVariant),
                    const SizedBox(width: 7),
                    Text(item.label, style: theme.textTheme.labelLarge?.copyWith(
                      color: active ? scheme.onPrimaryContainer : scheme.onSurface,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
                  ])
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(item.icon, size: 21, color: active ? scheme.primary : scheme.onSurfaceVariant),
                    const SizedBox(height: 3),
                    Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: active ? scheme.onPrimaryContainer : scheme.onSurfaceVariant)),
                  ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Super Admin and Ambulance use content-height columns. No sticky pane and
/// no independent scrolling here; the enclosing page owns vertical scrolling.
class PatientCareColumns extends StatelessWidget {
  const PatientCareColumns({super.key, required this.primary,
    required this.secondary, this.primaryWeight = 3, this.secondaryWeight = 2});
  final Widget primary, secondary;
  final int primaryWeight, secondaryWeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, bounds) {
    if (bounds.maxWidth >= 900) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: primaryWeight, child: primary),
        const SizedBox(width: 18),
        Expanded(flex: secondaryWeight, child: secondary),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      primary, const SizedBox(height: 14), secondary,
    ]);
  });
}

class PatientCarePanel extends StatelessWidget {
  const PatientCarePanel({super.key, required this.title, required this.children,
    this.subtitle, this.action});
  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: theme.colorScheme.outlineVariant)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700))),
            ?action,
          ]),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 12),
          ...children,
        ]),
      ),
    );
  }
}

class PatientCareStack extends StatelessWidget {
  const PatientCareStack({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const SizedBox(height: 14),
        children[i],
      ],
    ],
  );
}
