/// Opaque response comparison and server clock validation; never grants media.
String consultationSyncRevision(Object? raw) {
  if (raw is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw)) {
    throw const FormatException('Unverified consultation revision');
  }
  return raw;
}

DateTime? consultationServerInstant(Object? value) {
  if (value is! int || value <= 0 || value > 253402300799) return null;
  return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
}

void validateConsultationClock(Map<String, dynamic> row) {
  final zone = row['clinic_timezone'];
  if (consultationServerInstant(row['server_now']) == null ||
      !row.containsKey('clinic_timezone') ||
      (zone != null && (zone is! String || zone.isEmpty || zone.length > 128 ||
          !RegExp(r'^[A-Za-z0-9_+./-]+$').hasMatch(zone)))) {
    throw const FormatException('Invalid consultation clock');
  }
}
