import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/surgery/data/surgery_read_remote_data_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/surgery/presentation/surgery_read_screens.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AuthSessionState _ready(String role, {int clinicId = 5}) =>
    AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'read-only-surgery-token',
        refreshToken: 'refresh',
        userId: 26,
        role: role,
        clinicContextId: clinicId,
      ),
    );

Map<String, dynamic> _case(int id) => {
  'case_id': id,
  'case_status': 'planned',
  'journal_status': 'draft',
  'pacu_preparation_status': 'prepared',
  'operative_report_status': 'draft',
  'signature_roles': <dynamic>[],
  'material_trace_count': 0,
  'clinical_reference_count': 0,
  'documentary_only': true,
  'operative_completion_authorized': false,
  'pacu_arrival_or_transfer_authorized': false,
  'sign_out_authorized': false,
  'medication_administration_authorized': false,
  'billing_clearance_authorized': false,
};

Map<String, dynamic> _worklist({
  int clinicId = 5,
  String scope = 'assigned_cases',
}) => {
  'clinic_id': clinicId,
  'scope': scope,
  'total': 1,
  'limit': 20,
  'offset': 0,
  'metrics': {
    'planned': 1,
    'on_hold': 0,
    'cancelled': 0,
    'sealed_documentation': 0,
    'reviewed_pacu_preparations': 0,
    'dual_signed_reports': 0,
  },
  'cases': [_case(9)],
  'documentation_only': true,
  'operative_completion_authorized': false,
  'clinical_execution_authorized': false,
};

SurgeryReadRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard, {
  Future<AuthSessionState> Function()? load,
}) {
  return SurgeryReadRemoteDataSource(
    dashboardSource: DashboardRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadSession: load ?? () async => _ready('doctor'),
      sessionNavigationGuard: guard,
    ),
  );
}

void main() {
  for (final width in specialtyWorkspaceStaged
      ? const [320.0, 390.0, 768.0, 1440.0, 1920.0]
      : const [1440.0]) {
    testWidgets('Surgery worklist fits $width and does not auto-select', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final requests = <String>[];
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        requests.add(req.url.path);
        if (req.url.path == '/api/v1/dashboard/surgery/cases/9') {
          return http.Response(jsonEncode({'success': true, 'data': {
            ..._case(9), 'clinic_id': 5, 'patient_id': 2,
            'admission_id': 3, 'procedure_order_id': 4, 'case_version': 1,
          }}), 200);
        }
        return http.Response(jsonEncode({'success': true, 'data': _worklist()}), 200);
      });
      await tester.pumpWidget(MaterialApp(home: SurgeryWorklistScreen(
        source: _source(client, guard), guard: guard,
      )));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('surgery-case-9')), findsOneWidget);
      expect(requests, ['/api/v1/dashboard/surgery']);
      if (specialtyWorkspaceStaged && width >= 1050) {
        expect(find.byKey(const ValueKey('surgery-no-selection')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('surgery-case-9')));
        await tester.pumpAndSettle();
        expect(requests, ['/api/v1/dashboard/surgery', '/api/v1/dashboard/surgery/cases/9']);
        expect(find.byKey(const ValueKey('surgery-case-confirmed-detail')), findsOneWidget);
        guard.invalidate();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('surgery-case-confirmed-detail')), findsNothing);
        expect(find.byKey(const ValueKey('surgery-case-9')), findsNothing);
      } else {
        expect(find.byKey(const ValueKey('surgery-no-selection')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
      guard.dispose();
      client.close();
    });
  }
  if (!specialtyWorkspaceStaged) return;
  testWidgets('admin and super admin cannot enter surgical worklist reads', (tester) async {
    for (final role in const ['admin', 'super_admin']) {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        throw StateError('Denied role requested records');
      });
      await tester.pumpWidget(MaterialApp(home: SurgeryWorklistScreen(
        source: _source(client, guard, load: () async => _ready(role)), guard: guard,
      )));
      await tester.pumpAndSettle();
      expect(requests, 0);
      expect(find.byKey(const ValueKey('surgery-worklist-denied')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      guard.dispose();
      client.close();
    }
  });
}
