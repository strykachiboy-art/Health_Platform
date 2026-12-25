import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/nursing/data/nursing_handoff_care_team_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/data/nursing_note_workflow_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/data/ward_admission_workflow_remote_data_source.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_care_workspace_layout.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_handoffs_care_team_screen.dart';
import 'package:clinic_system_pro/features/nursing/presentation/nursing_notes_screen.dart';
import 'package:clinic_system_pro/features/nursing/presentation/ward_admissions_transfers_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'nursing_care_plans_tasks_screen_test.dart' as care;
import 'nursing_workspace_ui_test.dart' as ward;

Map<String, dynamic> _noteNote({
  String status = 'draft',
  String record = 'draft',
}) => {
  'id': 20,
  'clinic_id': 3,
  'patient_id': 7,
  'admission_id': 11,
  'author_staff_id': 8,
  'note_type': 'progress',
  'status': status,
  'record_status': record,
  'record_version': 1,
  'version': 1,
  'note_text': 'Documented patient progress',
  'observed_at': '2026-11-08T10:00:00+00:00',
  'signed_at': status == 'signed' ? '2026-11-08T10:30:00+00:00' : null,
};

http.Response _noteGet(http.Request request, {bool existing = true}) {
  if (request.url.path.endsWith('/current-admission')) {
    return http.Response(
      jsonEncode({
        'id': 11,
        'patient_id': 7,
        'bed_id': 9,
        'admitted_by_id': 8,
        'status': 'admitted',
      }),
      200,
    );
  }
  if (request.url.path.endsWith('/admissions/11/notes')) {
    return http.Response(
      jsonEncode({
        'items': existing ? [_noteNote(status: 'draft', record: 'draft')] : <Object>[],
        'total': existing ? 1 : 0,
      }),
      200,
    );
  }
  return http.Response('{}', 404);
}

Widget _noteApp(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'nurse',
  bool pushRoute = false,
}) {
  final source = NursingNoteWorkflowRemoteDataSource(
    apiClient: ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    ),
    loadSession: () async => AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'widget-note-token',
        refreshToken: 'refresh',
        userId: 42,
        role: role,
        clinicContextId: 3,
      ),
    ),
    sessionNavigationGuard: guard,
  );
  if (!pushRoute) {
    return MaterialApp(home: NursingNotesScreen(dataSource: source));
  }
  return MaterialApp(home: Builder(builder: (context) {
    return Scaffold(body: TextButton(
      key: const ValueKey('closure-note-open'),
      onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (_) => NursingNotesScreen(dataSource: source),
      )),
      child: const Text('Open nursing notes'),
    ));
  }));
}


Map<String, dynamic> _handoffAssignment() => {
  'assignment_id': 1,
  'assignment_kind': 'primary_nurse',
  'staff_id': 9,
  'staff_user_id': 48,
  'staff_display_name': 'Current primary nurse',
  'staff_active': true,
  'assigned_at': '2026-11-08T08:00:00Z',
  'ended_at': null,
};

Map<String, dynamic> _handoffHandoff({String status = 'draft'}) => {
  'id': 20,
  'clinic_id': 3,
  'patient_id': 7,
  'admission_id': 11,
  'outgoing_staff_id': 9,
  'incoming_staff_id': 10,
  'status': status,
  'version': 1,
  'shift_start_at': '2026-11-08T08:00:00Z',
  'shift_end_at': '2026-11-08T16:00:00Z',
  'situation': 'Patient status stable',
  'background': 'Admitted yesterday',
  'assessment': 'Monitoring required',
  'recommendation': 'Continue observations',
  'safety_concerns': 'Check allergies',
  'pending_actions': 'Await blood results',
};

http.Response _handoffGet(
  http.Request request, {
  bool includeHandoff = true,
  String handoffStatus = 'draft',
}) {
  final path = request.url.path;
  if (path.endsWith('/current-admission')) {
    return http.Response(
      jsonEncode({
        'id': 11,
        'patient_id': 7,
        'bed_id': 9,
        'admitted_by_id': 8,
        'status': 'admitted',
      }),
      200,
    );
  }
  if (path.endsWith('/care-team/assignment-history')) {
    return http.Response(
      jsonEncode({
        'items': [_handoffAssignment()],
        'total': 1,
      }),
      200,
    );
  }
  if (path.endsWith('/care-team')) {
    return http.Response(
      jsonEncode({
        'clinic_id': 3,
        'patient_id': 7,
        'admission_id': 11,
        'admission_status': 'admitted',
        'admission_active': true,
        'authoritative_assignment_available': true,
        'responsibility': {
          'primary_doctor_staff_id': null,
          'primary_nurse_staff_id': 9,
          'primary_doctor': null,
          'primary_nurse': _handoffAssignment(),
          'primary_doctor_confirmed': false,
          'primary_nurse_confirmed': true,
          'confirmed': false,
        },
      }),
      200,
    );
  }
  if (path.endsWith('/admissions/11/administrative-summary')) {
    return http.Response(jsonEncode({'clinic_id': 3, 'patient_id': 7, 'admission_id': 11, 'admission_status': 'admitted',
      'notes_by_status': {'draft': 1, 'signed': 0},
      'handoffs_by_status': {'draft': 1, 'ready': 0, 'acknowledged': 0, 'cancelled': 0},
      'care_plans_by_status': {'active': 1, 'on_hold': 0, 'completed': 0, 'cancelled': 0},
      'tasks_by_status': {'pending': 1, 'in_progress': 0, 'completed': 0, 'cancelled': 0}, 'overdue_open_tasks': 0}), 200);
  }
  if (path.endsWith('/admissions/11/handoffs')) {
    final items = includeHandoff
        ? [_handoffHandoff(status: handoffStatus)]
        : <Object>[];
    return http.Response(
      jsonEncode({'items': items, 'total': items.length}),
      200,
    );
  }
  if (path.endsWith('/handoffs/20/summary')) {
    return http.Response(
      jsonEncode({
        'handoff': _handoffHandoff(status: handoffStatus),
        'critical_alerts': <Object>[],
        'pending_lab_orders': <Object>[],
        'due_medication_administrations': <Object>[],
        'tasks': <Object>[],
      }),
      200,
    );
  }
  throw StateError('Unexpected GET: $path');
}

Widget _handoffApp(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'nurse',
}) {
  final source = NursingHandoffCareTeamRemoteDataSource(
    apiClient: ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    ),
    loadSession: () async => AuthSessionState.ready(
      AuthTokenResponse(
        accessToken: 'handoff-widget-token',
        refreshToken: 'refresh',
        userId: 42,
        role: role,
        clinicContextId: 3,
      ),
    ),
    sessionNavigationGuard: guard,
  );
  return MaterialApp(home: NursingHandoffsCareTeamScreen(dataSource: source));
}


AuthSessionState _admissionReady([String role = 'nurse']) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'token',
    refreshToken: 'refresh',
    userId: 41,
    role: role,
    clinicContextId: 3,
  ),
);

Widget _admissionApp(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'nurse',
}) => MaterialApp(
  home: WardAdmissionsTransfersScreen(
    dataSource: WardAdmissionWorkflowRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadSession: () async => _admissionReady(role),
      sessionNavigationGuard: guard,
    ),
  ),
);


Finder byKey(String name) => find.byKey(ValueKey(name));

Future<void> inspect(WidgetTester tester, String patient, String button) async {
  await tester.enterText(byKey(patient), '7');
  await tester.ensureVisible(byKey(button));
  await tester.tap(byKey(button));
  await tester.pumpAndSettle();
}

void main() {
  if (!nursingCareWorkspaceUiStaged) {
    testWidgets('UI17 gates preserve original care screen without IO', (tester) async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response('{}', 404);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(care.app(client, guard));
      expect(byKey('ui17-care'), findsNothing);
      expect(byKey('p23e-d-screen'), findsOneWidget);
      expect(calls, 0);
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('UI17 care fits $width and never auto selects an action', (tester) async {
      ward.viewport(tester, width, 1000);
      var writes = 0;
      final client = MockClient((req) async {
        if (req.method != 'GET') {
          writes++;
        }
        return care.getData(req);
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(care.app(client, guard));
      await inspect(tester, 'p23e-d-patient', 'p23e-d-review');
      expect(byKey('ui17-care'), findsOneWidget);
      expect(byKey('p23e-d-plan-20-hold'), findsNothing);
      expect(writes, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('loaded care plan pagination remains local and selection explicit', (tester) async {
    ward.viewport(tester, 1440, 2600);
    var calls = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      calls++;
      if (req.url.path.endsWith('/admissions/11/care-plans')) {
        return http.Response(jsonEncode({'items': [
          for (var i = 0; i < 6; i++)
            {...care.plan(), 'id': 20 + i, 'title': 'Plan fixture ${20 + i}'},
        ], 'total': 6}), 200);
      }
      return care.getData(req);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(care.app(client, guard));
    await inspect(tester, 'p23e-d-patient', 'p23e-d-review');
    final readCount = calls;
    expect(byKey('p23e-d-plan-20'), findsOneWidget);
    expect(byKey('p23e-d-plan-25'), findsNothing);
    await tester.tap(find.byTooltip('Next care plans page'));
    await tester.pumpAndSettle();
    expect(byKey('p23e-d-plan-25'), findsOneWidget);
    expect(byKey('p23e-d-plan-25-hold'), findsNothing);
    await tester.tap(byKey('p23e-d-plan-25'));
    await tester.pumpAndSettle();
    expect(byKey('p23e-d-plan-25-hold'), findsOneWidget);
    expect(byKey('p23e-d-plan-20-hold'), findsNothing);
    expect(calls, readCount);
    guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(byKey('p23e-d-plan-25-hold'), findsNothing);
    expect(byKey('p23e-d-unavailable'), findsOneWidget);
  });

  testWidgets('doctor selected plan is read only', (tester) async {
    ward.viewport(tester, 1440, 2400);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return care.getData(req);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(care.app(client, guard, role: 'doctor'));
    await inspect(tester, 'p23e-d-patient', 'p23e-d-review');
    await tester.tap(byKey('p23e-d-plan-20'));
    await tester.pumpAndSettle();
    expect(tester.widget<OutlinedButton>(byKey('p23e-d-plan-20-hold')).onPressed, isNull);
    expect(tester.widget<FilledButton>(byKey('p23e-d-create-plan')).onPressed, isNull);
  });

  testWidgets('note detail requires explicit selection and clears on logout', (tester) async {
    ward.viewport(tester, 1440, 2400);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return _noteGet(req, existing: true);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_noteApp(client, guard, role: 'nurse', pushRoute: false));
    await inspect(tester, 'p23e-e-patient', 'p23e-e-review');
    expect(byKey('ui17-notes'), findsOneWidget);
    expect(byKey('p23e-e-detail-20'), findsNothing);
    await tester.tap(byKey('p23e-e-note-20'));
    await tester.pumpAndSettle();
    expect(byKey('p23e-e-detail-20'), findsOneWidget);
    guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(byKey('p23e-e-detail-20'), findsNothing);
  });

  testWidgets('nurse care team and selected handoff retain read boundary', (tester) async {
    ward.viewport(tester, 1440, 2800);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return _handoffGet(req, includeHandoff: true, handoffStatus: 'draft');
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_handoffApp(client, guard, role: 'nurse'));
    await inspect(tester, 'p23e-f-patient', 'p23e-f-load');
    expect(byKey('ui17-handoffs'), findsOneWidget);
    expect(find.textContaining('Current primary nurse'), findsWidgets);
    expect(byKey('p23e-f-assign'), findsNothing);
    expect(byKey('p23e-f-summary'), findsNothing);
    await tester.tap(byKey('p23e-f-handoff-20'));
    await tester.pumpAndSettle();
    expect(byKey('p23e-f-summary'), findsOneWidget);
    guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(byKey('p23e-f-handoff-20'), findsNothing);
  });

  testWidgets('admissions requires live review before action', (tester) async {
    ward.viewport(tester, 390, 1000);
    var calls = 0;
    final client = MockClient((req) async {
      calls++;
      return http.Response('{}', 404);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(_admissionApp(client, guard, role: 'nurse'));
    expect(byKey('ui17-admissions'), findsOneWidget);
    expect(byKey('p23e-c-review'), findsOneWidget);
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin ward directory keeps legacy ownership and reads only', (tester) async {
    ward.viewport(tester, 1440, 1800);
    final fixture = ward.Fixture(role: 'admin');
    addTearDown(fixture.dispose);
    await tester.pumpWidget(fixture.app());
    await tester.pumpAndSettle();
    expect(byKey('ui17-ward-operations'), findsOneWidget);
    expect(byKey('p23e-b-ward-3'), findsOneWidget);
    expect(fixture.writes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nurse retains the promoted UI05 bed board', (tester) async {
    ward.viewport(tester, 1440);
    final fixture = ward.Fixture();
    addTearDown(fixture.dispose);
    await tester.pumpWidget(fixture.app());
    await tester.pumpAndSettle();
    expect(byKey('ui17-ward-operations'), findsNothing);
    expect(byKey('ui05-workspace-title'), findsOneWidget);
    expect(fixture.writes, 0);
    expect(tester.takeException(), isNull);
  });
}
