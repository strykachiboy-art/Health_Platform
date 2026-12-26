import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import '../data/rad01_f1_source.dart';
import '../data/rad01_integration_contract.dart';

/// Presentation switch only. F1's existing role, session, station and capability
/// checks are still required, and F2/F3 retain their independent switches.
const rad01WorkstationUiStaged = rad01F1Staged &&
    bool.fromEnvironment('CSP_RADIOLOGY_WORKSTATION_UI_STAGED', defaultValue: false);

/// UI02-A: an authorized planning snapshot, not a diagnostic image viewer.
/// All data and operational callbacks are supplied by the existing F1 state.
class Rad01WorkstationShell extends StatefulWidget {
  const Rad01WorkstationShell({
    super.key,
    required this.connected,
    required this.busy,
    required this.writesHeld,
    required this.clinicId,
    required this.rows,
    required this.selected,
    required this.controls,
    required this.actions,
    required this.page,
    required this.hasNext,
    required this.onRefresh,
    required this.onPrevious,
    required this.onNext,
    required this.onSelect,
    this.notice,
  });

  final bool connected, busy, writesHeld, hasNext;
  final int? clinicId;
  final int page;
  final List<Rad01ExamRow> rows;
  final Rad01ExamRow? selected;
  final List<Widget> controls;
  final Widget? actions;
  final VoidCallback? onRefresh, onPrevious, onNext;
  final ValueChanged<Rad01ExamRow>? onSelect;
  final String? notice;

  @override
  State<Rad01WorkstationShell> createState() => _Rad01WorkstationShellState();
}

class _Rad01WorkstationShellState extends State<Rad01WorkstationShell> {
  final _search = TextEditingController();
  final _compactScroll = ScrollController();
  String _query = '';
  bool _showDetail = false;

  @override
  void didUpdateWidget(covariant Rad01WorkstationShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.connected || !identical(oldWidget.rows, widget.rows) ||
        oldWidget.page != widget.page || oldWidget.clinicId != widget.clinicId) {
      _search.clear();
      _query = '';
    }
    if (!widget.connected || widget.selected == null) {
      _showDetail = false;
    }
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _compactScroll.hasClients) {
        _compactScroll.jumpTo(0);
      }
    });
  }

  @override
  void dispose() {
    _compactScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  static const _surface = PremiumWorkspaceTokens.radPanel;
  static const _edge = PremiumWorkspaceTokens.radBorder;
  static const _accent = PremiumWorkspaceTokens.radMint;
  static const _background = PremiumWorkspaceTokens.radCanvas;

  ThemeData _theme() => applyPremiumWorkspaceTheme(ThemeData(
    useMaterial3: true,
    colorScheme: const ColorScheme.dark(
      primary: _accent,
      onPrimary: PremiumWorkspaceTokens.radOnMint,
      secondary: PremiumWorkspaceTokens.radSecondaryInk,
      surface: _surface,
      onSurface: PremiumWorkspaceTokens.radInk,
      onSurfaceVariant: PremiumWorkspaceTokens.radMutedText,
      outline: PremiumWorkspaceTokens.radMuted,
      outlineVariant: _edge,
      primaryContainer: PremiumWorkspaceTokens.radSelection,
      onPrimaryContainer: PremiumWorkspaceTokens.radMintInk,
      error: Color(0xffffb4ab),
    ),
    scaffoldBackgroundColor: _background,
    visualDensity: VisualDensity.compact,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      isDense: true,
    ),
  ));

  Widget _panel(List<Widget> children, {Color color = _surface}) => Container(
    decoration: BoxDecoration(
      color: workspaceTone(context, color),
      border: Border.all(color: workspaceTone(context, _edge)),
      borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 10),
    ),
    padding: const EdgeInsets.all(12),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
  );

  Widget _heading(String label) => Text(label, style: TextStyle(
    fontSize: 16, fontWeight: FontWeight.w600, color: workspaceTone(context, PremiumWorkspaceTokens.radInk),
  ));

  Widget _header() => _panel([
    Wrap(spacing: 12, runSpacing: 8, alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center, children: [
      if (widget.connected && widget.clinicId != null)
        Text('Clinic #${widget.clinicId} · Assigned examination workspace')
      else
        const Text('No verified radiology session'),
      OutlinedButton.icon(
        key: const ValueKey('rad01-ui02-refresh'),
        onPressed: widget.busy ? null : widget.onRefresh,
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh authenticated session'),
      ),
    ]),
    const SizedBox(height: 8),
    Text('SYNTHETIC TEST ONLY — NOT FOR DIAGNOSIS, CLINICAL SIGNATURE OR CHART RELEASE',
      key: const ValueKey('rad01-f1-boundary'),
      style: TextStyle(color: workspaceTone(context, const Color(0xffffd69e)), fontWeight: FontWeight.w600),
    ),
    if (widget.busy) ...[const SizedBox(height: 8), const LinearProgressIndicator()],
    if (widget.notice != null) ...[
      const SizedBox(height: 8),
      Text(widget.notice!, key: const ValueKey('rad01-f1-notice')),
    ],
    if (widget.writesHeld) const Text('Writes held. No automatic replay.'),
  ]);

  List<Rad01ExamRow> _visibleRows() {
    if (!widget.connected) {
      return const [];
    }
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) {
      return widget.rows;
    }
    return widget.rows.where((r) => [r.label, r.modality, r.status,
      '${r.patientId}', '${r.examId}', '${r.orderId}', r.stationCode ?? '',
    ].any((value) => value.toLowerCase().contains(q))).toList(growable: false);
  }

  Widget _queue() {
    final rows = _visibleRows();
    return _panel([
      _heading('Assigned examinations'),
      const SizedBox(height: 12),
      if (widget.connected) ...widget.controls,
      if (widget.connected) ...[
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('rad01-ui02-search'),
          controller: _search,
          enabled: !widget.busy && widget.rows.isNotEmpty,
          maxLength: 100,
          onChanged: (value) => setState(() => _query = value),
          decoration: const InputDecoration(
            labelText: 'Filter loaded exams', hintText: 'Exam, patient ID, modality',
            prefixIcon: Icon(Icons.search), counterText: '',
          ),
        ),
        const SizedBox(height: 8),
        Text('${rows.length} of ${widget.rows.length} exams on page ${widget.page}',
          key: const ValueKey('rad01-ui02-page-count')),
        const SizedBox(height: 8),
        if (rows.isEmpty)
          Text(widget.rows.isEmpty ? 'No verified exams loaded.' : 'No matches on this page.'),
        for (final exam in rows) ...[
          _examTile(exam),
          const SizedBox(height: 6),
        ],
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton(onPressed: widget.busy || widget.page <= 1 ? null : widget.onPrevious,
            child: const Text('Previous page')),
          OutlinedButton(onPressed: widget.busy || !widget.hasNext ? null : widget.onNext,
            child: const Text('Next page')),
        ]),
      ],
      if (!widget.connected) const Text('Connect an authorized session to read assigned exams.'),
    ]);
  }

  Widget _examTile(Rad01ExamRow exam) {
    final active = identical(exam, widget.selected);
    return Material(
      color: active ? workspaceTone(context, PremiumWorkspaceTokens.radSelection) : workspaceTone(context, PremiumWorkspaceTokens.radIdleSurface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: active ? workspaceTone(context, _accent) : workspaceTone(context, _edge)),
      ),
      child: Semantics(selected: active, button: true, child: InkWell(
        key: ValueKey('rad01-ui02-exam-${exam.examId}'),
        borderRadius: BorderRadius.circular(6),
        onTap: widget.busy || widget.onSelect == null ? null : () {
          widget.onSelect!(exam);
          setState(() => _showDetail = true);
          _scrollToTop();
        },
        child: Padding(padding: const EdgeInsets.all(10), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 4, children: [
            Text(exam.modality.toUpperCase(), style: TextStyle(color: workspaceTone(context, _accent), fontWeight: FontWeight.w600)),
            Text(exam.status),
          ]),
          const SizedBox(height: 4),
          Text(exam.label, maxLines: 2, overflow: TextOverflow.ellipsis),
          Text('Exam #${exam.examId} · Patient #${exam.patientId}'),
          if (exam.scheduledAtClinic != null)
            Text('${exam.scheduledAtClinic} · ${exam.clinicTimezone}', maxLines: 2, overflow: TextOverflow.ellipsis),
        ])),
      )),
    );
  }

  Widget _contextPanel(Rad01ExamRow? selected) => _panel([
    _heading('Exam context'),
    const SizedBox(height: 12),
    if (selected == null) const Text('Select an assigned exam to view its verified reference.'),
    if (selected != null) ...[
      Text(selected.label, key: const ValueKey('rad01-ui02-selected-exam'),
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Text('Exam #${selected.examId} · ${selected.modality.toUpperCase()} · ${selected.status}'),
      Text('Patient #${selected.patientId} · Clinic #${selected.clinicId}'),
      Text('Order #${selected.orderId} · v${selected.orderVersion}'),
      Text('Exam version ${selected.examVersion}'),
      if (selected.admissionId != null) Text('Admission #${selected.admissionId}'),
      if (selected.consultationId != null) Text('Consultation #${selected.consultationId}'),
      if (selected.stationCode != null) Text('Station ${selected.stationCode}'),
      if (selected.scheduledAtClinic != null)
        Text('${selected.scheduledAtClinic} · ${selected.clinicTimezone}'),
      Text('Server scope: ${selected.capability.name}'),
    ],
    const SizedBox(height: 12),
    Container(
      key: const ValueKey('rad01-ui02-held-image'),
      constraints: const BoxConstraints(minHeight: 176),
      decoration: BoxDecoration(color: const Color(0xff070d0c), border: Border.all(color: workspaceTone(context, _edge)),
        borderRadius: BorderRadius.circular(8)),
      padding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center,
        children: [const Icon(Icons.image_not_supported_outlined, size: 40, color: PremiumWorkspaceTokens.radMutedText),
          const SizedBox(height: 8), const Text('Image view held in planning', textAlign: TextAlign.center, style: TextStyle(color: PremiumWorkspaceTokens.radInk)),
          const Text('This workspace does not load or render diagnostic pixels.', textAlign: TextAlign.center, style: TextStyle(color: PremiumWorkspaceTokens.radInk)),
        ]),
    ),
  ]);

  Widget _operations(Rad01ExamRow? selected) => _panel([
    _heading('Planning and operations'),
    const SizedBox(height: 12),
    if (selected == null) const Text('No exam selected.'),
    if (selected != null && widget.actions != null) widget.actions!,
    if (selected != null && widget.actions == null) const Text('No available actions for this selection.'),
    const SizedBox(height: 12),
    const Text('Diagnostic use, clinical signing and chart release are held. Existing staged operations verify permissions separately.'),
  ]);

  Widget _scroll(Widget child) => SingleChildScrollView(child: child);

  @override
  Widget build(BuildContext context) {
    final selected = widget.connected ? widget.selected : null;
    return Theme(data: workspaceThemeFor(context, _theme()), child: Scaffold(
      key: const ValueKey('rad01-ui02-workstation'),
      appBar: AppBar(title: const Text('Radiology workstation')),
      body: SafeArea(child: LayoutBuilder(builder: (context, constraints) {
        final split = constraints.maxWidth >= 760 && constraints.maxHeight >= 560 &&
            MediaQuery.textScalerOf(context).scale(14) <= 20;
        final wide = constraints.maxWidth >= 1160 && split;
        if (!split) {
          return SingleChildScrollView(controller: _compactScroll, padding: const EdgeInsets.all(10), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _header(), const SizedBox(height: 10),
            if (_showDetail && selected != null) ...[
              OutlinedButton.icon(key: const ValueKey('rad01-ui02-back-to-queue'),
                onPressed: widget.busy ? null : () {
                  setState(() => _showDetail = false);
                  _scrollToTop();
                },
                icon: const Icon(Icons.arrow_back), label: const Text('Back to assigned exams')),
              const SizedBox(height: 10), _contextPanel(selected),
              const SizedBox(height: 10), _operations(selected),
            ] else ...[_queue(), const SizedBox(height: 10), _contextPanel(null)],
          ]));
        }
        return Padding(padding: const EdgeInsets.all(12), child: Column(children: [
          _header(), const SizedBox(height: 10),
          Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 3, child: _scroll(_queue())),
            const SizedBox(width: 10),
            if (wide) ...[
              Expanded(flex: 4, child: _scroll(_contextPanel(selected))),
              const SizedBox(width: 10),
              Expanded(flex: 3, child: _scroll(_operations(selected))),
            ] else Expanded(flex: 5, child: _scroll(Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _contextPanel(selected), const SizedBox(height: 10), _operations(selected),
            ]))),
          ])),
        ]));
      })),
    ));
  }
}
