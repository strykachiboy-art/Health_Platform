part of 'sa_workspace_remote.dart';

// Reuse the existing session, review and one-shot gate; no independent
// credentials, transport, cache or offline mutation channel.
extension _AdminOperationalRemote on SaWorkspaceRemote {
  void _adminTarget(SaSession s, SaRequest q) {
    if ((!adminMode && !doctorMode && !accountantMode && !pharmacistMode && !nurseMode) ||
        !allows(s, q.operation) ||
        (q.operation.adminSpec!.selected && q.values['id'] != s.clinic)) {
      throw const SaUnavailable();
    }
    if (q.operation == SaOperation.adminTransferCreate &&
        q.values['destination_clinic_id'] == s.clinic) {
      throw const SaUnavailable();
    }
  }

  SaResult _adminParse(
    SaSession s,
    SaRequest q,
    Map<String, dynamic> raw,
    String shape,
    String scope,
    List<String> keys,
    Map<String, String> match, {
    bool select = false,
  }) {
    SaWorkspaceRemote._require(raw['error'] == null && raw['success'] != false);
    final explicit = const {
      'data',
      'dataPage',
      'rootPage',
      'integrationPage',
      'asset',
      'assignment',
      'history',
      'maintenance',
    }.contains(shape);
    if (explicit) {
      SaWorkspaceRemote._require(raw['success'] == true);
    }
    Map<String, dynamic>? pagination;
    final List<Map<String, dynamic>> incoming;
    switch (shape) {
      case 'dataPage':
        pagination = SaWorkspaceRemote._object(raw['data']);
        incoming = SaWorkspaceRemote._rows(pagination['items']);
      case 'rootPage':
      case 'rawPage':
        pagination = raw;
        incoming = SaWorkspaceRemote._rows(raw['items']);
      case 'integrationPage':
        pagination = SaWorkspaceRemote._object(raw['pagination']);
        incoming = SaWorkspaceRemote._rows(raw['data']);
      case 'clinicList':
        incoming = SaWorkspaceRemote._rows(raw['data']);
      case 'clinicObject':
      case 'data':
        incoming = [SaWorkspaceRemote._object(raw['data'])];
      case 'raw':
        incoming = [raw];
      case 'asset':
      case 'assignment':
      case 'history':
      case 'maintenance':
      case 'ward':
      case 'bed':
      case 'reservation':
        incoming = [SaWorkspaceRemote._object(raw[shape])];
      default:
        throw const FormatException(
          'Unexpected administrative response shape.',
        );
    }
    final ids = <int>{};
    final rows = <Map<String, dynamic>>[];
    for (final row in incoming) {
      final id = SaWorkspaceRemote._positive(row['id']);
      SaWorkspaceRemote._require(id <= 2147483647 && ids.add(id));
      if (scope == 'clinic') {
        SaWorkspaceRemote._require(
          row['clinic_id'] == s.clinic && s.clinic != null,
        );
      } else if (scope == 'transfer' || scope == 'transferSource') {
        final source = SaWorkspaceRemote._positive(row['source_clinic_id']);
        final destination = SaWorkspaceRemote._positive(
          row['destination_clinic_id'],
        );
        SaWorkspaceRemote._require(
          source != destination &&
              s.clinic != null &&
              (source == s.clinic ||
                  (scope == 'transfer' && destination == s.clinic)),
        );
        SaWorkspaceRemote._positive(row['item_id']);
        SaWorkspaceRemote._positive(row['quantity']);
        final requester = SaWorkspaceRemote._positive(row['requested_by_id']);
        if (const {
          'approved',
          'in_transit',
          'completed',
        }.contains(row['status'])) {
          final approver = SaWorkspaceRemote._positive(row['approved_by_id']);
          SaWorkspaceRemote._require(approver != requester);
        }
        SaWorkspaceRemote._require(
          const {
            'pending',
            'approved',
            'in_transit',
            'completed',
            'cancelled',
          }.contains(row['status']),
        );
      } else if (scope == 'supplier') {
        SaWorkspaceRemote._require(
          row.containsKey('clinic_id') &&
              (row['clinic_id'] == null || row['clinic_id'] == s.clinic),
        );
      } else {
        // These routes use verified server membership or parent scope; not
        // every serializer repeats clinic_id. Reject contradictory scope.
        SaWorkspaceRemote._require(
          !row.containsKey('clinic_id') || row['clinic_id'] == s.clinic,
        );
      }
      for (final e in match.entries) {
        if (select && e.key == 'id') {
          continue;
        }
        final wanted = q.values[e.value];
        if (wanted != null) {
          SaWorkspaceRemote._require(row[e.key] == wanted);
        }
      }
      if (keys.contains('is_controlled') && keys.contains('strength')) {
        SaWorkspaceRemote._require(row['name'] is String &&
            (row['name'] as String).trim().isNotEmpty &&
            row['is_active'] is bool && row['is_controlled'] is bool &&
            const {'antibiotic', 'analgesic', 'antiviral', 'antihistamine',
              'vitamin', 'controlled_substance', 'other'}.contains(row['category']));
      }
      if (keys.contains('drug_id') && keys.contains('expiry_date')) {
        SaWorkspaceRemote._positive(row['drug_id']);
        final quantity = row['quantity_on_hand'];
        final reorder = row['reorder_level'];
        final expiry = row['expiry_date'];
        final parsed = expiry is String ? DateTime.tryParse(expiry) : null;
        SaWorkspaceRemote._require(quantity is int && quantity >= 0 &&
            reorder is int && reorder >= 0 && row['batch_number'] is String &&
            parsed != null && expiry == parsed.toIso8601String().substring(0, 10));
        if (row['supplier_id'] != null) {
          SaWorkspaceRemote._positive(row['supplier_id']);
        }
      }
      if (keys.contains('sample_type') && keys.contains('critical_low')) {
        SaWorkspaceRemote._require(row['name'] is String &&
            (row['name'] as String).trim().isNotEmpty && row['is_active'] is bool &&
            const {'blood', 'urine', 'stool', 'saliva', 'tissue', 'swab', 'other'}.contains(row['sample_type']));
        if (q.operation == SaOperation.labCatalogueList && q.values['active_only'] == true) {
          SaWorkspaceRemote._require(row['is_active'] == true);
        }
      }
      final projected = SaWorkspaceRemote._project(row, keys.toSet());
      if (q.operation == SaOperation.pharmacyDispenseHistory ||
          q.operation == SaOperation.pharmacyDispenseDetail) {
        // Flask scopes these records through the owning prescription; its
        // serializer does not repeat clinic_id. Never infer patient identity.
        final prescription = SaWorkspaceRemote._positive(row['prescription_id']);
        final staff = SaWorkspaceRemote._positive(row['dispensed_by_id']);
        SaWorkspaceRemote._require(prescription <= 2147483647 && staff <= 2147483647 &&
            prescription == q.values['prescription_id'] &&
            const {'pending', 'partially_dispensed', 'dispensed', 'cancelled'}.contains(row['status']));
        for (final key in const ['created_at', 'updated_at', 'dispensed_at']) {
          final value = row[key];
          SaWorkspaceRemote._require(row.containsKey(key) &&
              ((key == 'dispensed_at' && value == null) ||
               (value is String && value.length <= 80 && DateTime.tryParse(value) != null)));
        }
        final lines = SaWorkspaceRemote._rows(row['items']);
        SaWorkspaceRemote._require(lines.length <= 100);
        final lineIds = <int>{};
        final allocations = <String>[];
        for (final line in lines) {
          final lineId = SaWorkspaceRemote._positive(line['id']);
          final batch = SaWorkspaceRemote._positive(line['batch_id']);
          final item = line['prescription_item_id'];
          final quantity = line['quantity_dispensed'];
          SaWorkspaceRemote._require(lineId <= 2147483647 && lineIds.add(lineId) &&
              batch <= 2147483647 && line['dispense_record_id'] == id &&
              line.containsKey('prescription_item_id') &&
              (item == null || (item is int && item > 0 && item <= 2147483647)) &&
              quantity is int && quantity >= 0 && quantity <= 2147483647);
          allocations.add('Line $lineId | item ${item ?? "unlinked legacy"} | batch $batch | quantity $quantity');
        }
        projected['allocation_count'] = lines.length;
        projected['allocations'] = allocations.isEmpty ? 'No allocations reported' : allocations.join('\n');
      }
      SaWorkspaceRemote._require(
        projected.values.every(
          (v) =>
              v == null ||
              v is bool ||
              v is num ||
              (v is String && v.length <= 12000),
        ),
      );
      if (!select || id == q.values['id']) {
        rows.add(projected);
      }
    }
    if (pagination != null) {
      final requested = select
          ? q.values['lookup_page'] as int
          : q.values['page'] as int?;
      final per = select ? 20 : q.values['per_page'];
      SaWorkspaceRemote._require(per == null || pagination['per_page'] == per);
      final checked = _page(
        pagination,
        select ? incoming : rows,
        requested: requested,
      );
      if (select) {
        SaWorkspaceRemote._require(rows.length == 1);
        return SaResult(rows);
      }
      return checked;
    }
    return SaResult(rows);
  }

  SaResult _adminReadResult(
    SaSession s,
    SaRequest q,
    Map<String, dynamic> raw,
  ) {
    _adminTarget(s, q);
    final spec = q.operation.adminSpec!;
    final result = _adminParse(
      s,
      q,
      raw,
      spec.shape,
      spec.scope,
      spec.keys,
      spec.match,
    );
    if (adminMode && q.operation == SaOperation.adminClinicDetail &&
        q.values['id'] == s.clinic) {
      final row = SaWorkspaceRemote._object(raw['data']);
      final credits = row['ai_credits'];
      final requests = row['ai_requests_this_month'];
      final present = row.containsKey('ai_credits') ||
          row.containsKey('ai_requests_this_month');
      if (present) {
        SaWorkspaceRemote._require(credits is int && credits >= 0 &&
            requests is int && requests >= 0);
        result.rows.single.addAll({
          'ai_credits': credits,
          'ai_requests_this_month': requests,
        });
      }
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> _adminPreflight(
    SaSession s,
    SaRequest q,
  ) async {
    _adminTarget(s, q);
    final spec = q.operation.adminSpec!;
    final rows = <Map<String, dynamic>>[];
    for (final a in spec.anchors) {
      if (a.skip.isNotEmpty && q.values[a.skip] == null) {
        continue;
      }
      final path = 'api/v1/${SaAdminSpec.render(a.path, q.values)}';
      final parsed = _adminParse(
        s,
        q,
        await _get(s, q.operation, path),
        a.shape,
        a.scope,
        a.keys,
        a.match,
        select: a.select,
      );
      SaWorkspaceRemote._require(parsed.rows.length == 1);
      final row = parsed.rows.single;
      for (final e in a.state.entries) {
        SaWorkspaceRemote._require(e.value.contains(row[e.key]));
      }
      if (q.operation == SaOperation.adminClinicBranchConfiguration) {
        SaWorkspaceRemote._require(row.containsKey('parent_clinic_id') &&
            row['is_headquarters'] is bool);
        final parent = row['parent_clinic_id'];
        SaWorkspaceRemote._require(parent == null || (parent is int && parent > 0));
        if (a.path == 'clinics/{id}') {
          SaWorkspaceRemote._require(parent != q.body['parent_clinic_id'] ||
              row['is_headquarters'] != q.body['is_headquarters']);
        }
      }
      if (q.operation == SaOperation.adminBedMaintenance &&
          a.shape == 'raw' &&
          a.keys.contains('bed_number')) {
        SaWorkspaceRemote._require(
          row['status'] ==
              (q.body['under_maintenance'] == true
                  ? 'available'
                  : 'maintenance'),
        );
      }
      if (q.operation == SaOperation.adminTransferCreate) {
        final available = row['quantity_on_hand'];
        SaWorkspaceRemote._require(
          available is int && available >= (q.values['quantity'] as int),
        );
      }
      rows.add(row);
    }
    return rows;
  }

  String _adminKey(SaSession s, SaRequest q) {
    final spec = q.operation.adminSpec!;
    // Session-only lock. No persisted input, request retry or auto replay.
    return 'admin-workspace|${s.actor.userId}|${s.actor.tenantId}|${s.clinic}|${q.operation.name}|${q.path}|${jsonEncode([for (final k in spec.createKey) q.values[k]])}';
  }

  SaResult _adminReceipt(
    SaSession s,
    SaRequest q,
    Map<String, dynamic> raw,
    List<Map<String, dynamic>> latest,
  ) {
    _adminTarget(s, q);
    final spec = q.operation.adminSpec!;
    if (spec.shape == 'familyDelete') {
      SaWorkspaceRemote._require(
        raw['success'] == true &&
            raw['message'] == 'Family member removed successfully',
      );
      return SaResult([
        {'id': q.values['id'], 'patient_id': q.values['patient_id']},
      ], note: 'Server confirmed family contact removal.');
    }
    final result = _adminParse(
      s,
      q,
      raw,
      spec.shape,
      spec.scope,
      spec.keys,
      spec.match,
    );
    final row = result.rows.single;
    if (const {SaOperation.pharmacyDrugMetadata, SaOperation.pharmacyDrugActivate,
      SaOperation.pharmacyDrugDeactivate}.contains(q.operation)) {
      final previous = latest.single;
      for (final key in const ['name', 'generic_name', 'category', 'rxnorm_code',
        'dosage_form', 'strength', 'unit_price', 'is_controlled', 'manufacturer', 'barcode', 'is_active']) {
        if (q.body.containsKey(key) || (key == 'is_active' &&
            q.operation != SaOperation.pharmacyDrugMetadata)) {
          continue;
        }
        SaWorkspaceRemote._require(row[key] == previous[key]);
      }
    }
    if (q.operation == SaOperation.pharmacyBatchCreate) {
      SaWorkspaceRemote._require(row.containsKey('supplier_id') &&
          row['supplier_id'] == q.body['supplier_id']);
    }
    if (q.operation == SaOperation.labCatalogueDraft) {
      SaWorkspaceRemote._require(const ['critical_low', 'critical_high', 'price', 'reference_range', 'unit']
          .every((key) => row.containsKey(key) && row[key] == null));
    }
    if (q.operation == SaOperation.adminClinicBranchConfiguration) {
      SaWorkspaceRemote._require(row.containsKey('parent_clinic_id') &&
          row['is_headquarters'] is bool &&
          raw['message'] == 'Clinic branch configuration updated successfully');
    }
    for (final e in spec.expected.entries) {
      SaWorkspaceRemote._require(row[e.key] == e.value);
    }
    for (final key in spec.echo) {
      if (!q.body.containsKey(key)) {
        continue;
      }
      if (spec.decimal.contains(key)) {
        SaWorkspaceRemote._require(
          SaWorkspaceRemote._money(row[key]) ==
              SaWorkspaceRemote._money(q.body[key]),
        );
      } else {
        SaWorkspaceRemote._require(row[key] == q.body[key]);
      }
    }
    if (const {
      SaOperation.adminMaintenanceStart,
      SaOperation.adminMaintenanceComplete,
      SaOperation.adminMaintenanceCancel,
    }.contains(q.operation)) {
      SaWorkspaceRemote._require(row['asset_id'] == latest.single['asset_id']);
    }
    if (const {
      SaOperation.adminSettingsEnable,
      SaOperation.adminSettingsDisable,
      SaOperation.adminIntegrationEnable,
      SaOperation.adminIntegrationDisable,
    }.contains(q.operation)) {
      SaWorkspaceRemote._require(row['id'] == latest.single['id']);
    }
    if (q.operation == SaOperation.adminStockMovement) {
      final quantity = q.body['quantity'] as int;
      final type = q.body['movement_type'];
      final incoming =
          type == 'restock' || (type == 'adjustment' && quantity > 0);
      SaWorkspaceRemote._require(
        row['quantity'] == quantity.abs() &&
            row['batch_id'] == q.body['batch_id'] &&
            row['direction'] == (incoming ? 'in' : 'out'),
      );
    }
    if (const {
      SaOperation.adminTransferApprove,
      SaOperation.adminTransferComplete,
      SaOperation.adminTransferCancel,
    }.contains(q.operation)) {
      for (final key in const [
        'item_id',
        'batch_id',
        'source_clinic_id',
        'destination_clinic_id',
        'quantity',
        'requested_by_id',
      ]) {
        SaWorkspaceRemote._require(row[key] == latest.single[key]);
      }
    }
    if (q.operation == SaOperation.adminTransferComplete) {
      SaWorkspaceRemote._require(
        row['approved_by_id'] == latest.single['approved_by_id'],
      );
    }
    if (q.operation == SaOperation.adminTransferCreate) {
      SaWorkspaceRemote._require(row['batch_id'] == q.body['batch_id']);
    }
    if (q.operation == SaOperation.adminReservationCancel) {
      final prior = latest.last;
      SaWorkspaceRemote._require(
        row['bed_id'] == prior['bed_id'] &&
            row['patient_id'] == prior['patient_id'],
      );
    }
    if (q.operation == SaOperation.adminBedMaintenance) {
      SaWorkspaceRemote._require(
        row['status'] ==
            (q.body['under_maintenance'] == true ? 'maintenance' : 'available'),
      );
    }
    if (q.operation == SaOperation.adminTheatreCreate) {
      SaWorkspaceRemote._require(
        raw['documentation_only'] == true &&
            const [
              'operative_completion_authorized',
              'anesthesia_induction_authorized',
              'medication_administration_authorized',
              'nursing_transfer_authorized',
              'billing_clearance_authorized',
            ].every((k) => raw[k] == false),
      );
    }
    return result;
  }
}
