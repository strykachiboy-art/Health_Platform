part of 'ward_dashboard_screen.dart';

// UI05: the approved Pharmacy-derived graphite / mint nursing workstation.
// Layout only: WardDashboardRemoteDataSource owns reads, the admission
// workflow owns all mutation preflight, confirmation, receipt and replay gates.
const _canvas = PremiumWorkspaceTokens.legacyCanvas;
const _panel = PremiumWorkspaceTokens.legacyPanel;
const _shelf = PremiumWorkspaceTokens.legacyElevated;
const _selectedSurface = PremiumWorkspaceTokens.legacySelection;
const _rule = PremiumWorkspaceTokens.legacyBorder;
const _ink = PremiumWorkspaceTokens.legacyInk;
const _muted = PremiumWorkspaceTokens.legacySecondaryInk;
const _mint = PremiumWorkspaceTokens.legacyMint;
const _amber = Color(0xFFF3C080);
const _occupied = Color(0xFF9AAFC0);
const _maintenance = Color(0xFF899893);

ThemeData _nursingTheme() {
  final colors = ColorScheme.fromSeed(
    seedColor: _mint, brightness: Brightness.dark,
  ).copyWith(primary: _mint, onPrimary: PremiumWorkspaceTokens.legacyOnMint, surface: _panel,
    onSurface: _ink, onSurfaceVariant: _muted, outline: _rule);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(7),
    borderSide: const BorderSide(color: _rule),
  );
  return applyPremiumWorkspaceTheme(ThemeData(
    useMaterial3: true, colorScheme: colors,
    scaffoldBackgroundColor: _canvas,
    dividerColor: _rule,
    textTheme: const TextTheme(
      bodyMedium: TextStyle(fontSize: 13, height: 1.35),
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
      minimumSize: const Size(48, 42),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
      foregroundColor: _ink, minimumSize: const Size(48, 40),
      side: const BorderSide(color: _rule),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    )),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(
      foregroundColor: _ink,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    )),
  ));
}

Color _statusColor(BuildContext context, WardBedStatus status) => switch (status) {
  WardBedStatus.available => workspaceTone(context, _mint),
  WardBedStatus.occupied => workspaceTone(context, _occupied),
  WardBedStatus.reserved => workspaceTone(context, _amber),
  WardBedStatus.maintenance => workspaceTone(context, _maintenance),
};

IconData _statusIcon(WardBedStatus status) => switch (status) {
  WardBedStatus.available => Icons.check_circle_outline,
  WardBedStatus.occupied => Icons.bed_outlined,
  WardBedStatus.reserved => Icons.bookmark_outline,
  WardBedStatus.maintenance => Icons.build_outlined,
};

Widget _column(List<Widget> children) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: children,
);

Widget _frame(BuildContext context, {required Widget header, required Widget body, Widget? footer,
    required bool bounded}) {
  final content = Padding(padding: const EdgeInsets.all(12), child: body);
  final panel = Container(
    decoration: BoxDecoration(color: workspaceTone(context, _panel),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: workspaceTone(context, _rule))),
    child: Column(
      mainAxisSize: workspacePanelAxis(bounded),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.all(14), child: header),
        const Divider(height: 1),
        if (bounded)
          Flexible(fit: workspacePanelFit, child: SingleChildScrollView(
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

Widget _mutedText(BuildContext context, String text) => Text(text,
  style: TextStyle(color: workspaceTone(context, _muted), fontSize: 12, height: 1.4));

extension _NursingLayout on _WardDashboardScreenState {
  void _openNursing(int index) {
    if (!_nursingView || _dockBusy || _loadingWards || _wards == null ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    final source = widget.dataSource;
    final child = switch (index) {
      1 => WardAdmissionsTransfersScreen(
        problemSource: widget.problemSource, dataSource: _clinicalSource),
      2 => NursingCarePlansTasksScreen(
        problemSource: widget.problemSource,
        dataSource: NursingCarePlanTaskRemoteDataSource(
          apiClient: source.apiClient, loadSession: source.loadSession,
          sessionNavigationGuard: source.sessionNavigationGuard)),
      3 => NursingNotesScreen(dataSource: NursingNoteWorkflowRemoteDataSource(
        apiClient: source.apiClient, loadSession: source.loadSession,
        sessionNavigationGuard: source.sessionNavigationGuard)),
      4 => NursingHandoffsCareTeamScreen(
        dataSource: NursingHandoffCareTeamRemoteDataSource(
          apiClient: source.apiClient, loadSession: source.loadSession,
          sessionNavigationGuard: source.sessionNavigationGuard)),
      _ => const SizedBox.shrink(),
    };
    if (index < 1 || index > 4) {
      return;
    }
    unawaited(_openWorkflow(MaterialPageRoute<void>(
      builder: (_) => Theme(data: workspaceThemeFor(context, _nursingTheme()), child: child),
    )));
  }

  void _home(BuildContext context) {
    if (_dockBusy) return;
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go('/home');
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Widget _top(BuildContext context) => _column([
    Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(color: workspaceTone(context, _panel),
        border: Border(bottom: BorderSide(color: workspaceTone(context, _rule)))),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8, runSpacing: 6,
        children: [
          Text('Clinic #$_nursingClinicId',
            style: const TextStyle(fontWeight: FontWeight.w600)),
          Wrap(
            spacing: 6, runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('ui05-home'),
                onPressed: !_dockBusy &&
                    (GoRouter.maybeOf(context) != null ||
                        Navigator.of(context).canPop()) ? () => _home(context) : null,
                icon: const Icon(Icons.home_outlined, size: 18),
                label: const Text('Home')),
              OutlinedButton.icon(
                key: const ValueKey('p23e-b-refresh'),
                onPressed: _dockBusy || _loadingWards ? null : () =>
                  _loadWards(page: _wards?.page ?? 1, selectedId: _selected?.id),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Refresh')),
              const Text('Nurse session'),
            ],
          ),
        ],
      ),
    ),
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Wrap(
        spacing: 12, runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Nursing workspace', key: ValueKey('ui05-workspace-title'),
            style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
          _mutedText(context, 'Wards & beds'),
        ],
      ),
    ),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Wrap(
        spacing: 4, runSpacing: 4,
        children: [
          Container(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: workspaceTone(context, _mint), width: 2))),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Text('Bed board',
              style: TextStyle(color: workspaceTone(context, _ink), fontWeight: FontWeight.w600))),
          for (final entry in <(String, String, int)>[
            ('Admissions & transfers', 'p23e-c-open', 1),
            ('Care plans & tasks', 'p23e-d-open', 2),
            ('Nursing notes', 'p23e-e-open', 3),
            ('Handoffs & care team', 'p23e-f-open', 4),
          ])
            TextButton(
              key: ValueKey(entry.$2),
              onPressed: _dockBusy || _loadingWards || _wards == null ? null : () => _openNursing(entry.$3),
              child: Text(entry.$1)),
        ],
      ),
    ),
    const Divider(height: 1),
  ]);

  Widget _pager<T>(WardPage<T> page, String kind,
      VoidCallback? prev, VoidCallback? next) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 4, runSpacing: 4,
    children: [
      _mutedText(context, 'Page ${page.page} · ${page.total} total'),
      Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          key: ValueKey('p23e-b-$kind-prev'),
          tooltip: 'Previous $kind',
          onPressed: page.hasPrevious && !_dockBusy ? prev : null,
          icon: const Icon(Icons.chevron_left)),
        IconButton(
          key: ValueKey('p23e-b-$kind-next'),
          tooltip: 'Next $kind',
          onPressed: page.hasNext && !_dockBusy ? next : null,
          icon: const Icon(Icons.chevron_right)),
      ]),
    ],
  );

  Widget _wardList(bool bounded) {
    final wards = _wards;
    final filter = _wardFilter.trim().toLowerCase();
    final visible = wards?.items.where((ward) =>
      ward.name.toLowerCase().contains(filter) ||
      _kind(ward.kind).toLowerCase().contains(filter) ||
      '${ward.id}'.contains(filter)).toList() ?? const <WardRecord>[];
    return _frame(context, bounded: bounded,
      header: _column([
        const Text('Wards', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        TextFormField(
          key: ValueKey('ui05-ward-filter-$_wardsGeneration'),
          initialValue: _wardFilter,
          enabled: !_dockBusy && !_loadingWards,
          onChanged: _changeWardFilter,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search, size: 19), hintText: 'Filter this page'),
        ),
      ]),
      body: _column([
        if (_loadingWards) const LinearProgressIndicator(),
        if (_wardError != null) Text(_wardError!,
          key: const ValueKey('p23e-b-ward-error')),
        if (!_loadingWards && wards != null && wards.items.isEmpty)
          const Text('No wards returned for this clinic.'),
        if (wards != null && wards.items.isNotEmpty && visible.isEmpty)
          const Text('No wards on this page match the filter.'),
        for (final ward in visible)
          Padding(padding: const EdgeInsets.only(bottom: 6),
            child: _wardTile(ward)),
      ]),
      footer: wards == null ? null : _pager(wards, 'wards',
        () => _loadWards(page: wards.page - 1),
        () => _loadWards(page: wards.page + 1)),
    );
  }

  Widget _wardTile(WardRecord ward) {
    final selected = _selected?.id == ward.id;
    return Semantics(
      selected: selected, button: true,
      child: Material(
        color: selected ? workspaceTone(context, _selectedSurface) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: BorderSide(color: selected ? workspaceTone(context, _mint) : Colors.transparent)),
        child: InkWell(
          key: ValueKey('p23e-b-ward-${ward.id}'),
          onTap: _dockBusy ? null : () => _selectWard(ward),
          borderRadius: BorderRadius.circular(7),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: _column([
                Text(ward.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                _mutedText(context, '${_kind(ward.kind)} · Capacity ${ward.capacity}'),
                _mutedText(context, 'Ward ID: ${ward.id}'),
              ])),
              if (selected) Icon(Icons.check, size: 17, color: workspaceTone(context, _mint)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _bedBoard(bool bounded) {
    final selected = _selected;
    final occupancy = _occupancy;
    final beds = _beds;
    return _frame(context, bounded: bounded,
      header: _column([
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8, runSpacing: 4,
          children: [
            Text(selected == null ? 'Bed board' : '${selected.name} · Bed board',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            if (_boardStale)
              Text('Refresh required', style: TextStyle(color: workspaceTone(context, _amber)))
            else if (occupancy != null) _mutedText(context, 'Server readback'),
          ],
        ),
        if (occupancy != null) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 10, runSpacing: 6, children: [
            _mutedText(context, '${occupancy.totalBeds} configured'),
            _count(WardBedStatus.occupied, occupancy.occupied),
            _count(WardBedStatus.available, occupancy.available),
            _count(WardBedStatus.reserved, occupancy.reserved),
            _count(WardBedStatus.maintenance, occupancy.maintenance),
          ]),
        ],
        const SizedBox(height: 10),
        Wrap(spacing: 12, runSpacing: 6, children: [
          for (final status in WardBedStatus.values)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(_statusIcon(status), size: 15, color: _statusColor(context, status)),
              const SizedBox(width: 4), _mutedText(context, _bedLabel(status)),
            ]),
        ]),
      ]),
      body: _column([
        if (selected == null)
          const Text('Select a ward to view its beds.'),
        if (_loadingDetail) const LinearProgressIndicator(
          key: ValueKey('p23e-b-loading-beds')),
        if (_detailError != null) ...[
          Text(_detailError!, key: const ValueKey('p23e-b-bed-error')),
          if (selected != null)
            TextButton(
              key: const ValueKey('p23e-b-retry-beds'),
              onPressed: _dockBusy ? null : () => _selectWard(selected),
              child: const Text('Retry bed read')),
        ],
        if (beds != null && beds.items.isEmpty) const Text('No beds on this page.'),
        if (beds != null && beds.items.isNotEmpty)
          LayoutBuilder(builder: (context, bounds) {
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final width = bounds.maxWidth;
            final columns = scale > 1.35 ? 1 :
                width >= 600 ? 4 : width >= 450 ? 3 : width >= 280 ? 2 : 1;
            final tileWidth = (width - 10 * (columns - 1)) / columns;
            return Wrap(spacing: 10, runSpacing: 10, children: [
              for (final bed in beds.items)
                SizedBox(width: tileWidth, child: _bedTile(bed)),
            ]);
          }),
      ]),
      footer: beds == null || selected == null ? null : _column([
        _pager(beds, 'beds',
          () => _selectWard(selected, bedPage: beds.page - 1),
          () => _selectWard(selected, bedPage: beds.page + 1)),
        _mutedText(context, 'Occupant identity is not shown on the bed board.'),
      ]),
    );
  }

  Widget _count(WardBedStatus status, int count) =>
    Text('${_bedLabel(status)}: $count',
      style: TextStyle(color: _statusColor(context, status), fontSize: 12));

  Widget _bedTile(WardBedRecord bed) {
    final selected = _selectedBed?.id == bed.id;
    final color = _statusColor(context, bed.status);
    return Semantics(
      selected: selected, button: true,
      child: Material(
        color: selected ? workspaceTone(context, _selectedSurface) : workspaceTone(context, _shelf),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: selected ? workspaceTone(context, _mint) : workspaceTone(context, _rule), width: selected ? 1.5 : 1)),
        child: InkWell(
          key: ValueKey('p23e-b-bed-${bed.id}'),
          onTap: _dockBusy || _boardStale ? null : () => _chooseBoardBed(bed),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            constraints: const BoxConstraints(minHeight: 90),
            padding: const EdgeInsets.all(12),
            child: _column([
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Text('Bed ${bed.number}',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
                Icon(_statusIcon(bed.status), size: 17, color: color),
              ]),
              const SizedBox(height: 4),
              _mutedText(context, 'Bed ID: ${bed.id}'),
              const SizedBox(height: 9),
              Text(_bedLabel(bed.status), style: TextStyle(color: color, fontSize: 12)),
              if (selected) Text('Selected',
                style: TextStyle(color: workspaceTone(context, _mint), fontSize: 11)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _dock(bool bounded) {
    final bed = _selectedBed;
    final ward = _selected;
    return _frame(context, bounded: bounded,
      header: _column([
        _mutedText(context, 'SELECTED BED'),
        const SizedBox(height: 6),
        Text(bed == null ? 'No bed selected' : 'Bed ${bed.number}',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        if (ward != null) _mutedText(context, ward.name),
        if (bed != null) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(_statusIcon(bed.status), color: _statusColor(context, bed.status), size: 17),
            const SizedBox(width: 6),
            Expanded(child: Text(_boardStale ? 'Previous read · refresh required' :
                _bedLabel(bed.status), style: TextStyle(color:
                  _boardStale ? workspaceTone(context, _amber) : _statusColor(context, bed.status)))),
          ]),
        ],
      ]),
      body: _column([
        if (_clinicalSource.writeAttempted)
          Padding(padding: const EdgeInsets.only(bottom: 10),
            child: Text('A clinical write was attempted. Reconcile with the server. '
              'Further writes remain locked.', style: TextStyle(color: workspaceTone(context, _amber)))),
        if (bed == null || ward == null)
          const Text('Choose an exact bed on the board to start an admission review.')
        else
          WardAdmissionsTransfersScreen(
            key: _dockKey,
            dataSource: _clinicalSource,
            problemSource: widget.problemSource,
            boardBed: bed,
            boardUserId: _nursingUserId,
            boardClinicId: _nursingClinicId,
            onBoardInteraction: _boardInteraction,
            onOpenNotes: () => _openNursing(3),
            onOpenCare: () => _openNursing(2),
            onOpenHandoff: () => _openNursing(4),
          ),
      ]),
    );
  }

  Widget _nursingLayout(BuildContext context) {
    return Theme(data: workspaceThemeFor(context, _nursingTheme()), child: PopScope<Object?>(
      canPop: !_dockBusy,
      child: Scaffold(
        key: const ValueKey('ui05-nursing-workspace'),
        body: SafeArea(child: LayoutBuilder(builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final wide = bounds.maxWidth >= 1160 && bounds.maxHeight >= 540 && scale <= 1.35;
          if (!wide) {
            return SingleChildScrollView(
              key: const ValueKey('ui05-narrow-scroll'),
              child: _column([
                _top(context),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: _column([
                    _wardList(false), const SizedBox(height: 12),
                    _bedBoard(false), const SizedBox(height: 12),
                    _dock(false),
                  ]),
                ),
              ]),
            );
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              width: 64,
              decoration: BoxDecoration(
                color: premiumWorkspaceThemeStaged ? workspaceTone(context, PremiumWorkspacePalette.rail) : workspaceTone(context, _panel),
                border: Border(right: BorderSide(color: workspaceTone(context, _rule)))),
              child: Column(children: [
                const SizedBox(height: 12),
                const Text('CSP', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 20),
                IconButton(tooltip: 'Home',
                  onPressed: _dockBusy || (GoRouter.maybeOf(context) == null &&
                      !Navigator.of(context).canPop()) ? null : () => _home(context),
                  icon: const Icon(Icons.home_outlined)),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: workspaceTone(context, _selectedSurface),
                    borderRadius: BorderRadius.circular(7)),
                  child: Tooltip(message: 'Nursing workspace',
                    child: Icon(Icons.medical_services_outlined, color: workspaceTone(context, _mint)))),
              ]),
            ),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _top(context),
                Expanded(child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    SizedBox(width: bounds.maxWidth >= 1400 ? 270 : 220,
                      child: _wardList(true)),
                    const SizedBox(width: 12),
                    Expanded(child: _bedBoard(true)),
                    const SizedBox(width: 12),
                    SizedBox(width: bounds.maxWidth >= 1400 ? 320 : 290,
                      child: _dock(true)),
                  ]),
                )),
              ],
            )),
          ]);
        })),
      ),
    ));
  }
}
