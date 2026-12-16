// RAD01-F draft: separate B2 contracts. Never relax RAD7/RADC envelopes.
import 'rad7_ris_contract.dart';
import 'rad01_planning_contract.dart';

Never _invalid() => throw const FormatException('Invalid integrated radiology response.');
Map<String, dynamic> _object(Object? v) => v is Map<String, dynamic> ? v : _invalid();
int _positive(Object? v) => rad7Positive(v, 'integration identity');
int? _nullableId(Object? v) => v == null ? null : _positive(v);
String _string(Object? v, {int max = 128}) => rad7String(v, 'integration value', max: max);
bool _boolean(Object? v) => v is bool ? v : _invalid();
String _digest(Object? v) => v is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(v) ? v : _invalid();
DateTime _date(Object? v) {
  return rad01ParseTimestamp(v);
}
void _noClinical(Map<String, dynamic> d) {
  for (final k in const ['archive_verified','diagnostic_report_signed','released_to_chart','diagnostic_use_authorized','critical_delivery_confirmed']) {
    if (d.containsKey(k) && d[k] != false) { _invalid(); }
  }
}
Map<String, dynamic> _envelope(Map<String, dynamic> raw, {required bool staged}) {
  if (raw['success'] != true) { _invalid(); }
  _noClinical(raw);
  final d = _object(raw['data']);
  _noClinical(d);
  if (staged && (raw['synthetic_only'] != true || raw['diagnostic_report_signed'] != false || raw['released_to_chart'] != false || d['synthetic_only'] != true)) { _invalid(); }
  if (!staged && raw.containsKey('synthetic_only') && raw['synthetic_only'] != true) { _invalid(); }
  return d;
}

enum Rad01Capability { owner, acquire, interpret }

/// A server-selected documentary row, not a mutation or viewer authorization.
class Rad01ExamRow {
  const Rad01ExamRow._({required this.examId,required this.orderId,required this.clinicId,required this.patientId,required this.admissionId,required this.consultationId,required this.orderVersion,required this.examVersion,required this.label,required this.modality,required this.status,required this.orderStatus,required this.stationCode,required this.scheduledAtClinic,required this.clinicTimezone,required this.capability,required this.chartRecorded,required this.recordVersion,required this.contentDigest,required this.critical,required this.acknowledged});
  final int examId, orderId, clinicId, patientId, orderVersion, examVersion;
  final int? admissionId, consultationId, recordVersion;
  final String label, modality, status, orderStatus, clinicTimezone;
  final String? stationCode, scheduledAtClinic, contentDigest;
  final Rad01Capability capability;
  final bool? chartRecorded, critical, acknowledged;

  factory Rad01ExamRow.parse(Map<String, dynamic> d, {required int clinicId, required Rad01Capability capability, int? patientId, String? stationCode}) {
    _noClinical(d);
    if (d['synthetic_only'] != true || d['archive_verified'] != false || d['diagnostic_report_signed'] != false || d['released_to_chart'] != false || d['diagnostic_use_authorized'] != false || d['capability'] != capability.name) { _invalid(); }
    final exam = _positive(d['exam_id']);
    final clinic = _positive(d['clinic_id']);
    final patient = _positive(d['patient_id']);
    if (_positive(d['id']) != exam || clinic != clinicId || (patientId != null && patient != patientId)) { _invalid(); }
    if (!d.containsKey('admission_id') || !d.containsKey('consultation_id')) { _invalid(); }
    final admission = _nullableId(d['admission_id']);
    final consultation = _nullableId(d['consultation_id']);
    if (admission == null && consultation == null) { _invalid(); }
    final status = _string(d['status']);
    if (!const {'planned','scheduled','cancelled'}.contains(status)) { _invalid(); }
    final station = d['station_code'] == null ? null : _string(d['station_code'], max: 64);
    final utc = d['scheduled_at_utc'];
    final local = d['scheduled_at_clinic'];
    if ((station == null) != (utc == null) || (station == null) != (local == null)) { _invalid(); }
    if (utc != null && (!_date(utc).isAtSameMomentAs(_date(local)) || !RegExp(r'(Z|\+00:00)$').hasMatch(utc as String))) { _invalid(); }
    if (station != null && !RegExp(r'^[A-Z0-9_]{2,16}$').hasMatch(station)) { _invalid(); }
    if (stationCode != null && (stationCode != station || status != 'scheduled')) { _invalid(); }
    final orderStatus = _string(d['order_status']);
    if (status == 'cancelled' ? (orderStatus != 'cancelled' || station != null) : !const {'pending','active','in_progress','on_hold'}.contains(orderStatus)) { _invalid(); }
    if (status == 'scheduled' && station == null) { _invalid(); }
    final chart = patientId == null ? null : _boolean(d['synthetic_chart_recorded']);
    const resultKeys = ['record_version','content_sha256','critical','acknowledged'];
    if (d.containsKey('report_text') || (chart != true && resultKeys.any(d.containsKey))) { _invalid(); }
    if (patientId == null && d.containsKey('synthetic_chart_recorded')) { _invalid(); }
    return Rad01ExamRow._(examId: exam,orderId: _positive(d['imaging_order_id']),clinicId: clinic,patientId: patient,admissionId: admission,consultationId: consultation,orderVersion: _positive(d['order_version']),examVersion: _positive(d['exam_version']),label: _string(d['label']),modality: _string(d['modality']),status: status,orderStatus: orderStatus,stationCode: station,scheduledAtClinic: local as String?,clinicTimezone: _string(d['clinic_timezone']),capability: capability,chartRecorded: chart,recordVersion: chart == true ? _positive(d['record_version']) : null,contentDigest: chart == true ? _digest(d['content_sha256']) : null,critical: chart == true ? _boolean(d['critical']) : null,acknowledged: chart == true ? _boolean(d['acknowledged']) : null);
  }
}

class Rad01SelectionPage {
  const Rad01SelectionPage._(this.items,this.page,this.hasNext);
  final List<Rad01ExamRow> items;
  final int page;
  final bool hasNext;
  factory Rad01SelectionPage.parse(Map<String,dynamic> raw,{required int clinicId, required Rad01Capability capability,required int page,required int perPage,int? patientId,String? stationCode}) {
    final d = _envelope(raw, staged: false);
    if (_positive(d['clinic_id']) != clinicId || _positive(d['page']) != page || _positive(d['per_page']) != perPage || page < 1 || page > 1000 || perPage < 1 || perPage > 50) { _invalid(); }
    final rows = d['items'];
    if (rows is! List || rows.length > perPage) { _invalid(); }
    final seen = <int>{};
    final items = <Rad01ExamRow>[];
    for (final rawRow in rows) {
      final row = Rad01ExamRow.parse(_object(rawRow),clinicId: clinicId,capability: capability,patientId: patientId,stationCode: stationCode);
      if (!seen.add(row.examId)) { _invalid(); }
      items.add(row);
    }
    final next = _boolean(d['has_next']);
    if (next && items.length != perPage) { _invalid(); }
    return Rad01SelectionPage._(List.unmodifiable(items),page,next);
  }
}

class Rad01CopySummary {
  const Rad01CopySummary._(this.examId,this.version,this.releasedAt);
  final int examId, version;
  final DateTime releasedAt;
  factory Rad01CopySummary._parse(Map<String,dynamic> d) {
    _noClinical(d);
    if (d['synthetic_only'] != true) { _invalid(); }
    return Rad01CopySummary._(_positive(d['exam_id']),_positive(d['record_version']),_date(d['released_at']));
  }
  static List<Rad01CopySummary> parseList(Map<String,dynamic> raw) {
    final rows = _envelope(raw, staged: true)['items'];
    if (rows is! List || rows.length > 50) { _invalid(); }
    final seen = <int>{};
    final items = <Rad01CopySummary>[];
    for (final value in rows) {
      final row = Rad01CopySummary._parse(_object(value));
      if (!seen.add(row.examId)) { _invalid(); }
      items.add(row);
    }
    return List.unmodifiable(items);
  }
}

class Rad01Copy {
  const Rad01Copy._(this.summary,this.reportId,this.text,this.finalizedAt,this.modality);
  final Rad01CopySummary summary;
  final int reportId;
  final String text, modality;
  final DateTime finalizedAt;
  factory Rad01Copy.parse(Map<String,dynamic> raw, Rad01CopySummary selected, {bool allowSc = false}) {
    final d = _envelope(raw, staged: true);
    final actual = Rad01CopySummary._parse(d);
    if (actual.examId != selected.examId || actual.version != selected.version || actual.releasedAt != selected.releasedAt || (d['modality'] != 'ct' && !(allowSc && d['modality'] == 'xray')) || d['staged_finalized'] != true || d['staged_patient_released'] != true || d['archive_verified'] != false || d['diagnostic_report_signed'] != false || d['released_to_chart'] != false) { _invalid(); }
    final text = _string(d['report_text'], max: 12000);
    if (!text.startsWith('SYNTHETIC ') || RegExp(r'[^\x09\x0a\x20-\x7e]').hasMatch(text)) { _invalid(); }
    return Rad01Copy._(actual,_positive(d['report_id']),text,_date(d['finalized_at']),d['modality'] as String);
  }
}
