// RAD01-F1: typed planning receipts, deliberately separate from legacy RIS
// and managed B2 responses. A documentary selection is not an authority grant.
import 'rad7_ris_contract.dart';

Never _bad() => throw const FormatException('Invalid RAD01 planning receipt.');
int _id(Object? v) => rad7Positive(v, 'planning identity');
String _str(Object? v, {int max = 128}) =>
    rad7String(v, 'planning value', max: max);
Map<String, dynamic> _obj(Object? v) =>
    v is Map<String, dynamic> ? v : _bad();
const _active = {'pending', 'active', 'in_progress', 'on_hold'};
const _clinicalHolds = [
  'archive_verified', 'diagnostic_report_signed', 'released_to_chart',
];
void _held(Map<String, dynamic> d, Iterable<String> keys) {
  for (final key in keys) {
    if (d[key] != false) { _bad(); }
  }
}
DateTime rad01ParseTimestamp(Object? value) {
  final s = _str(value, max: 64);
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d{1,6})?)?(Z|[+-]\d{2}:\d{2})$').firstMatch(s);
  if (match == null) { _bad(); }
  final y=int.parse(match.group(1)!),m=int.parse(match.group(2)!),d=int.parse(match.group(3)!);
  final h=int.parse(match.group(4)!),minute=int.parse(match.group(5)!),second=int.parse(match.group(6)??'0');
  final offset=match.group(7)!;
  final calendar=DateTime.utc(y,m,d);
  if (y<1||calendar.year!=y||calendar.month!=m||calendar.day!=d||h>23||minute>59||second>59) { _bad(); }
  if(offset!='Z') {
    final hours=int.parse(offset.substring(1,3)),minutes=int.parse(offset.substring(4,6));
    if(hours>14||minutes>59||(hours==14&&minutes!=0)) { _bad(); }
  }
  final parsed=DateTime.tryParse(s);
  if(parsed==null) { _bad(); }
  return parsed;
}
DateTime _timestamp(Object? value) => rad01ParseTimestamp(value);

class Rad01OutpatientOrder {
  const Rad01OutpatientOrder._(this.id, this.clinicId, this.patientId,
      this.consultationId, this.orderingStaffId, this.version, this.status,
      this.study, this.modality, this.risEstablished);
  final int id, clinicId, patientId, consultationId, orderingStaffId, version;
  final String status, study, modality;
  final bool risEstablished;
  bool get active => _active.contains(status);

  factory Rad01OutpatientOrder.fromData(Map<String, dynamic> d, {
    required int clinicId, required int patientId, required int consultationId,
  }) {
    _held(d, _clinicalHolds);
    if (_id(d['clinic_id']) != clinicId || _id(d['patient_id']) != patientId ||
        _id(d['consultation_id']) != consultationId ||
        !d.containsKey('admission_id') || d['admission_id'] != null ||
        d['lineage'] != 'outpatient_consultation' || d['synthetic_only'] != true ||
        d['ris_established'] is! bool) { _bad(); }
    final status = _str(d['status']);
    // Other terminal states, if introduced, require a reviewed contract.
    if (!_active.contains(status) && status != 'cancelled' && status != 'completed') { _bad(); }
    final study = _str(d['study_name'], max: 255);
    if (d['label'] != study) { _bad(); }
    _str(d['body_site'], max: 255);
    _str(d['indication'], max: 10000);
    _str(d['priority']);
    return Rad01OutpatientOrder._(_id(d['id']), clinicId, patientId,
        consultationId, _id(d['ordered_by_staff_id']), _id(d['version']),
        status, study, _str(d['modality'], max: 32), d['ris_established'] as bool);
  }

  factory Rad01OutpatientOrder.fromReceipt(Map<String, dynamic> raw, {
    required int clinicId, required int patientId, required int consultationId,
  }) => Rad01OutpatientOrder.fromData(rad7Envelope(raw), clinicId: clinicId,
      patientId: patientId, consultationId: consultationId);

  void requireCancelledFrom(Rad01OutpatientOrder before) {
    if (id != before.id || clinicId != before.clinicId || patientId != before.patientId ||
        consultationId != before.consultationId || orderingStaffId != before.orderingStaffId ||
        study != before.study || modality != before.modality ||
        !before.active || before.risEstablished || risEstablished || status != 'cancelled' ||
        version != before.version + 1) { _bad(); }
  }
}

class Rad01OrderPage {
  const Rad01OrderPage._(this.items, this.hasNext);
  final List<Rad01OutpatientOrder> items;
  final bool hasNext;
  factory Rad01OrderPage.parse(Map<String, dynamic> raw, {
    required int clinicId, required int patientId, required int consultationId,
    required int page, required int perPage,
  }) {
    if (raw['success'] != true || page < 1 || page > 1000 ||
        perPage < 1 || perPage > 50) { _bad(); }
    final d = _obj(raw['data']);
    if (_id(d['clinic_id']) != clinicId || _id(d['page']) != page ||
        _id(d['per_page']) != perPage || d['has_next'] is! bool) { _bad(); }
    final rows = d['items'];
    if (rows is! List || rows.length > perPage ||
        (d['has_next'] == true && rows.length != perPage)) { _bad(); }
    final seen = <int>{};
    final result = <Rad01OutpatientOrder>[];
    for (final row in rows) {
      final parsed = Rad01OutpatientOrder.fromData(_obj(row), clinicId: clinicId,
          patientId: patientId, consultationId: consultationId);
      if (!seen.add(parsed.id)) { _bad(); }
      result.add(parsed);
    }
    return Rad01OrderPage._(List.unmodifiable(result), d['has_next'] as bool);
  }
}

class Rad01StationOptions {
  const Rad01StationOptions._(this.clinicId, this.modality, this.codes);
  final int clinicId;
  final String modality;
  final List<String> codes;
  factory Rad01StationOptions.parse(Map<String, dynamic> raw, {
    required int clinicId, required String modality,
  }) {
    final d = rad7Envelope(raw);
    if (_id(d['clinic_id']) != clinicId || d['modality'] != modality ||
        d['synthetic_registry'] != true || d['physical_station_verified'] != false) { _bad(); }
    final rows = d['stations'];
    if (rows is! List || rows.length > 100) { _bad(); }
    final codes = <String>{};
    for (final value in rows) {
      final code = _str(value, max: 16);
      if (!RegExp(r'^[A-Z0-9_]{2,16}$').hasMatch(code) || !codes.add(code)) { _bad(); }
    }
    return Rad01StationOptions._(clinicId, modality, List.unmodifiable(codes));
  }
}

class Rad01OutpatientExam {
  const Rad01OutpatientExam._(this.id, this.orderId, this.clinicId, this.patientId,
      this.consultationId, this.orderVersion, this.version, this.status,
      this.orderStatus, this.modality, this.station, this.scheduledUtc,
      this.scheduledClinic, this.timezone);
  final int id, orderId, clinicId, patientId, consultationId, orderVersion, version;
  final String status, orderStatus, modality, timezone;
  final String? station, scheduledUtc, scheduledClinic;

  factory Rad01OutpatientExam.fromReceipt(Map<String, dynamic> raw, Rad01OutpatientOrder order) {
    final d = rad7Envelope(raw);
    _held(d, [..._clinicalHolds, 'worklist_published', 'mwl_published',
      'physical_station_verified', 'diagnostic_use_authorized', 'clinical_acquisition_authorized']);
    final examId = _id(d['exam_id']);
    final accession = _str(d['accession_number'], max: 48);
    if (_id(d['id']) != examId || d['label'] != accession ||
        d['issuer_namespace'] != 'CSP-CLINIC-${order.clinicId}' ||
        _id(d['imaging_order_id']) != order.id || _id(d['clinic_id']) != order.clinicId ||
        _id(d['patient_id']) != order.patientId || _id(d['consultation_id']) != order.consultationId ||
        !d.containsKey('admission_id') || d['admission_id'] != null ||
        d['modality'] != order.modality || d['synthetic_only'] != true ||
        d['planning_only'] != true) { _bad(); }
    final status = _str(d['status']);
    final orderStatus = _str(d['order_status']);
    final orderVersion = _id(d['order_version']);
    final version = _id(d['version']);
    if (!const {'planned', 'scheduled', 'cancelled'}.contains(status) ||
        (status == 'cancelled' ? orderStatus != 'cancelled' : !_active.contains(orderStatus))) { _bad(); }
    final station = d['station_code'];
    final utc = d['scheduled_at_utc'];
    final local = d['scheduled_at_clinic'];
    if (status == 'scheduled') {
      if (station is! String || !RegExp(r'^[A-Z0-9_]{2,16}$').hasMatch(station) ||
          !_timestamp(utc).isAtSameMomentAs(_timestamp(local)) ||
          !RegExp(r'(Z|\+00:00)$').hasMatch(utc as String)) { _bad(); }
    } else if (station != null || utc != null || local != null) { _bad(); }
    return Rad01OutpatientExam._(examId, order.id, order.clinicId, order.patientId,
        order.consultationId, orderVersion, version, status, orderStatus, order.modality,
        station as String?, utc as String?, local as String?, _str(d['clinic_timezone']));
  }

  void requireEstablishedFrom(Rad01OutpatientOrder order) {
    if (orderId != order.id || clinicId != order.clinicId || patientId != order.patientId ||
        consultationId != order.consultationId || modality != order.modality ||
        !order.active || order.risEstablished || orderVersion != order.version ||
        orderStatus != order.status || version != 1 || status != 'planned') { _bad(); }
  }
  void requireScheduledFrom(Rad01OutpatientExam before, Rad01StationOptions options,
      String selectedStation, DateTime requested) {
    _same(before);
    if (!const {'planned','scheduled'}.contains(before.status) || status != 'scheduled' ||
        version != before.version + 1 || orderVersion != before.orderVersion ||
        orderStatus != before.orderStatus || options.clinicId != clinicId || options.modality != modality ||
        !options.codes.contains(selectedStation) || station != selectedStation ||
        !_timestamp(scheduledUtc).isAtSameMomentAs(requested)) { _bad(); }
  }
  void requireCancelledFrom(Rad01OutpatientExam before) {
    _same(before);
    if (!const {'planned','scheduled'}.contains(before.status) || status != 'cancelled' ||
        version != before.version + 1 || orderVersion != before.orderVersion + 1 ||
        orderStatus != 'cancelled') { _bad(); }
  }
  void _same(Rad01OutpatientExam before) {
    if (id != before.id || orderId != before.orderId || clinicId != before.clinicId ||
        patientId != before.patientId || consultationId != before.consultationId ||
        modality != before.modality) { _bad(); }
  }
}
