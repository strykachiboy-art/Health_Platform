import 'dart:async';

import 'package:flutter/material.dart';
import '../../printing/data/clinic_print_service.dart';
import '../../printing/presentation/clinic_print_action.dart';
import '../data/rad01_f1_source.dart';
import '../data/rad01_integration_contract.dart';
import 'rad01_reporting_shell.dart';

/// One scoped task at a time. Session changes permanently retire this screen.
class Rad01F3Workspace extends StatefulWidget {
  const Rad01F3Workspace({super.key, required this.source, this.patientId, this.orderId,
    this.meetingId, this.session, this.exam, this.safety = false});
  final Rad01F1Source source;
  final int? patientId, orderId, meetingId;
  final Rad01F1Session? session;
  final Rad01ExamRow? exam;
  final bool safety;

  @override
  State<Rad01F3Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Rad01F3Workspace> with WidgetsBindingObserver {
  late final int _revision;
  int _generation = 0;
  bool _busy = false, _retired = false, _masked = false;
  String? _notice, _pending;
  Rad01F1Session? _staff;
  Rad01Recipient? _recipient;
  Rad01SelectionPage? _records;
  Rad01Result? _result;
  Rad01CopyPreview? _preview;
  List<Rad01CopySummary>? _copies;
  Rad01Copy? _copy;
  Rad01Meeting? _meeting;
  Rad01Reference? _selection;
  final _scroll = ScrollController();

  static const _labels = {
    'normal':'Classify as non-critical','critical':'Classify as critical',
    'acknowledge':'Acknowledge critical result','escalate':'Escalate to the configured doctor',
    'chart-decision':'Record staged chart decision','copy':'Issue this patient copy',
    'withdraw-copy':'Withdraw patient copy','withdraw-chart':'Withdraw chart decision and any active copy',
    'attach':'Attach exam reference',
  };

  bool get _valid => mounted && !_retired && rad01F3Staged &&
      widget.source.guard.canAccessProtectedRoutes && widget.source.guard.revision == _revision;
  bool get _ready => _valid && !_busy && !_masked;
  bool get _write => _ready && !widget.source.writesHeld;
  bool get _patient => widget.patientId == null && widget.meetingId == null && widget.exam == null;
  String get _title => _patient ? 'My imaging copies' : widget.meetingId != null ?
      'Meeting references' : widget.exam == null ? 'Imaging history' :
      widget.safety ? 'Safety withdrawal' : 'Result review';

  @override
  void initState() {
    super.initState();
    _revision = widget.source.guard.revision;
    widget.source.guard.addListener(_retire);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  void _wipe() {
    _pending = null;
    _selection = null;
    _records = null;
    _copies = null;
    _result = null;
    _preview = null;
    _meeting = null;
    _copy = null;
    _notice = null;
    _recipient = null;
    if (_staff != widget.session) { _staff?.clear(); }
    _staff = null;
  }

  void _retire() {
    if (!mounted) { return; }
    _generation++;
    setState(() { _retired = true; _wipe(); });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted || _retired) { return; }
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _generation++;
      setState(() { _masked = true; _busy = false; _wipe(); });
    } else if (state == AppLifecycleState.resumed && _masked) {
      setState(() { _masked = false; _notice = 'Refresh to verify current access.'; });
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.source.guard.removeListener(_retire);
    WidgetsBinding.instance.removeObserver(this);
    _wipe();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _run(Future<VoidCallback> Function() task) async {
    if (!_ready) { return; }
    final g = ++_generation;
    setState(() { _busy = true; _notice = null; _pending = null; });
    try {
      final apply = await task();
      if (_valid && g == _generation) { setState(apply); }
    } on Object catch (error) {
      if (_valid && g == _generation) {
        setState(() {
          _wipe();
          _notice = error is Rad01Uncertain ?
            'Outcome unconfirmed. Preserve the evidence and reconcile before any further action.' :
            'Current record unavailable. Check access, record status and connection, then refresh.';
        });
      }
    } finally {
      if (_valid && g == _generation) {
        setState(() => _busy = false);
        if (_scroll.hasClients) { _scroll.jumpTo(0); }
      }
    }
  }

  Future<void> _load({int page = 1}) => _run(() async {
    _wipe();
    if (_patient) {
      final patient = await widget.source.recipient();
      final list = await patient.copies();
      return () { _recipient = patient; _copies = list; };
    }
    final s = widget.session ?? await widget.source.connect();
    if (s.source != widget.source) { throw const Rad01Unavailable(); }
    if (widget.meetingId != null) {
      final m = await s.meetingOptions(widget.meetingId!);
      return () { _staff = s; _meeting = m; };
    }
    if (widget.exam != null) {
      final r = await s.reviewResult(widget.exam!,safety:widget.safety);
      return () { _staff = s; _result = r; };
    }
    final records = await s.records(widget.patientId!,order:widget.orderId,page:page);
    return () { _staff = s; _records = records; };
  });

  Future<void> _open(Rad01ExamRow e, {bool safety = false}) async {
    if (!_ready) { return; }
    final g = _generation;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
      Rad01F3Workspace(source:widget.source, session:_staff, exam:e, safety:safety)));
    if (_ready && g == _generation) { await _load(page:_records?.page ?? 1); }
  }

  void _confirm(String key) {
    if (!_write || _pending != key) { return; }
    final choice = _selection;
    unawaited(_run(() async {
      if (key == 'attach') {
        final m = await _staff!.attachReference(_meeting!,choice!);
        return () { _meeting = m; _selection = null; _notice = 'Reference confirmed in this meeting.'; };
      }
      final classify = key == 'normal' || key == 'critical';
      final next = await _staff!.decide(_result!,classify ? 'result-classify' : key,
          critical:classify ? key == 'critical' : null,preview:key == 'copy' ? _preview : null);
      return () {
        _result = next;
        _preview = null;
        _notice = 'Staged decision confirmed. The status below is current.';
      };
    }));
  }

  Widget _panel(String title, List<Widget> children, {bool attention = false}) {
    final t = Theme.of(context);
    return Padding(padding:const EdgeInsets.only(bottom:16),child:DecoratedBox(
      decoration:BoxDecoration(color:attention ? t.colorScheme.errorContainer : t.colorScheme.surface,
        borderRadius:BorderRadius.circular(18),
        border:Border.all(color:attention ? t.colorScheme.error : t.colorScheme.outlineVariant)),
      child:Padding(padding:const EdgeInsets.all(20),child:Column(
        crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Text(title,style:t.textTheme.titleMedium?.copyWith(fontWeight:FontWeight.w700,
            color:attention ? t.colorScheme.onErrorContainer : null)),
          const SizedBox(height:12),...children,
        ]))));
  }

  Widget _request(String key, {Rad01Reference? reference}) {
    final label = _labels[key]!;
    final destructive = key.startsWith('withdraw') || key == 'critical';
    return OutlinedButton.icon(icon:Icon(destructive ? Icons.warning_amber_rounded : Icons.arrow_forward_rounded),
      label:Text(label), onPressed:!_write ? null : () {
        setState(() { _pending = key; _selection = reference; });
        if (_scroll.hasClients) { _scroll.jumpTo(0); }
      });
  }

  Widget _confirmation(String action) {
    final r = _result;
    return _panel('Confirm this action',[
      Text(_labels[action]!, style:Theme.of(context).textTheme.titleLarge),
      const SizedBox(height:8),
      if (r != null) Text('${r.exam.label}  ·  Version ${r.version}  ·  ${r.exam.modality.toUpperCase()}'),
      if (_selection != null) Text('${_selection!.label}  ·  Only the exam reference will be attached.'),
      if (action == 'copy') const Text('Only the current patient account can receive this version.'),
      if (action == 'withdraw-chart') const Text('This also removes access to any active copy of this version.'),
      if (action == 'escalate') const Text('This records a synthetic alert. Delivery remains unconfirmed.'),
      const SizedBox(height:12),
      Wrap(spacing:12,runSpacing:8,children:[
        FilledButton(onPressed:_write ? () => _confirm(action) : null,child:const Text('Confirm')),
        TextButton(onPressed:_ready ? () => setState(() { _pending = null; _selection = null; }) : null,
          child:const Text('Cancel')),
      ]),
    ]);
  }

  Widget _review(Rad01Result r) {
    final a = r.actions;
    final critical = r.critical == true && !r.acknowledged;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if (critical) _panel('Critical result awaiting acknowledgement',[
        Text(r.escalated ? 'Escalation recorded. Delivery unconfirmed.' : 'No escalation recorded.'),
      ],attention:true),
      _panel('${r.exam.label}  ·  ${r.exam.modality.toUpperCase()}  ·  v${r.version}',[
        Text('${r.exam.admissionId == null ? "Outpatient" : "Inpatient"}  ·  Patient #${r.exam.patientId}'),
        if (!r.safety) ...[
          const Divider(height:28),
          Text(_preview != null ? 'Patient copy preview' : 'Frozen report',
            style:Theme.of(context).textTheme.labelLarge),
          const SizedBox(height:8),Text(r.text!,style:Theme.of(context).textTheme.bodyLarge),
        ] else const Text('Withdrawal controls only. Report content is hidden.'),
        const Divider(height:28),
        Wrap(spacing:8,runSpacing:6,children:[
          if (!r.safety) Chip(label:Text(r.critical == null ? 'Awaiting classification' :
            r.critical! ? r.acknowledged ? 'Critical · acknowledged' : 'Critical' : 'Non-critical')),
          Chip(label:Text('Chart · ${r.chart}')),Chip(label:Text('Copy · ${r.copy}')),
        ]),
      ]),
      if (_pending == null && a.isNotEmpty) _panel(_preview != null ? 'Review the copy before issue' : 'Available actions',[
        if (_preview != null) ...[
          _request('copy'),
          TextButton(onPressed:() => setState(() => _preview = null),child:const Text('Discard preview')),
        ] else ...[
          if (a.contains('result-classify')) ...[_request('normal'),_request('critical')],
          for (final k in ['acknowledge','escalate','chart-decision']) if (a.contains(k)) _request(k),
          if (a.contains('copy-preview')) FilledButton(onPressed:!_write ? null : () =>
            unawaited(_run(() async {
              final p = await _staff!.previewCopy(r);
              return () { _preview = p; };
            })),child:const Text('Preview patient copy')),
          for (final k in ['withdraw-copy','withdraw-chart']) if (a.contains(k)) _request(k),
        ],
      ]),
      if (a.isEmpty) const Text('No action available for this version and role.'),
    ]);
  }

  Widget _history(Rad01SelectionPage page) => Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    if (page.items.isEmpty) const Text('No matching exams for this ordering doctor.'),
    for (final e in page.items) _panel('${e.label}  ·  ${e.modality.toUpperCase()}',[
      Text('${e.admissionId == null ? "Outpatient" : "Inpatient"}  ·  ${e.status}'),
      if (e.scheduledAtClinic != null) Text('${e.scheduledAtClinic}  ·  ${e.clinicTimezone}'),
      Text(e.chartRecorded == true ? 'Staged chart decision recorded · v${e.recordVersion}' : 'No current staged chart decision'),
      if ({'xray','ct'}.contains(e.modality)) Wrap(spacing:12,runSpacing:8,children:[
        FilledButton(onPressed:() => unawaited(_open(e)),child:const Text('Review result')),
        TextButton(onPressed:() => unawaited(_open(e,safety:true)),child:const Text('Safety withdrawal')),
      ]),
    ]),
    Wrap(spacing:16,crossAxisAlignment:WrapCrossAlignment.center,children:[
      if (page.page > 1) TextButton(onPressed:() => unawaited(_load(page:page.page-1)),child:const Text('Previous')),
      Text('Page ${page.page}'),
      if (page.hasNext) TextButton(onPressed:() => unawaited(_load(page:page.page+1)),child:const Text('Next')),
    ]),
  ]);

  Widget _patientView(List<Rad01CopySummary> items) {
    final copy = _copy;
    if (copy != null) {
      return _panel('${copy.modality.toUpperCase()}  ·  Version ${copy.summary.version}',[
        Text(copy.text,style:Theme.of(context).textTheme.bodyLarge),
        const Divider(height:28),
        if (clinicPrintStaged) ClinicPrintAction(key:ValueKey(copy.summary.examId),
          api:widget.source.api, loadSession:_recipient!.printSession, guard:widget.source.guard,
          source:ClinicPrintSource.stagedRadiology, recordId:copy.summary.examId,
          integratedVersion:copy.summary.version),
        TextButton(onPressed:() => unawaited(_load()),child:const Text('Back to my copies')),
      ]);
    }
    if (items.isEmpty) { return const Text('No copies are currently available to you.'); }
    return Column(children:[
      for (final item in items) ListTile(leading:const Icon(Icons.description_outlined),
        title:Text('Imaging copy • Exam ${item.examId}  ·  v${item.version}'),
        subtitle:Text('Issued ${item.releasedAt.toUtc().toIso8601String()}'),
        trailing:const Icon(Icons.arrow_forward_rounded),
        onTap:() => unawaited(_run(() async {
          final detail = await _recipient!.detail(item);
          return () { _copy = detail; };
        }))),
    ]);
  }

  List<Widget> _cActions(Rad01Result r) {
    if (_pending != null) { return const []; }
    final a = r.actions;
    final p = _preview;
    if (p != null) {
      return [
        if (identical(p.result, r) && !r.safety && a.contains('copy-preview')) _request('copy'),
        TextButton(onPressed:_ready ? () => setState(() => _preview = null) : null,
          child:const Text('Discard preview')),
      ];
    }
    return [
      if (!r.safety && a.contains('result-classify')) ...[_request('normal'),_request('critical')],
      for (final k in ['acknowledge','escalate','chart-decision'])
        if (!r.safety && a.contains(k)) _request(k),
      if (!r.safety && a.contains('copy-preview'))
        FilledButton(onPressed:!_write ? null : () => unawaited(_run(() async {
          final preview = await _staff!.previewCopy(r);
          return () { _preview = preview; };
        })),child:const Text('Preview patient copy')),
      for (final k in ['withdraw-copy','withdraw-chart']) if (a.contains(k)) _request(k),
    ];
  }

  List<Widget> _cConfirmation(String action, Rad01Result r) => [
    Text(_labels[action]!, style:const TextStyle(fontSize:20,fontWeight:FontWeight.w600)),
    const SizedBox(height:8),
    Text('${r.exam.label} · Report #${r.report} · Version ${r.version} · ${r.exam.modality.toUpperCase()}'),
    if (action == 'copy') const Text('Only the current patient account can receive this version.'),
    if (action == 'withdraw-chart') const Text('This also removes access to any active copy of this version.'),
    if (action == 'escalate') const Text('This records a synthetic alert. Delivery remains unconfirmed.'),
    const SizedBox(height:12),
    Wrap(spacing:12,runSpacing:8,children:[
      FilledButton(key:const ValueKey('rad01-ui02c-confirm'),
        onPressed:_write ? () => _confirm(action) : null,child:const Text('Confirm')),
      TextButton(onPressed:_ready ? () => setState(() { _pending = null; _selection = null; }) : null,
        child:const Text('Cancel')),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    if (rad01ReportingUiStaged && !_patient && widget.meetingId == null) {
      final available = _valid && !_masked;
      final r = available && !_busy ? _result : null;
      final records = available && !_busy ? _records : null;
      final pending = _pending;
      return Rad01ResultWorkspaceShell(
        title:_title, available:available, busy:_busy, writesHeld:widget.source.writesHeld,
        notice:available ? _notice : null, result:r, records:records,
        previewActive:r != null && identical(_preview?.result,r) && !r.safety,
        actions:r == null ? const [] : _cActions(r),
        confirmation:r != null && pending != null ? _cConfirmation(pending,r) : const [],
        scroll:_scroll,
        onRefresh:_ready ? () => unawaited(_load(page:_records?.page ?? 1)) : null,
        onReview:_ready ? (e) => unawaited(_open(e)) : null,
        onSafety:_ready ? (e) => unawaited(_open(e,safety:true)) : null,
        onPrevious:_ready && records != null && records.page > 1
          ? () => unawaited(_load(page:records.page-1)) : null,
        onNext:_ready && records != null && records.hasNext
          ? () => unawaited(_load(page:records.page+1)) : null,
      );
    }
    final t = Theme.of(context);
    final m = _meeting;
    return Scaffold(appBar:AppBar(title:Text(_title),actions:[
      IconButton(tooltip:'Refresh access and status',onPressed:_ready ? () => unawaited(_load(page:_records?.page ?? 1)) : null,
        icon:const Icon(Icons.refresh_rounded)),
    ]),body:SafeArea(child:!_valid || _masked ? const Center(child:Text('Imaging access unavailable.')) :
      Align(alignment:Alignment.topCenter,child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:840),
        child:ListView(controller:_scroll,padding:const EdgeInsets.all(20),children:[
          Text('SYNTHETIC ONLY',style:t.textTheme.labelLarge?.copyWith(letterSpacing:1.6,color:t.colorScheme.primary)),
          const Text('For testing only. No diagnostic signature, clinical release or delivery confirmation.'),
          const SizedBox(height:16),
          if (_busy) ...[const LinearProgressIndicator(),const SizedBox(height:16),const Text('Checking current access and status…')]
          else ...[
            if (_notice != null) Padding(padding:const EdgeInsets.only(bottom:16),
              child:Semantics(liveRegion:true,child:Text(_notice!))),
            if (!_patient && widget.source.writesHeld) const Text('Writes held. Do not replay a request.'),
            if (_pending != null) _confirmation(_pending!),
            if (_records != null) _history(_records!),
            if (_result != null) _review(_result!),
            if (_copies != null) _patientView(_copies!),
            if (m != null && _pending == null) _panel('Current admission',[
              const Text('Select an exam from this admission. The report stays private.'),
              if (m.options.isEmpty) const Text('No eligible scheduled exams.'),
              for (final o in m.options) ListTile(title:Text(o.label),subtitle:o.entry == null ?
                _request('attach',reference:o) : const Text('Reference attached')),
            ]),
          ],
        ])))));
  }
}
