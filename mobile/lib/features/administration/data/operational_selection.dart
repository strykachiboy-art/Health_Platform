import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';

/// Fixed server-owned discovery contracts, not authorization or mutation grants.
class OperationalSelection {
  const OperationalSelection(
    this.path,
    this.roles, {
    this.extra = const {},
    this.parents = const {},
    this.shared = false,
    this.inheritedClinic = false,
    this.allowInactive = false,
    this.staffDirectory = false,
    this.relatedIdField,
    this.excludeCurrent = false,
    this.transferScope = false,
  });
  final String path;
  final Set<String> roles;
  final Map<String, String> extra;
  final Map<String, int> parents;
  final bool shared, inheritedClinic, allowInactive, staffDirectory;
  final String? relatedIdField;
  final bool excludeCurrent, transferScope;

  static const staffRoles = wd09cfStaffRoles;
  static const inventoryRoles = wd09cfInventoryRoles;
  static const assetRoles = wd09cfAssetRoles;
  static const managerRoles = wd09cfManagerRoles;
  static const payrollRoles = wd09cfPayrollRoles;

  static OperationalSelection staff({bool active = false}) =>
      OperationalSelection(
        'api/v1/staff',
        staffRoles,
        staffDirectory: true,
        extra: active ? const {'status': 'active'} : const {},
      );
  static OperationalSelection department({bool active = false}) =>
      OperationalSelection(
        'api/v1/departments/selection',
        staffRoles,
        extra: active ? const {'status': 'active'} : const {},
      );
  static OperationalSelection item({
    String activity = 'active',
    String stock = 'any',
  }) => OperationalSelection(
    'api/v1/inventory/selection/items',
    inventoryRoles,
    extra: {'activity': activity, 'stock': stock},
    allowInactive: activity != 'active',
  );
  static OperationalSelection supplier({bool shared = true}) =>
      OperationalSelection(
        'api/v1/inventory/selection/suppliers',
        inventoryRoles,
        shared: shared,
      );
  static OperationalSelection batch(int item, {String operation = 'review'}) =>
      OperationalSelection(
        'api/v1/inventory/selection/items/$item/batches',
        inventoryRoles,
        parents: {'item_id': item},
        extra: {
          'operation': operation,
          'activity': operation == 'review' ? 'all' : 'active',
        },
        allowInactive: operation == 'review',
      );
  static OperationalSelection movements(int item) => OperationalSelection(
    'api/v1/inventory/selection/items/$item/movements',
    inventoryRoles,
    parents: {'item_id': item},
  );
  static const destination = OperationalSelection(
    'api/v1/inventory/selection/destination-clinics',
    inventoryRoles,
    inheritedClinic: true,
    excludeCurrent: true,
  );
  static OperationalSelection transfer(String operation) =>
      OperationalSelection(
        'api/v1/inventory/selection/transfers',
        inventoryRoles,
        inheritedClinic: true,
        transferScope: true,
        extra: {'operation': operation},
      );
  static OperationalSelection asset({bool all = true}) => OperationalSelection(
    'api/v1/assets/selection',
    assetRoles,
    extra: {'activity': all ? 'all' : 'active'},
    allowInactive: all,
  );
  static OperationalSelection maintenance(int assetId, {String? status}) =>
      OperationalSelection(
        'api/v1/assets/selection/$assetId/maintenance',
        assetRoles,
        parents: {'asset_id': assetId},
        extra: {'status': ?status},
      );
  static OperationalSelection membership(int staffId) => OperationalSelection(
    'api/v1/staff-departments/selection/staff/$staffId',
    staffRoles,
    parents: {'staff_id': staffId},
    extra: const {'status': 'active'},
    relatedIdField: 'department_id',
  );
  static const invoice = OperationalSelection(
    'api/v1/billing/selection/invoices',
    {'accountant'},
  );
  static OperationalSelection payments(int invoiceId) => OperationalSelection(
    'api/v1/billing/selection/invoices/$invoiceId/payments',
    const {'accountant'},
    inheritedClinic: true,
    parents: {'invoice_id': invoiceId},
  );
  static OperationalSelection leave({bool pending = false}) =>
      OperationalSelection(
        'api/v1/staff/selection/leave',
        staffRoles,
        extra: pending ? const {'status': 'pending'} : const {},
      );
  static OperationalSelection excuses({bool pending = false}) =>
      OperationalSelection(
        'api/v1/staff/selection/excuses',
        staffRoles,
        extra: pending ? const {'status': 'pending'} : const {},
      );
  static OperationalSelection payroll({bool unpaid = false}) =>
      OperationalSelection(
        'api/v1/staff/selection/payroll',
        payrollRoles,
        extra: unpaid ? const {'payment_state': 'unpaid'} : const {},
      );

  bool allows(String role) => roles.contains(role.trim().toLowerCase());

  static OperationalSelection? wd(Wd09cfAction action, String key) {
    if (key == 'staff_id') {
      return staff(active: true);
    }
    if (key != 'record') {
      return null;
    }
    return switch (action) {
      Wd09cfAction.staffUpdate || Wd09cfAction.staffStatus => staff(),
      Wd09cfAction.departmentUpdate ||
      Wd09cfAction.departmentStatus => department(),
      Wd09cfAction.inventoryUpdate => item(activity: 'all'),
      Wd09cfAction.assetUpdate ||
      Wd09cfAction.assetRetire ||
      Wd09cfAction.assetDispose ||
      Wd09cfAction.assetAssign ||
      Wd09cfAction.assetReturn => asset(),
      Wd09cfAction.payrollMarkPaid => payroll(unpaid: true),
      _ => null,
    };
  }

  static bool maintenanceOperation(SaOperation op) => const {
    SaOperation.adminAssetMaintenanceDetail,
    SaOperation.adminMaintenanceStart,
    SaOperation.adminMaintenanceComplete,
    SaOperation.adminMaintenanceCancel,
  }.contains(op);

  static OperationalSelection? sa(
    SaOperation op,
    String key,
    Map<String, String> values,
  ) {
    final itemId = int.tryParse(values['item_id'] ?? '');
    final staffId = int.tryParse(values['staff_id'] ?? '');
    if (key == 'staff_id') {
      return staff(active: op == SaOperation.assignMembership);
    }
    if (key == 'department_id') {
      if (op == SaOperation.primaryMembership ||
          op == SaOperation.endMembership) {
        return staffId == null || staffId <= 0 ? null : membership(staffId);
      }
      return department(active: op == SaOperation.assignMembership);
    }
    if (key == 'leave_request_id') {
      return leave();
    }
    if (key == 'item_id') {
      return item(
        activity:
            const {
              SaOperation.adminBatchDetail,
              SaOperation.adminBatchUpdate,
              SaOperation.adminBatches,
              SaOperation.adminStockMovements,
            }.contains(op)
            ? 'all'
            : 'active',
      );
    }
    if (key == 'supplier_id') {
      return supplier();
    }
    if (key == 'destination_clinic_id' &&
        op == SaOperation.adminTransferCreate) {
      return destination;
    }
    if (key == 'asset_id') {
      return asset();
    }
    if (key == 'batch_id' && itemId != null && itemId > 0) {
      final operation = op == SaOperation.adminTransferCreate
          ? 'transfer'
          : switch (values['movement_type']) {
              'restock' => 'receive',
              'usage' => 'usage',
              'expired' => 'expired',
              _ => 'review',
            };
      return batch(itemId, operation: operation);
    }
    if (key != 'id') {
      return null;
    }
    return switch (op) {
      SaOperation.leaveDetail => leave(),
      SaOperation.leaveApprove ||
      SaOperation.leaveReject => leave(pending: true),
      SaOperation.excuseDetail => excuses(),
      SaOperation.excuseApprove ||
      SaOperation.excuseReject => excuses(pending: true),
      SaOperation.payrollDetail => payroll(),
      SaOperation.adminItemDeactivate => item(),
      SaOperation.adminItemReactivate => item(activity: 'inactive'),
      SaOperation.adminSupplierDetail => supplier(),
      SaOperation.adminSupplierUpdate ||
      SaOperation.adminSupplierDeactivate => supplier(shared: false),
      SaOperation.adminBatchDetail || SaOperation.adminBatchUpdate =>
        itemId == null || itemId <= 0 ? null : batch(itemId),
      SaOperation.adminTransferDetail => transfer('review'),
      SaOperation.adminTransferApprove => transfer('approve'),
      SaOperation.adminTransferComplete => transfer('complete'),
      SaOperation.adminTransferCancel => transfer('cancel'),
      _ => null,
    };
  }
}
