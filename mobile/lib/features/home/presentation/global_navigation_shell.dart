import 'dart:math' as math;

import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/clinical_desktop_theme.dart';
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
  bool _folded = false;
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
    final desktop = clinicalDesktop(context);
    final doctorRail = desktop && width >= 960 && _canOpen &&
        widget.role?.trim().toLowerCase() == 'doctor' &&
        (widget.homeAction == null || widget.entries.any((e) =>
          e.id == 'doctor_clinical_workspace' && e.selected));
    final d = DeskInk(context);
    final folded = _folded || width < 1140;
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
          backgroundColor: workspaceTone(context, PremiumWorkspacePalette.canvas),
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: doctorRail ? d.rail : workspaceTone(context, PremiumWorkspacePalette.rail),
            foregroundColor: workspaceTone(context, PremiumWorkspacePalette.ink),
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            toolbarHeight: doctorRail ? 54 : desktop ? 48 : 56,
            titleSpacing: 8,
            shape: Border(bottom: BorderSide(
              color: workspaceTone(context, PremiumWorkspacePalette.border),
            )),
            title: Row(
              children: [
                if (doctorRail) ...[
                  SizedBox(width: folded ? 64 : 200, child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Row(children: [
                      Container(width: 34, height: 34, alignment: Alignment.center,
                        decoration: BoxDecoration(color: const Color(0xff087d72),
                          borderRadius: BorderRadius.circular(10)),
                        child: const Icon(Icons.monitor_heart_outlined, size: 22, color: Colors.white)),
                      if (!folded) ...[
                        const SizedBox(width: 10),
                        Expanded(child: Column(mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('Clinic System Pro', style: d.type(15, weight: FontWeight.w600)),
                            d.eyebrow('Doctor workspace'),
                          ])),
                      ],
                    ]),
                  )),
                ] else if (titleWide) ...[
                  Icon(Icons.health_and_safety_outlined,
                    color: workspaceTone(context, PremiumWorkspacePalette.mint), size: 22),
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
                        foregroundColor: _open ? workspaceTone(context, PremiumWorkspacePalette.mint)
                            : workspaceTone(context, PremiumWorkspacePalette.ink),
                        backgroundColor: _open ? workspaceTone(context, PremiumWorkspacePalette.selection)
                            : workspaceTone(context, PremiumWorkspacePalette.elevated),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: Size(0, desktop ? 34 : 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                          side: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border)),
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
                if (doctorRail && widget.homeAction != null) ...[
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 9),
                    child: Icon(Icons.chevron_right, size: 16, color: d.muted)),
                  Text('Care queue', style: d.type(14, weight: FontWeight.w600)),
                ] else if (widget.homeAction != null) widget.homeAction!,
                if (widget.homeAction == null && titleWide)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: Text('Home', style: TextStyle(fontSize: 14,
                      color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
                  ),
              ],
            ),
            actions: [
              if (width >= 760 && widget.searchAction != null)
                widget.searchAction!,
              if (width >= (sharedApplicationStaged ? 390 : 560) && widget.notificationAction != null)
                widget.notificationAction!,
              if (width >= 1050 && widget.available)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(contextText,
                      key: const ValueKey('live01-active-clinic'),
                      style: TextStyle(fontSize: 12,
                        color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
                  ),
                ),
              if (ivoryWorkspaceThemeStaged && widget.available)
                const WorkspaceAppearanceButton(),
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
                  color: workspaceTone(context, PremiumWorkspacePalette.rail),
                  child: Text(contextText,
                    key: const ValueKey('live01-active-clinic'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11,
                      color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
                ),
              if (!doctorRail && widget.statusStrip != null) widget.statusStrip!,
              Expanded(
                key: const ValueKey('workspace-body'),
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ExcludeSemantics(
                        excluding: _open,
                        child: ExcludeFocus(
                          excluding: _open,
                          child: !clinicalDesktopStaged ? widget.child : Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (doctorRail) _DoctorNavigationRail(
                                home: widget.homeAction == null,
                                folded: folded,
                                onFold: () => setState(() => _folded = !_folded),
                                clinic: widget.clinicId,
                                goHome: widget.homeAction?.onPressed,
                                homeKey: widget.homeAction?.key,
                                onAll: _toggle,
                                entries: widget.entries,
                                onOpen: (entry) {
                                  if (!_open && _canOpen &&
                                      widget.entries.any((current) => identical(current, entry))) {
                                    entry.onOpen();
                                  }
                                },
                              ),
                              Expanded(key: const ValueKey('elite-workspace-child'), child: widget.child),
                            ],
                          ),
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
              if (doctorRail && widget.statusStrip != null) widget.statusStrip!,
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
      color: workspaceTone(context, PremiumWorkspacePalette.panel),
      elevation: 10,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border)),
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
                    child: Text(_title(group), style: TextStyle(
                      color: workspaceTone(context, PremiumWorkspacePalette.muted), fontSize: 10,
                      fontWeight: FontWeight.w600, letterSpacing: 0.5)),
                  ),
                  for (final entry in matches.where((item) => item.group == group))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Material(
                        key: entry.itemKey ?? ValueKey('csp-global-dest-${entry.id}'),
                        color: entry.selected ? workspaceTone(context, PremiumWorkspacePalette.selection)
                            : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                          side: BorderSide(color: entry.selected
                              ? workspaceTone(context, PremiumWorkspacePalette.selectionBorder) : Colors.transparent),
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
                                    color: entry.selected ? workspaceTone(context, PremiumWorkspacePalette.mint)
                                        : workspaceTone(context, PremiumWorkspacePalette.secondaryInk)),
                                  child: entry.icon,
                                ),
                                const SizedBox(width: 10),
                                Expanded(child: Text(entry.label,
                                  style: TextStyle(fontSize: 13,
                                    color: entry.selected ? workspaceTone(context, PremiumWorkspacePalette.mint)
                                        : workspaceTone(context, PremiumWorkspacePalette.ink)))),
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
                      style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.ink),
                        fontSize: 13),
                      onChanged: (value) => setState(() => _query = value),
                      decoration: InputDecoration(
                        hintText: 'Filter workspaces',
                        hintStyle: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted)),
                        prefixIcon: Icon(Icons.search,
                          color: workspaceTone(context, PremiumWorkspacePalette.muted)),
                        suffixIcon: IconButton(
                          tooltip: 'Close workspace navigation',
                          onPressed: widget.onClose,
                          icon: Icon(Icons.close,
                            color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk)),
                        ),
                        filled: true,
                        fillColor: workspaceTone(context, PremiumWorkspacePalette.input),
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border))),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(6),
                          borderSide: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.focus))),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: workspaceTone(context, PremiumWorkspacePalette.divider)),
                  Flexible(
                    child: SingleChildScrollView(
                      primary: false,
                      child: matches.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text('No matching workspaces',
                                key: const ValueKey('csp-global-empty'),
                                style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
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
                    Divider(height: 1, color: workspaceTone(context, PremiumWorkspacePalette.divider)),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          Expanded(child: Text('Tab · Enter · Esc',
                            style: TextStyle(fontSize: 11, color: workspaceTone(context, PremiumWorkspacePalette.muted)))),
                          if (bounds.maxWidth >= 460)
                            Expanded(child: Text(widget.contextLabel,
                              textAlign: TextAlign.end, overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11,
                                color: workspaceTone(context, PremiumWorkspacePalette.muted)))),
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

/// The same authenticated entries drive the rail and the workspace launcher.
class _DoctorNavigationRail extends StatelessWidget {
  const _DoctorNavigationRail({required this.home, required this.entries,
    required this.onOpen, required this.folded, required this.onFold,
    required this.clinic, required this.goHome, required this.homeKey, required this.onAll});
  final bool home;
  final bool folded;
  final List<GlobalNavEntry> entries;
  final ValueChanged<GlobalNavEntry> onOpen;
  final VoidCallback onFold;
  final Key? homeKey;
  final VoidCallback? goHome;
  final VoidCallback onAll;
  final int? clinic;

  @override
  Widget build(BuildContext context) {
    final d = DeskInk(context);
    final byId = {for (final e in entries) e.id: e};
    final short = MediaQuery.sizeOf(context).height < 760;
    Widget item(String id, String label, IconData icon, bool active, VoidCallback? open) {
      return Semantics(selected: active, button: true, child: Tooltip(
        message: folded ? label : '', child: Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Material(color: active ? d.selected : Colors.transparent,
            borderRadius: BorderRadius.circular(7), clipBehavior: Clip.antiAlias,
            child: InkWell(key: id == 'home' && homeKey != null
                ? homeKey : ValueKey('elite-doctor-rail-$id'), onTap: open,
              child: Container(
                constraints: BoxConstraints(minHeight: short ? 35 : 39),
                padding: EdgeInsets.symmetric(horizontal: folded ? 0 : 12, vertical: 6),
                decoration: BoxDecoration(border: Border(left: BorderSide(
                  color: active ? d.accent : Colors.transparent, width: 3))),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(icon, color: active ? d.accent : d.secondary, size: 18),
                  if (!folded) ...[
                    const SizedBox(width: 12),
                    Expanded(child: Text(label, style: d.type(14, color: active ? d.ink : d.secondary,
                      weight: active ? FontWeight.w600 : FontWeight.w400))),
                  ],
                ]),
              ),
            ),
          ),
        ),
      ));
    }
    Widget section(String title) => folded ? Padding(
      padding: const EdgeInsets.symmetric(vertical: 7), child: d.rule()) :
      Padding(padding: EdgeInsets.fromLTRB(14, short ? 10 : 14, 4, 8),
        child: d.eyebrow(title));
    Widget link(String id, String title, IconData icon) {
      final e = byId[id];
      if (e == null) return const SizedBox.shrink();
      return item(id, title, icon, e.selected, e.selected ? null : () => onOpen(e));
    }
    return Container(
      key: const ValueKey('elite-doctor-rail'),
      width: folded ? 64 : 200,
      decoration: BoxDecoration(color: d.rail, border: Border(right: BorderSide(color: d.line))),
      child: Column(children: [
        Expanded(child: ListView(primary: false, padding: EdgeInsets.fromLTRB(
            folded ? 8 : 12, 8, folded ? 8 : 12, 8), children: [
          section('Workspace'),
          item('home', 'Home', Icons.grid_view_outlined, home, home ? null : goHome),
          link('doctor_clinical_workspace', 'Care queue', Icons.view_agenda_outlined),
          link('patients', 'Patients', Icons.people_outline),
          link('appointments', 'Appointments', Icons.calendar_today_outlined),
          link('consultations', 'Consultations', Icons.assignment_outlined),
          link('select01_prescriptions', 'Prescriptions', Icons.medication_outlined),
          section('Care team'),
          link('clinical_orders', 'Clinical orders', Icons.fact_check_outlined),
          link('radiology', 'Radiology', Icons.monitor_heart_outlined),
          link('clinical_safety', 'Clinical alerts', Icons.notification_important_outlined),
          link('chat', 'Clinic Connect', Icons.forum_outlined),
          item('all', 'All workspaces', Icons.apps, false, onAll),
        ])),
        if (!folded && (clinic ?? 0) > 0)
          Padding(padding: const EdgeInsets.all(10), child: d.panel(
            Padding(padding: const EdgeInsets.all(8), child: Row(children: [
              d.iconTile(Icons.local_hospital_outlined, size: 32),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Clinic #$clinic', style: d.type(13, weight: FontWeight.w600)),
                Text('Doctor', style: d.meta),
              ])),
            ])), radius: 8)),
        d.rule(),
        if (MediaQuery.sizeOf(context).width >= 1140)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: item('fold', folded ? 'Expand sidebar' : 'Collapse sidebar',
            folded ? Icons.keyboard_double_arrow_right : Icons.keyboard_double_arrow_left,
            false, onFold)),
      ]),
    );
  }
}
