import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/nursing/data/selection_query.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

enum AdminRecordField {
  patient,
  relatedPatient,
  family,
  insurance,
  reservation,
  pendingReservation,
}

const _family = {
  SaOperation.adminFamilyList,
  SaOperation.adminFamilyCreate,
  SaOperation.adminFamilyUpdate,
  SaOperation.adminFamilyRemove,
};
const _insurance = {
  SaOperation.adminInsuranceList,
  SaOperation.adminInsuranceCreate,
  SaOperation.adminInsuranceUpdate,
};
const _readPatients = {
  SaOperation.adminFamilyList,
  SaOperation.adminInsuranceList,
  SaOperation.adminReservations,
};

bool adminPatientChildOperation(SaOperation op) =>
    _family.contains(op) ||
    _insurance.contains(op) ||
    op == SaOperation.adminReservationCancel;

AdminRecordField? adminRecordField(
  SaOperation op,
  String key,
  Map<String, String> values,
) {
  if (key == 'patient_id' &&
      (adminPatientChildOperation(op) || op == SaOperation.adminReservations)) {
    return AdminRecordField.patient;
  }
  if (key == 'related_patient_id' &&
      (op == SaOperation.adminFamilyCreate ||
          op == SaOperation.adminFamilyUpdate)) {
    return AdminRecordField.relatedPatient;
  }
  if (key != 'id') {
    return null;
  }
  if (op == SaOperation.adminReservationDetail) {
    return AdminRecordField.reservation;
  }
  final parent = int.tryParse(values['patient_id'] ?? '');
  if (parent == null || parent <= 0 || parent > 2147483647) {
    return null;
  }
  if (op == SaOperation.adminFamilyUpdate ||
      op == SaOperation.adminFamilyRemove) {
    return AdminRecordField.family;
  }
  if (op == SaOperation.adminInsuranceUpdate) {
    return AdminRecordField.insurance;
  }
  if (op == SaOperation.adminReservationCancel) {
    return AdminRecordField.pendingReservation;
  }
  return null;
}

/// Keep the original page identity required by the existing mutation anchor.
/// Text search on legacy lists is explicitly page-local; no filtered page is
/// represented as an unfiltered preflight receipt.
SpecializedPage parseAdminChildPage(
  Map<String, dynamic> envelope, {
  required AdminRecordField field,
  required int patientId,
  required int page,
  required String term,
}) {
  if (patientId <= 0 || patientId > 2147483647 || page < 1) {
    throw const FormatException('Invalid parent or page.');
  }
  final reservation =
      field == AdminRecordField.reservation ||
      field == AdminRecordField.pendingReservation;
  if (!reservation &&
      field != AdminRecordField.family &&
      field != AdminRecordField.insurance) {
    throw const FormatException('Unsupported record selector.');
  }
  final data = reservation ? envelope : envelope['data'];
  if ((!reservation && envelope['success'] != true) ||
      data is! Map<String, dynamic> ||
      data['page'] != page ||
      data['per_page'] != 20 ||
      data['total'] is! int ||
      data['items'] is! List) {
    throw const FormatException('Invalid record page.');
  }
  final total = data['total'] as int;
  final rows = data['items'] as List;
  if (total < 0 || rows.length > 20 || rows.length > total) {
    throw const FormatException('Invalid record count.');
  }
  final query = clinicalSelectionQuery(term, maxLength: 150);
  final exact = int.tryParse(query['exact_id'] ?? '');
  final search = (query['search'] ?? '').toLowerCase();
  final seen = <int>{};
  final options = <SpecializedOption>[];
  for (final raw in rows) {
    if (raw is! Map<String, dynamic> || raw['patient_id'] != patientId) {
      throw const FormatException('Patient parent mismatch.');
    }
    final id = raw['id'];
    if (id is! int || id <= 0 || id > 2147483647 || !seen.add(id)) {
      throw const FormatException('Invalid record identity.');
    }
    final String label;
    final String detail;
    if (reservation) {
      final bed = raw['bed_id'];
      final status = raw['status'];
      if (bed is! int ||
          bed <= 0 ||
          !const {
            'pending',
            'cancelled',
            'expired',
            'fulfilled',
          }.contains(status) ||
          (field == AdminRecordField.pendingReservation &&
              status != 'pending')) {
        throw const FormatException('Reservation eligibility mismatch.');
      }
      label = 'Reservation #$id';
      detail = 'Bed #$bed · $status';
    } else {
      final name =
          raw[field == AdminRecordField.family ? 'full_name' : 'provider_name'];
      if (name is! String || name.trim().isEmpty || name.length > 160) {
        throw const FormatException('Invalid record label.');
      }
      label = name;
      if (field == AdminRecordField.family) {
        final relation = raw['relation'];
        if (relation is! String ||
            relation.trim().isEmpty ||
            relation.length > 40) {
          throw const FormatException('Invalid family relation.');
        }
        detail = 'Family #$id · $relation';
      } else {
        final active = raw['is_active'];
        if (active is! bool) {
          throw const FormatException('Invalid policy state.');
        }
        detail = 'Policy #$id · ${active ? 'active' : 'inactive'}';
      }
    }
    if (exact != null
        ? id == exact
        : '$label $detail'.toLowerCase().contains(search)) {
      options.add(SpecializedOption(id, label, detail, sourcePage: page));
    }
  }
  return SpecializedPage(List.unmodifiable(options), page * 20 < total);
}

Future<SpecializedOption?> _patient(
  BuildContext context,
  SpecializedPicker picker, {
  required bool historical,
  int? exclude,
}) async {
  const roles = {'admin'};
  final revision = picker.guard.revision;
  try {
    final actor = await picker.session(revision, roles);
    if (!context.mounted) {
      return null;
    }
    final reader = PatientRemoteDataSource(
      apiClient: picker.api,
      loadAccessToken: () async => actor.accessToken,
      loadSession: picker.load,
      sessionNavigationGuard: picker.guard,
    );
    return await picker.choose(
      context,
      title: historical
          ? 'Select patient record (including inactive)'
          : 'Select active patient',
      path: 'api/v1/patients',
      roles: roles,
      customFetch: (term, page) async {
        final filters = clinicalSelectionQuery(term, maxLength: 150);
        final result = await reader.fetchPatients(
          search: filters['search'],
          exactId: int.tryParse(filters['exact_id'] ?? ''),
          page: page,
          perPage: 20,
          activeOnly: !historical,
        );
        if (!SpecializedPicker.same(
          actor,
          await picker.session(revision, roles),
        )) {
          throw const FormatException('Session changed.');
        }
        if (result.items.any(
          (p) =>
              p.clinicId != actor.clinicContextId ||
              (!historical && !p.isActive),
        )) {
          throw const FormatException('Patient eligibility mismatch.');
        }
        return SpecializedPage([
          for (final p in result.items)
            if (p.id != exclude)
              SpecializedOption(
                p.id,
                p.fullName,
                'Patient #${p.id} · ${p.patientNumber} · ${p.isActive ? 'active' : 'inactive'}',
              ),
        ], result.page * result.perPage < result.total);
      },
    );
  } on Object {
    return null;
  }
}

Future<SpecializedOption?> pickAdminRecord(
  BuildContext context,
  SpecializedPicker picker,
  AdminRecordField field,
  Map<String, String> values, {
  required SaOperation operation,
}) async {
  const roles = {'admin'};
  final revision = picker.guard.revision;
  try {
    final actor = await picker.session(revision, roles);
    if (!context.mounted) {
      return null;
    }
    final parent = int.tryParse(values['patient_id'] ?? '');
    if (field == AdminRecordField.patient ||
        field == AdminRecordField.relatedPatient) {
      return await _patient(
        context,
        picker,
        historical:
            field == AdminRecordField.patient &&
            (_readPatients.contains(operation) ||
                operation == SaOperation.adminReservationCancel),
        exclude: field == AdminRecordField.relatedPatient ? parent : null,
      );
    }
    final int? patientId;
    if (field == AdminRecordField.reservation) {
      final selected = await _patient(context, picker, historical: true);
      patientId = selected?.id;
    } else {
      patientId = parent;
    }
    if (patientId == null ||
        patientId <= 0 ||
        patientId > 2147483647 ||
        !SpecializedPicker.same(actor, await picker.session(revision, roles)) ||
        !context.mounted) {
      return null;
    }
    final reader = PatientRemoteDataSource(
      apiClient: picker.api,
      loadAccessToken: () async => actor.accessToken,
      loadSession: picker.load,
      sessionNavigationGuard: picker.guard,
    );
    final p = await reader.fetchPatient(patientId: patientId);
    if (p.id != patientId ||
        p.clinicId != actor.clinicContextId ||
        !context.mounted ||
        !SpecializedPicker.same(actor, await picker.session(revision, roles))) {
      return null;
    }
    final reservation =
        field == AdminRecordField.reservation ||
        field == AdminRecordField.pendingReservation;
    final path = reservation
        ? 'api/v1/wards/reservations'
        : 'api/v1/patients/$patientId/${field == AdminRecordField.family ? 'family' : 'insurance'}';
    if (!context.mounted) {
      return null;
    }
    return await picker.choose(
      context,
      title: 'Patient #$patientId — search current page or browse',
      path: path,
      roles: roles,
      customFetch: (term, page) async {
        final raw = await picker.api.getJson(
          Uri(
            path: path,
            queryParameters: {
              'page': '$page',
              'per_page': '20',
              if (reservation) 'patient_id': '$patientId',
              if (field == AdminRecordField.pendingReservation)
                'status': 'pending',
            },
          ).toString(),
          bearerToken: actor.accessToken,
        );
        if (!SpecializedPicker.same(
          actor,
          await picker.session(revision, roles),
        )) {
          throw const FormatException('Session changed.');
        }
        return parseAdminChildPage(
          raw,
          field: field,
          patientId: p.id,
          page: page,
          term: term,
        );
      },
    );
  } on Object {
    return null;
  }
}

Future<SpecializedOption?> pickDoctorDepartmentStaff(
  BuildContext context,
  SpecializedPicker picker,
) async {
  const roles = {'doctor'};
  final revision = picker.guard.revision;
  try {
    final actor = await picker.session(revision, roles);
    if (!context.mounted) {
      return null;
    }
    final department = await picker.choose(
      context,
      title: 'Search clinic departments',
      path: 'api/v1/departments/selection',
      roles: roles,
    );
    if (department == null ||
        !SpecializedPicker.same(actor, await picker.session(revision, roles)) ||
        !context.mounted) {
      return null;
    }
    return await picker.choose(
      context,
      title: 'Staff in ${department.label}',
      path: 'api/v1/staff-departments/selection/department/${department.id}',
      roles: roles,
      parents: {'department_id': department.id},
    );
  } on Object {
    return null;
  }
}
