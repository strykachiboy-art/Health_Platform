import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_clinical_note_screen.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_detail_screen.dart';
import 'package:clinic_system_pro/features/consultations/presentation/consultation_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

AuthSessionState _ready({String role = 'doctor'}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'widget-clinical-token',
    refreshToken: 'refresh-token',
    userId: 42,
    role: role,
    clinicContextId: 3,
  ),
);

Map<String, dynamic> _row({
  String status = 'in_progress',
  String recordStatus = 'draft',
  int version = 1,
  String? notes,
}) => <String, dynamic>{
  'id': 11,
  'clinic_id': 3,
  'patient_id': 7,
  'staff_id': 8,
  'appointment_id': null,
  'icd10_code': null,
  'consultation_type': 'general',
  'status': status,
  'record_status': recordStatus,
  'record_version': version,
  'finalized_by_staff_id': recordStatus == 'draft' ? null : 8,
  'finalized_at': recordStatus == 'draft' ? null : '2026-11-07T08:30:00+00:00',
  'latest_amendment_id': recordStatus == 'amended' ? 200 : null,
  'chief_complaint': 'Fever',
  'symptoms': null,
  'diagnosis': status == 'completed' ? 'Confirmed' : null,
  'treatment_plan': null,
  'notes': notes,
  'voice_note_url': null,
  'transcribed_text': null,
  'template_id': null,
  'started_at': '2026-11-07T08:00:00',
  'ended_at': status == 'in_progress' ? null : '2026-11-07T08:20:00+00:00',
  'created_at': '2026-11-07T08:00:00+00:00',
  'updated_at': '2026-11-07T08:00:00+00:00',
};

http.Response _res(Map<String, dynamic> row) =>
    http.Response(jsonEncode({'success': true, 'data': row}), 200);

ConsultationRemoteDataSource _source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'doctor',
}) => ConsultationRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => _ready(role: role),
  sessionNavigationGuard: guard,
);


void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!consultationWorkspaceUiStaged) {
    testWidgets('disabled gates preserve the existing note editor', (tester) async {
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        return _res(_row());
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      _size(tester, 1280);
      await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
        consultationDataSource: _source(client, guard), patientId: 7,
        consultationId: 11,
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('p23c-note-loaded')), findsOneWidget);
      expect(find.byType(ConsultationWorkspaceFrame), findsNothing);
      expect(find.byKey(const ValueKey('p23c-note-Chief complaint')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    return;
  }

  for (final width in <double>[320, 390, 768, 840, 1199, 1200, 1440, 1920]) {
    testWidgets('encounter note fits width $width and uses server scope', (tester) async {
      _size(tester, width);
      var calls = 0;
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        expect(req.url.path, '/api/v1/consultations/11');
        calls++;
        return _res(_row(notes: 'Synthetic private encounter'));
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
        consultationDataSource: _source(client, guard), patientId: 7,
        consultationId: 11,
      )));
      await tester.pumpAndSettle();
      final frame = find.byType(ConsultationWorkspaceFrame);
      expect(frame, findsOneWidget);
      expect(Theme.of(tester.element(frame)).scaffoldBackgroundColor,
        PremiumWorkspacePalette.canvas);
      expect(find.text('Patient #7'), findsOneWidget);
      expect(find.text('Clinician #8'), findsOneWidget);
      final note = find.byKey(const ValueKey('p23c-note-Notes'));
      await tester.ensureVisible(note);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(note).controller!.text,
        'Synthetic private encounter');
      expect(calls, 1);
      expect(tester.takeException(), isNull);
      guard.markSignedOut();
      await tester.pumpAndSettle();
      expect(frame, findsNothing);
      expect(note, findsNothing);
      expect(find.text('Patient #7'), findsNothing);
    });
  }

  for (final width in <double>[320, 1440]) {
    testWidgets('read record fits width $width without a mutation form', (tester) async {
      _size(tester, width);
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        return _res(_row(notes: 'Read-only observation'));
      });
      addTearDown(client.close);
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      var opens = 0;
      await tester.pumpWidget(MaterialApp(home: ConsultationDetailScreen(
        dataSource: _source(client, guard), patientId: 7, consultationId: 11,
        onClinicalActionsRequested: () => opens++,
      )));
      await tester.pumpAndSettle();
      expect(find.byType(ConsultationWorkspaceFrame), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Read-only observation'), findsOneWidget);
      final action = find.byKey(const ValueKey('p23c-open-clinical-note'));
      await tester.ensureVisible(action);
      await tester.tap(action);
      expect(opens, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('linked workflows invoke supplied navigation only on explicit tap', (tester) async {
    _size(tester, 1440);
    var reads = 0;
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      reads++;
      return _res(_row());
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
      consultationDataSource: _source(client, guard), patientId: 7,
      consultationId: 11,
      onReadRecord: () => opened.add('read'),
      onPatientChart: () => opened.add('patient'),
      onClinicalOrders: () => opened.add('orders'),
      onPatientOrders: () => opened.add('lab'),
      onTemplates: () => opened.add('templates'),
    )));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    for (final pair in <(String, String)>[
      ('Read consultation record', 'read'), ('Patient chart', 'patient'),
      ('Clinical orders', 'orders'), ('Patient laboratory orders', 'lab'),
      ('Consultation templates', 'templates'),
    ]) {
      final target = find.text(pair.$1);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(opened.last, pair.$2);
    }
    expect(opened, ['read', 'patient', 'orders', 'lab', 'templates']);
    expect(reads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nurse cannot edit or open doctor linked workflows', (tester) async {
    _size(tester, 1440);
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      return _res(_row(status: 'completed'));
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
      consultationDataSource: _source(client, guard, role: 'nurse'),
      patientId: 7, consultationId: 11,
      onClinicalOrders: () => fail('Unauthorized navigation'),
      onTemplates: () => fail('Unauthorized navigation'),
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23c-note-save')), findsNothing);
    expect(find.byKey(const ValueKey('p23c-note-finalize')), findsNothing);
    expect(find.text('Clinical orders'), findsNothing);
    expect(find.text('Consultation templates'), findsNothing);
    final field = find.byKey(const ValueKey('p23c-note-Notes'));
    expect(find.byType(ConsultationWorkspaceFrame), findsOneWidget);
    expect(tester.widget<TextField>(field).enabled, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('foreign response cannot render encounter or links', (tester) async {
    _size(tester, 1440);
    final client = MockClient((req) async => _res({
      ..._row(), 'patient_id': 99,
    }));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
      consultationDataSource: _source(client, guard), patientId: 7,
      consultationId: 11,
      onPatientChart: () => fail('Foreign record navigation'),
    )));
    await tester.pumpAndSettle();
    expect(find.byType(ConsultationWorkspaceFrame), findsNothing);
    expect(find.byKey(const ValueKey('p23c-note-unavailable')), findsOneWidget);
    expect(find.text('Patient chart'), findsNothing);
  });

  testWidgets('revocation during read discards late clinical data', (tester) async {
    _size(tester, 1440);
    final pending = Completer<http.Response>();
    final client = MockClient((req) => pending.future);
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: ConsultationClinicalNoteScreen(
      consultationDataSource: _source(client, guard), patientId: 7,
      consultationId: 11,
    )));
    await tester.pump();
    guard.markSignedOut();
    pending.complete(_res(_row(notes: 'Late clinical data')));
    await tester.pumpAndSettle();
    expect(find.byType(ConsultationWorkspaceFrame), findsNothing);
    expect(find.text('Late clinical data'), findsNothing);
    expect(find.byKey(const ValueKey('p23c-note-unavailable')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
