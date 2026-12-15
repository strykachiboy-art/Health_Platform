/// Staged synthetic-only controls. This flag is not a clinical credential.
const roleGapControlledStaged = bool.fromEnvironment('CSP_ROLE_GAP01_F2C_STAGED');

DateTime controlledExpiry(String? value, DateTime now) {
  if (value == null ||
      !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$').hasMatch(value)) {
    throw const FormatException('An explicit timezone-aware expiry is required.');
  }
  final date = DateTime.tryParse(value);
  // Dart permits overflowing calendar fields; reject those before using them.
  final day = DateTime.tryParse('${value.substring(0, 10)}T00:00:00Z');
  if (date == null || day == null || day.toIso8601String().substring(0, 10) != value.substring(0, 10) ||
      int.parse(value.substring(11, 13)) > 23 ||
      int.parse(value.substring(14, 16)) > 59 ||
      int.parse(value.substring(17, 19)) > 59 ||
      !date.isAfter(now)) {
    throw const FormatException('Invalid or expired medication order.');
  }
  if (!value.endsWith('Z')) {
    final offset = value.substring(value.length - 5);
    if (int.parse(offset.substring(0, 2)) > 23 || int.parse(offset.substring(3)) > 59) {
      throw const FormatException('Invalid timezone offset.');
    }
  }
  return date.toUtc();
}

class ControlledMedicationFields {
  const ControlledMedicationFields({required this.doseValue, required this.doseUnit, required this.frequencyCode});
  final double doseValue;
  final String doseUnit, frequencyCode;

  Map<String, dynamic> toWire() {
    if (!doseValue.isFinite || doseValue <= 0 || doseUnit.isEmpty ||
        doseUnit.trim() != doseUnit || doseUnit.length > 32 ||
        frequencyCode.length > 64 || !RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$').hasMatch(frequencyCode)) {
      throw const FormatException('Explicit structured medication fields required.');
    }
    return {'dose_value': doseValue, 'dose_unit': doseUnit, 'frequency_code': frequencyCode};
  }
}

/// Fresh exact catalogue response, never a local authorization or staff credential.
bool controlledCatalogueClassification(Map<String, dynamic> raw, int clinic, int drug) {
  final data = raw['data'];
  if (raw['success'] != true || data is! Map<String, dynamic> || data['clinic_id'] != clinic ||
      data['page'] != 1 || data['per_page'] != 25 || data['has_next'] != false ||
      data['items'] is! List || (data['items'] as List).length != 1) {
    throw const FormatException('Exact catalogue evidence unavailable.');
  }
  final row = (data['items'] as List).single;
  if (row is! Map<String, dynamic> || row['id'] != drug || !row.containsKey('clinic_id') ||
      (row['clinic_id'] != null && row['clinic_id'] != clinic) || row['is_active'] != true ||
      row['is_controlled'] is! bool || row['classification_review_required'] != false ||
      row['category'] is! String || (row['category'] == 'controlled_substance' && row['is_controlled'] != true)) {
    throw const FormatException('Medication classification unavailable or inconsistent.');
  }
  return row['is_controlled'] as bool;
}

void validateControlledDispense({required bool controlled, required bool attested,
    required bool identityVerified, required String? physicalBatch, required String expectedBatch}) {
  if (controlled) {
    if (!roleGapControlledStaged || !attested || !identityVerified || physicalBatch != expectedBatch || expectedBatch.isEmpty) {
      throw const FormatException('Controlled dispensing requires separate patient and physical batch verification.');
    }
  } else if (attested || identityVerified || physicalBatch != null) {
    throw const FormatException('No controlled line to attest.');
  }
}
