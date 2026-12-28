import 'dart:async';

import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/session/system_roles.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/windows_workstation_shortcuts.dart';
import 'package:clinic_system_pro/features/home/presentation/global_navigation_shell.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_radiology_navigation.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_layout.dart';

/// Shared navigation around existing feature routes. It never authenticates a
/// request or grants role/clinic permission; the backend checks every request.
/// The guarded child is not mounted until a current local session is resolved.
class AuthenticatedFeatureFrame extends StatefulWidget {
  const AuthenticatedFeatureFrame({
    super.key,
    required this.child,
    required this.location,
    required this.loadSession,
    this.sessionNavigationGuard,
    this.statusStripBuilder,
  });

  final Widget child;
  final String location;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard? sessionNavigationGuard;
  final Widget Function()? statusStripBuilder;

  @override
  State<AuthenticatedFeatureFrame> createState() =>
      _AuthenticatedFeatureFrameState();
}

class _AuthenticatedFeatureFrameState extends State<AuthenticatedFeatureFrame> {
  String? _role;
  int? _clinicId;
  bool _loading = true;
  int _generation = 0;
  int _workspaceEpoch = 0;

  @override
  void initState() {
    super.initState();
    widget.sessionNavigationGuard?.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant AuthenticatedFeatureFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.location != widget.location &&
        (!sharedApplicationStaged ||
            (!_notificationLocation(oldWidget.location) &&
                !_notificationLocation(widget.location)))) {
      _workspaceEpoch++;
    }
    if (!identical(
      oldWidget.sessionNavigationGuard,
      widget.sessionNavigationGuard,
    )) {
      oldWidget.sessionNavigationGuard?.removeListener(_onSessionChanged);
      widget.sessionNavigationGuard?.addListener(_onSessionChanged);
    }
    if (!identical(
          oldWidget.sessionNavigationGuard,
          widget.sessionNavigationGuard,
        ) ||
          !identical(oldWidget.loadSession, widget.loadSession) ||
        (supportAssignedRadiologyStaged && oldWidget.location != widget.location &&
            (widget.location == supportAssignedRadiologyPath ||
                oldWidget.location == supportAssignedRadiologyPath))) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    widget.sessionNavigationGuard?.removeListener(_onSessionChanged);
    _generation++;
    _role = null;
    _clinicId = null;
    super.dispose();
  }

  void _onSessionChanged() {
    _generation++;
    _workspaceEpoch++;
    if (!mounted) return;
    if (widget.sessionNavigationGuard?.canAccessProtectedRoutes == true) {
      unawaited(_load());
    } else {
      setState(() {
        _role = null;
        _clinicId = null;
        _loading = false;
      });
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final guard = widget.sessionNavigationGuard;
    final revision = guard?.revision;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _role = null;
      _clinicId = null;
    });
    if (guard != null && !guard.canAccessProtectedRoutes) {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final state = await widget.loadSession();
      if (!mounted ||
          generation != _generation ||
          guard?.revision != revision ||
          (guard != null && !guard.canAccessProtectedRoutes)) {
        return;
      }
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0) {
        setState(() => _loading = false);
        return;
      }
      final support = session.role.trim().toLowerCase() == 'support_staff';
      if (isRetiredSystemRole(session.role) ||
          (support && !supportAssignedRadiologyAllowed(
            actor: session, uri: Uri.parse(widget.location),
            sessionReady: guard?.canAccessProtectedRoutes == true &&
                guard?.revision == revision,
          ))) {
        setState(() => _loading = false);
        return;
      }
      setState(() {
        _role = session.role;
        _clinicId = session.clinicContextId;
        _loading = false;
      });
    } on Object {
      if (!mounted ||
          generation != _generation ||
          guard?.revision != revision) {
        return;
      }
      setState(() => _loading = false);
    }
  }

  bool _notificationLocation(String path) =>
      path == '/notifications' || path.startsWith('/notifications/');

  void _go(String path) {
    if (_loading ||
        _role == null ||
        widget.sessionNavigationGuard?.canAccessProtectedRoutes == false) {
      return;
    }
    if (sharedApplicationStaged && path == '/notifications') {
      if (widget.location != path && !widget.location.startsWith('$path/')) {
        unawaited(context.push<void>(path));
      }
      return;
    }
    context.go(path);
  }

  @override
  Widget build(BuildContext context) {
    final role = _role;
    final support = role?.trim().toLowerCase() == 'support_staff';
    // Support never enters the generic shell. Its only exception is the
    // existing assigned acquisition worklist, with a dedicated return path.
    if (support && supportAssignedRadiologyStaged &&
        widget.location == supportAssignedRadiologyPath &&
        !_loading && widget.sessionNavigationGuard?.canAccessProtectedRoutes == true) {
      return Scaffold(
        body: SafeArea(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: Wrap(alignment: WrapAlignment.spaceBetween, children: [
              TextButton.icon(
                key: const ValueKey('ui28-support-back'),
                onPressed: () => context.go('/support-profile'),
                icon: const Icon(Icons.arrow_back),
                label: const Text('Support workspace'),
              ),
              TextButton.icon(
                onPressed: () => context.go('/login?session=1'),
                icon: const Icon(Icons.logout),
                label: const Text('Session and sign out'),
              ),
            ]),
          ),
          Expanded(child: KeyedSubtree(
            key: ValueKey('ui28-support-radiology-$_workspaceEpoch'),
            child: widget.child,
          )),
        ])),
      );
    }
    final available =
        !_loading &&
        role != null && !support &&
        widget.sessionNavigationGuard?.canAccessProtectedRoutes != false;
    final destinations = available
        ? homeDestinationsFor(role: role, clinicContextId: _clinicId)
        : const <HomeDestination>[];
    final wide = MediaQuery.sizeOf(context).width >= 850;
    final selected = destinations.indexWhere(
      (destination) =>
          widget.location == destination.path ||
          widget.location.startsWith('${destination.path}/'),
    );
    // The portal renders its own patient navigation. The frame continues to
    // own session verification and destroys the child on session invalidation.
    if (patientPortalWorkspaceStaged &&
        available &&
        role.trim().toLowerCase() == 'patient' &&
        widget.location == '/patient-portal') {
      return KeyedSubtree(
        key: ValueKey('wd02-workspace-$_workspaceEpoch'),
        child: widget.child,
      );
    }
    if (globalNavigationStaged) {
      final notifications = destinations.where((d) => d.id == 'notifications');
      final notification = notifications.isEmpty ? null : notifications.first;
      // Longest matching existing path wins; no selection grants authority.
      String? activeId;
      var pathLength = 0;
      for (final destination in destinations) {
        if ((widget.location == destination.path ||
              widget.location.startsWith('${destination.path}/')) &&
            destination.path.length > pathLength) {
          activeId = destination.id;
          pathLength = destination.path.length;
        }
      }
      final entries = <GlobalNavEntry>[
        for (final destination in destinations)
          GlobalNavEntry(
            id: destination.id,
            label: destination.label,
            icon: Icon(destination.icon),
            group: globalNavGroupFor(destination.id),
            selected: activeId == destination.id,
            onOpen: () => _go(destination.path),
          ),
        if (available) ...[
          GlobalNavEntry(id: 'profile', label: 'Profile and clinic',
            icon: const Icon(Icons.person_outline), group: GlobalNavGroup.account,
            onOpen: () => _go('/account')),
          GlobalNavEntry(id: 'session', label: 'Session and sign out',
            icon: const Icon(Icons.account_circle_outlined), group: GlobalNavGroup.account,
            onOpen: () => _go('/login?session=1')),
        ],
      ];
      return WindowsWorkstationShortcuts(
        onHome: available ? () => _go('/home') : null,
        onPatients: available && destinations.any((d) => d.id == 'patients')
            ? () => _go('/patients') : null,
        child: GlobalNavigationShell(
          scaffoldKey: const ValueKey('p22-feature-shell'),
          available: available,
          canNavigate: () => !_loading && _role != null &&
              widget.sessionNavigationGuard?.canAccessProtectedRoutes != false,
          identityEpoch: (_generation, _workspaceEpoch, widget.location),
          role: role,
          clinicId: _clinicId,
          entries: entries,
          homeAction: IconButton(
            key: const ValueKey('p22-feature-home'),
            tooltip: 'Back to home',
            onPressed: available ? () => _go('/home') : null,
            icon: const Icon(Icons.home_outlined),
          ),
          accountAction: IconButton(
            key: const ValueKey('p22-s05-open-account-feature'),
            tooltip: 'Profile and clinic',
            onPressed: available ? () => _go('/account') : null,
            icon: const Icon(Icons.person_outline),
          ),
          sessionAction: IconButton(
            key: const ValueKey('p22-feature-session-controls'),
            tooltip: 'Session and sign out',
            onPressed: available ? () => _go('/login?session=1') : null,
            icon: const Icon(Icons.account_circle_outlined),
          ),
          notificationAction: notification == null ? null : IconButton(
            key: const ValueKey('csp-global-notifications'),
            tooltip: 'Notifications',
            onPressed: available ? () => _go(notification.path) : null,
            icon: const SharedNotificationIcon(),
          ),
          statusStrip: available ? widget.statusStripBuilder?.call() : null,
          child: _loading
              ? const Center(child: CircularProgressIndicator(
                  key: ValueKey('p22-feature-loading')))
              : !available
              ? const Center(child: Text(
                  'Authenticated session unavailable. Return to sign in.',
                  key: ValueKey('p22-feature-session-unavailable')))
              : KeyedSubtree(
                  key: ValueKey('wd02-workspace-$_workspaceEpoch'),
                  child: widget.child,
                ),
        ),
      );
    }
    return WindowsWorkstationShortcuts(
      onHome: available ? () => _go('/home') : null,
      onPatients:
          available &&
              destinations.any((destination) => destination.id == 'patients')
          ? () => _go('/patients')
          : null,
      child: Scaffold(
        key: const ValueKey('p22-feature-shell'),
        appBar: AppBar(
          title: const Text('Clinic System Pro'),
          leading: IconButton(
            key: const ValueKey('p22-feature-home'),
            tooltip: 'Back to home',
            onPressed: available ? () => _go('/home') : null,
            icon: const Icon(Icons.home_outlined),
          ),
          actions: [
            IconButton(
              key: const ValueKey('p22-s05-open-account-feature'),
              tooltip: 'Profile and clinic',
              onPressed: available ? () => _go('/account') : null,
              icon: const Icon(Icons.person_outline),
            ),
            if (!wide && destinations.isNotEmpty)
              Builder(
                builder: (menuContext) => IconButton(
                  key: const ValueKey('p22-feature-menu'),
                  tooltip: 'Open navigation menu',
                  onPressed: () => Scaffold.of(menuContext).openDrawer(),
                  icon: const Icon(Icons.menu),
                ),
              ),
            IconButton(
              key: const ValueKey('p22-feature-session-controls'),
              tooltip: 'Session and sign out',
              onPressed: available ? () => _go('/login?session=1') : null,
              icon: const Icon(Icons.account_circle_outlined),
            ),
          ],
        ),
        drawer: !wide && destinations.isNotEmpty
            ? Drawer(
                child: SafeArea(
                  child: ListView(
                    children: [
                      ListTile(
                        key: const ValueKey('p22-feature-drawer-home'),
                        leading: const Icon(Icons.home_outlined),
                        title: const Text('Home'),
                        onTap: () {
                          Navigator.of(context).pop();
                          _go('/home');
                        },
                      ),
                      for (final destination in destinations)
                        ListTile(
                          key: ValueKey('p22-feature-drawer-${destination.id}'),
                          leading: Icon(destination.icon),
                          title: Text(destination.label),
                          onTap: () {
                            Navigator.of(context).pop();
                            _go(destination.path);
                          },
                        ),
                    ],
                  ),
                ),
              )
            : null,
        body: Column(
          children: [
            if (available && widget.statusStripBuilder != null) widget.statusStripBuilder!(),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                        key: ValueKey('p22-feature-loading'),
                      ),
                    )
                  : !available
                  ? const Center(
                      child: Text(
                        'Authenticated session unavailable. Return to sign in.',
                        key: ValueKey('p22-feature-session-unavailable'),
                      ),
                    )
                  : Row(
                      children: [
                        if (wide) ...[
                          NavigationRail(
                            scrollable: true,
                            selectedIndex: selected < 0 ? null : selected + 1,
                            labelType: NavigationRailLabelType.all,
                            destinations: [
                              const NavigationRailDestination(
                                icon: Icon(Icons.home_outlined),
                                label: Text('Home'),
                              ),
                              for (final destination in destinations)
                                NavigationRailDestination(
                                  icon: Icon(destination.icon),
                                  label: Text(destination.label),
                                ),
                            ],
                            onDestinationSelected: (index) => _go(
                              index == 0
                                  ? '/home'
                                  : destinations[index - 1].path,
                            ),
                          ),
                          const VerticalDivider(width: 1),
                        ],
                        Expanded(
                          child: KeyedSubtree(
                            key: ValueKey('wd02-workspace-$_workspaceEpoch'),
                            child: widget.child,
                          ),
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
