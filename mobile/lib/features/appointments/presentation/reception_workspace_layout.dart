part of 'role_gap_reception_workspace.dart';

// UI06: refined front desk design, using CSP's graphite/mint palette.
// This part renders existing server records; all transport and writes remain
// owned by RoleGapReceptionWorkspace and ReceptionSource.
const _canvas = PremiumWorkspaceTokens.legacyCanvas;
const _panel = PremiumWorkspaceTokens.legacyPanel;
const _shelf = PremiumWorkspaceTokens.legacyElevated;
const _selection = PremiumWorkspaceTokens.legacySelection;
const _rule = PremiumWorkspaceTokens.legacyBorder;
const _ink = PremiumWorkspaceTokens.legacyInk;
const _muted = PremiumWorkspaceTokens.legacySecondaryInk;
const _mint = PremiumWorkspaceTokens.legacyMint;
const _amber = Color(0xFFF3C080);

enum _AttendanceFilter {
  all('All loaded'), pending('Not checked in'), waiting('Waiting'), other('Other');
  const _AttendanceFilter(this.label);
  final String label;
  bool matches(AttendanceRecord record) => switch (this) {
    _AttendanceFilter.all => true,
    _AttendanceFilter.pending => record.state == 'not_checked_in',
    _AttendanceFilter.waiting => record.state == 'waiting',
    _AttendanceFilter.other => !const {'waiting', 'not_checked_in'}.contains(record.state),
  };
}

ThemeData _receptionTheme() {
  final colors = ColorScheme.fromSeed(
    seedColor: _mint, brightness: Brightness.dark,
  ).copyWith(primary: _mint, onPrimary: PremiumWorkspaceTokens.legacyOnMint, surface: _panel,
    onSurface: _ink, onSurfaceVariant: _muted, outline: _rule);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: const BorderSide(color: _rule),
  );
  return applyPremiumWorkspaceTheme(ThemeData(
    useMaterial3: true, colorScheme: colors,
    scaffoldBackgroundColor: _canvas, dividerColor: _rule,
    appBarTheme: const AppBarTheme(backgroundColor: _canvas,
      foregroundColor: _ink, surfaceTintColor: Colors.transparent),
    textTheme: const TextTheme(
      bodyMedium: TextStyle(fontSize: 14, height: 1.35),
      bodySmall: TextStyle(fontSize: 12, color: _muted, height: 1.35),
      titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      titleLarge: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: _canvas, isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: border, enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: _mint)),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      backgroundColor: _mint, foregroundColor: PremiumWorkspaceTokens.legacyOnMint,
      minimumSize: const Size(48, 44),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
      foregroundColor: _ink, minimumSize: const Size(48, 42),
      side: const BorderSide(color: _rule),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    )),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(
      foregroundColor: _ink, minimumSize: const Size(48, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    )),
  ));
}

String _statusLabel(String value) {
  final words = value.replaceAll('_', ' ');
  return words.isEmpty ? 'Unknown' : '${words[0].toUpperCase()}${words.substring(1)}';
}
String _utcTime(DateTime time) {
  final utc = time.toUtc();
  return '${utc.hour.toString().padLeft(2, '0')}:${utc.minute.toString().padLeft(2, '0')}';
}
String _utcFull(DateTime? time) {
  if (time == null) return 'Not recorded';
  final utc = time.toUtc();
  return '${utc.year}-${utc.month.toString().padLeft(2, '0')}-${utc.day.toString().padLeft(2, '0')} ${_utcTime(utc)} UTC';
}
String _waitText(int? seconds) {
  if (seconds == null) return 'Not known';
  if (seconds < 60) return '$seconds s';
  return '${seconds ~/ 60} min ${seconds % 60} s';
}
Widget _mutedText(BuildContext context, String text) => Text(text,
  style: TextStyle(color: workspaceTone(context, _muted), fontSize: 12, height: 1.35));
Widget _stack(List<Widget> children) => Column(
  mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
  children: children,
);
Widget _labelValue(BuildContext context, String label, String value) => _stack([
  _mutedText(context, label), const SizedBox(height: 5),
  Text(value, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
]);
Widget _statusPill(BuildContext context, String status) {
  final tone = switch (status) {
    'waiting' || 'schedule_changed_review' => workspaceTone(context, _amber),
    'confirmed' => workspaceTone(context, _mint),
    _ => workspaceTone(context, _muted),
  };
  return Align(alignment: Alignment.centerLeft, widthFactor: 1, child: Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(color: workspaceTone(context, _shelf),
      border: Border.all(color: workspaceTone(context, _rule)), borderRadius: BorderRadius.circular(6)),
    child: Text(_statusLabel(status),
      style: TextStyle(fontSize: 12, color: tone, height: 1.2)),
  ));
}

Widget _surface(BuildContext context, {required Widget header, required Widget content,
    Widget? footer, required bool bounded}) {
  final panel = Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(color: workspaceTone(context, _panel), borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 10),
      border: Border.all(color: workspaceTone(context, _rule))),
    child: Column(
      mainAxisSize: workspacePanelAxis(bounded),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.all(14), child: header),
        const Divider(height: 1),
        if (bounded) Flexible(fit: workspacePanelFit, child: SingleChildScrollView(
            primary: finalWorkspacePolishStaged ? false : null, child: content))
        else content,
        if (footer != null) ...[
          const Divider(height: 1),
          Padding(padding: const EdgeInsets.all(10), child: footer),
        ],
      ],
    ),
  );
  return bounded ? workspaceContentPanel(panel) : panel;
}

extension _ReceptionLayout on _RoleGapReceptionWorkspaceState {
  List<AttendanceRecord> get _visibleRows {
    final query = _pageSearch.text.trim().toLowerCase();
    return _attendance.where((row) =>
      _pageFilter.matches(row) &&
      (query.isEmpty || '${row.name} ${row.patient} ${row.id}'
        .toLowerCase().contains(query))).toList(growable: false);
  }

  Widget _navLink(String label, String path) => TextButton(
    onPressed: _ready ? () => unawaited(_openExisting(path)) : null,
    child: Text(label),
  );

  Widget _header() {
    final hasRouter = GoRouter.maybeOf(context) != null;
    final createAvailable = hasRouter &&
        context.dependOnInheritedWidgetOfExactType<AppointmentCreateQueueScope>() != null;
    final visit = _visit;
    return _stack([
      Wrap(
        alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12, runSpacing: 12,
        children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min, children: [
              Text('Attendance', style: TextStyle(fontSize: 27,
                fontWeight: FontWeight.w700, color: workspaceTone(context, _ink))),
              const SizedBox(height: 3),
              Text('Clinic-day check-in and room readiness', style: TextStyle(color: workspaceTone(context, _muted))),
            ]),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (hasRouter)
              OutlinedButton.icon(
                key: const ValueKey('reception-register'),
                onPressed: _ready ? () => unawaited(_openExisting('/patients/register')) : null,
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                label: const Text('Patient registration')),
            if (createAvailable)
              FilledButton.icon(
                key: const ValueKey('reception-create-request'),
                onPressed: _ready ? () => unawaited(_openExisting('/appointments/create')) : null,
                icon: const Icon(Icons.event_available_outlined, size: 18),
                label: const Text('New appointment request')),
          ]),
        ],
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: workspaceTone(context, _mint), width: 2))),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.fact_check_outlined, color: workspaceTone(context, _mint), size: 18), const SizedBox(width: 7),
              Text('Attendance', style: TextStyle(color: workspaceTone(context, _mint), fontWeight: FontWeight.w600)),
            ]),
          ),
          if (hasRouter) ...[
            _navLink('Patient appointments', visit == null
                ? '/appointments' : '/appointments/patient/${visit.patient}'),
            _navLink('Staff schedule', visit == null
                ? '/appointments' : '/appointments/staff/${visit.staff}'),
          ],
          TextButton(key: const ValueKey('reception-visitors'),
            onPressed: _ready ? _visitorsTab : null, child: const Text('Visitors')),
        ],
      ),
      const Divider(height: 1),
      const SizedBox(height: 8),
      // Current session/refresh feedback is not a synthetic status indicator.
      Text(_message, style: TextStyle(color: workspaceTone(context, _muted), fontSize: 12)),
      if (_busy) const Padding(padding: EdgeInsets.only(top: 6),
        child: LinearProgressIndicator()),
      if (_source.blocked) Padding(padding: const EdgeInsets.only(top: 6),
        child: Text('Writes locked for this session. Reconcile the server outcome before proceeding.',
          style: TextStyle(color: workspaceTone(context, _amber)))),
      const SizedBox(height: 12),
    ]);
  }

  Widget _worklistHeader() => _stack([
    Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10, runSpacing: 10, children: [
        Text('Attendance worklist', style: TextStyle(fontSize: 18,
          color: workspaceTone(context, _ink), fontWeight: FontWeight.w600)),
        OutlinedButton.icon(key: const ValueKey('reception-refresh'),
          onPressed: _ready ? () => unawaited(_load(_page)) : null,
          icon: const Icon(Icons.refresh, size: 17), label: const Text('Refresh')),
      ]),
    const SizedBox(height: 12),
    TextField(
      key: const ValueKey('reception-page-search'),
      controller: _pageSearch, enabled: _ready,
      onChanged: _queryChanged,
      decoration: const InputDecoration(
        prefixIcon: Icon(Icons.search, size: 18),
        labelText: 'Search loaded page',
        hintText: 'Patient name, patient ID or appointment ID',
      ),
    ),
    const SizedBox(height: 10),
    Wrap(spacing: 7, runSpacing: 7, children: [
      for (final filter in _AttendanceFilter.values)
        ChoiceChip(key: ValueKey('reception-filter-${filter.name}'),
          label: Text('${filter.label}  ${_attendance.where(filter.matches).length}'),
          selected: _pageFilter == filter,
          showCheckmark: false, selectedColor: workspaceTone(context, _selection),
          side: BorderSide(color: workspaceTone(context, _rule)),
          onSelected: _ready ? (_) => _filter(filter) : null),
    ]),
  ]);

  Widget _tableCell(Widget child, int flex) => Expanded(flex: flex,
    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 5), child: child));

  Widget _tableHeader() => Container(
    color: premiumWorkspaceThemeStaged ? workspaceTone(context, PremiumWorkspacePalette.header) : workspaceTone(context, _shelf),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 12),
    child: Row(children: [
      _tableCell(_mutedText(context, 'Time (UTC)'), 11),
      _tableCell(_mutedText(context, 'Patient'), 25),
      _tableCell(_mutedText(context, 'Appt ID'), 12),
      _tableCell(_mutedText(context, 'Status'), 16),
      _tableCell(_mutedText(context, 'Attendance'), 18),
      _tableCell(_mutedText(context, 'Room'), 11),
      _tableCell(_mutedText(context, 'Wait'), 13),
    ]),
  );

  Widget _patientName(AttendanceRecord row) => _stack([
    Text(row.name, style: const TextStyle(fontWeight: FontWeight.w600)),
    const SizedBox(height: 3), _mutedText(context, 'Patient #${row.patient}'),
  ]);

  Widget _row(AttendanceRecord row, bool table) {
    final selected = _visit?.id == row.id && _visit?.patient == row.patient;
    return Material(
      color: selected ? workspaceTone(context, _selection) : workspaceTone(context, _panel),
      child: InkWell(
        key: ValueKey('reception-row-${row.id}'),
        onTap: _ready ? () => unawaited(_pickVisit(row)) : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          decoration: BoxDecoration(border: Border(
            left: BorderSide(color: selected ? workspaceTone(context, _mint) : Colors.transparent, width: 3),
            bottom: BorderSide(color: workspaceTone(context, _rule)))),
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 9),
          child: table ? Row(children: [
            _tableCell(Tooltip(message: _utcFull(row.scheduled), child: Text(_utcTime(row.scheduled))), 11),
            _tableCell(_patientName(row), 25),
            _tableCell(Text('#${row.id}', style: TextStyle(color: workspaceTone(context, _muted))), 12),
            _tableCell(_statusPill(context, row.appointmentStatus), 16),
            _tableCell(_statusPill(context, row.state), 18),
            _tableCell(Text(row.room ?? '—'), 11),
            _tableCell(Text(_waitText(row.waiting)), 13),
          ]) : _stack([
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: _patientName(row)),
              const SizedBox(width: 10),
              Tooltip(message: _utcFull(row.scheduled),
                child: Text('${_utcTime(row.scheduled)} UTC')),
            ]),
            const SizedBox(height: 7),
            _mutedText(context, 'Appointment #${row.id} · Room ${row.room ?? "not assigned"}'),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 5, crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _statusPill(context, row.appointmentStatus), _statusPill(context, row.state),
                _mutedText(context, 'Wait: ${_waitText(row.waiting)}'),
              ]),
          ]),
        ),
      ),
    );
  }

  Widget _pageFooter() => Wrap(
    alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8, runSpacing: 6,
    children: [
      _mutedText(context, 'Page $_page · ${_visibleRows.length} of ${_attendance.length} loaded'),
      Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(key: const ValueKey('reception-prev-page'),
          tooltip: 'Previous page', onPressed: _ready && _page > 1
              ? () => unawaited(_load(_page - 1)) : null,
          icon: const Icon(Icons.chevron_left)),
        IconButton(key: const ValueKey('reception-next-page'),
          tooltip: 'Next page', onPressed: _ready && _next
              ? () => unawaited(_load(_page + 1)) : null,
          icon: const Icon(Icons.chevron_right)),
      ]),
    ],
  );

  Widget _worklist(bool bounded) => _surface(context,
    header: _worklistHeader(), bounded: bounded, footer: _pageFooter(),
    content: LayoutBuilder(builder: (context, constraints) {
      final table = constraints.maxWidth >= 660;
      final rows = _visibleRows;
      return _stack([
        if (table) _tableHeader(),
        if (rows.isEmpty) Padding(padding: const EdgeInsets.all(18),
          child: Text(_busy ? 'Loading server records…' :
              _attendance.isEmpty ? 'No authorized appointments on this page.' :
              'No appointments match the loaded-page filter.')),
        for (final row in rows) _row(row, table),
      ]);
    }),
  );

  Widget _detailValues(AttendanceRecord visit) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth >= 256
          ? (constraints.maxWidth - 12) / 2 : constraints.maxWidth;
      final values = <(String, String)>[
        ('Scheduled (UTC)', _utcFull(visit.scheduled)),
        ('Appointment ID', '#${visit.id}'),
        ('Staff ID', '#${visit.staff}'),
        ('Attendance', _statusLabel(visit.state)),
        ('Check-in', _utcFull(visit.checkedIn)),
        ('Room', visit.room ?? 'Not assigned'),
        ('Waiting', _waitText(visit.waiting)),
        ('Consultation start', _utcFull(visit.consultation)),
      ];
      return Wrap(spacing: 12, runSpacing: 12, children: [
        for (final pair in values)
          SizedBox(width: width, child: _stack([
            _labelValue(context, pair.$1, pair.$2), const SizedBox(height: 7),
            const Divider(height: 1),
          ])),
      ]);
    },
  );

  Widget _actionPanel(AttendanceRecord visit) {
    final action = _action;
    final available = visit.actions;
    if (available.isEmpty) {
      return Text('No documented attendance action is available for this record.',
        style: TextStyle(color: workspaceTone(context, _muted)));
    }
    final selectedAction = action != null && available.contains(action);
    final actionLabel = action == null ? '' : _statusLabel(action);
    final needsValue = selectedAction && action != 'check_in';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: workspaceTone(context, _shelf),
        border: Border.all(color: workspaceTone(context, _rule)), borderRadius: BorderRadius.circular(8)),
      child: _stack([
        _mutedText(context, 'Next step'),
        const SizedBox(height: 5),
        Text(selectedAction ? actionLabel : 'Select attendance action',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        if (available.length > 1 || !selectedAction) _actions(available),
        if (selectedAction) ...[
          if (needsValue) _field(_value, action == 'assign_room' ? 'Room label' : 'Reason',
            action == 'assign_room' ? 80 : 300),
          Material(
            type: MaterialType.transparency,
            child: _confirm('I verified the selected patient identity and reviewed this attendance action.'),
          ),
          FilledButton(key: const ValueKey('reception-confirm-action'),
            onPressed: _writable && _confirmed && (!needsValue || _value.text.trim().isNotEmpty)
                ? () => unawaited(_attendanceWrite()) : null,
            child: Text('Confirm ${actionLabel.toLowerCase()}')),
          const SizedBox(height: 8),
          _mutedText(context, 'Status changes only after verified server response.'),
        ],
      ]),
    );
  }

  Widget _detail(bool bounded) {
    final visit = _visit;
    return _surface(context,
      bounded: bounded,
      header: const Text('Selected appointment', style: TextStyle(
        fontSize: 18, fontWeight: FontWeight.w600)),
      content: Padding(padding: const EdgeInsets.all(14), child: visit == null
          ? _stack([
            Icon(Icons.person_search_outlined, size: 36, color: workspaceTone(context, _muted)),
            const SizedBox(height: 12),
            const Text('Select an appointment', textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text('Choose an exact row to read the server record and review attendance actions.',
              textAlign: TextAlign.center, style: TextStyle(color: workspaceTone(context, _muted), fontSize: 13)),
          ]) : _stack([
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CircleAvatar(backgroundColor: workspaceTone(context, _selection), foregroundColor: workspaceTone(context, _mint),
                child: const Icon(Icons.person_outline)),
              const SizedBox(width: 12),
              Expanded(child: _stack([
                Text(visit.name, key: const ValueKey('reception-selected-name'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                _mutedText(context, 'Patient #${visit.patient} · revision ${visit.revision}'),
              ])),
            ]),
            const SizedBox(height: 12), _statusPill(context, visit.appointmentStatus),
            const SizedBox(height: 12), const Divider(height: 1),
            const SizedBox(height: 12), _detailValues(visit),
            const SizedBox(height: 16), _actionPanel(visit),
          ])),
    );
  }

  Widget _attendanceWorkspace() => Scaffold(
    key: const ValueKey('reception-workspace-staged'),
    appBar: AppBar(title: Text('Reception · Clinic #$_clinicId', maxLines: 1,
      overflow: TextOverflow.ellipsis)),
    body: SafeArea(child: LayoutBuilder(builder: (context, constraints) {
      // Compact windows and phones scroll as one page. Desktop worklist and
      // detail each get their own bounded scroll region.
      final wide = constraints.maxWidth >= 1100 && constraints.maxHeight >= 670 &&
          MediaQuery.textScalerOf(context).scale(14) <= 18;
      final padding = EdgeInsets.all(constraints.maxWidth < 600 ? 12 : 18);
      if (!wide) {
        return SingleChildScrollView(controller: _outerScroll, padding: padding, child: _stack([
          _header(),
          if (_visit != null) ...[_detail(false), const SizedBox(height: 12)],
          _worklist(false),
          if (_visit == null) ...[const SizedBox(height: 12), _detail(false)],
        ]));
      }
      return Padding(padding: padding, child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 7, child: _worklist(true)),
              const SizedBox(width: 14),
              Expanded(flex: 3, child: _detail(true)),
            ])),
        ],
      ));
    })),
  );
}
