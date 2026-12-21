import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation-only, subordinate to the existing staged theme/profile.
const globalNavigationStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_GLOBAL_NAVIGATION_UI_STAGED');

enum GlobalNavGroup { clinical, operations, account }

/// Every item is supplied by the authenticated caller's existing allowlist or
/// existing guarded action. This widget never constructs a route.
class GlobalNavEntry {
  const GlobalNavEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.group,
    required this.onOpen,
    this.selected = false,
    this.itemKey,
  });

  final String id;
  final String label;
  final Widget icon;
  final GlobalNavGroup group;
  final VoidCallback onOpen;
  final bool selected;
  final Key? itemKey;
}

/// Presentation classification only, applied after existing authorization.
GlobalNavGroup globalNavGroupFor(String id) {
  if (const {
    'doctor_clinical_workspace', 'patients', 'consultations',
    'radiology', 'rad01_f1', 'surgery', 'clinical_ai', 'clinical_orders',
    'radc_staged', 'lab_release', 'blood_bank', 'patient_portal',
    'rad01_f3_copies',
  }.contains(id)) {
    return GlobalNavGroup.clinical;
  }
  if (const {
    'notifications', 'device_management', 'device_registration',
    'chat', 'feedback', 'pending_work',
  }.contains(id) || id.startsWith('communication_')) {
    return GlobalNavGroup.account;
  }
  return GlobalNavGroup.operations;
}

/// Shared header and in-tree modal launcher. No new route, network operation,
/// patient identity or new authority. The workspace child stays mounted while
/// the launcher opens/closes; invalidated sessions remove it at the caller.
class GlobalNavigationShell extends StatefulWidget {
  const GlobalNavigationShell({
    super.key,
    required this.scaffoldKey,
    required this.available,
    required this.canNavigate,
    required this.identityEpoch,
    required this.role,
    required this.clinicId,
    required this.entries,
    required this.child,
    required this.accountAction,
    required this.sessionAction,
    this.homeAction,
    this.searchAction,
    this.notificationAction,
    this.statusStrip,
  });

  final Key scaffoldKey;
  final bool available;
  final bool Function() canNavigate;
  final Object identityEpoch;
  final String? role;
  final int? clinicId;
  final List<GlobalNavEntry> entries;
  final Widget child;
  final IconButton accountAction;
  final IconButton sessionAction;
  final IconButton? homeAction;
  final IconButton? searchAction;
  final IconButton? notificationAction;
  final Widget? statusStrip;

  @override
  State<GlobalNavigationShell> createState() => _GlobalNavigationShellState();
}

class _GlobalNavigationShellState extends State<GlobalNavigationShell> {
  bool _open = false;
  final _launcherFocus = FocusNode(debugLabel: 'Workspace launcher');

  @override
  void didUpdateWidget(covariant GlobalNavigationShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.available || oldWidget.identityEpoch != widget.identityEpoch) {
      _open = false;
    }
  }

  @override
  void dispose() {
    _launcherFocus.dispose();
    super.dispose();
  }

  bool get _canOpen => widget.available && widget.canNavigate() &&
      widget.entries.isNotEmpty;

  void _close({bool restoreFocus = true}) {
    if (!_open) {
      return;
    }
    setState(() => _open = false);
    if (restoreFocus && widget.available) {
      _launcherFocus.requestFocus();
    }
  }

  void _toggle() {
    if (_open) {
      _close();
    } else if (_canOpen) {
      setState(() => _open = true);
    }
  }

  void _select(GlobalNavEntry entry) {
    if (!_open || !_canOpen ||
        !widget.entries.any((current) => identical(current, entry))) {
      return;
    }
    _close(restoreFocus: false);
    entry.onOpen();
  }

  String get _scopeLabel {
    final clinic = widget.clinicId;
    return clinic != null && clinic > 0
        ? 'Active clinic #$clinic'
        : 'No selected clinic';
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final titleWide = width >= 820;
    final contextText = widget.available && widget.role != null
        ? '${widget.role} · $_scopeLabel'
        : 'Session unavailable';
    return CallbackShortcuts(
      bindings: {
        if (_open)
          const SingleActivator(LogicalKeyboardKey.escape): _close,
        if (_canOpen)
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): _toggle,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: widget.scaffoldKey,
          backgroundColor: PremiumWorkspacePalette.canvas,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: PremiumWorkspacePalette.rail,
            foregroundColor: PremiumWorkspacePalette.ink,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            toolbarHeight: 56,
            titleSpacing: 8,
            shape: const Border(bottom: BorderSide(
              color: PremiumWorkspacePalette.border,
            )),
            title: Row(
              children: [
                if (titleWide) ...[
                  const Icon(Icons.health_and_safety_outlined,
                    color: PremiumWorkspacePalette.mint, size: 22),
                  const SizedBox(width: 8),
                  const Text('Clinic System Pro',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 16),
                ],
                Flexible(
                  child: Semantics(
                    expanded: _open,
                    label: 'Workspaces',
                    child: TextButton(
                      key: const ValueKey('csp-global-launcher'),
                      focusNode: _launcherFocus,
                      onPressed: _canOpen ? _toggle : null,
                      style: TextButton.styleFrom(
                        foregroundColor: _open ? PremiumWorkspacePalette.mint
                            : PremiumWorkspacePalette.ink,
                        backgroundColor: _open ? PremiumWorkspacePalette.selection
                            : PremiumWorkspacePalette.elevated,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                          side: const BorderSide(color: PremiumWorkspacePalette.border),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.apps, size: 18),
                          if (width >= 390) ...[
                            const SizedBox(width: 6),
                            const Flexible(child: Text('Workspaces',
                              overflow: TextOverflow.ellipsis)),
                          ],
                          const SizedBox(width: 3),
                          Icon(_open ? Icons.expand_less : Icons.expand_more, size: 17),
                        ],
                      ),
                    ),
                  ),
                ),
                if (widget.homeAction != null) widget.homeAction!,
                if (widget.homeAction == null && titleWide)
                  const Padding(
                    padding: EdgeInsets.only(left: 12),
                    child: Text('Home', style: TextStyle(fontSize: 14,
                      color: PremiumWorkspacePalette.secondaryInk)),
                  ),
              ],
            ),
            actions: [
              if (width >= 760 && widget.searchAction != null)
                widget.searchAction!,
              if (width >= 560 && widget.notificationAction != null)
                widget.notificationAction!,
              if (width >= 1050 && widget.available)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(contextText,
                      key: const ValueKey('live01-active-clinic'),
                      style: const TextStyle(fontSize: 12,
                        color: PremiumWorkspacePalette.secondaryInk)),
                  ),
                ),
              widget.accountAction,
              widget.sessionAction,
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              if (widget.available && width < 1050)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  color: PremiumWorkspacePalette.rail,
                  child: Text(contextText,
                    key: const ValueKey('live01-active-clinic'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11,
                      color: PremiumWorkspacePalette.secondaryInk)),
                ),
              if (widget.statusStrip != null) widget.statusStrip!,
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ExcludeSemantics(
                        excluding: _open,
                        child: ExcludeFocus(
                          excluding: _open,
                          child: widget.child,
                        ),
                      ),
                    ),
                    if (_open && _canOpen) ...[
                      Positioned.fill(
                        child: ModalBarrier(
                          color: Colors.transparent,
                          dismissible: true,
                          onDismiss: _close,
                          semanticsLabel: 'Close workspace navigation',
                        ),
                      ),
                      Positioned.fill(
                        child: LayoutBuilder(
                          builder: (context, bounds) => Align(
                            alignment: Alignment.topLeft,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                width >= 1000 ? 86 : 8, 8, 8, 8),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: math.min(880,
                                    math.max(0, bounds.maxWidth -
                                      (width >= 1000 ? 94 : 16))).toDouble(),
                                  maxHeight: math.max(0, bounds.maxHeight - 16).toDouble(),
                                ),
                                child: _WorkspaceLauncher(
                                  entries: widget.entries,
                                  contextLabel: contextText,
                                  onOpen: _select,
                                  onClose: _close,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WorkspaceLauncher extends StatefulWidget {
  const _WorkspaceLauncher({
    required this.entries,
    required this.contextLabel,
    required this.onOpen,
    required this.onClose,
  });
  final List<GlobalNavEntry> entries;
  final String contextLabel;
  final ValueChanged<GlobalNavEntry> onOpen;
  final VoidCallback onClose;

  @override
  State<_WorkspaceLauncher> createState() => _WorkspaceLauncherState();
}

class _WorkspaceLauncherState extends State<_WorkspaceLauncher> {
  String _query = '';

  String _title(GlobalNavGroup group) => switch (group) {
    GlobalNavGroup.clinical => 'CLINICAL WORK',
    GlobalNavGroup.operations => 'CARE & OPERATIONS',
    GlobalNavGroup.account => 'COMMUNICATIONS & ACCOUNT',
  };

  @override
  Widget build(BuildContext context) {
    final matches = widget.entries.where((entry) =>
        entry.label.toLowerCase().contains(_query.trim().toLowerCase()))
        .toList(growable: false);
    final groups = GlobalNavGroup.values.where((group) =>
        matches.any((entry) => entry.group == group)).toList();
    return Material(
      key: const ValueKey('csp-global-launcher-panel'),
      color: PremiumWorkspacePalette.panel,
      elevation: 10,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: PremiumWorkspacePalette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: FocusTraversalGroup(
        child: LayoutBuilder(
          builder: (context, bounds) {
            Widget section(GlobalNavGroup group) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Text(_title(group), style: const TextStyle(
                      color: PremiumWorkspacePalette.muted, fontSize: 10,
                      fontWeight: FontWeight.w600, letterSpacing: 0.5)),
                  ),
                  for (final entry in matches.where((item) => item.group == group))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Material(
                        key: entry.itemKey ?? ValueKey('csp-global-dest-${entry.id}'),
                        color: entry.selected ? PremiumWorkspacePalette.selection
                            : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                          side: BorderSide(color: entry.selected
                              ? PremiumWorkspacePalette.selectionBorder : Colors.transparent),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => widget.onOpen(entry),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 12),
                            child: Row(
                              children: [
                                IconTheme(
                                  data: IconThemeData(size: 18,
                                    color: entry.selected ? PremiumWorkspacePalette.mint
                                        : PremiumWorkspacePalette.secondaryInk),
                                  child: entry.icon,
                                ),
                                const SizedBox(width: 10),
                                Expanded(child: Text(entry.label,
                                  style: TextStyle(fontSize: 13,
                                    color: entry.selected ? PremiumWorkspacePalette.mint
                                        : PremiumWorkspacePalette.ink))),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
            return SizedBox(
              width: bounds.maxWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: TextField(
                      key: const ValueKey('csp-global-filter'),
                      autofocus: true,
                      style: const TextStyle(color: PremiumWorkspacePalette.ink,
                        fontSize: 13),
                      onChanged: (value) => setState(() => _query = value),
                      decoration: InputDecoration(
                        hintText: 'Filter workspaces',
                        hintStyle: const TextStyle(color: PremiumWorkspacePalette.muted),
                        prefixIcon: const Icon(Icons.search,
                          color: PremiumWorkspacePalette.muted),
                        suffixIcon: IconButton(
                          tooltip: 'Close workspace navigation',
                          onPressed: widget.onClose,
                          icon: const Icon(Icons.close,
                            color: PremiumWorkspacePalette.secondaryInk),
                        ),
                        filled: true,
                        fillColor: PremiumWorkspacePalette.input,
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: const BorderSide(color: PremiumWorkspacePalette.border)),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: const BorderSide(color: PremiumWorkspacePalette.focus)),
                      ),
                    ),
                  ),
                  const Divider(height: 1, color: PremiumWorkspacePalette.divider),
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: matches.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(24),
                              child: Text('No matching workspaces',
                                key: ValueKey('csp-global-empty'),
                                style: TextStyle(color: PremiumWorkspacePalette.muted)),
                            )
                          : bounds.maxWidth >= 700
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final group in groups)
                                    Expanded(child: section(group)),
                                ],
                              )
                            : Column(children: [
                                for (final group in groups) section(group),
                              ]),
                    ),
                  ),
                  if (bounds.maxHeight >= 180) ...[
                    const Divider(height: 1, color: PremiumWorkspacePalette.divider),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          const Expanded(child: Text('Tab · Enter · Esc',
                            style: TextStyle(fontSize: 11, color: PremiumWorkspacePalette.muted))),
                          if (bounds.maxWidth >= 460)
                            Expanded(child: Text(widget.contextLabel,
                              textAlign: TextAlign.end, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11,
                                color: PremiumWorkspacePalette.muted))),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
