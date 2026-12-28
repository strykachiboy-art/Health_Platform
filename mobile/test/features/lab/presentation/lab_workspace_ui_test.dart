import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_result_finalization_screen.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/presentation/lab_patient_orders_screen.dart';
import 'package:clinic_system_pro/features/p23h_navigation/p23h_clinical_action_hub.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _stamp = '2026-12-19T10:00:00Z';

Map<String, dynamic> _row({
  int id = 12,
  bool completeValues = false,
  bool verified = false,
  String status = 'in_progress',
}) {
  final collected = status != 'ordered';
  final processed = status == 'in_progress' || status == 'completed';
  return {
    'id': id, 'clinic_id': 3, 'patient_id': 7,
    'consultation_id': null, 'ordered_by_id': 18,
    'status': status, 'created_at': _stamp,
    'collected_by_id': collected ? 42 : null,
    'sample_collected_at': collected ? _stamp : null,
    'processed_by_id': processed ? 42 : null,
    'processed_at': processed ? _stamp : null,
    'verified_by_id': verified ? 42 : null,
    'verified_at': verified ? _stamp : null,
    'completed_at': status == 'completed' ? _stamp : null,
    'items': [
      for (var i = 1; i <= 2; i++)
        {
          'id': id * 100 + i, 'order_id': id, 'test_id': i,
          'test': {
            'id': i, 'clinic_id': 3,
            'name': i == 1 ? 'Synthetic assay A' : 'Synthetic assay B',
            'sample_type': 'blood', 'is_active': true,
          },
          'result_value': completeValues && processed ? '17.3' : null,
          'resulted_at': completeValues && processed ? _stamp : null,
          'flag': completeValues && processed ? 'normal' : null,
          'result_notes': null,
        },
    ],
  };
}

Map<String, dynamic> _adminRow() => {
  'id': 12, 'clinic_id': 3, 'patient_id': 7,
  'status': 'completed', 'ordered_by_id': 18,
  'collected_by_id': 42, 'processed_by_id': 42, 'verified_by_id': 42,
  'created_at': _stamp, 'sample_collected_at': _stamp,
  'processed_at': _stamp, 'verified_at': _stamp, 'completed_at': _stamp,
  'updated_at': _stamp, 'administrative_only': true,
};

http.Response _ok(Map<String, dynamic> data) =>
    http.Response(jsonEncode({'success': true, 'data': data}), 200);

class _Harness {
  _Harness({this.role = 'lab_technician', this.detail,
    Map<String, dynamic>? row, this.action, this.many = false}) {
    current = row ?? _row();
    client = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      expect(request.method, 'GET');
      if (request.url.path.endsWith('/12')) {
        return detail == null ? _ok(current) : await detail!(calls.length);
      }
      expect(request.url.path, '/api/v1/lab/orders');
      return _ok({
        'items': many ? [for (var id = 12; id <= 18; id++) _row(id: id)] : [current],
        'total': many ? 7 : 1, 'page': 1, 'per_page': 20,
        if (role == 'admin') 'administrative_only': true,
      });
    });
    source = LabOrderReadRemoteDataSource(
      apiClient: ApiClient(config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
        client: client),
      loadSession: () async => AuthSessionState.ready(AuthTokenResponse(
        accessToken: 'synthetic-lab-token', refreshToken: 'synthetic-refresh',
        userId: 42, clinicContextId: 3, role: role)),
      sessionNavigationGuard: guard,
    );
    addTearDown(client.close);
    addTearDown(guard.dispose);
  }

  final String role;
  final bool many;
  final Future<http.Response> Function(int)? detail;
  final Future<void> Function(P23HClinicalActionIntent)? action;
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final calls = <String>[];
  late Map<String, dynamic> current;
  late final MockClient client;
  late final LabOrderReadRemoteDataSource source;

  Widget get host => MaterialApp(home: LabPatientOrdersScreen(
    patientId: 7, dataSource: source,
    onClinicalAction: action ?? (_) async {},
  ));
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, String key) async {
  final target = _key(key);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, String action) {
  final button = tester.widget<ButtonStyleButton>(_key('lab-workspace-$action'));
  return button.onPressed != null;
}

void main() {
  if (!laboratoryWorkspaceUiStaged) {
    testWidgets('flag or profile off keeps the legacy laboratory screen', (tester) async {
      final h = _Harness(role: 'doctor');
      await tester.pumpWidget(h.host);
      await tester.pumpAndSettle();
      expect(find.text('Patient laboratory orders'), findsOneWidget);
      expect(_key('lab-workspace-scroll'), findsNothing);
      expect(h.calls.length, 1);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('workstation fits $width with exact explicit selection', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = _Harness();
      await tester.pumpWidget(h.host);
      await tester.pumpAndSettle();
      expect(_key('lab-detail-12'), findsNothing);
      expect(h.calls.length, 1);
      await _tap(tester, 'lab-view-detail-12');
      expect(_key('lab-detail-12'), findsOneWidget);
      expect(find.text('Item #1201 selected'), findsNothing);
      expect(_enabled(tester, 'enterResult'), isFalse);
      expect(_enabled(tester, 'verifyResults'), isFalse);
      expect(_enabled(tester, 'completeLabOrder'), isFalse);
      await _tap(tester, 'lab-workspace-item-1202');
      expect(_enabled(tester, 'enterResult'), isTrue);
      expect(tester.takeException(), isNull);
      expect(h.calls.length, 3);
    });
  }

  if (finalWorkspacePolishStaged) {
    testWidgets('loaded lab pages clear exact selected order without a server read', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = _Harness(many: true);
      await tester.pumpWidget(h.host);
      await tester.pumpAndSettle();
      await _tap(tester, 'lab-view-detail-12');
      expect(_key('lab-detail-12'), findsOneWidget);
      final reads = h.calls.length;
      await _tap(tester, 'ui28-lab-page-next');
      expect(_key('lab-detail-12'), findsNothing);
      expect(_key('lab-view-detail-18'), findsOneWidget);
      expect(_key('lab-view-detail-12'), findsNothing);
      expect(h.calls.length, reads);
      await _tap(tester, 'ui28-lab-page-previous');
      expect(_key('lab-view-detail-12'), findsOneWidget);
      expect(_key('lab-detail-12'), findsNothing);
      expect(h.calls.length, reads);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('result action uses the exact chosen item and rechecks on return', (tester) async {
    final intents = <P23HClinicalActionIntent>[];
    final h = _Harness(action: (intent) async { intents.add(intent); });
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await _tap(tester, 'lab-view-detail-12');
    await _tap(tester, 'lab-workspace-item-1202');
    await _tap(tester, 'lab-workspace-enterResult');
    expect(intents.single.kind, P23HClinicalActionKind.enterResult);
    expect(intents.single.patientId, 7);
    expect(intents.single.orderId, 12);
    expect(intents.single.orderItemId, 1202);
    expect(h.calls.length, 5);
    expect(_enabled(tester, 'enterResult'), isFalse);
  });

  testWidgets('existing guarded route receives the exact order and item', (tester) async {
    final h = _Harness();
    final router = createAppRouter(
      healthDataSource: BackendHealthRemoteDataSource(apiClient: h.source.apiClient),
      loginScreen: const Scaffold(body: Text('Sign in')),
      sessionNavigationGuard: h.guard,
      patientPrescriptionDataSource: PatientPrescriptionRemoteDataSource(
        apiClient: h.source.apiClient,
        loadSession: h.source.loadSession,
        sessionNavigationGuard: h.guard),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.go('/patients/7/lab-orders');
    await tester.pumpAndSettle();
    await _tap(tester, 'lab-view-detail-12');
    await _tap(tester, 'lab-workspace-item-1202');
    await _tap(tester, 'lab-workspace-enterResult');
    final action = tester.widget<LabResultFinalizationScreen>(
      find.byType(LabResultFinalizationScreen));
    expect(action.patientId, 7);
    expect(action.orderId, 12);
    expect(action.orderItemId, 1202);
    expect(h.calls.length, 3);
    router.pop();
    await tester.pumpAndSettle();
    expect(_key('lab-detail-12'), findsOneWidget);
    expect(h.calls.length, 5);
  });

  testWidgets('verification and completion follow actual server milestones', (tester) async {
    final h = _Harness(row: _row(completeValues: true));
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await _tap(tester, 'lab-view-detail-12');
    expect(_enabled(tester, 'verifyResults'), isTrue);
    expect(_enabled(tester, 'completeLabOrder'), isFalse);
    h.current = _row(completeValues: true, verified: true);
    await _tap(tester, 'lab-workspace-recheck');
    expect(_enabled(tester, 'verifyResults'), isFalse);
    expect(_enabled(tester, 'completeLabOrder'), isTrue);
    await _tap(tester, 'lab-workspace-item-1201');
    expect(_enabled(tester, 'enterResult'), isFalse);
  });

  testWidgets('specimen policy selects the correct collection boundary', (tester) async {
    final h = _Harness(row: _row(status: 'ordered'));
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await _tap(tester, 'lab-view-detail-12');
    if (roleGapLabStaged) {
      expect(_key('lab-open-specimen-workspace'), findsOneWidget);
      expect(_key('lab-workspace-collectSample'), findsNothing);
    } else {
      expect(_enabled(tester, 'collectSample'), isTrue);
      expect(_key('lab-open-specimen-workspace'), findsNothing);
    }
    expect(_enabled(tester, 'enterResult'), isFalse);
  });

  testWidgets('administrative scope never shows test values or clinical actions', (tester) async {
    final h = _Harness(role: 'admin', row: _adminRow());
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await _tap(tester, 'lab-view-detail-12');
    expect(find.textContaining('Administrative status only'), findsOneWidget);
    expect(_key('lab-workspace-enterResult'), findsNothing);
    expect(find.text('Test items'), findsNothing);
    expect(h.calls.length, 2);
  });

  testWidgets('unauthorized role makes no laboratory request', (tester) async {
    final h = _Harness(role: 'pharmacist');
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    expect(h.calls, isEmpty);
    expect(_key('lab-read-error'), findsOneWidget);
    expect(_key('lab-workspace-enterResult'), findsNothing);
  });

  testWidgets('revocation during detailed evidence cannot restore clinical content', (tester) async {
    final pending = Completer<http.Response>();
    final entered = Completer<void>();
    final h = _Harness(detail: (calls) async {
      if (calls == 3) {
        entered.complete();
        return pending.future;
      }
      return _ok(_row());
    });
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('lab-view-detail-12'));
    await tester.pumpAndSettle();
    await tester.tap(_key('lab-view-detail-12'));
    await tester.pump();
    await entered.future;
    h.guard.invalidate();
    await tester.pump();
    pending.complete(_ok(_row(completeValues: true)));
    await tester.pumpAndSettle();
    expect(_key('lab-detail-12'), findsNothing);
    expect(_key('lab-workspace-enterResult'), findsNothing);
    expect(find.textContaining('Synthetic assay'), findsNothing);
  });

  testWidgets('search filters the loaded page without additional requests', (tester) async {
    final h = _Harness();
    await tester.pumpWidget(h.host);
    await tester.pumpAndSettle();
    await tester.enterText(_key('lab-workspace-search'), 'not a matching order');
    await tester.pumpAndSettle();
    expect(_key('lab-order-12'), findsNothing);
    expect(h.calls.length, 1);
    await tester.enterText(_key('lab-workspace-search'), '12');
    await tester.pumpAndSettle();
    expect(_key('lab-order-12'), findsOneWidget);
    expect(h.calls.length, 1);
  });
}
