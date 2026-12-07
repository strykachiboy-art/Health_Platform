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
