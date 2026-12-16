part of 'rad01_f1_source.dart';

const rad01F3Staged = rad01F2Staged &&
    bool.fromEnvironment('CSP_RAD01_F3_STAGED', defaultValue: false);

void _keys3(Map<String,dynamic> data, Set<String> fields) {
  if (data.length != fields.length || !data.keys.every(fields.contains)) { _deny(); }
}

const _boundaryKeys = {'synthetic_only','archive_verified','diagnostic_use_authorized',
  'diagnostic_report_signed','released_to_chart','critical_delivery_confirmed'};

Map<String,dynamic> _unwrap3(Map<String,dynamic> raw, {bool full = true}) {
  _keys3(raw, {'success','data','synthetic_only','diagnostic_report_signed','released_to_chart'});
  final d = _f2ActionData(raw);
  _f2Boundary(d, full: full);
  if (d['synthetic_only'] != true || (full && d['critical_delivery_confirmed'] != false)) { _deny(); }
  return d;
}

typedef _Decision = ({bool critical, bool acknowledged, bool escalated, bool chart});

_Decision _decision3(Map<String,dynamic> d, int report, int version, String digest) {
  _keys3(d, {'report_id','record_version','content_sha256','critical','acknowledged',
      'synthetic_escalated','synthetic_chart_recorded','critical_delivery_confirmed',
      'diagnostic_report_signed','released_to_chart','synthetic_only'});
  if (_id(d['report_id']) != report || _id(d['record_version']) != version ||
      _f2Digest(d['content_sha256']) != digest || d['synthetic_only'] != true ||
      d['critical_delivery_confirmed'] != false || d['diagnostic_report_signed'] != false ||
      d['released_to_chart'] != false) { _deny(); }
  final value = (critical: _f2Bool(d['critical']), acknowledged: _f2Bool(d['acknowledged']),
    escalated: _f2Bool(d['synthetic_escalated']), chart: _f2Bool(d['synthetic_chart_recorded']));
  if ((!value.critical && (value.acknowledged || value.escalated)) ||
      (value.critical && !value.acknowledged && value.chart)) { _deny(); }
  return value;
}

class Rad01Result {
  const Rad01Result._(this.exam, this.capability, this.publication, this.report, this.version,
    this.digest, this.text, this.finalized, this._decision, this.chart, this.copy, this.actions);
  final Rad01ExamRow exam;
  final String capability, digest, chart, copy;
  final int publication, report, version;
  final String? text;
  final DateTime? finalized;
  final _Decision? _decision;
  final Set<String> actions;
  bool? get critical => _decision?.critical;
  bool get acknowledged => _decision?.acknowledged ?? false;
  bool get escalated => _decision?.escalated ?? false;
  bool get safety => capability == 'withdrawal';

  factory Rad01Result.parse(Map<String,dynamic> raw, Rad01ExamRow e, {bool safety = false}) {
    final d = _unwrap3(raw);
    _keys3(d, {..._boundaryKeys,'exam_id','clinic_id','patient_id','imaging_order_id',
      'admission_id','consultation_id','exam_version','order_version','publication_id','modality',
      'capability','report_id','record_version','content_sha256','chart_state','copy_state','actions',
      if (!safety) ...['report_text','decision','finalized_at']});
    final owner = e.capability == Rad01Capability.owner;
    final cap = safety ? 'withdrawal' : e.capability.name;
    if ((!owner && (safety || e.capability != Rad01Capability.interpret)) ||
        d['capability'] != cap || _id(d['exam_id']) != e.examId || _id(d['patient_id']) != e.patientId ||
        _id(d['clinic_id']) != e.clinicId || _id(d['imaging_order_id']) != e.orderId ||
        _id(d['exam_version']) != e.examVersion || _id(d['order_version']) != e.orderVersion ||
        (d['admission_id'] == null ? null : _id(d['admission_id'])) != e.admissionId ||
        (d['consultation_id'] == null ? null : _id(d['consultation_id'])) != e.consultationId ||
        _f2String(d['modality'], {'ct','xray'}) != e.modality) { _deny(); }
    final version = _id(d['record_version']), report = _id(d['report_id']);
    final digest = _f2Digest(d['content_sha256']);
    final chart = _f2String(d['chart_state'], {'none','active','withdrawn'});
    final copy = _f2String(d['copy_state'], {'none','active','withdrawn'});
    final decision = d['decision'] == null ? null : _decision3(_object(d['decision']), report, version, digest);
    if ((copy == 'active' && chart != 'active') || (copy != 'none' && chart == 'none') ||
        (!safety && decision == null && (owner || chart != 'none')) ||
        (decision != null && decision.chart != (chart == 'active')) ||
        (decision != null && decision.critical && !decision.acknowledged && chart != 'none')) { _deny(); }
    final allowed = <String>{};
    if (owner) {
      if (chart == 'active') {
        allowed.add('withdraw-chart');
        if (copy == 'active') { allowed.add('withdraw-copy'); }
        if (!safety && copy == 'none') { allowed.add('copy-preview'); }
      } else if (!safety && chart == 'none' && decision != null) {
        allowed.add(decision.critical && !decision.acknowledged ? 'acknowledge' : 'chart-decision');
      }
    } else if (decision == null) {
      allowed.add('result-classify');
    } else if (decision.critical && !decision.acknowledged && !decision.escalated) {
      allowed.add('escalate');
    }
    final values = d['actions'];
    if (values is! List || values.length > 3) { _deny(); }
    final actions = values.map((v) => _f2String(v, allowed)).toSet();
    if (actions.length != values.length) { _deny(); }
    return Rad01Result._(e, cap, _id(d['publication_id']), report, version, digest,
        safety ? null : _f2Text(d['report_text']), safety ? null : rad01ParseTimestamp(d['finalized_at']),
        decision, chart, copy, Set.unmodifiable(actions));
  }

  bool _sameSource(Rad01Result x) => x.exam == exam && x.report == report &&
      x.version == version && x.digest == digest && x.publication == publication;

  void _copyReceipt(Map<String,dynamic> d, {required bool preview}) {
    _keys3(d, {'exam_id','report_id','record_version','report_text','modality','synthetic_only',
      'staged_finalized','finalized_at','staged_patient_released','archive_verified',
      'diagnostic_report_signed','released_to_chart',if (preview) 'preview_sha256'});
    if (_id(d['exam_id']) != exam.examId || _id(d['report_id']) != report ||
        _id(d['record_version']) != version || _f2Text(d['report_text']) != text ||
        d['modality'] != exam.modality || rad01ParseTimestamp(d['finalized_at']) != finalized ||
        d['staged_finalized'] != true || d['staged_patient_released'] != !preview ||
        d['archive_verified'] != false || d['diagnostic_report_signed'] != false ||
        d['released_to_chart'] != false) { _deny(); }
  }
}

class Rad01CopyPreview {
  const Rad01CopyPreview._(this.result, this._digest);
  final Rad01Result result;
  final String _digest;
}

extension Rad01F3Access on Rad01F1Source {
  Future<Rad01Recipient> recipient() async {
    if (!rad01F3Staged) { _deny(); }
    final rev = guard.revision;
    final a = await _ready(rev, patient: true);
    final session = Rad01F1Session._(this, a, rev);
    session._eligible3();
    return Rad01Recipient._(session);
  }
}

class Rad01Recipient {
  Rad01Recipient._(this._session);
  final Rad01F1Session _session;

  Future<AuthSessionState> printSession() async {
    final state = await _session.source.loadSession();
    await _session.check();
    final token = state.session;
    final a = _session._actor;
    if (state.disposition != AuthSessionDisposition.ready || token == null || token.role != 'patient' ||
        token.userId != a.userId || token.tenantId != a.tenantId || token.clinicContextId != a.clinicContextId ||
        token.accessToken != a.accessToken || token.refreshToken != a.refreshToken) { _deny(); }
    return state;
  }

  Future<List<Rad01CopySummary>> copies() async {
    _session.clear();
    final raw = await _session._get('$_integration/me/copies');
    final d = _unwrap3(raw, full:false);
    _keys3(d, {'items','synthetic_only'});
    final rows = Rad01CopySummary.parseList(raw);
    for (final x in d['items'] as List) {
      _keys3(_object(x), {'exam_id','record_version','released_at','synthetic_only'});
    }
    for (final row in rows) { _session._remember(row); }
    return rows;
  }

  Future<Rad01Copy> detail(Rad01CopySummary selected) async {
    _session._owns(selected);
    final raw = await _session._get('$_integration/me/copies/${selected.examId}');
    _session._owns(selected);
    final d = _unwrap3(raw, full:false);
    _keys3(d, {'exam_id','record_version','released_at','report_id','report_text','modality',
       'synthetic_only','staged_finalized','finalized_at','staged_patient_released',
       'diagnostic_report_signed','archive_verified','released_to_chart'});
    final copy = Rad01Copy.parse(raw, selected, allowSc:rad01F3Staged);
    if (copy.finalizedAt.isAfter(selected.releasedAt)) { _deny(); }
    return copy;
  }
}

extension Rad01F3Results on Rad01F1Session {
  void _eligible3() {
    if (!rad01F3Staged || (_actor.tenantId ?? '').trim().isEmpty ||
        _actor.refreshToken.trim().isEmpty) { _deny(); }
  }

  Future<Rad01SelectionPage> records(int patient, {int? order, int page = 1}) async {
    _eligible3();
    _doctor();
    final q = _query(page, extra: {if (order != null) 'order_id':'${_id(order)}'});
    final raw = await _get('$_integration/patients/${_id(patient)}/records?$q');
    final result = Rad01SelectionPage.parse(raw, clinicId:clinicId, patientId:patient,
      capability:Rad01Capability.owner, page:page, perPage:30);
    for (final e in result.items) {
      if (order != null && e.orderId != order) { _deny(); }
    }
    for (final e in result.items) { _remember(e); }
    return result;
  }

  Future<Rad01Result> reviewResult(Rad01ExamRow e, {bool safety = false}) async {
    _eligible3();
    _doctor();
    _owns(e);
    if (e.clinicId != clinicId || e.capability == Rad01Capability.acquire ||
        (safety && e.capability != Rad01Capability.owner) || !{'ct','xray'}.contains(e.modality)) { _deny(); }
    final cap = safety ? 'withdrawal' : e.capability.name;
    final raw = await _request('$_integration/exams/${e.examId}/result-review?capability=$cap', expected:200);
    _owns(e);
    return _remember(Rad01Result.parse(raw,e,safety:safety));
  }

  Future<void> _fresh3(Rad01Result r, String action) async {
    _owns(r);
    if (!r.actions.contains(action) || writesHeld) { _deny(); }
    final x = await reviewResult(r.exam,safety:r.safety);
    _issued.remove(x);
    if (!x._sameSource(r) || x.text != r.text || x.finalized != r.finalized ||
        x._decision != r._decision || x.copy != r.copy || x.chart != r.chart ||
        !x.actions.contains(action)) { _deny(); }
    _owns(r);
  }

  Future<Rad01CopyPreview> previewCopy(Rad01Result r) async {
    await _fresh3(r,'copy-preview');
    final raw = await _request('$_integration/exams/${r.exam.examId}/action',expected:200,
      body:{'action':'copy-preview','payload':{'publication_id':r.publication}});
    final d = _unwrap3(raw,full:false);
    r._copyReceipt(d,preview:true);
    _owns(r);
    return _remember(Rad01CopyPreview._(r,_f2Digest(d['preview_sha256'])));
  }

  Future<Rad01Result> decide(Rad01Result r, String action, {bool? critical, Rad01CopyPreview? preview}) async {
    if ((action == 'result-classify') != (critical != null) || (action == 'copy') != (preview != null)
        || action == 'copy-preview') { _deny(); }
    if (preview != null) {
      _owns(preview);
      if (preview.result != r) { _deny(); }
    }
    final withdrawal = action == 'withdraw-chart' || action == 'withdraw-copy';
    await _fresh3(r, action == 'copy' ? 'copy-preview' : action);
    final payload = <String,dynamic>{'publication_id':r.publication,
      if (preview != null) 'preview_sha256':preview._digest else ...{
        'expected_version':r.version, if (!withdrawal) 'content_sha256':r.digest,
        'is_critical': ?critical}};
    if (preview != null && !_issued.remove(preview)) { _deny(); }
    if (!_issued.remove(r)) { _deny(); }
    _Decision? receipt;
    await _write<void>('$_integration/exams/${r.exam.examId}/action', {'action':action,'payload':payload},
        'result/${r.exam.examId}/${r.report}/${r.version}/$action', (raw) {
      final d = _unwrap3(raw,full:false);
      if (action == 'copy') {
        r._copyReceipt(d,preview:false);
      } else if (action == 'withdraw-copy') {
        _keys3(d, {'exam_id','record_version','staged_patient_released','synthetic_only',
                    'diagnostic_report_signed','released_to_chart'});
        if (_id(d['exam_id']) != r.exam.examId || _id(d['record_version']) != r.version ||
            d['staged_patient_released'] != false || d['diagnostic_report_signed'] != false ||
            d['released_to_chart'] != false) { _deny(); }
      } else {
        final v = _decision3(d,r.report,r.version,r.digest);
        if ((action == 'result-classify' && v.critical != critical) ||
            (action == 'acknowledge' && !v.acknowledged) || (action == 'escalate' && !v.escalated) ||
            (action == 'chart-decision' && !v.chart) || (action == 'withdraw-chart' && v.chart)) { _deny(); }
        receipt = v;
      }
    });
    source._f2Readback = true;
    try {
      final x = await reviewResult(r.exam, safety:r.safety || withdrawal);
      if (!x._sameSource(r) || (!x.safety && (x.text != r.text || x.finalized != r.finalized ||
           (receipt != null && receipt != x._decision))) ||
          (action == 'copy' && x.copy != 'active') ||
          (action == 'withdraw-copy' && x.copy != 'withdrawn') ||
          (action == 'withdraw-chart' && (x.chart != 'withdrawn' || x.copy == 'active'))) { _deny(); }
      return x;
    } on Object {
      source._uncertain = true;
      clear();
      throw const Rad01Uncertain();
    } finally { source._f2Readback = false; }
  }
}

class Rad01Reference {
  const Rad01Reference._(this.examId, this.label, this.entry);
  final int examId;
  final String label;
  final int? entry;
}

class Rad01Meeting {
  const Rad01Meeting._(this.id,this.version,this.patient,this.admission,this.options);
  final int id, version, patient, admission;
  final List<Rad01Reference> options;
}

extension Rad01F3Meetings on Rad01F1Session {
  Future<Rad01Meeting> meetingOptions(int id) async {
    _doctor();
    _eligible3();
    final d = _unwrap3(await _get('$_integration/meetings/${_id(id)}/references'));
    _keys3(d,{..._boundaryKeys,'session_id','session_version','clinic_id','patient_id','admission_id','items'});
    final items = d['items'];
    if (_id(d['clinic_id']) != clinicId || _id(d['session_id']) != id || items is! List || items.length > 50) { _deny(); }
    final seen = <int>{}, entries = <int>{};
    final options = <Rad01Reference>[];
    for (final value in items) {
      final x = _object(value);
      _keys3(x, {'exam_id','label','entry_id'});
      final exam = _id(x['exam_id']), entry = x['entry_id'] == null ? null : _id(x['entry_id']);
      if (!seen.add(exam) || (entry != null && !entries.add(entry))) { _deny(); }
      options.add(Rad01Reference._(exam,rad7String(x['label'],'exam'),entry));
    }
    return _remember(Rad01Meeting._(id,_id(d['session_version']),_id(d['patient_id']),
      _id(d['admission_id']),List.unmodifiable(options)));
  }

  Future<Rad01Meeting> attachReference(Rad01Meeting m, Rad01Reference option) async {
    _owns(m);
    if (!m.options.contains(option) || option.entry != null) { _deny(); }
    final current = await meetingOptions(m.id);
    if (current.version != m.version || current.patient != m.patient || current.admission != m.admission ||
        !current.options.any((o) => o.examId == option.examId && o.label == option.label && o.entry == null)) { _deny(); }
    if (!_issued.remove(m)) { _deny(); }
    final entry = await _write('$_integration/meetings/${m.id}/references',
      {'exam_id':option.examId,'expected_version':m.version},'meeting/${m.id}/${option.examId}', (raw) {
        final d = _unwrap3(raw);
        _keys3(d,{..._boundaryKeys,'session_id','session_version','exam_id','entry_id'});
        if (_id(d['session_id']) != m.id || _id(d['session_version']) != m.version+1 ||
            _id(d['exam_id']) != option.examId) { _deny(); }
        return _id(d['entry_id']);
      });
    source._f2Readback = true;
    try {
      final next = await meetingOptions(m.id);
      if (next.version != m.version+1 || next.patient != m.patient || next.admission != m.admission ||
          !next.options.any((o) => o.examId == option.examId && o.entry == entry)) { _deny(); }
      return next;
    } on Object {
      source._uncertain = true;
      clear();
      throw const Rad01Uncertain();
    } finally { source._f2Readback = false; }
  }
}
