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
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_workspace_policy.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_detail_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_registration_screen.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_profile_edit_screen.dart';

Map<String, dynamic> row({int id = 7, int clinic = 3, bool active = true}) => {
  'id': id,
  'clinic_id': clinic,
  'patient_number': 'PW-$id',
  'first_name': 'Synthetic',
  'last_name': 'Patient',
  'date_of_birth': null,
  'gender': null,
  'blood_type': null,
  'phone': null,
  'email': null,
  'address': null,
  'allergies': null,
  'chronic_conditions': null,
  'emirates_id': null,
  'umrn': null,
  'is_active': active,
  'created_at': '2026-01-01T10:00:00Z',
  'updated_at': '2026-01-01T10:00:00Z',
};
http.Response response(Map<String, dynamic> data) =>
    http.Response(jsonEncode({'success': true, 'data': data}), 200);
SessionNavigationGuard guard() {
  final result = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(result.dispose);
  return result;
}

PatientRemoteDataSource source(
  MockClient client,
  SessionNavigationGuard? g,
  String role,
) => PatientRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadAccessToken: () async => 'pw-token',
  loadSession: g == null
      ? null
      : () async => AuthSessionState.ready(
          AuthTokenResponse(
            accessToken: 'pw-token',
            refreshToken: 'pw-refresh',
            userId: 42,
            role: role,
            clinicContextId: 3,
          ),
        ),
  sessionNavigationGuard: g,
);
void main() {
  test('PW01 policy separates all 15 roles, patient management and clinical actions', () {
    for (final role in [
      'super_admin',
      'admin',
      'doctor',
      'nurse',
      'patient',
      'pharmacist',
      'lab_technician',
      'receptionist',
      'accountant',
      'paramedic',
      'emt',
      'driver',
      'ambulance_dispatcher',
      'ambulance_coordinator',
      'support_staff',
    ]) {
      final p = PatientWorkspacePolicy(role);
      expect(p.canSetStatus, role == 'admin', reason: role);
      expect(p.canEdit, {'admin', 'receptionist'}.contains(role), reason: role);
      expect(
        p.permits(PatientWorkspacePolicy.prescriptions),
        {'doctor', 'pharmacist'}.contains(role),
      );
      expect(
        p.permits(PatientWorkspacePolicy.timeline),
        {'doctor', 'nurse'}.contains(role),
      );
      expect(
        p.canWrite(
          PatientWorkspacePolicy.actions,
          active: false,
          emergency: false,
        ),
        isFalse,
      );
      expect(
        p.canWrite(
          PatientWorkspacePolicy.actions,
          active: true,
          emergency: true,
        ),
        isFalse,
      );
    }
    expect(const PatientWorkspacePolicy(null).canEdit, isFalse);
    expect(const PatientWorkspacePolicy('unknown').canSetStatus, isFalse);
  });
  test('PW02 denied role, missing scope and foreign expected clinic send no mutation', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return response(row());
    });
    addTearDown(client.close);
    final g = guard();
    final denied = throwsA(isA<PatientReadSessionMismatchException>());
    await expectLater(
      source(
        client,
        g,
        'receptionist',
      ).setPatientStatus(patientId: 7, isActive: false),
      denied,
    );
    await expectLater(
      source(client, g, 'doctor').createPatient(firstName: 'A', lastName: 'B'),
      denied,
    );
    await expectLater(
      source(
        client,
        g,
        'doctor',
      ).updatePatient(patientId: 7, updates: {'first_name': 'A'}),
      denied,
    );
    await expectLater(
      source(
        client,
        null,
        'admin',
      ).setPatientStatus(patientId: 7, isActive: false),
      denied,
    );
    await expectLater(
      source(
        client,
        g,
        'admin',
      ).setPatientStatus(patientId: 7, isActive: false, expectedClinicId: 9),
      denied,
    );
    expect(calls, 0);
  });
  test(
    'PW03 authorized status sends only audited clinical record change',
    () async {
      final client = MockClient((request) async {
        expect(request.method, 'PATCH');
        expect(request.url.path, '/api/v1/patients/7/status');
        expect(request.headers['authorization'], 'Bearer pw-token');
        expect(jsonDecode(request.body), {
          'is_active': false,
          'reason': 'Administrative review',
        });
        return response(row(active: false));
      });
      addTearDown(client.close);
      final result = await source(client, guard(), 'admin').setPatientStatus(
        patientId: 7,
        isActive: false,
        reason: 'Administrative review',
        expectedClinicId: 3,
      );
      expect(result.isActive, isFalse);
    },
  );
  test(
    'PW04 mismatched patient, clinic and status receipts rejected',
    () async {
      final g = guard();
      for (final data in [
        row(id: 8, active: false),
        row(clinic: 9, active: false),
        row(active: true),
      ]) {
        final client = MockClient((_) async => response(data));
        addTearDown(client.close);
        await expectLater(
          source(
            client,
            g,
            'admin',
          ).setPatientStatus(patientId: 7, isActive: false),
          throwsA(isA<PatientReadScopeViolationException>()),
        );
      }
    },
  );
  test('PW05 invalidated session rejects late status receipt', () async {
    final g = guard();
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    final client = MockClient((_) {
      started.complete();
      return pending.future;
    });
    addTearDown(client.close);
    final result = source(
      client,
      g,
      'admin',
    ).setPatientStatus(patientId: 7, isActive: false);
    final expectation = expectLater(
      result,
      throwsA(isA<PatientReadSessionMismatchException>()),
    );
    await started.future;
    g.invalidate();
    pending.complete(response(row(active: false)));
    await expectation;
  });
  for (final role in ['admin', 'receptionist', 'doctor', 'nurse']) {
    testWidgets('PW06 workspace mutation controls for $role', (tester) async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        return response(row());
      });
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: PatientDetailScreen(
            dataSource: source(client, guard(), role),
            patientId: 7,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('patient-detail-name')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('patient-status-action-button')),
        role == 'admin' ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('patient-detail-edit-button')),
        {'admin', 'receptionist'}.contains(role)
            ? findsOneWidget
            : findsNothing,
      );
    });
  }
  testWidgets(
    'PW07 historical chart preserves identity and does not mount clinical mutation shortcut',
    (tester) async {
      final client = MockClient((_) async => response(row(active: false)));
      addTearDown(client.close);
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PatientDetailScreen(
            dataSource: source(client, guard(), 'doctor'),
            patientId: 7,
            onClinicalActionsRequested: () => calls++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('patient-historical-banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('p23h-clinical-actions-7')),
        findsNothing,
      );
      expect(calls, 0);
    },
  );
  testWidgets('PW08 direct registration and editor deny unauthorized doctor', (
    tester,
  ) async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return response(row());
    });
    addTearDown(client.close);
    final s = source(client, guard(), 'doctor');
    await tester.pumpWidget(
      MaterialApp(home: PatientRegistrationScreen(dataSource: s)),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('patient-registration-submit-button')),
      findsNothing,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PatientProfileEditScreen(
          dataSource: s,
          patient: Patient.fromJson(row()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('patient-profile-edit-save')),
      findsNothing,
    );
    expect(calls, 0);
  });
  testWidgets(
    'PW09 doctor opens role-scoped section without losing patient identity',
    (tester) async {
      final client = MockClient((_) async => response(row()));
      addTearDown(client.close);
      var calls = 0;
      final g = guard();
      await tester.pumpWidget(
        MaterialApp(
          home: PatientDetailScreen(
            dataSource: source(client, g, 'doctor'),
            patientId: 7,
            onLabOrdersRequested: () => calls++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('p23h-patient-lab-orders-7')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('clinical-workspace-sections')),
      );
      await tester.pumpAndSettle();
      final item = find.descendant(
        of: find.byWidgetPredicate((w) => w is PopupMenuItem),
        matching: find.text('Orders and clinical actions'),
      );
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('patient-detail-name')), findsOneWidget);
      final link = find.byKey(const ValueKey('p23h-patient-lab-orders-7'));
      await tester.ensureVisible(link);
      await tester.tap(link);
      expect(calls, 1);
      g.invalidate();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('patient-detail-name')), findsNothing);
    },
  );
  testWidgets('PW10 directory does not offer patient registration to nurses', (
    tester,
  ) async {
    final client = MockClient(
      (_) async => response({
        'items': [row()],
        'total': 1,
        'page': 1,
        'per_page': 25,
      }),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        home: PatientDirectoryScreen(
          dataSource: source(client, guard(), 'nurse'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('patient-row-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('patient-register-button')), findsNothing);
  });
}
