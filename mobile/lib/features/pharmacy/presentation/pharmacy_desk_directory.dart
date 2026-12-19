import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_page.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

enum DeskList { patients, orders, items, batches }

class DeskChoice {
  const DeskChoice(this.id, this.name, {this.detail, this.drug, this.prescribed,
    this.remaining, this.onHand, this.expiry});
  final int id;
  final String name;
  final String? detail, expiry;
  final int? drug, prescribed, remaining, onHand;
}

class DeskPage {
  const DeskPage(this.rows, this.page, this.more);
  final List<DeskChoice> rows;
  final int page;
  final bool more;
}

typedef DeskProduct = ({String title, bool controlled, String? strength, String? form});

class DeskAccessLost implements Exception {
  const DeskAccessLost();
}

/// SELECT01 directory reads only. All request paths derive from a selected
/// parent. The signed-in actor supplies the clinic, never a query parameter.
class PharmacyDeskDirectory {
  PharmacyDeskDirectory(PharmacyInventoryRemoteDataSource inventory)
      : revision = inventory.sessionNavigationGuard.revision,
        _picker = SpecializedPicker(api: inventory.apiClient,
          load: inventory.loadSession, guard: inventory.sessionNavigationGuard);

  final SpecializedPicker _picker;
  final int revision;
  AuthTokenResponse? _actor;
  int? get clinic => _actor?.clinicContextId;
  int? get user => _actor?.userId;
  bool get current => _picker.guard.canAccessProtectedRoutes &&
      _picker.guard.revision == revision;

  Future<void> verify() async {
    try {
      if (!current) {
        throw const DeskAccessLost();
      }
      final actor = await _picker.session(revision, const {'pharmacist'});
      if (actor.accessToken.trim() != actor.accessToken ||
          (_actor != null && !SpecializedPicker.same(_actor!, actor))) {
        throw const DeskAccessLost();
      }
      _actor = actor;
    } on Object {
      throw const DeskAccessLost();
    }
  }

  static int _id(int? value) {
    if (value == null || value < 1 || value > 2147483647) {
      throw const FormatException('Invalid selection ID.');
    }
    return value;
  }

  Future<DeskProduct> product(DeskChoice item) async {
    await verify();
    final id = _id(item.drug);
    final raw = await _picker.api.getJson('api/v1/pharmacy/drugs/$id',
        bearerToken: _actor!.accessToken);
    await verify();
    final data = raw['data'];
    if (raw['success'] != true || data is! Map<String, dynamic>) {
      throw const FormatException('Drug unavailable.');
    }
    final drug = PharmacyDrug.fromJson(data, expectedClinicId: clinic!, expectedId: id);
    if (!drug.isActive || drug.name != item.name ||
        (drug.category == 'controlled_substance' && !drug.isControlled)) {
      throw const FormatException('Catalogue selection changed.');
    }
    final form = (data['dosage_form'] as String?)?.trim();
    final strength = drug.strength?.trim();
    final parts = [drug.name];
    for (final value in [strength, form]) {
      if (value != null && value.isNotEmpty &&
          !drug.name.toLowerCase().contains(value.toLowerCase())) {
        parts.add(value);
      }
    }
    return (title: parts.join(' · '), controlled: drug.isControlled,
        strength: strength, form: form);
  }

  Future<DeskPage> read(DeskList kind, int page, {String term = '',
      int? patient, int? order, DeskChoice? item, int? quantity}) async {
    await verify();
    const base = 'api/v1/pharmacy/selection';
    if (page < 1 || page > 1000) {
      throw const FormatException('Invalid page.');
    }
    final path = switch (kind) {
      DeskList.patients => 'api/v1/patients',
      DeskList.orders => '$base/patients/${_id(patient)}/prescriptions',
      DeskList.items => '$base/prescriptions/${_id(order)}/items',
      DeskList.batches => '$base/prescriptions/${_id(order)}/items/${_id(item?.id)}/batches',
    };
    final filters = clinicalSelectionQuery(term, maxLength: 150);
    final exact = int.tryParse(filters['exact_id'] ?? '');
    final uri = Uri(path: path, queryParameters: {
      'page': '$page', 'per_page': '25',
      if (kind == DeskList.patients) 'active_only': 'true',
      if (kind == DeskList.batches) 'minimum_quantity': '${_id(quantity)}',
      if (exact != null) 'exact_id': '$exact',
      if (filters.containsKey('search'))
        (kind == DeskList.patients ? 'search' : 'q'): filters['search']!,
    });
    final raw = await _picker.api.getJson(uri.toString(),
        bearerToken: _actor!.accessToken);
    await verify();
    final data = raw['data'];
    if (raw['success'] != true || data is! Map<String, dynamic>) {
      throw const FormatException('Directory unavailable.');
    }
    if (kind == DeskList.patients) {
      final list = PatientPage.fromJson(data);
      if (list.page != page || list.perPage != 25 ||
          list.items.length > list.total || (exact != null && list.total > 1) ||
          list.items.map((p) => p.id).toSet().length != list.items.length ||
          list.items.any((p) => p.clinicId != clinic || !p.isActive ||
              (exact != null && exact != p.id))) {
        throw const FormatException('Patient scope mismatch.');
      }
      return DeskPage([
        for (final p in list.items)
          DeskChoice(_id(p.id), p.fullName, detail: p.patientNumber),
      ], page, page * 25 < list.total);
    }
    final parsed = SpecializedPage.parse(raw, clinicId: clinic!, page: page,
      exactId: exact, inheritedClinic: kind == DeskList.items, parents: {
        if (kind == DeskList.orders) 'patient_id': patient!,
        if (kind == DeskList.items) 'prescription_id': order!,
        if (kind == DeskList.batches) 'drug_id': item!.drug!,
      });
    final rows = data['items'] as List;
    final choices = <DeskChoice>[];
    for (var i = 0; i < parsed.items.length; i++) {
      final choice = parsed.items[i];
      final row = rows[i] as Map<String, dynamic>;
      if (kind == DeskList.orders) {
        if (row['status'] != 'active') {
          throw const FormatException('Order is no longer active.');
        }
        choices.add(DeskChoice(choice.id, choice.label));
        continue;
      }
      final drug = _id(row['drug_id'] as int?);
      final remaining = _id(row['remaining_quantity'] as int?);
      if (kind == DeskList.items) {
        final count = _id(row['quantity'] as int?);
        if (remaining > count) {
          throw const FormatException('Remaining quantity unavailable.');
        }
        choices.add(DeskChoice(choice.id, choice.label, drug: drug,
            prescribed: count, remaining: remaining));
        continue;
      }
      final expiry = row['expiry_date'] as String;
      final date = DateTime.tryParse('${expiry}T00:00:00Z');
      final stock = row['quantity_on_hand'] as int;
      if (date == null || date.toIso8601String().split('T').first != expiry ||
          !date.isAfter(DateTime.now().toUtc()) ||
          row['batch_number'] != choice.label || stock < quantity! ||
          remaining < quantity || remaining > item!.prescribed!) {
        throw const FormatException('Batch eligibility changed.');
      }
      choices.add(DeskChoice(choice.id, choice.label, drug: drug,
          onHand: stock, expiry: expiry, remaining: remaining));
    }
    return DeskPage(List.unmodifiable(choices), page, parsed.hasNext);
  }
}
