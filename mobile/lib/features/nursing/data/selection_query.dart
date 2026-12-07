/// SELECT01: explicit exact IDs, literal directory searches, bounded pages.
/// No clinic/actor input is accepted. The authenticated server owns scope.
Map<String, String> clinicalSelectionQuery(String raw, {int maxLength = 100}) {
  final term = raw.trim();
  if (term.length > maxLength || raw.codeUnits.any((c) => c < 32 || c == 127)) {
    throw const FormatException('Invalid directory search.');
  }
  if (term.isEmpty) return const <String, String>{};
  if (term.startsWith('#')) {
    final digits = term.substring(1);
    final id = int.tryParse(digits);
    if (!RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(digits) ||
        id == null ||
        id > 2147483647) {
      throw const FormatException('Invalid exact record ID.');
    }
    return {'exact_id': '$id'};
  }
  return {'search': term};
}

class ClinicalStaffOption {
  const ClinicalStaffOption(this.id, this.name);
  final int id;
  final String name;
}

class ClinicalStaffPage {
  const ClinicalStaffPage(this.items, this.hasNext);
  final List<ClinicalStaffOption> items;
  final bool hasNext;

  factory ClinicalStaffPage.fromEnvelope(
    Map<String, dynamic> envelope, {
    required int clinicId,
    required int page,
    required int perPage,
    int? exactId,
  }) {
    final data = envelope['data'];
    if (data is! Map<String, dynamic> ||
        data['page'] != page ||
        data['per_page'] != perPage ||
        page < 1 ||
        perPage < 1 ||
        perPage > 50) {
      throw const FormatException('Invalid staff directory page.');
    }
    final raw = data['items'];
    final total = data['total'];
    if (raw is! List ||
        total is! int ||
        total < 0 ||
        raw.length > perPage ||
        raw.length > total ||
        (exactId != null && total > 1)) {
      throw const FormatException('Invalid staff directory rows.');
    }
    final seen = <int>{};
    final rows = <ClinicalStaffOption>[];
    for (final item in raw) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('Invalid staff directory row.');
      }
      final id = item['id'];
      final first = item['first_name'];
      final last = item['last_name'];
      if (id is! int ||
          id <= 0 ||
          id > 2147483647 ||
          !seen.add(id) ||
          item['clinic_id'] != clinicId ||
          item['status'] != 'active' ||
          (exactId != null && id != exactId) ||
          first is! String ||
          last is! String ||
          first.trim().isEmpty ||
          last.trim().isEmpty) {
        throw const FormatException(
          'Staff directory scope or eligibility mismatch.',
        );
      }
      rows.add(ClinicalStaffOption(id, '${first.trim()} ${last.trim()}'));
    }
    return ClinicalStaffPage(List.unmodifiable(rows), page * perPage < total);
  }
}
