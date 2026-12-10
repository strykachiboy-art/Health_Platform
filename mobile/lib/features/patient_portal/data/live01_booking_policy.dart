/// Mirrors the existing patient portal server time rules for UI guidance only.
/// The authenticated backend remains authoritative. The appointment model uses
/// naive UTC database timestamps; explicit offsets are also accepted.
DateTime? live01PortalUtc(Object? raw) {
  if (raw is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}').hasMatch(raw)) {
    return null;
  }
  final offset = RegExp(r'(?:[zZ]|[+-]\d{2}(?::?\d{2})?)$').hasMatch(raw);
  return DateTime.tryParse(offset ? raw : '${raw}Z')?.toUtc();
}

bool live01PatientCanCancel(Map<String, dynamic> row, DateTime now) {
  final id = row['id'];
  final start = live01PortalUtc(row['scheduled_start']);
  return id is int && id > 0 && row['status'] == 'scheduled' &&
      start != null && start.isAfter(now.toUtc().add(const Duration(hours: 2)));
}

String? live01BookingTimeError(DateTime start, DateTime now) {
  final instant = start.toUtc();
  final clock = now.toUtc();
  if (instant.isBefore(clock.add(const Duration(minutes: 15)))) {
    return 'Choose a time at least 15 minutes in the future.';
  }
  if (instant.isAfter(clock.add(const Duration(days: 90)))) {
    return 'Choose a time within the next 90 days.';
  }
  return null;
}
