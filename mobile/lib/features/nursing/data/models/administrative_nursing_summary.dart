/// Administrative aggregates only. No clinical text may be accepted.
class AdministrativeNursingSummary {
  const AdministrativeNursingSummary._(this.groups, this.overdue);
  final Map<String, Map<String, int>> groups;
  final int overdue;
  static const statuses = <String, Set<String>>{
    'notes_by_status': {'draft', 'signed'},
    'handoffs_by_status': {'draft', 'ready', 'acknowledged', 'cancelled'},
    'care_plans_by_status': {'active', 'on_hold', 'completed', 'cancelled'},
    'tasks_by_status': {'pending', 'in_progress', 'completed', 'cancelled'},
  };
  factory AdministrativeNursingSummary.parse(Map<String, dynamic> raw, {
    required int clinicId, required int patientId, required int admissionId,
  }) {
    final keys = {'clinic_id', 'patient_id', 'admission_id', 'admission_status',
      ...statuses.keys, 'overdue_open_tasks'};
    if (clinicId <= 0 || patientId <= 0 || admissionId <= 0 ||
        raw.length != keys.length || !keys.every(raw.containsKey) ||
        raw['clinic_id'] != clinicId || raw['patient_id'] != patientId ||
        raw['admission_id'] != admissionId || raw['admission_status'] != 'admitted') {
      throw const FormatException('Administrative admission scope mismatch.');
    }
    final groups = <String, Map<String, int>>{};
    for (final entry in statuses.entries) {
      final group = raw[entry.key];
      if (group is! Map<String, dynamic> || group.length != entry.value.length ||
          !entry.value.every(group.containsKey)) {
        throw const FormatException('Invalid nursing status counts.');
      }
      final counts = <String, int>{};
      for (final state in entry.value) {
        final n = group[state];
        if (n is! int || n < 0 || n > 2147483647) {
          throw const FormatException('Invalid nursing count.');
        }
        counts[state] = n;
      }
      groups[entry.key] = Map.unmodifiable(counts);
    }
    final overdue = raw['overdue_open_tasks'];
    final tasks = groups['tasks_by_status']!;
    if (overdue is! int || overdue < 0 || overdue > tasks['pending']! + tasks['in_progress']!) {
      throw const FormatException('Invalid overdue count.');
    }
    return AdministrativeNursingSummary._(Map.unmodifiable(groups), overdue);
  }
}
