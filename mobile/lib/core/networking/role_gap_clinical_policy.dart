import 'role_gap_operations_policy.dart';

const roleGapClinicalStaged = roleGapOperationsStaged &&
    bool.fromEnvironment('CSP_ROLE_GAP01_F1C_STAGED', defaultValue: false);
const clinicalRoles = {'doctor', 'nurse', 'emt', 'paramedic'};
const epcrActions = {'draft', 'sign', 'amend', 'observe', 'release', 'acknowledge', 'exception'};
const medicationActions = {'authorize', 'administered', 'held', 'refused', 'cancelled', 'expired', 'correct'};

String? clinicalKind(Uri uri) {
  final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  final chart = RegExp(r'^api/v1/patients/([1-9][0-9]{0,9})/clinical-timeline/ambulance-reports/([1-9][0-9]{0,9})$').firstMatch(path);
  if (chart != null && int.parse(chart.group(1)!) <= 2147483647 && int.parse(chart.group(2)!) <= 2147483647) return 'publication';
  final match = RegExp(r'^api/v1/ambulance/trips/([1-9][0-9]{0,9})/(records/epcr|epcr-integrity|medication-records|medication-options)$').firstMatch(path);
  if (match == null || int.parse(match.group(1)!) > 2147483647) {
    return null;
  }
  return switch (match.group(2)) {
    'records/epcr' => 'epcr', 'epcr-integrity' => 'integrity',
    'medication-records' => 'medication', _ => 'options',
  };
}

bool clinicalRole(String kind, String role, String? action) {
  if (!clinicalRoles.contains(role)) return false;
  if (kind == 'publication') return const {'doctor','nurse'}.contains(role) && action == null;
  if (kind == 'options') return role == 'doctor' && action == null;
  if (action == null) return const {'epcr','integrity','medication'}.contains(kind);
  if (kind == 'epcr') {
    if (const {'draft','sign','amend','observe'}.contains(action)) {
      return const {'emt','paramedic'}.contains(role);
    }
    if (action == 'acknowledge') return role == 'doctor' || role == 'nurse';
    return role == 'doctor' && const {'release','exception'}.contains(action);
  }
  if (kind == 'medication') {
    if (const {'authorize','cancelled','expired','correct'}.contains(action)) {
      return role == 'doctor';
    }
    return const {'emt','paramedic'}.contains(role) && const {'administered','held','refused'}.contains(action);
  }
  return false;
}

bool clinicalTransport(Uri uri, String method, {required bool emptyBody}) {
  final kind = clinicalKind(uri);
  if (kind == null || uri.hasFragment || uri.userInfo.isNotEmpty) return false;
  if (method == 'POST') {
    return !emptyBody && !uri.hasQuery && const {'epcr','medication'}.contains(kind);
  }
  if (method != 'GET' || !emptyBody) return false;
  final q = uri.queryParametersAll;
  if (q.values.any((v) => v.length != 1)) return false;
  if (kind == 'integrity' || kind == 'publication') return q.isEmpty;
  final cursor = kind == 'options' ? 'after_drug_id' : 'after_revision';
  if (q.keys.any((key) => key != cursor && !(kind == 'options' && key == 'q'))) return false;
  final text = q['q']?.single;
  if (text != null && (text.length > 120 || text.contains(RegExp(r'[\x00-\x1f\x7f]')))) return false;
  final value = q[cursor]?.single;
  return value == null || (RegExp(r'^(0|[1-9][0-9]{0,9})$').hasMatch(value) && int.parse(value) <= 2147483647);
}
