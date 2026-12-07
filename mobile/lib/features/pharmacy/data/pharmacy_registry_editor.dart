import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

const pharmacyRegistryTextLimits = <String, int>{
  'name': 150,
  'generic_name': 150,
  'manufacturer': 150,
  'dosage_form': 50,
  'strength': 50,
  'barcode': 80,
  'rxnorm_code': 20,
};
const pharmacyRegistryCategories = <String>[
  'antibiotic',
  'analgesic',
  'antiviral',
  'antihistamine',
  'vitamin',
  'controlled_substance',
  'other',
];

class RegistryReview {
  const RegistryReview(this.drug, this.fields, this.updatedAt);
  final PharmacyDrug drug;
  final Map<String, dynamic> fields;
  final String updatedAt;
}

/// Edit and activation are distinct operations with distinct backend roles.
/// Global catalogue records can be read but never changed from a clinic.
class PharmacyRegistryEditor {
  PharmacyRegistryEditor(this.inventory);
  final PharmacyInventoryRemoteDataSource inventory;
  bool _attempted = false;
  bool get writeAttempted => _attempted;
  SpecializedPicker get _picker => SpecializedPicker(
    api: inventory.apiClient,
    load: inventory.loadSession,
    guard: inventory.sessionNavigationGuard,
  );
  Future<AuthTokenResponse> actor(int revision, Set<String> roles) =>
      _picker.session(revision, roles);
  Future<void> verify(
    AuthTokenResponse before,
    int revision,
    Set<String> roles,
  ) async {
    if (!SpecializedPicker.same(before, await actor(revision, roles))) {
      throw const FormatException('Registry session changed.');
    }
  }

  static Map<String, dynamic> _row(Map<String, dynamic> response) {
    final row = response['data'];
    if (response['success'] != true || row is! Map<String, dynamic>) {
      throw const FormatException('Registry response unavailable.');
    }
    return row;
  }

  static String? _price(Object? value) {
    if (value == null) {
      return null;
    }
    final raw = value.toString();
    if (!RegExp(r'^\d+(\.\d+)?$').hasMatch(raw)) {
      throw const FormatException('Invalid registry price.');
    }
    final parts = raw.split('.');
    final whole = parts[0].replaceFirst(RegExp(r'^0+(?=\d)'), '');
    final fraction = parts.length == 2
        ? parts[1].replaceFirst(RegExp(r'0+$'), '')
        : '';
    return fraction.isEmpty ? whole : '$whole.$fraction';
  }

  static RegistryReview _parse(Map<String, dynamic> raw, int clinic, int id) {
    final drug = PharmacyDrug.fromJson(
      raw,
      expectedClinicId: clinic,
      expectedId: id,
    );
    final fields = <String, dynamic>{
      'category': drug.category,
      'is_controlled': drug.isControlled,
    };
    for (final entry in pharmacyRegistryTextLimits.entries) {
      if (!raw.containsKey(entry.key)) {
        throw const FormatException('Missing registry field.');
      }
      final value = raw[entry.key];
      if ((value != null && (value is! String || value.length > entry.value)) ||
          (entry.key == 'name' && (value is! String || value.trim().isEmpty))) {
        throw const FormatException('Invalid registry field.');
      }
      fields[entry.key] = value;
    }
    if (!raw.containsKey('unit_price')) {
      throw const FormatException('Missing registry price.');
    }
    fields['unit_price'] = _price(raw['unit_price']);
    final revision = raw['updated_at'];
    if (revision is! String || DateTime.tryParse(revision) == null) {
      throw const FormatException('Invalid registry revision.');
    }
    return RegistryReview(drug, Map.unmodifiable(fields), revision);
  }

  Future<RegistryReview> read(
    int id,
    AuthTokenResponse before,
    int revision,
  ) async {
    if (id <= 0 || id > 2147483647) {
      throw ArgumentError.value(id);
    }
    const roles = {'admin', 'pharmacist'};
    await verify(before, revision, roles);
    final raw = await inventory.apiClient.getJson(
      'api/v1/pharmacy/drugs/$id',
      bearerToken: before.accessToken,
    );
    await verify(before, revision, roles);
    return _parse(_row(raw), before.clinicContextId!, id);
  }

  static bool _same(RegistryReview a, RegistryReview b) =>
      a.drug.id == b.drug.id &&
      a.drug.clinicId == b.drug.clinicId &&
      a.drug.isActive == b.drug.isActive &&
      a.updatedAt == b.updatedAt &&
      a.fields.entries.every(
        (e) => b.fields.containsKey(e.key) && b.fields[e.key] == e.value,
      );
  static Map<String, dynamic> validateChanges(
    RegistryReview review,
    Map<String, dynamic> desired,
  ) {
    final body = <String, dynamic>{};
    for (final entry in desired.entries) {
      final key = entry.key;
      final value = entry.value;
      if (pharmacyRegistryTextLimits.containsKey(key)) {
        if (value != null &&
            (value is! String ||
                value != value.trim() ||
                value.length > pharmacyRegistryTextLimits[key]!)) {
          throw const FormatException('Invalid registry text.');
        }
        if (key == 'name' && (value is! String || value.isEmpty)) {
          throw const FormatException('Drug name is required.');
        }
      } else if (key == 'category') {
        if (!pharmacyRegistryCategories.contains(value)) {
          throw const FormatException('Invalid drug category.');
        }
      } else if (key == 'is_controlled') {
        if (value is! bool) {
          throw const FormatException('Invalid controlled flag.');
        }
      } else if (key == 'unit_price') {
        // Preserve decimal text; do not convert prices through a floating point type.
        if (value != null &&
            (value is! String ||
                !RegExp(r'^\d{1,10}(\.\d{1,2})?$').hasMatch(value))) {
          throw const FormatException(
            'Enter a nonnegative decimal price with up to two fractional digits.',
          );
        }
      } else {
        throw const FormatException('Unsupported registry field.');
      }
      final normalized = key == 'unit_price' ? _price(value) : value;
      if (normalized != review.fields[key]) {
        body[key] = normalized;
      }
    }
    final category = body['category'] ?? review.fields['category'];
    final controlled = body['is_controlled'] ?? review.fields['is_controlled'];
    if (category == 'controlled_substance' && controlled != true) {
      throw const FormatException(
        'Controlled category requires controlled flag.',
      );
    }
    if (body.isEmpty) {
      throw const FormatException('No changed fields.');
    }
    return body;
  }

  Future<RegistryReview> change(
    RegistryReview review,
    AuthTokenResponse original,
    int revision, {
    Map<String, dynamic>? fields,
    bool? active,
  }) async {
    if (_attempted || ((fields == null) == (active == null))) {
      throw const FormatException('Registry operation unavailable.');
    }
    final roles = fields != null ? const {'pharmacist'} : const {'admin'};
    await verify(original, revision, roles);
    if (review.drug.clinicId != original.clinicContextId ||
        (active != null && active == review.drug.isActive)) {
      throw const FormatException('Clinic-specific changed record required.');
    }
    final body = fields == null
        ? <String, dynamic>{}
        : validateChanges(review, fields);
    final fresh = await read(review.drug.id, original, revision);
    if (!_same(review, fresh)) {
      throw const FormatException('Registry evidence changed. Review again.');
    }
    await verify(original, revision, roles);
    if (_attempted) {
      throw const FormatException('Registry write already attempted.');
    }
    _attempted = true;
    final path = 'api/v1/pharmacy/drugs/${review.drug.id}';
    final response = active == null
        ? await inventory.apiClient.patchJson(
            path,
            body: body,
            bearerToken: original.accessToken,
          )
        : await inventory.apiClient.postJson(
            '$path/${active ? "activate" : "deactivate"}',
            body: body,
            bearerToken: original.accessToken,
          );
    await verify(original, revision, roles);
    final accepted = _parse(
      _row(response),
      original.clinicContextId!,
      review.drug.id,
    );
    final confirmed = await read(review.drug.id, original, revision);
    if (!_same(accepted, confirmed) ||
        confirmed.drug.clinicId != original.clinicContextId ||
        (active != null && confirmed.drug.isActive != active) ||
        body.entries.any((e) => confirmed.fields[e.key] != e.value)) {
      throw const FormatException(
        'Registry write outcome unconfirmed. Reconcile server records.',
      );
    }
    return confirmed;
  }
}
