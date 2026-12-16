// F1 reviewer contract. Discovery is documentary, not a grant. The server
// rechecks independent authority, tenant binding and current versions.
import 'rad7_ris_contract.dart';
import 'rad01_planning_contract.dart';

Never _bad() => throw const FormatException('Invalid staged reviewer response.');
Map<String, dynamic> _map(Object? v) => v is Map<String, dynamic> ? v : _bad();
int _id(Object? v) => rad7Positive(v, 'reviewer identity');
String _text(Object? v, {int max = 161}) {
  final s = rad7String(v, 'reviewer label', max: max);
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(s)) { _bad(); }
  return s;
}
bool _bool(Object? v) => v is bool ? v : _bad();
void _boundary(Map<String, dynamic> d) {
  if (d['synthetic_only'] != true || d['diagnostic_report_signed'] != false ||
      d['released_to_chart'] != false ||
      const ['patient_id','admission_id','consultation_id','report_text','credential_reference'].any(d.containsKey)) { _bad(); }
}
DateTime _utc(Object? v) {
  final s = _text(v, max: 64);
  if (!s.endsWith('Z')) { _bad(); }
  return rad01ParseTimestamp(s);
}
class Rad01ReviewExam {
  const Rad01ReviewExam._(this.id,this.clinicId,this.examVersion,this.orderVersion,
      this.label,this.modality,this.status,this.canApprove);
  final int id, clinicId, examVersion, orderVersion;
  final String label, modality, status;
  final bool canApprove;
  factory Rad01ReviewExam.parse(Map<String,dynamic> d,{required int clinicId}) {
    _boundary(d);
    final id = _id(d['exam_id']);
    final status = _text(d['status']);
    final can = _bool(d['can_approve']);
    if (_id(d['id']) != id || _id(d['clinic_id']) != clinicId ||
        !const {'planned','scheduled','cancelled'}.contains(status) || (can && status != 'scheduled')) { _bad(); }
    return Rad01ReviewExam._(id,clinicId,_id(d['exam_version']),_id(d['order_version']),
        _text(d['label']),_text(d['modality']),status,can);
  }
}
class Rad01ReviewPage {
  const Rad01ReviewPage._(this.items,this.page,this.hasNext);
  final List<Rad01ReviewExam> items;
  final int page;
  final bool hasNext;
  factory Rad01ReviewPage.parse(Map<String,dynamic> raw,{required int clinicId,required int page,required int perPage}) {
    if (raw['success'] != true || page < 1 || page > 1000 || perPage < 1 || perPage > 50) { _bad(); }
    final d = _map(raw['data']);
    if (_id(d['clinic_id']) != clinicId || _id(d['page']) != page || _id(d['per_page']) != perPage) { _bad(); }
    final rows = d['items'];
    if (rows is! List || rows.length > perPage) { _bad(); }
    final result = <Rad01ReviewExam>[];
    final ids = <int>{};
    for (final value in rows) {
      final row = Rad01ReviewExam.parse(_map(value),clinicId:clinicId);
      if (!ids.add(row.id)) { _bad(); }
      result.add(row);
    }
    final next = _bool(d['has_next']);
    if (next && result.length != perPage) { _bad(); }
    return Rad01ReviewPage._(List.unmodifiable(result),page,next);
  }
}
enum Rad01AuthorityOperation { approve, revoke }
class Rad01AuthorityOption {
  const Rad01AuthorityOption._(this.staffId,this.label,this.capability,this.operation,this.expiresAt);
  final int staffId;
  final String label, capability;
  final Rad01AuthorityOperation operation;
  final DateTime? expiresAt;
}
class Rad01AuthorityOptions {
  const Rad01AuthorityOptions._(this.exam,this.items);
  final Rad01ReviewExam exam;
  final List<Rad01AuthorityOption> items;
  factory Rad01AuthorityOptions.parse(Map<String,dynamic> raw,Rad01ReviewExam selected) {
    if (raw['success'] != true) { _bad(); }
    _boundary(raw);
    final d = _map(raw['data']);
    final exam = Rad01ReviewExam.parse(d,clinicId:selected.clinicId);
    // Versions may have changed since discovery: force a fresh selection.
    if (exam.id != selected.id || exam.examVersion != selected.examVersion ||
        exam.orderVersion != selected.orderVersion || exam.modality != selected.modality) { _bad(); }
    final rows = d['items'];
    if (rows is! List || rows.length > 400) { _bad(); }
    final seen = <int>{};
    final out = <Rad01AuthorityOption>[];
    for (final value in rows) {
      final row = _map(value);
      if (row.keys.toSet().difference(const {'staff_id','label','capability','operation','expires_at'}).isNotEmpty || row.length != 5) { _bad(); }
      final id = _id(row['staff_id']);
      final capability = _text(row['capability']);
      if (!seen.add(id) || !const {'acquire','interpret'}.contains(capability)) { _bad(); }
      final operation = row['operation'];
      if (operation == 'approve' && exam.canApprove && row['expires_at'] == null) {
        out.add(Rad01AuthorityOption._(id,_text(row['label']),capability,Rad01AuthorityOperation.approve,null));
      } else if (operation == 'revoke' && row['expires_at'] != null) {
        out.add(Rad01AuthorityOption._(id,_text(row['label']),capability,Rad01AuthorityOperation.revoke,_utc(row['expires_at'])));
      } else {
        _bad();
      }
    }
    return Rad01AuthorityOptions._(exam,List.unmodifiable(out));
  }
  /// Only a server-returned option object in this exact selection can be used.
  Map<String,dynamic> actionBody(Rad01AuthorityOption option,{DateTime? expiresAt,required DateTime now}) {
    if (!items.any((x) => identical(x,option))) { _bad(); }
    if (option.operation == Rad01AuthorityOperation.revoke) {
      if (expiresAt != null) { _bad(); }
      return {'action':'revoke','payload':{'target_staff_id':option.staffId}};
    }
    if (!exam.canApprove || expiresAt == null || !expiresAt.isAfter(now) || expiresAt.difference(now) > const Duration(hours:24)) { _bad(); }
    return {'action':'approve','payload':{'target_staff_id':option.staffId,'expected_exam_version':exam.examVersion,
      'expected_order_version':exam.orderVersion,'expires_at':expiresAt.toUtc().toIso8601String()}};
  }
  void validateReceipt(Map<String,dynamic> raw,Rad01AuthorityOption option,{DateTime? expiresAt}) {
    if (!items.any((x) => identical(x,option)) || raw['success'] != true) { _bad(); }
    _boundary(raw);
    final d = _map(raw['data']);
    if (d['synthetic_only'] != true || _id(d['exam_id']) != exam.id || _id(d['staff_id']) != option.staffId ||
        (d.containsKey('diagnostic_report_signed') && d['diagnostic_report_signed'] != false) ||
        (d.containsKey('released_to_chart') && d['released_to_chart'] != false)) { _bad(); }
    if (option.operation == Rad01AuthorityOperation.revoke) {
      if (d['revoked'] != true) { _bad(); }
    } else if (d['capability'] != option.capability || expiresAt == null || !_utc(d['expires_at']).isAtSameMomentAs(expiresAt)) {
      _bad();
    }
  }
}
