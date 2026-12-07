import 'package:clinic_system_pro/features/administration/data/wd13_clinic_management_remote_data_source.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';

Future<SpecializedOption?> pickOperational(
  BuildContext context,
  SpecializedPicker picker,
  OperationalSelection spec, {
  required String title,
}) => picker.choose(
  context,
  title: title,
  path: spec.path,
  roles: spec.roles,
  extra: spec.extra,
  parents: spec.parents,
  shared: spec.shared,
  inheritedClinic: spec.inheritedClinic,
  staffDirectory: spec.staffDirectory,
  allowInactive: spec.allowInactive,
  relatedIdField: spec.relatedIdField,
  excludeCurrent: spec.excludeCurrent,
  transferScope: spec.transferScope,
);

/// The payment/link writer still requires the original outstanding page. Never
/// substitute a selection endpoint page for that evidence.
Future<SpecializedOption?> pickOutstandingInvoice(
  BuildContext context,
  BillingOutstandingRemoteDataSource source,
) =>
    SpecializedPicker(
      api: source.apiClient,
      load: source.loadSession,
      guard: source.sessionNavigationGuard,
    ).choose(
      context,
      title: 'Outstanding invoices — search current page or browse pages',
      path: 'api/v1/billing/selection/invoices',
      roles: const {'admin'},
      customFetch: (term, page) async {
        final result = await source.fetchOutstanding(page: page, perPage: 20);
        final query = term.trim().toLowerCase();
        final id = query.startsWith('#')
            ? int.tryParse(query.substring(1))
            : null;
        return SpecializedPage([
          for (final invoice in result.items)
            if (query.isEmpty ||
                (query.startsWith('#')
                    ? invoice.id == id
                    : invoice.invoiceNumber.toLowerCase().contains(query) ||
                          '${invoice.patientId}' == query))
              SpecializedOption(
                invoice.id,
                invoice.invoiceNumber,
                'Patient #${invoice.patientId} · ${invoice.status.name} · ${invoice.currency ?? "Currency unspecified"} ${invoice.totalAmount}',
                sourcePage: result.page,
              ),
        ], result.hasNext);
      },
    );

/// Existing full supplier directory includes inactive local records. Filter
/// only the current server page and never offer shared records for writes.
Future<SpecializedOption?> pickInactiveSupplier(BuildContext context, SpecializedPicker picker) => picker.choose(
  context, title: 'Inactive clinic suppliers - search current page or browse',
  path: 'api/v1/inventory/suppliers', roles: OperationalSelection.inventoryRoles,
  customFetch: (term, page) async {
    final revision = picker.guard.revision;
    final actor = await picker.session(revision, OperationalSelection.inventoryRoles);
    final raw = await picker.api.getJson('api/v1/inventory/suppliers?page=$page&per_page=25&include_inactive=true', bearerToken: actor.accessToken);
    if (!SpecializedPicker.same(actor, await picker.session(revision, OperationalSelection.inventoryRoles))) {
      throw const FormatException('Session changed.');
    }
    return inactiveSupplierPage(raw, clinicId: actor.clinicContextId!, page: page, term: term);
  });

SpecializedPage inactiveSupplierPage(Map<String, dynamic> raw, {required int clinicId, required int page, required String term}) {
  final data = raw['data'];
  if (raw['success'] != true || data is! Map<String, dynamic> || data['page'] != page || data['per_page'] != 25 || data['total'] is! int || data['items'] is! List) {
    throw const FormatException('Invalid supplier page.');
  }
  final rows = data['items'] as List;
  final total = data['total'] as int;
  if (total < 0 || rows.length > 25 || rows.length > total) {
    throw const FormatException('Invalid supplier count.');
  }
  final seen = <int>{};
  final options = <SpecializedOption>[];
  final query = term.trim().toLowerCase();
  for (final row in rows) {
    if (row is! Map<String, dynamic> || !row.containsKey('clinic_id') ||
        (row['clinic_id'] != null && row['clinic_id'] != clinicId)) {
      throw const FormatException('Supplier scope mismatch.');
    }
    final id = row['id']; final name = row['name']; final active = row['is_active'];
    if (id is! int || id <= 0 || id > 2147483647 || !seen.add(id) || name is! String || name.trim().isEmpty || active is! bool) {
      throw const FormatException('Invalid supplier row.');
    }
    if (row['clinic_id'] == clinicId && !active && (query.isEmpty || name.toLowerCase().contains(query) || query == '#$id')) {
      options.add(SpecializedOption(id, name, 'Supplier #$id | inactive'));
    }
  }
  return SpecializedPage(List.unmodifiable(options), page * 25 < total);
}

/// Platform clinic discovery reuses the existing Super Admin reader. A clinic
/// selection is not permission to move a user; the original writer rechecks.
Future<SpecializedOption?> pickTransferClinic(BuildContext context, SpecializedPicker picker, {required int? previousClinic}) {
  final reader = Wd13ClinicManagementRemoteDataSource(apiClient: picker.api,
    loadSession: picker.load, sessionNavigationGuard: picker.guard,
    createGate: Wd13RootClinicAttemptGate());
  return picker.choose(context, title: 'Select active destination clinic',
    path: 'api/v1/clinics', roles: const {'super_admin'}, platformRead: true,
    customFetch: (term, page) async {
      final records = await reader.list(status: 'active');
      final query = term.trim().toLowerCase();
      final matches = records.where((r) => r.id != previousClinic &&
        (query.isEmpty || r.name.toLowerCase().contains(query) || query == '#${r.id}')).toList();
      return SpecializedPage([
        for (final r in matches.skip((page - 1) * 25).take(25))
          SpecializedOption(r.id, r.name, 'Clinic #${r.id} | ${r.status}'),
      ], page * 25 < matches.length);
    });
}
