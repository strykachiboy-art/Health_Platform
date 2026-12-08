import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/nursing/data/models/ward_overview.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

/// Administrative resource discovery. Never grants permission to change a bed.
enum AdminWardField { ward, maintenanceBed, reservationBed, labTest }

AdminWardField? adminWardField(SaOperation operation, String key) {
  if (operation == SaOperation.adminWardUpdate && key == 'id' ||
      (operation == SaOperation.adminBedCreate ||
              operation == SaOperation.adminBedMaintenance) &&
          key == 'ward_id') {
    return AdminWardField.ward;
  }
  if (operation == SaOperation.adminBedMaintenance && key == 'id') {
    return AdminWardField.maintenanceBed;
  }
  if ((operation == SaOperation.adminReservations ||
          operation == SaOperation.adminBedReservation) &&
      key == 'bed_id') {
    return AdminWardField.reservationBed;
  }
  if (operation == SaOperation.adminLabCatalogPrice && key == 'id') {
    return AdminWardField.labTest;
  }
  return null;
}

bool adminMaintenanceEligible(WardBedStatus status, bool underMaintenance) =>
    underMaintenance
    ? status == WardBedStatus.available || status == WardBedStatus.maintenance
    : status == WardBedStatus.maintenance;

/// Existing ward reader checks every result against clinic/parent identity.
Future<SpecializedPage> loadAdminWardOptions(
  SpecializedPicker picker,
  String term,
  int page, {
  int? wardId,
  bool? underMaintenance,
}) async {
  const roles = {'admin'};
  final revision = picker.guard.revision;
  final actor = await picker.session(revision, roles);
  final filters = clinicalSelectionQuery(term, maxLength: 150);
  final exact = int.tryParse(filters['exact_id'] ?? '');
  final source = WardDashboardRemoteDataSource(
    apiClient: picker.api,
    loadSession: picker.load,
    sessionNavigationGuard: picker.guard,
  );
  final List<SpecializedOption> options;
  final bool hasNext;
  if (wardId == null) {
    if (underMaintenance != null) {
      throw const FormatException('Select parent ward first.');
    }
    final rows = await source.fetchWards(
      page: page,
      perPage: 25,
      search: filters['search'],
      exactId: exact,
    );
    options = [
      for (final row in rows.items)
        SpecializedOption(
          row.id,
          row.name,
          'Ward #${row.id} · ${row.kind.name}',
        ),
    ];
    hasNext = rows.hasNext;
  } else {
    final rows = await source.fetchBeds(
      wardId: wardId,
      page: page,
      perPage: 25,
      search: filters['search'],
      exactId: exact,
      status: underMaintenance == false ? WardBedStatus.maintenance : null,
    );
    options = [
      for (final row in rows.items)
        if (underMaintenance == null ||
            adminMaintenanceEligible(row.status, underMaintenance))
          SpecializedOption(
            row.id,
            'Bed ${row.number}',
            'Bed #${row.id} · ${row.status.name}',
          ),
    ];
    hasNext = rows.hasNext;
  }
  if (!SpecializedPicker.same(actor, await picker.session(revision, roles)) ||
      options.any((o) => o.id <= 0 || o.id > 2147483647) ||
      options.map((o) => o.id).toSet().length != options.length) {
    throw const FormatException('Ward selection identity or session mismatch.');
  }
  return SpecializedPage(List.unmodifiable(options), hasNext);
}

/// Shared catalogue rows are legitimate reads, but not clinic price-edit targets.
Future<SpecializedPage> loadAdminLabOptions(
  SpecializedPicker picker,
  String term,
  int page,
) async {
  const roles = {'admin'};
  final revision = picker.guard.revision;
  final actor = await picker.session(revision, roles);
  final filters = clinicalSelectionQuery(term, maxLength: 150);
  final raw = await picker.api.getJson(
    Uri(
      path: 'api/v1/lab/selection/tests',
      queryParameters: {
        'page': '$page',
        'per_page': '25',
        if (filters.containsKey('search')) 'q': filters['search']!,
        if (filters.containsKey('exact_id')) 'exact_id': filters['exact_id']!,
      },
    ).toString(),
    bearerToken: actor.accessToken,
  );
  if (!SpecializedPicker.same(actor, await picker.session(revision, roles))) {
    throw const FormatException('Session changed.');
  }
  final parsed = SpecializedPage.parse(
    raw,
    clinicId: actor.clinicContextId!,
    page: page,
    exactId: int.tryParse(filters['exact_id'] ?? ''),
    shared: true,
  );
  final owned = <int>{};
  final data = raw['data'] as Map<String, dynamic>;
  for (final value in data['items'] as List) {
    final row = value as Map<String, dynamic>;
    if (row['is_active'] != true) {
      throw const FormatException('Lab catalogue state mismatch.');
    }
    if (row['clinic_id'] == actor.clinicContextId) owned.add(row['id'] as int);
  }
  return SpecializedPage(
    List.unmodifiable(parsed.items.where((row) => owned.contains(row.id))),
    parsed.hasNext,
  );
}

Future<SpecializedOption?> pickAdminWardResource(
  BuildContext context,
  SpecializedPicker picker,
  AdminWardField field, {
  int? wardId,
  bool? underMaintenance,
}) async {
  const roles = {'admin'};
  final revision = picker.guard.revision;
  try {
    final actor = await picker.session(revision, roles);
    if (!context.mounted) {
      return null;
    }
    if (field == AdminWardField.labTest) {
      return await picker.choose(
        context,
        title: 'Select clinic-owned active lab test',
        path: 'api/v1/lab/selection/tests',
        roles: roles,
        customFetch: (term, page) => loadAdminLabOptions(picker, term, page),
      );
    }
    Future<SpecializedOption?> wards() => picker.choose(
      context,
      title: 'Select ward',
      path: 'api/v1/wards',
      roles: roles,
      customFetch: (term, page) => loadAdminWardOptions(picker, term, page),
    );
    if (field == AdminWardField.ward) {
      return await wards();
    }
    if (field == AdminWardField.reservationBed) {
      final selected = await wards();
      if (selected == null) {
        return null;
      }
      wardId = selected.id;
    } else if (wardId == null || underMaintenance == null) {
      return null;
    }
    if (!SpecializedPicker.same(actor, await picker.session(revision, roles)) ||
        !context.mounted) {
      return null;
    }
    final parent = wardId;
    return await picker.choose(
      context,
      title: 'Select bed in ward #$parent',
      path: 'api/v1/wards/$parent/beds',
      roles: roles,
      customFetch: (term, page) => loadAdminWardOptions(
        picker,
        term,
        page,
        wardId: parent,
        underMaintenance: underMaintenance,
      ),
    );
  } on Object {
    return null;
  }
}
