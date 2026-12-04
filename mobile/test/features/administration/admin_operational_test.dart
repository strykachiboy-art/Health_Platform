import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';

class _Case {
  const _Case(
    this.fields,
    this.path,
    this.verb,
    this.body,
    this.response,
    this.reads,
  );
  final Map<String, String> fields;
  final String path, verb;
  final Map<String, dynamic> body, response;
  final Map<String, Map<String, dynamic>> reads;
}

// Fixed synthetic request and response fixtures, independent of the Dart
// implementation's route construction and projection.
const _cases = <SaOperation, _Case>{
  SaOperation.adminClinics: _Case({}, "/api/v1/clinics", "GET", {}, {
    "data": [
      {
        "id": 11,
        "name": "Synthetic record",
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    ],
  }, {}),
  SaOperation.adminClinicDetail: _Case(
    {"id": "11"},
    "/api/v1/clinics/11",
    "GET",
    {},
    {
      "data": {
        "id": 11,
        "name": "Synthetic record",
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminClinicBranches: _Case(
    {"id": "11"},
    "/api/v1/clinics/11/branches",
    "GET",
    {},
    {
      "data": [
        {
          "id": 11,
          "name": "Synthetic record",
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
          "parent_clinic_id": 11,
        },
      ],
    },
    {},
  ),
  SaOperation.adminClinicProfile: _Case(
    {
      "id": "7",
      "name": "Synthetic name",
      "clinic_type": "general",
      "address": "Synthetic address",
      "city": "Synthetic city",
      "country": "Synthetic country",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "timezone": "Synthetic timezone",
    },
    "/api/v1/clinics/7",
    "PATCH",
    {
      "name": "Synthetic name",
      "clinic_type": "general",
      "address": "Synthetic address",
      "city": "Synthetic city",
      "country": "Synthetic country",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "timezone": "Synthetic timezone",
    },
    {
      "data": {
        "id": 7,
        "name": "Synthetic name",
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
        "clinic_type": "general",
        "address": "Synthetic address",
        "city": "Synthetic city",
        "country": "Synthetic country",
        "phone": "Synthetic phone",
        "email": "sample@example.com",
        "timezone": "Synthetic timezone",
      },
    },
    {
      "/api/v1/clinics/7": {
        "data": {
          "id": 7,
          "name": "Synthetic record",
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminClinicStatus: _Case(
    {"id": "7", "status": "active"},
    "/api/v1/clinics/7/status",
    "PATCH",
    {"status": "active"},
    {
      "data": {
        "id": 7,
        "name": "Synthetic record",
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/clinics/7": {
        "data": {
          "id": 7,
          "name": "Synthetic record",
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminClinicBranchCreate: _Case(
    {
      "id": "7",
      "name": "Synthetic name",
      "clinic_type": "general",
      "address": "Synthetic address",
      "city": "Synthetic city",
      "country": "Synthetic country",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "timezone": "Synthetic timezone",
    },
    "/api/v1/clinics/7/branches",
    "POST",
    {
      "name": "Synthetic name",
      "clinic_type": "general",
      "address": "Synthetic address",
      "city": "Synthetic city",
      "country": "Synthetic country",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "timezone": "Synthetic timezone",
    },
    {
      "data": {
        "id": 11,
        "name": "Synthetic name",
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
        "parent_clinic_id": 7,
        "is_headquarters": false,
      },
    },
    {
      "/api/v1/clinics/7": {
        "data": {
          "id": 7,
          "name": "Synthetic record",
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminLowStock: _Case(
    {"page": "1", "per_page": "20"},
    "/api/v1/inventory/items/low-stock?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "clinic_id": 7,
            "name": "Synthetic record",
            "quantity_on_hand": 100,
            "is_active": true,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminItemDeactivate: _Case(
    {"id": "11"},
    "/api/v1/inventory/items/11/deactivate",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "quantity_on_hand": 100,
        "is_active": false,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/inventory/items/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminItemReactivate: _Case(
    {"id": "11"},
    "/api/v1/inventory/items/11/reactivate",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "quantity_on_hand": 100,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/inventory/items/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminSuppliers: _Case(
    {"page": "1", "per_page": "20", "include_inactive": "true"},
    "/api/v1/inventory/suppliers?page=1&per_page=20&include_inactive=true",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "clinic_id": 7,
            "name": "Synthetic record",
            "is_active": true,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminSupplierDetail: _Case(
    {"id": "11"},
    "/api/v1/inventory/suppliers/11",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminSupplierCreate: _Case(
    {
      "name": "Synthetic name",
      "contact_person": "Synthetic contact person",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "address": "Synthetic address",
    },
    "/api/v1/inventory/suppliers",
    "POST",
    {
      "name": "Synthetic name",
      "contact_person": "Synthetic contact person",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "address": "Synthetic address",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic name",
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "contact_person": "Synthetic contact person",
        "phone": "Synthetic phone",
        "email": "sample@example.com",
        "address": "Synthetic address",
      },
    },
    {},
  ),
  SaOperation.adminSupplierUpdate: _Case(
    {
      "id": "11",
      "name": "Synthetic name",
      "contact_person": "Synthetic contact person",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "address": "Synthetic address",
    },
    "/api/v1/inventory/suppliers/11",
    "PATCH",
    {
      "name": "Synthetic name",
      "contact_person": "Synthetic contact person",
      "phone": "Synthetic phone",
      "email": "sample@example.com",
      "address": "Synthetic address",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic name",
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "contact_person": "Synthetic contact person",
        "phone": "Synthetic phone",
        "email": "sample@example.com",
        "address": "Synthetic address",
      },
    },
    {
      "/api/v1/inventory/suppliers/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminSupplierDeactivate: _Case(
    {"id": "11"},
    "/api/v1/inventory/suppliers/11/deactivate",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "is_active": false,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/inventory/suppliers/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminSupplierReactivate: _Case(
    {"id": "11"},
    "/api/v1/inventory/suppliers/11/reactivate",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/inventory/suppliers/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminBatches: _Case(
    {
      "item_id": "21",
      "page": "1",
      "per_page": "20",
      "include_inactive": "true",
    },
    "/api/v1/inventory/items/21/batches?page=1&per_page=20&include_inactive=true",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "item_id": 21,
            "supplier_id": 51,
            "quantity_on_hand": 100,
            "is_active": true,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminBatchDetail: _Case(
    {"id": "11", "item_id": "21"},
    "/api/v1/inventory/batches/11",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "item_id": 21,
        "supplier_id": 51,
        "quantity_on_hand": 100,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminBatchCreate: _Case(
    {
      "item_id": "21",
      "batch_number": "Synthetic batch number",
      "supplier_id": "51",
      "unit_cost": "12.50",
      "expiry_date": "2030-01-01",
    },
    "/api/v1/inventory/batches",
    "POST",
    {
      "item_id": 21,
      "batch_number": "Synthetic batch number",
      "supplier_id": 51,
      "unit_cost": "12.50",
      "expiry_date": "2030-01-01",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "item_id": 21,
        "supplier_id": 51,
        "quantity_on_hand": 0,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "batch_number": "Synthetic batch number",
        "unit_cost": "12.50",
        "expiry_date": "2030-01-01",
      },
    },
    {
      "/api/v1/inventory/items/21": {
        "success": true,
        "data": {
          "id": 21,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/inventory/suppliers/51": {
        "success": true,
        "data": {
          "id": 51,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminBatchUpdate: _Case(
    {
      "id": "11",
      "item_id": "21",
      "batch_number": "Synthetic batch number",
      "supplier_id": "51",
      "unit_cost": "12.50",
      "expiry_date": "2030-01-01",
    },
    "/api/v1/inventory/batches/11",
    "PATCH",
    {
      "batch_number": "Synthetic batch number",
      "supplier_id": 51,
      "unit_cost": "12.50",
      "expiry_date": "2030-01-01",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "item_id": 21,
        "supplier_id": 51,
        "quantity_on_hand": 100,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "batch_number": "Synthetic batch number",
        "unit_cost": "12.50",
        "expiry_date": "2030-01-01",
      },
    },
    {
      "/api/v1/inventory/items/21": {
        "success": true,
        "data": {
          "id": 21,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/inventory/batches/11": {
        "success": true,
        "data": {
          "id": 11,
          "item_id": 21,
          "supplier_id": 51,
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/inventory/suppliers/51": {
        "success": true,
        "data": {
          "id": 51,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminExpiringBatches: _Case(
    {"page": "1", "per_page": "20", "days": "30"},
    "/api/v1/inventory/batches/expiring?page=1&per_page=20&days=30",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "item_id": 21,
            "supplier_id": 51,
            "quantity_on_hand": 100,
            "is_active": true,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminStockMovements: _Case(
    {"item_id": "21", "page": "1", "per_page": "20"},
    "/api/v1/inventory/items/21/movements?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {"id": 11, "item_id": 21, "batch_id": 61, "quantity": 4},
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminStockMovement: _Case(
    {
      "item_id": "21",
      "batch_id": "61",
      "movement_type": "restock",
      "quantity": "4",
      "reason": "Synthetic reason",
    },
    "/api/v1/inventory/movements",
    "POST",
    {
      "item_id": 21,
      "batch_id": 61,
      "movement_type": "restock",
      "quantity": 4,
      "reason": "Synthetic reason",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "movement_type": "restock",
        "reason": "Synthetic reason",
        "direction": "in",
      },
    },
    {
      "/api/v1/inventory/items/21": {
        "success": true,
        "data": {
          "id": 21,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/inventory/batches/61": {
        "success": true,
        "data": {
          "id": 61,
          "item_id": 21,
          "supplier_id": 51,
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminTransfers: _Case(
    {"page": "1", "per_page": "20", "status": "pending"},
    "/api/v1/inventory/transfers?page=1&per_page=20&status=pending",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "source_clinic_id": 7,
            "destination_clinic_id": 8,
            "status": "pending",
            "item_id": 21,
            "batch_id": 61,
            "quantity": 4,
            "requested_by_id": 51,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminTransferDetail: _Case(
    {"id": "11"},
    "/api/v1/inventory/transfers/11",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "source_clinic_id": 7,
        "destination_clinic_id": 8,
        "status": "pending",
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "requested_by_id": 51,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminTransferCreate: _Case(
    {
      "item_id": "21",
      "destination_clinic_id": "8",
      "quantity": "4",
      "batch_id": "61",
      "reason": "Synthetic reason",
    },
    "/api/v1/inventory/transfers",
    "POST",
    {
      "item_id": 21,
      "destination_clinic_id": 8,
      "quantity": 4,
      "batch_id": 61,
      "reason": "Synthetic reason",
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "source_clinic_id": 7,
        "destination_clinic_id": 8,
        "status": "pending",
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "requested_by_id": 51,
        "updated_at": "2030-01-01T00:00:00Z",
        "reason": "Synthetic reason",
      },
    },
    {
      "/api/v1/inventory/items/21": {
        "success": true,
        "data": {
          "id": 21,
          "clinic_id": 7,
          "name": "Synthetic record",
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/inventory/batches/61": {
        "success": true,
        "data": {
          "id": 61,
          "item_id": 21,
          "supplier_id": 51,
          "quantity_on_hand": 100,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminTransferApprove: _Case(
    {"id": "11"},
    "/api/v1/inventory/transfers/11/approve",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "source_clinic_id": 7,
        "destination_clinic_id": 8,
        "status": "approved",
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "requested_by_id": 51,
        "updated_at": "2030-01-01T00:00:00Z",
        "approved_by_id": 52,
      },
    },
    {
      "/api/v1/inventory/transfers/11": {
        "success": true,
        "data": {
          "id": 11,
          "source_clinic_id": 7,
          "destination_clinic_id": 8,
          "status": "pending",
          "item_id": 21,
          "batch_id": 61,
          "quantity": 4,
          "requested_by_id": 51,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminTransferComplete: _Case(
    {"id": "11"},
    "/api/v1/inventory/transfers/11/complete",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "source_clinic_id": 7,
        "destination_clinic_id": 8,
        "status": "completed",
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "requested_by_id": 51,
        "updated_at": "2030-01-01T00:00:00Z",
        "approved_by_id": 52,
      },
    },
    {
      "/api/v1/inventory/transfers/11": {
        "success": true,
        "data": {
          "id": 11,
          "source_clinic_id": 7,
          "destination_clinic_id": 8,
          "status": "approved",
          "item_id": 21,
          "batch_id": 61,
          "quantity": 4,
          "requested_by_id": 51,
          "updated_at": "2030-01-01T00:00:00Z",
          "approved_by_id": 52,
        },
      },
    },
  ),
  SaOperation.adminTransferCancel: _Case(
    {"id": "11", "reason": "Synthetic reason"},
    "/api/v1/inventory/transfers/11/cancel",
    "POST",
    {"reason": "Synthetic reason"},
    {
      "success": true,
      "data": {
        "id": 11,
        "source_clinic_id": 7,
        "destination_clinic_id": 8,
        "status": "cancelled",
        "item_id": 21,
        "batch_id": 61,
        "quantity": 4,
        "requested_by_id": 51,
        "updated_at": "2030-01-01T00:00:00Z",
        "reason": "Synthetic reason",
      },
    },
    {
      "/api/v1/inventory/transfers/11": {
        "success": true,
        "data": {
          "id": 11,
          "source_clinic_id": 7,
          "destination_clinic_id": 8,
          "status": "pending",
          "item_id": 21,
          "batch_id": 61,
          "quantity": 4,
          "requested_by_id": 51,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminAssetAssignments: _Case(
    {"asset_id": "41", "page": "1", "per_page": "20"},
    "/api/v1/assets/41/assignments?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "items": [
        {
          "id": 11,
          "clinic_id": 7,
          "asset_id": 41,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      ],
      "page": 1,
      "per_page": 20,
      "total": 1,
    },
    {},
  ),
  SaOperation.adminAssetAssignmentsDetail: _Case(
    {"id": "11"},
    "/api/v1/assets/assignments/11",
    "GET",
    {},
    {
      "success": true,
      "assignment": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminAssetHistory: _Case(
    {"asset_id": "41", "page": "1", "per_page": "20"},
    "/api/v1/assets/41/history?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "items": [
        {"id": 11, "clinic_id": 7, "asset_id": 41},
      ],
      "page": 1,
      "per_page": 20,
      "total": 1,
    },
    {},
  ),
  SaOperation.adminAssetHistoryDetail: _Case(
    {"id": "11"},
    "/api/v1/assets/history/11",
    "GET",
    {},
    {
      "success": true,
      "history": {"id": 11, "clinic_id": 7, "asset_id": 41},
    },
    {},
  ),
  SaOperation.adminAssetMaintenance: _Case(
    {"asset_id": "41", "page": "1", "per_page": "20"},
    "/api/v1/assets/41/maintenance?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "items": [
        {
          "id": 11,
          "clinic_id": 7,
          "asset_id": 41,
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      ],
      "page": 1,
      "per_page": 20,
      "total": 1,
    },
    {},
  ),
  SaOperation.adminAssetMaintenanceDetail: _Case(
    {"id": "11"},
    "/api/v1/assets/maintenance/11",
    "GET",
    {},
    {
      "success": true,
      "maintenance": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminMaintenanceSchedule: _Case(
    {
      "asset_id": "41",
      "scheduled_date": "2030-01-01",
      "description": "Synthetic description",
      "notes": "Synthetic notes",
    },
    "/api/v1/assets/41/maintenance",
    "POST",
    {
      "scheduled_date": "2030-01-01",
      "description": "Synthetic description",
      "notes": "Synthetic notes",
    },
    {
      "success": true,
      "maintenance": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
        "description": "Synthetic description",
        "scheduled_date": "2030-01-01",
        "notes": "Synthetic notes",
      },
    },
    {
      "/api/v1/assets/41": {
        "success": true,
        "asset": {
          "id": 41,
          "clinic_id": 7,
          "name": "Synthetic record",
          "status": "active",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminMaintenanceStart: _Case(
    {"id": "11", "notes": "Synthetic notes"},
    "/api/v1/assets/maintenance/11/start",
    "POST",
    {"notes": "Synthetic notes"},
    {
      "success": true,
      "maintenance": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "status": "in_progress",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/assets/maintenance/11": {
        "success": true,
        "maintenance": {
          "id": 11,
          "clinic_id": 7,
          "asset_id": 41,
          "status": "scheduled",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminMaintenanceComplete: _Case(
    {"id": "11", "cost": "12.50", "notes": "Synthetic notes"},
    "/api/v1/assets/maintenance/11/complete",
    "POST",
    {"cost": "12.50", "notes": "Synthetic notes"},
    {
      "success": true,
      "maintenance": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "status": "completed",
        "updated_at": "2030-01-01T00:00:00Z",
        "cost": "12.50",
      },
    },
    {
      "/api/v1/assets/maintenance/11": {
        "success": true,
        "maintenance": {
          "id": 11,
          "clinic_id": 7,
          "asset_id": 41,
          "status": "in_progress",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminMaintenanceCancel: _Case(
    {"id": "11", "reason": "Synthetic reason"},
    "/api/v1/assets/maintenance/11/cancel",
    "POST",
    {"reason": "Synthetic reason"},
    {
      "success": true,
      "maintenance": {
        "id": 11,
        "clinic_id": 7,
        "asset_id": 41,
        "status": "cancelled",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/assets/maintenance/11": {
        "success": true,
        "maintenance": {
          "id": 11,
          "clinic_id": 7,
          "asset_id": 41,
          "status": "scheduled",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminFamilyList: _Case(
    {"patient_id": "31", "page": "1", "per_page": "20"},
    "/api/v1/patients/31/family?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "patient_id": 31,
            "related_patient_id": 32,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminFamilyCreate: _Case(
    {
      "patient_id": "31",
      "full_name": "Synthetic full name",
      "relation": "spouse",
      "phone": "Synthetic phone",
      "is_emergency_contact": "true",
      "related_patient_id": "32",
    },
    "/api/v1/patients/31/family",
    "POST",
    {
      "full_name": "Synthetic full name",
      "relation": "spouse",
      "phone": "Synthetic phone",
      "is_emergency_contact": true,
      "related_patient_id": 32,
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "patient_id": 31,
        "related_patient_id": 32,
        "updated_at": "2030-01-01T00:00:00Z",
        "full_name": "Synthetic full name",
        "relation": "spouse",
        "phone": "Synthetic phone",
        "is_emergency_contact": true,
      },
    },
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/patients/32": {
        "success": true,
        "data": {
          "id": 32,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminFamilyUpdate: _Case(
    {
      "patient_id": "31",
      "id": "11",
      "lookup_page": "1",
      "full_name": "Synthetic full name",
      "relation": "spouse",
      "phone": "Synthetic phone",
      "is_emergency_contact": "true",
      "related_patient_id": "32",
    },
    "/api/v1/patients/31/family/11",
    "PATCH",
    {
      "full_name": "Synthetic full name",
      "relation": "spouse",
      "phone": "Synthetic phone",
      "is_emergency_contact": true,
      "related_patient_id": 32,
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "patient_id": 31,
        "related_patient_id": 32,
        "updated_at": "2030-01-01T00:00:00Z",
        "full_name": "Synthetic full name",
        "relation": "spouse",
        "phone": "Synthetic phone",
        "is_emergency_contact": true,
      },
    },
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/patients/31/family?page=1&per_page=20": {
        "success": true,
        "data": {
          "items": [
            {
              "id": 11,
              "patient_id": 31,
              "related_patient_id": 32,
              "updated_at": "2030-01-01T00:00:00Z",
            },
          ],
          "page": 1,
          "per_page": 20,
          "total": 1,
        },
      },
      "/api/v1/patients/32": {
        "success": true,
        "data": {
          "id": 32,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminFamilyRemove: _Case(
    {"patient_id": "31", "id": "11", "lookup_page": "1"},
    "/api/v1/patients/31/family/11",
    "DELETE",
    {},
    {"success": true, "message": "Family member removed successfully"},
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/patients/31/family?page=1&per_page=20": {
        "success": true,
        "data": {
          "items": [
            {
              "id": 11,
              "patient_id": 31,
              "related_patient_id": 32,
              "updated_at": "2030-01-01T00:00:00Z",
            },
          ],
          "page": 1,
          "per_page": 20,
          "total": 1,
        },
      },
    },
  ),
  SaOperation.adminInsuranceList: _Case(
    {"patient_id": "31", "page": "1", "per_page": "20"},
    "/api/v1/patients/31/insurance?page=1&per_page=20",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "items": [
          {
            "id": 11,
            "patient_id": 31,
            "is_active": true,
            "updated_at": "2030-01-01T00:00:00Z",
          },
        ],
        "page": 1,
        "per_page": 20,
        "total": 1,
      },
    },
    {},
  ),
  SaOperation.adminInsuranceCreate: _Case(
    {
      "patient_id": "31",
      "provider_name": "Synthetic provider name",
      "policy_number": "Synthetic policy number",
      "plan_type": "Synthetic plan type",
      "coverage_start": "2030-01-01",
      "coverage_end": "2030-12-31",
      "is_primary": "true",
      "is_active": "true",
    },
    "/api/v1/patients/31/insurance",
    "POST",
    {
      "provider_name": "Synthetic provider name",
      "policy_number": "Synthetic policy number",
      "plan_type": "Synthetic plan type",
      "coverage_start": "2030-01-01",
      "coverage_end": "2030-12-31",
      "is_primary": true,
      "is_active": true,
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "patient_id": 31,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "provider_name": "Synthetic provider name",
        "policy_number": "Synthetic policy number",
        "plan_type": "Synthetic plan type",
        "coverage_start": "2030-01-01",
        "coverage_end": "2030-12-31",
        "is_primary": true,
      },
    },
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminInsuranceUpdate: _Case(
    {
      "patient_id": "31",
      "id": "11",
      "lookup_page": "1",
      "provider_name": "Synthetic provider name",
      "policy_number": "Synthetic policy number",
      "plan_type": "Synthetic plan type",
      "coverage_start": "2030-01-01",
      "coverage_end": "2030-12-31",
      "is_primary": "true",
      "is_active": "true",
    },
    "/api/v1/patients/31/insurance/11",
    "PATCH",
    {
      "provider_name": "Synthetic provider name",
      "policy_number": "Synthetic policy number",
      "plan_type": "Synthetic plan type",
      "coverage_start": "2030-01-01",
      "coverage_end": "2030-12-31",
      "is_primary": true,
      "is_active": true,
    },
    {
      "success": true,
      "data": {
        "id": 11,
        "patient_id": 31,
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "provider_name": "Synthetic provider name",
        "policy_number": "Synthetic policy number",
        "plan_type": "Synthetic plan type",
        "coverage_start": "2030-01-01",
        "coverage_end": "2030-12-31",
        "is_primary": true,
      },
    },
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/patients/31/insurance?page=1&per_page=20": {
        "success": true,
        "data": {
          "items": [
            {
              "id": 11,
              "patient_id": 31,
              "is_active": true,
              "updated_at": "2030-01-01T00:00:00Z",
            },
          ],
          "page": 1,
          "per_page": 20,
          "total": 1,
        },
      },
    },
  ),
  SaOperation.adminSettingsInitialize: _Case(
    {},
    "/api/v1/settings/clinic/initialize",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminSettingsEnable: _Case(
    {},
    "/api/v1/settings/clinic/enable",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/settings/clinic": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "is_enabled": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminSettingsDisable: _Case(
    {},
    "/api/v1/settings/clinic/disable",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": false,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/settings/clinic": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "is_enabled": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
  SaOperation.adminIntegrations: _Case(
    {"page": "1", "per_page": "20", "include_disabled": "true"},
    "/api/v1/settings/integrations?page=1&per_page=20&include_disabled=true",
    "GET",
    {},
    {
      "success": true,
      "data": [
        {
          "id": 11,
          "clinic_id": 7,
          "is_enabled": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      ],
      "pagination": {"page": 1, "per_page": 20, "total": 1},
    },
    {},
  ),
  SaOperation.adminIntegrationById: _Case(
    {"id": "11"},
    "/api/v1/settings/integrations/id/11",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": true,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {},
  ),
  SaOperation.adminIntegrationDetail: _Case(
    {"provider": "sample-provider"},
    "/api/v1/settings/integrations/sample-provider",
    "GET",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "provider": "sample-provider",
      },
    },
    {},
  ),
  SaOperation.adminIntegrationEnable: _Case(
    {"provider": "sample-provider"},
    "/api/v1/settings/integrations/sample-provider/enable",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "provider": "sample-provider",
      },
    },
    {
      "/api/v1/settings/integrations/sample-provider": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "is_enabled": true,
          "updated_at": "2030-01-01T00:00:00Z",
          "provider": "sample-provider",
        },
      },
    },
  ),
  SaOperation.adminIntegrationDisable: _Case(
    {"provider": "sample-provider"},
    "/api/v1/settings/integrations/sample-provider/disable",
    "POST",
    {},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_enabled": false,
        "updated_at": "2030-01-01T00:00:00Z",
        "provider": "sample-provider",
      },
    },
    {
      "/api/v1/settings/integrations/sample-provider": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "is_enabled": true,
          "updated_at": "2030-01-01T00:00:00Z",
          "provider": "sample-provider",
        },
      },
    },
  ),
  SaOperation.adminWardCreate: _Case(
    {"name": "Synthetic name", "ward_type": "general", "capacity": "12"},
    "/api/v1/wards",
    "POST",
    {"name": "Synthetic name", "ward_type": "general", "capacity": 12},
    {
      "ward": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic name",
        "capacity": 12,
        "updated_at": "2030-01-01T00:00:00Z",
        "ward_type": "general",
      },
    },
    {},
  ),
  SaOperation.adminWardUpdate: _Case(
    {
      "id": "11",
      "name": "Synthetic name",
      "ward_type": "general",
      "capacity": "12",
    },
    "/api/v1/wards/11",
    "PATCH",
    {"name": "Synthetic name", "ward_type": "general", "capacity": 12},
    {
      "ward": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic name",
        "capacity": 12,
        "updated_at": "2030-01-01T00:00:00Z",
        "ward_type": "general",
      },
    },
    {
      "/api/v1/wards/11": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "capacity": 12,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
  ),
  SaOperation.adminBedCreate: _Case(
    {"ward_id": "22", "bed_number": "Synthetic bed number"},
    "/api/v1/wards/22/beds",
    "POST",
    {"bed_number": "Synthetic bed number"},
    {
      "bed": {
        "id": 11,
        "ward_id": 22,
        "status": "active",
        "updated_at": "2030-01-01T00:00:00Z",
        "bed_number": "Synthetic bed number",
      },
    },
    {
      "/api/v1/wards/22": {
        "id": 22,
        "clinic_id": 7,
        "name": "Synthetic record",
        "capacity": 12,
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
  ),
  SaOperation.adminBedMaintenance: _Case(
    {"id": "11", "ward_id": "22", "under_maintenance": "true"},
    "/api/v1/wards/beds/11/maintenance",
    "PATCH",
    {"under_maintenance": true},
    {
      "bed": {
        "id": 11,
        "ward_id": 22,
        "status": "maintenance",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/wards/22": {
        "id": 22,
        "clinic_id": 7,
        "name": "Synthetic record",
        "capacity": 12,
        "updated_at": "2030-01-01T00:00:00Z",
      },
      "/api/v1/wards/beds/11": {
        "id": 11,
        "ward_id": 22,
        "status": "available",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
  ),
  SaOperation.adminReservations: _Case(
    {
      "page": "1",
      "per_page": "20",
      "patient_id": "31",
      "bed_id": "23",
      "status": "pending",
    },
    "/api/v1/wards/reservations?page=1&per_page=20&patient_id=31&bed_id=23&status=pending",
    "GET",
    {},
    {
      "items": [
        {
          "id": 11,
          "patient_id": 31,
          "bed_id": 23,
          "status": "pending",
          "updated_at": "2030-01-01T00:00:00Z",
        },
      ],
      "page": 1,
      "per_page": 20,
      "total": 1,
    },
    {},
  ),
  SaOperation.adminReservationDetail: _Case(
    {"id": "11"},
    "/api/v1/wards/reservations/11",
    "GET",
    {},
    {
      "id": 11,
      "patient_id": 31,
      "bed_id": 23,
      "status": "active",
      "updated_at": "2030-01-01T00:00:00Z",
    },
    {},
  ),
  SaOperation.adminBedReservation: _Case(
    {"bed_id": "23"},
    "/api/v1/wards/beds/23/reservation",
    "GET",
    {},
    {
      "id": 11,
      "patient_id": 31,
      "bed_id": 23,
      "status": "active",
      "updated_at": "2030-01-01T00:00:00Z",
    },
    {},
  ),
  SaOperation.adminReservationCancel: _Case(
    {"id": "11", "patient_id": "31", "reason": "Synthetic reason"},
    "/api/v1/wards/reservations/11/cancel",
    "POST",
    {"reason": "Synthetic reason"},
    {
      "reservation": {
        "id": 11,
        "patient_id": 31,
        "bed_id": 23,
        "status": "cancelled",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
    {
      "/api/v1/patients/31": {
        "success": true,
        "data": {
          "id": 31,
          "clinic_id": 7,
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
      "/api/v1/wards/reservations/11": {
        "id": 11,
        "patient_id": 31,
        "bed_id": 23,
        "status": "pending",
        "updated_at": "2030-01-01T00:00:00Z",
      },
    },
  ),
  SaOperation.adminTheatreCreate: _Case(
    {"code": "Synthetic code", "display_name": "Synthetic display name"},
    "/api/v1/surgery/theatres",
    "POST",
    {"code": "Synthetic code", "display_name": "Synthetic display name"},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "is_active": true,
        "code": "Synthetic code",
      },
      "documentation_only": true,
      "operative_completion_authorized": false,
      "anesthesia_induction_authorized": false,
      "medication_administration_authorized": false,
      "nursing_transfer_authorized": false,
      "billing_clearance_authorized": false,
    },
    {},
  ),
  SaOperation.adminLabCatalogPrice: _Case(
    {"id": "11", "price": "12.50"},
    "/api/v1/lab/tests/11",
    "PATCH",
    {"price": "12.50"},
    {
      "success": true,
      "data": {
        "id": 11,
        "clinic_id": 7,
        "name": "Synthetic record",
        "is_active": true,
        "updated_at": "2030-01-01T00:00:00Z",
        "price": "12.50",
      },
    },
    {
      "/api/v1/lab/tests/11": {
        "success": true,
        "data": {
          "id": 11,
          "clinic_id": 7,
          "name": "Synthetic record",
          "is_active": true,
          "updated_at": "2030-01-01T00:00:00Z",
        },
      },
    },
  ),
};
const _tenant = '12345678-1234-1234-1234-123456789abc';
SaWorkspaceRemote _source(
  MockClient client,
  SessionNavigationGuard guard, {
  bool admin = true,
  bool staging = true,
  bool catalogueStaged = true,
  bool doctor = false,
  bool pharmacist = false,
  bool nurse = false,
  int? clinic = 7,
  String? tenant = _tenant,
  String role = 'admin',
}) => SaWorkspaceRemote(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => AuthSessionState.ready(
    AuthTokenResponse(
      accessToken: 'token',
      refreshToken: 'refresh',
      userId: 41,
      role: role,
      clinicContextId: clinic,
      tenantId: tenant,
    ),
  ),
  guard: guard,
  gate: Wd09cfOneShotGate(),
  adminMode: admin,
  doctorMode: doctor,
  pharmacistMode: pharmacist,
  clinicalCatalogueStaged: catalogueStaged,
  nurseMode: nurse,
  staging: staging,
);
http.Response _reply(Map<String, dynamic> raw) => http.Response(
  jsonEncode(raw),
  200,
  headers: {'content-type': 'application/json'},
);

const _catalogueDrug = <String, dynamic>{
  'id': 11, 'clinic_id': 7, 'name': 'Synthetic drug', 'generic_name': 'Synthetic generic',
  'category': 'other', 'dosage_form': 'tablet', 'strength': 'synthetic',
  'manufacturer': 'Original', 'barcode': 'SYNTHETIC', 'rxnorm_code': null,
  'unit_price': null, 'is_controlled': false, 'is_active': true,
  'updated_at': '2030-01-01T00:00:00Z',
};
const _catalogueBatch = <String, dynamic>{
  'id': 12, 'clinic_id': 7, 'drug_id': 11, 'supplier_id': null, 'batch_number': 'B1',
  'quantity_on_hand': 2, 'reorder_level': 1, 'expiry_date': '2099-01-01',
};
const _catalogueLab = <String, dynamic>{
  'id': 13, 'clinic_id': 7, 'name': 'Synthetic test', 'code': 'SYNTEST',
  'sample_type': 'blood', 'is_active': false, 'price': null, 'critical_low': null,
  'critical_high': null, 'reference_range': null, 'unit': null,
};
const _catalogueCases = <SaOperation, _Case>{
  SaOperation.pharmacyBatchDetail: _Case({'id': '12'}, '/api/v1/pharmacy/batches/12', 'GET', {},
    {'success': true, 'data': _catalogueBatch}, {}),
  SaOperation.pharmacyExpiringBatches: _Case({'page': '1', 'per_page': '20', 'days': '30'},
    '/api/v1/pharmacy/batches/expiring?page=1&per_page=20&days=30', 'GET', {},
    {'success': true, 'data': {'items': [_catalogueBatch], 'page': 1, 'per_page': 20, 'total': 1}}, {}),
  SaOperation.pharmacyDrugCreate: _Case({'name': 'Synthetic drug', 'generic_name': 'Synthetic generic',
    'category': 'other', 'dosage_form': 'tablet', 'strength': 'synthetic', 'manufacturer': 'Original',
    'barcode': 'SYNTHETIC', 'is_controlled': 'false'}, '/api/v1/pharmacy/drugs', 'POST',
    {'name': 'Synthetic drug', 'generic_name': 'Synthetic generic', 'category': 'other',
    'dosage_form': 'tablet', 'strength': 'synthetic', 'manufacturer': 'Original',
    'barcode': 'SYNTHETIC', 'is_controlled': false}, {'success': true, 'data': _catalogueDrug}, {}),
  SaOperation.pharmacyDrugMetadata: _Case({'id': '11', 'manufacturer': 'New'}, '/api/v1/pharmacy/drugs/11', 'PATCH',
    {'manufacturer': 'New'}, {'success': true, 'data': {
  'id': 11, 'clinic_id': 7, 'name': 'Synthetic drug', 'generic_name': 'Synthetic generic',
  'category': 'other', 'dosage_form': 'tablet', 'strength': 'synthetic',
  'manufacturer': 'New', 'barcode': 'SYNTHETIC', 'rxnorm_code': null,
  'unit_price': null, 'is_controlled': false, 'is_active': true,
  'updated_at': '2030-01-01T00:00:00Z',
}},
    {'/api/v1/pharmacy/drugs/11': {'success': true, 'data': _catalogueDrug}}),
  SaOperation.pharmacyBatchCreate: _Case({'drug_id': '11', 'batch_number': 'B1', 'quantity_on_hand': '2',
    'expiry_date': '2099-01-01', 'reorder_level': '1'}, '/api/v1/pharmacy/batches', 'POST',
    {'drug_id': 11, 'batch_number': 'B1', 'quantity_on_hand': 2, 'expiry_date': '2099-01-01', 'reorder_level': 1},
    {'success': true, 'data': _catalogueBatch}, {'/api/v1/pharmacy/drugs/11': {'success': true, 'data': _catalogueDrug}}),
  SaOperation.pharmacyDrugActivate: _Case({'id': '11'}, '/api/v1/pharmacy/drugs/11/activate', 'POST', {},
    {'success': true, 'data': _catalogueDrug},
    {'/api/v1/pharmacy/drugs/11': {'success': true, 'data': {
  'id': 11, 'clinic_id': 7, 'name': 'Synthetic drug', 'generic_name': 'Synthetic generic',
  'category': 'other', 'dosage_form': 'tablet', 'strength': 'synthetic',
  'manufacturer': 'Original', 'barcode': 'SYNTHETIC', 'rxnorm_code': null,
  'unit_price': null, 'is_controlled': false, 'is_active': false,
  'updated_at': '2030-01-01T00:00:00Z',
}}}),
  SaOperation.pharmacyDrugDeactivate: _Case({'id': '11'}, '/api/v1/pharmacy/drugs/11/deactivate', 'POST', {},
    {'success': true, 'data': {
  'id': 11, 'clinic_id': 7, 'name': 'Synthetic drug', 'generic_name': 'Synthetic generic',
  'category': 'other', 'dosage_form': 'tablet', 'strength': 'synthetic',
  'manufacturer': 'Original', 'barcode': 'SYNTHETIC', 'rxnorm_code': null,
  'unit_price': null, 'is_controlled': false, 'is_active': false,
  'updated_at': '2030-01-01T00:00:00Z',
}},
    {'/api/v1/pharmacy/drugs/11': {'success': true, 'data': _catalogueDrug}}),
  SaOperation.labCatalogueList: _Case({'page': '1', 'per_page': '20', 'active_only': 'false'},
    '/api/v1/lab/tests?page=1&per_page=20&active_only=false', 'GET', {},
    {'success': true, 'data': {'items': [_catalogueLab], 'page': 1, 'per_page': 20, 'total': 1}}, {}),
  SaOperation.labCatalogueDetail: _Case({'id': '13'}, '/api/v1/lab/tests/13', 'GET', {},
    {'success': true, 'data': _catalogueLab}, {}),
  SaOperation.labCatalogueDraft: _Case({'name': 'Synthetic test', 'code': 'SYNTEST', 'sample_type': 'blood'},
    '/api/v1/lab/tests', 'POST', {'name': 'Synthetic test', 'code': 'SYNTEST', 'sample_type': 'blood', 'is_active': false},
    {'success': true, 'data': _catalogueLab}, {}),
};

Map<String, dynamic> _historyRecord({int prescription = 31, int record = 11,
    String status = 'partially_dispensed', int lineRecord = 11,
    bool duplicate = false, int quantity = 2, int? item = 12}) {
  Map<String, dynamic> line() => {
    'id': 21, 'dispense_record_id': lineRecord, 'batch_id': 41,
    'prescription_item_id': item, 'quantity_dispensed': quantity,
  };
  return {
    'id': record, 'prescription_id': prescription, 'dispensed_by_id': 51,
    'status': status, 'dispensed_at': '2030-01-01T00:00:00Z',
    'created_at': '2030-01-01T00:00:00Z', 'updated_at': '2030-01-01T00:00:00Z',
    'notes': 'private clinical text', 'items': [line(), if (duplicate) line()],
  };
}

void main() {
  for (final role in ['admin', 'pharmacist']) {
    for (final op in [SaOperation.pharmacyDispenseHistory, SaOperation.pharmacyDispenseDetail]) {
      test('dispense history $role exact ${op.name}', () async {
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        final list = op == SaOperation.pharmacyDispenseHistory;
        var calls = 0;
        final client = MockClient((r) async {
          calls++;
          expect(r.method, 'GET');
          expect(r.headers['authorization'], 'Bearer token');
          expect(r.body, isEmpty);
          expect(r.url.path, list ? '/api/v1/pharmacy/prescriptions/31/dispense-records' : '/api/v1/pharmacy/dispense/11');
          expect(r.url.queryParameters, list ? {'page': '1', 'per_page': '20'} : <String, String>{});
          return _reply({'success': true, 'data': list ? {
            'items': [_historyRecord()], 'total': 1, 'page': 1, 'per_page': 20,
          } : _historyRecord()});
        });
        addTearDown(client.close);
        final source = _source(client, guard, admin: role == 'admin', pharmacist: role == 'pharmacist', role: role, staging: false);
        final actor = await source.session();
        expect(source.allows(actor, op), isTrue);
        final result = await source.read(actor, op, list ? {
          'prescription_id': '31', 'page': '1', 'per_page': '20',
        } : {'id': '11', 'prescription_id': '31'});
        expect(result.rows.single['id'], 11);
        expect(result.rows.single['prescription_id'], 31);
        expect(result.rows.single['allocation_count'], 1);
        expect(result.rows.single['allocations'], 'Line 21 | item 12 | batch 41 | quantity 2');
        expect(jsonEncode(result.rows), isNot(contains('private clinical text')));
        expect(calls, 1);
        await expectLater(source.review(actor, op, {}), throwsA(isA<SaUnavailable>()));
        expect(calls, 1);
      });
    }
  }
  for (final invalid in ['prescription', 'record', 'line', 'duplicate', 'quantity', 'status', 'clinic']) {
    test('dispense history rejects $invalid', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final row = _historyRecord(
        prescription: invalid == 'prescription' ? 99 : 31,
        record: invalid == 'record' ? 99 : 11,
        lineRecord: invalid == 'line' ? 99 : 11,
        duplicate: invalid == 'duplicate', quantity: invalid == 'quantity' ? -1 : 2,
        status: invalid == 'status' ? 'unknown' : 'partially_dispensed',
      );
      if (invalid == 'clinic') row['clinic_id'] = 99;
      final client = MockClient((_) async => _reply({'success': true, 'data': row}));
      addTearDown(client.close);
      final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
      await expectLater(source.read(await source.session(), SaOperation.pharmacyDispenseDetail,
          {'id': '11', 'prescription_id': '31'}), throwsFormatException);
    });
  }
  test('dispense history preserves explicitly unlinked legacy zero quantity', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async => _reply({'success': true, 'data': _historyRecord(item: null, quantity: 0)}));
    addTearDown(client.close);
    final source = _source(client, guard);
    final result = await source.read(await source.session(), SaOperation.pharmacyDispenseDetail, {'id': '11', 'prescription_id': '31'});
    expect(result.rows.single['allocations'], 'Line 21 | item unlinked legacy | batch 41 | quantity 0');
  });
  test('dispense history rejects mismatched pagination', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async => _reply({'success': true, 'data': {
      'items': [_historyRecord()], 'total': 1, 'page': 2, 'per_page': 20,
    }}));
    addTearDown(client.close);
    final source = _source(client, guard);
    await expectLater(source.read(await source.session(), SaOperation.pharmacyDispenseHistory,
        {'prescription_id': '31', 'page': '1', 'per_page': '20'}), throwsFormatException);
  });
  test('dispense history rejects repeated record IDs', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async => _reply({'success': true, 'data': {
      'items': [_historyRecord(), _historyRecord()], 'total': 2, 'page': 1, 'per_page': 20,
    }}));
    addTearDown(client.close);
    final source = _source(client, guard);
    await expectLater(source.read(await source.session(), SaOperation.pharmacyDispenseHistory,
        {'prescription_id': '31', 'page': '1', 'per_page': '20'}), throwsFormatException);
  });
  test('dispense history discards late response after session invalidation', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async {
      guard.invalidate();
      return _reply({'success': true, 'data': _historyRecord()});
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
    await expectLater(source.read(await source.session(), SaOperation.pharmacyDispenseDetail,
        {'id': '11', 'prescription_id': '31'}), throwsA(isA<SaUnavailable>()));
  });
  test('dispense history denies non-authorized roles before HTTP', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async { calls++; throw StateError('Unexpected HTTP'); });
    addTearDown(client.close);
    for (final role in ['doctor', 'nurse', 'super_admin']) {
      final source = _source(client, guard, admin: false, doctor: role == 'doctor', nurse: role == 'nurse', role: role);
      final actor = await source.session();
      for (final op in [SaOperation.pharmacyDispenseHistory, SaOperation.pharmacyDispenseDetail]) {
        expect(source.allows(actor, op), isFalse);
        await expectLater(source.read(actor, op, op == SaOperation.pharmacyDispenseHistory ? {'prescription_id': '31', 'page': '1', 'per_page': '20'} : {'id': '11', 'prescription_id': '31'}), throwsA(isA<SaUnavailable>()));
      }
    }
    expect(calls, 0);
  });
  const pharmacistCatalogue = <SaOperation>{
    SaOperation.pharmacyBatchDetail,
    SaOperation.pharmacyExpiringBatches,
    SaOperation.pharmacyDrugCreate,
    SaOperation.pharmacyDrugMetadata,
    SaOperation.pharmacyBatchCreate,
  };
  const adminCatalogue = <SaOperation>{
    SaOperation.pharmacyBatchDetail,
    SaOperation.pharmacyExpiringBatches,
    SaOperation.pharmacyDrugActivate,
    SaOperation.pharmacyDrugDeactivate,
    SaOperation.labCatalogueList,
    SaOperation.labCatalogueDetail,
    SaOperation.labCatalogueDraft,
  };
  for (final role in ['admin', 'pharmacist']) {
    final allowed = role == 'admin' ? adminCatalogue : pharmacistCatalogue;
    for (final op in allowed) {
      test('catalogue $role exact ${op.name}', () async {
        final c = _catalogueCases[op]!;
        var calls = 0;
        var reads = 0;
        final client = MockClient((r) async {
          expect(r.headers['authorization'], 'Bearer token');
          final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
          if (r.method == c.verb && path == c.path) {
            calls++;
            if (op.writes) {
              expect(jsonDecode(r.body), c.body);
            } else {
              expect(r.body, isEmpty);
            }
            return _reply(c.response);
          }
          expect(r.method, 'GET');
          expect(c.reads.containsKey(path), isTrue, reason: path);
          reads++;
          return _reply(c.reads[path]!);
        });
        addTearDown(client.close);
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(guard.dispose);
        final source = _source(client, guard, admin: role == 'admin',
            pharmacist: role == 'pharmacist', role: role);
        final actor = await source.session();
        expect(source.allows(actor, op), isTrue);
        final SaResult result;
        if (op.writes) {
          final review = await source.review(actor, op, c.fields);
          expect(calls, 0);
          expect(reads, c.reads.length);
          result = await source.submit(review);
          expect(reads, 2 * c.reads.length);
          await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
        } else {
          result = await source.read(actor, op, c.fields);
          expect(reads, 0);
        }
        expect(calls, 1);
        expect(result.rows, hasLength(1));
      });
    }
  }
  test('catalogue exact role and double staging boundary', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final role in ['admin', 'pharmacist', 'doctor', 'nurse', 'super_admin']) {
      for (final staged in [false, true]) {
        for (final catalogue in [false, true]) {
          final source = _source(client, guard, admin: role == 'admin',
              pharmacist: role == 'pharmacist', doctor: role == 'doctor', nurse: role == 'nurse',
              role: role, staging: staged, catalogueStaged: catalogue);
          final actor = await source.session();
          final allowed = role == 'admin' ? adminCatalogue : role == 'pharmacist' ? pharmacistCatalogue : <SaOperation>{};
          for (final e in _catalogueCases.entries) {
            final op = e.key;
            final yes = allowed.contains(op) && (!op.writes || (staged && catalogue));
            expect(source.allows(actor, op), yes, reason: '$role $op');
            if (!yes) {
              await expectLater(op.writes ? source.review(actor, op, e.value.fields) : source.read(actor, op, e.value.fields),
                  throwsA(isA<SaUnavailable>()));
            }
          }
        }
      }
    }
    expect(calls, 0);
  });
  test('catalogue rejects invalid classification and clinical edits', () {
    final drug = _catalogueCases[SaOperation.pharmacyDrugCreate]!.fields;
    expect(() => SaOperation.pharmacyDrugCreate.prepare({...drug, 'category': 'controlled_substance'}), throwsFormatException);
    expect(() => SaOperation.pharmacyDrugMetadata.prepare({'id': '11', 'strength': 'different'}), throwsFormatException);
    expect(() => SaOperation.pharmacyDrugMetadata.prepare({'id': '11'}), throwsFormatException);
    expect(() => SaOperation.labCatalogueDraft.prepare({..._catalogueCases[SaOperation.labCatalogueDraft]!.fields, 'is_active': 'true'}), throwsFormatException);
    expect(() => SaOperation.labCatalogueDraft.prepare({..._catalogueCases[SaOperation.labCatalogueDraft]!.fields, 'critical_high': '5'}), throwsFormatException);
  });
  test('catalogue rejects shared drug metadata mutation and foreign batch', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      expect(r.method, 'GET');
      return _reply(r.url.path.contains('/drugs/')
          ? {'success': true, 'data': {..._catalogueDrug, 'clinic_id': null}}
          : {'success': true, 'data': {..._catalogueBatch, 'clinic_id': 9}});
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
    final s = await source.session();
    await expectLater(source.review(s, SaOperation.pharmacyDrugMetadata,
        _catalogueCases[SaOperation.pharmacyDrugMetadata]!.fields), throwsFormatException);
    await expectLater(source.read(s, SaOperation.pharmacyBatchDetail, {'id': '12'}), throwsFormatException);
    expect(calls, 2);
  });
  test('catalogue mismatched medication receipt cannot replay', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var writes = 0;
    final client = MockClient((r) async {
      if (r.method == 'PATCH') {
        writes++;
        return _reply({'success': true, 'data': {..._catalogueDrug, 'manufacturer': 'New', 'strength': 'changed'}});
      }
      expect(r.method, 'GET');
      return _reply({'success': true, 'data': _catalogueDrug});
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
    final review = await source.review(await source.session(), SaOperation.pharmacyDrugMetadata,
        _catalogueCases[SaOperation.pharmacyDrugMetadata]!.fields);
    await expectLater(source.submit(review), throwsFormatException);
    await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(writes, 1);
  });
  test('catalogue inactive test cannot receive active receipt', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var writes = 0;
    final client = MockClient((r) async {
      expect(r.method, 'POST');
      writes++;
      return _reply({'success': true, 'data': {..._catalogueLab, 'is_active': true}});
    });
    addTearDown(client.close);
    final source = _source(client, guard);
    final review = await source.review(await source.session(), SaOperation.labCatalogueDraft,
        _catalogueCases[SaOperation.labCatalogueDraft]!.fields);
    await expectLater(source.submit(review), throwsFormatException);
    await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(writes, 1);
  });
  test('catalogue late batch read is discarded', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((_) async {
      guard.invalidate();
      return _reply({'success': true, 'data': _catalogueBatch});
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
    await expectLater(source.read(await source.session(), SaOperation.pharmacyBatchDetail, {'id': '12'}),
        throwsA(isA<SaUnavailable>()));
  });
  const nurseExpected = <SaOperation>{
    SaOperation.adminWardCreate,
    SaOperation.adminWardUpdate,
    SaOperation.adminBedCreate,
    SaOperation.adminBedMaintenance,
    SaOperation.adminReservations,
    SaOperation.adminReservationDetail,
    SaOperation.adminBedReservation,
    SaOperation.adminReservationCancel,
  };
  for (final op in nurseExpected) {
    test('nurse ward contract ${op.name}', () async {
      final c = _cases[op]!;
      var finalCalls = 0;
      var preReads = 0;
      final client = MockClient((r) async {
        expect(r.headers['authorization'], 'Bearer token');
        final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
        if (r.method == c.verb && path == c.path) {
          finalCalls++;
          if (c.verb == 'GET') {
            expect(r.body, isEmpty);
          } else {
            expect(jsonDecode(r.body), c.body);
          }
          return _reply(c.response);
        }
        expect(r.method, 'GET');
        expect(c.reads.containsKey(path), isTrue, reason: path);
        preReads++;
        return _reply(c.reads[path]!);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(client, guard, admin: false,
          nurse: true, role: 'nurse');
      final actor = await source.session();
      expect(source.allows(actor, op), isTrue);
      final SaResult result;
      if (op.writes) {
        final review = await source.review(actor, op, c.fields);
        expect(finalCalls, 0);
        expect(preReads, c.reads.length);
        result = await source.submit(review);
        expect(preReads, 2 * c.reads.length);
        await expectLater(source.submit(review),
            throwsA(isA<Wd09cfAlreadyAttempted>()));
      } else {
        result = await source.read(actor, op, c.fields);
        expect(preReads, 0);
      }
      expect(finalCalls, 1);
      expect(result.rows, hasLength(1));
    });
  }
  test('nurse exact ward allowlist and all writes staged', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final staging in [false, true]) {
      final source = _source(client, guard, admin: false, nurse: true,
          role: 'nurse', staging: staging);
      final actor = await source.session();
      final expected = nurseExpected.where((op) => staging || !op.writes).toSet();
      expect(SaOperation.values.where((op) => source.allows(actor, op)).toSet(), expected);
      for (final op in SaOperation.values.where((op) => !expected.contains(op))) {
        await expectLater(op.writes ? source.review(actor, op, {}) : source.read(actor, op, {}),
            throwsA(isA<SaUnavailable>()));
      }
    }
    expect(calls, 0);
  });
  test('nurse rejects foreign roles missing scope and mixed modes', () async {
    final client = MockClient((_) async => throw StateError('Unexpected HTTP'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final role in ['admin', 'super_admin', 'doctor', 'pharmacist', 'accountant', 'patient', 'lab_technician', 'receptionist', 'driver', 'paramedic', 'emt', 'ambulance_dispatcher', 'ambulance_coordinator', 'other']) {
      await expectLater(_source(client, guard, admin: false, nurse: true, role: role).session(), throwsA(isA<SaUnavailable>()));
    }
    for (final source in [
      _source(client, guard, admin: false, nurse: true, role: 'nurse', clinic: null),
      _source(client, guard, admin: false, nurse: true, role: 'nurse', tenant: null),
      _source(client, guard, admin: true, nurse: true, role: 'nurse'),
      _source(client, guard, admin: false, doctor: true, nurse: true, role: 'nurse'),
      _source(client, guard, admin: false, pharmacist: true, nurse: true, role: 'nurse'),
    ]) {
      await expectLater(source.session(), throwsA(isA<SaUnavailable>()));
    }
  });
  test('nurse late ward response is discarded', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final c = _cases[SaOperation.adminReservations]!;
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      guard.invalidate();
      return _reply(c.response);
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, nurse: true, role: 'nurse', staging: false);
    final actor = await source.session();
    await expectLater(source.read(actor, SaOperation.adminReservations, c.fields), throwsA(isA<SaUnavailable>()));
    expect(calls, 1);
  });
  test('nurse changed reservation bed receipt is rejected and never replayed', () async {
    final c = _cases[SaOperation.adminReservationCancel]!;
    var writes = 0;
    final client = MockClient((r) async {
      final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
      if (r.method == 'POST') {
        writes++;
        expect(path, c.path);
        final row = Map<String, dynamic>.of(c.response['reservation'] as Map<String, dynamic>);
        row['bed_id'] = 999;
        return _reply({...c.response, 'reservation': row});
      }
      expect(r.method, 'GET');
      return _reply(c.reads[path]!);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard, admin: false, nurse: true, role: 'nurse');
    final actor = await source.session();
    final review = await source.review(actor, SaOperation.adminReservationCancel, c.fields);
    expect(writes, 0);
    await expectLater(source.submit(review), throwsFormatException);
    await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(writes, 1);
  });
  const pharmacistExpected = <SaOperation>{
    SaOperation.adminLowStock,
    SaOperation.adminSuppliers,
    SaOperation.adminSupplierDetail,
    SaOperation.adminSupplierCreate,
    SaOperation.adminBatches,
    SaOperation.adminBatchDetail,
    SaOperation.adminBatchCreate,
    SaOperation.adminBatchUpdate,
    SaOperation.adminExpiringBatches,
    SaOperation.adminStockMovements,
    SaOperation.adminStockMovement,
    SaOperation.adminTransfers,
    SaOperation.adminTransferDetail,
    SaOperation.adminTransferCreate,
    SaOperation.adminTransferApprove,
    SaOperation.adminTransferComplete,
    SaOperation.adminTransferCancel,
  };
  for (final op in pharmacistExpected) {
    test('pharmacist inventory contract ${op.name}', () async {
      final c = _cases[op]!;
      var finalCalls = 0;
      var preReads = 0;
      final client = MockClient((r) async {
        expect(r.headers['authorization'], 'Bearer token');
        final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
        if (r.method == c.verb && path == c.path) {
          finalCalls++;
          if (c.verb == 'GET') {
            expect(r.body, isEmpty);
          } else {
            expect(jsonDecode(r.body), c.body);
          }
          return _reply(c.response);
        }
        expect(r.method, 'GET');
        expect(c.reads.containsKey(path), isTrue, reason: path);
        preReads++;
        return _reply(c.reads[path]!);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(client, guard, admin: false,
          pharmacist: true, role: 'pharmacist');
      final actor = await source.session();
      expect(source.allows(actor, op), isTrue);
      final SaResult result;
      if (op.writes) {
        final review = await source.review(actor, op, c.fields);
        expect(finalCalls, 0);
        expect(preReads, c.reads.length);
        result = await source.submit(review);
        expect(preReads, 2 * c.reads.length);
        await expectLater(source.submit(review),
            throwsA(isA<Wd09cfAlreadyAttempted>()));
      } else {
        result = await source.read(actor, op, c.fields);
        expect(preReads, 0);
      }
      expect(finalCalls, 1);
      expect(result.rows, hasLength(1));
    });
  }
  test('pharmacist exact inventory allowlist and all writes staged', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final staging in [false, true]) {
      final source = _source(client, guard, admin: false, pharmacist: true,
          role: 'pharmacist', staging: staging);
      final actor = await source.session();
      final expected = {...pharmacistExpected,
        SaOperation.pharmacyBatchDetail,
        SaOperation.pharmacyExpiringBatches,
        SaOperation.pharmacyDrugCreate,
        SaOperation.pharmacyDrugMetadata,
        SaOperation.pharmacyBatchCreate,
        SaOperation.pharmacyDispenseHistory,
        SaOperation.pharmacyDispenseDetail,
      }.where((op) => staging || !op.writes).toSet();
      expect(SaOperation.values.where((op) => source.allows(actor, op)).toSet(), expected);
      for (final op in SaOperation.values.where((op) => !expected.contains(op))) {
        await expectLater(op.writes ? source.review(actor, op, {}) : source.read(actor, op, {}),
            throwsA(isA<SaUnavailable>()));
      }
    }
    expect(calls, 0);
  });
  test('pharmacist rejects foreign roles missing scope and mixed modes', () async {
    final client = MockClient((_) async => throw StateError('Unexpected HTTP'));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    for (final role in ['admin', 'super_admin', 'doctor', 'nurse', 'accountant', 'patient', 'lab_technician', 'receptionist', 'driver', 'paramedic', 'emt', 'ambulance_dispatcher', 'ambulance_coordinator', 'other']) {
      await expectLater(_source(client, guard, admin: false, pharmacist: true, role: role).session(), throwsA(isA<SaUnavailable>()));
    }
    for (final source in [
      _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist', clinic: null),
      _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist', tenant: null),
      _source(client, guard, admin: true, pharmacist: true, role: 'pharmacist'),
      _source(client, guard, admin: false, doctor: true, pharmacist: true, role: 'pharmacist'),
    ]) {
      await expectLater(source.session(), throwsA(isA<SaUnavailable>()));
    }
  });
  test('pharmacist late inventory response is discarded', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final c = _cases[SaOperation.adminLowStock]!;
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      guard.invalidate();
      return _reply(c.response);
    });
    addTearDown(client.close);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist', staging: false);
    final actor = await source.session();
    await expectLater(source.read(actor, SaOperation.adminLowStock, c.fields), throwsA(isA<SaUnavailable>()));
    expect(calls, 1);
  });
  test('pharmacist foreign transfer receipt is rejected and never replayed', () async {
    final c = _cases[SaOperation.adminTransferApprove]!;
    var writes = 0;
    final client = MockClient((r) async {
      final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
      if (r.method == 'POST') {
        writes++;
        expect(path, c.path);
        final row = Map<String, dynamic>.of(c.response['data'] as Map<String, dynamic>);
        row['source_clinic_id'] = 999;
        return _reply({...c.response, 'data': row});
      }
      expect(r.method, 'GET');
      return _reply(c.reads[path]!);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard, admin: false, pharmacist: true, role: 'pharmacist');
    final actor = await source.session();
    final review = await source.review(actor, SaOperation.adminTransferApprove, c.fields);
    expect(writes, 0);
    await expectLater(source.submit(review), throwsFormatException);
    await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
    expect(writes, 1);
  });
  const doctorExtended = <SaOperation>{
    SaOperation.adminClinics,
    SaOperation.adminClinicDetail,
    SaOperation.adminClinicBranches,
    SaOperation.adminFamilyList,
    SaOperation.adminInsuranceList,
    SaOperation.adminIntegrations,
    SaOperation.adminIntegrationById,
    SaOperation.adminIntegrationDetail,
    SaOperation.adminReservations,
    SaOperation.adminReservationDetail,
    SaOperation.adminBedReservation,
    SaOperation.adminWardCreate,
    SaOperation.adminWardUpdate,
    SaOperation.adminBedCreate,
    SaOperation.adminBedMaintenance,
    SaOperation.adminReservationCancel,
  };
  for (final op in doctorExtended) {
    test('doctor reused resource contract ${op.name}', () async {
      final c = _cases[op]!;
      var finalCalls = 0;
      var preReads = 0;
      final client = MockClient((r) async {
        expect(r.headers['authorization'], 'Bearer token');
        final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
        if (r.method == c.verb && path == c.path) {
          finalCalls++;
          if (c.verb == 'GET') {
            expect(r.body, isEmpty);
          } else {
            expect(jsonDecode(r.body), c.body);
          }
          return _reply(c.response);
        }
        expect(r.method, 'GET');
        expect(c.reads.containsKey(path), isTrue, reason: path);
        preReads++;
        return _reply(c.reads[path]!);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(client, guard, admin: false, doctor: true, role: 'doctor', staging: false);
      final actor = await source.session();
      expect(source.allows(actor, op), isTrue);
      final SaResult result;
      if (op.writes) {
        final review = await source.review(actor, op, c.fields);
        expect(finalCalls, 0);
        expect(preReads, c.reads.length);
        result = await source.submit(review);
        expect(preReads, 2*c.reads.length);
        await expectLater(source.submit(review), throwsA(isA<Wd09cfAlreadyAttempted>()));
      } else {
        result = await source.read(actor, op, c.fields);
        expect(preReads, 0);
      }
      expect(result.rows, isNotEmpty);
      expect(finalCalls, 1);
    });
  }
  test('doctor integration metadata excludes configuration and secrets', () async {
    final client = MockClient((_) async => _reply({'success':true,'data':{
      'id':11,'clinic_id':7,'provider':'synthetic','is_enabled':false,
      'configuration':{'credential':'never-render'},'secret':'never-render',
    }}));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard, admin:false, doctor:true, role:'doctor', staging:false);
    final result = await source.read(await source.session(), SaOperation.adminIntegrationById, {'id':'11'});
    expect(jsonEncode(result.rows), isNot(contains('never-render')));
  });
  test('doctor patient contact response rejects mismatched patient', () async {
    final client = MockClient((_) async => _reply({'success':true,'data':{
      'items':[{'id':11,'patient_id':99}], 'page':1,'per_page':20,'total':1,
    }}));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard, admin:false, doctor:true, role:'doctor', staging:false);
    await expectLater(source.read(await source.session(), SaOperation.adminFamilyList, {'patient_id':'31','page':'1','per_page':'20'}), throwsFormatException);
  });

  for (final e in _cases.entries) {
    test('expanded admin contract ${e.key.name}', () async {
      final op = e.key;
      final c = e.value;
      var writes = 0;
      var preReads = 0;
      final client = MockClient((r) async {
        expect(r.headers['authorization'], 'Bearer token');
        final path = r.url.path + (r.url.hasQuery ? '?${r.url.query}' : '');
        if (r.method == c.verb && path == c.path) {
          writes++;
          if (c.verb == 'GET' || c.verb == 'DELETE') {
            expect(r.body, isEmpty);
          } else {
            expect(jsonDecode(r.body), c.body);
          }
          return _reply(c.response);
        }
        expect(r.method, 'GET');
        expect(c.reads.containsKey(path), isTrue, reason: path);
        preReads++;
        return _reply(c.reads[path]!);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(client, guard);
      final actor = await source.session();
      expect(source.allows(actor, op), isTrue);
      final SaResult result;
      if (op.writes) {
        final review = await source.review(actor, op, c.fields);
        expect(writes, 0);
        expect(preReads, c.reads.length);
        result = await source.submit(review);
        expect(preReads, 2 * c.reads.length);
        await expectLater(
          source.submit(review),
          throwsA(isA<Wd09cfAlreadyAttempted>()),
        );
      } else {
        result = await source.read(actor, op, c.fields);
      }
      expect(writes, 1);
      expect(result.rows, hasLength(1));
    });
  }
  test('extended actions never enter the original Super Admin mode', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard, admin: false, role: 'super_admin');
    final actor = await source.session();
    for (final e in _cases.entries) {
      expect(source.allows(actor, e.key), isFalse);
      await expectLater(
        e.key.writes
            ? source.review(actor, e.key, e.value.fields)
            : source.read(actor, e.key, e.value.fields),
        throwsA(isA<SaUnavailable>()),
      );
    }
    expect(calls, 0);
  });
  test(
    'six staging-held resource actions cannot send HTTP in default mode',
    () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        throw StateError('Unexpected HTTP');
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final source = _source(client, guard, staging: false);
      final actor = await source.session();
      final held = _cases.entries.where((e) => e.key.releaseHeld);
      expect(held, hasLength(6));
      for (final e in held) {
        await expectLater(
          source.review(actor, e.key, e.value.fields),
          throwsA(isA<SaUnavailable>()),
        );
      }
      expect(calls, 0);
    },
  );
  test('clinic profile cannot change a non-selected clinic', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    final actor = await source.session();
    await expectLater(
      source.review(actor, SaOperation.adminClinicProfile, {
        'id': '99',
        'name': 'Other',
      }),
      throwsA(isA<SaUnavailable>()),
    );
    expect(calls, 0);
  });
  test('shared supplier cannot be mutated by clinic Admin', () async {
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      expect(r.method, 'GET');
      return _reply({
        'success': true,
        'data': {'id': 11, 'clinic_id': null, 'name': 'Shared'},
      });
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    final actor = await source.session();
    await expectLater(
      source.review(actor, SaOperation.adminSupplierUpdate, {
        'id': '11',
        'name': 'Other',
      }),
      throwsFormatException,
    );
    expect(calls, 1);
  });
  test('changed asset maintenance pre-read prevents write', () async {
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      expect(r.method, 'GET');
      return _reply({
        'success': true,
        'maintenance': {
          'id': 11,
          'clinic_id': 7,
          'asset_id': 41,
          'status': 'scheduled',
          'updated_at': 'version-$calls',
        },
      });
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    final actor = await source.session();
    final review = await source.review(
      actor,
      SaOperation.adminMaintenanceStart,
      {'id': '11'},
    );
    await expectLater(source.submit(review), throwsFormatException);
    expect(calls, 2);
  });
  test('foreign transfer rows cannot be displayed', () async {
    final client = MockClient(
      (_) async => _reply({
        'success': true,
        'data': {
          'id': 11,
          'source_clinic_id': 8,
          'destination_clinic_id': 9,
          'item_id': 21,
          'quantity': 4,
          'requested_by_id': 51,
          'status': 'pending',
        },
      }),
    );
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    await expectLater(
      source.read(await source.session(), SaOperation.adminTransferDetail, {
        'id': '11',
      }),
      throwsFormatException,
    );
  });
  test('same clinic destination blocked before network', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      throw StateError('Unexpected HTTP');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    await expectLater(
      source.review(await source.session(), SaOperation.adminTransferCreate, {
        'item_id': '21',
        'destination_clinic_id': '7',
        'quantity': '4',
      }),
      throwsA(isA<SaUnavailable>()),
    );
    expect(calls, 0);
  });
  test('destination clinic cannot approve transfer', () async {
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      expect(r.method, 'GET');
      return _reply({
        'success': true,
        'data': {
          'id': 11,
          'source_clinic_id': 8,
          'destination_clinic_id': 7,
          'item_id': 21,
          'quantity': 4,
          'requested_by_id': 51,
          'status': 'pending',
        },
      });
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    await expectLater(
      source.review(await source.session(), SaOperation.adminTransferApprove, {
        'id': '11',
      }),
      throwsFormatException,
    );
    expect(calls, 1);
  });
  test('foreign inventory response rejected rather than displayed', () async {
    final client = MockClient(
      (r) async => _reply({
        'success': true,
        'data': {
          'items': [
            {'id': 11, 'clinic_id': 8},
          ],
          'total': 1,
          'page': 1,
          'per_page': 20,
        },
      }),
    );
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _source(client, guard);
    final actor = await source.session();
    await expectLater(
      source.read(actor, SaOperation.adminLowStock, {}),
      throwsFormatException,
    );
  });
}
