import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/consultation_sync.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/blood_bank/presentation/patient_released_transfusion_entry.dart';
import 'features/blood_bank/blood_bank_source_test.dart' as bb;

Map<String, dynamic> history({bool empty = false, String status = 'completed'}) => {
  'success': true, 'data': {'items': empty ? [] : [{
    'id': 1, 'admission_id': 2, 'order_id': 3, 'started_at': '2026-12-14T08:00:00Z',
    'ended_at': '2026-12-14T09:00:00Z', 'status': status, 'reaction_reported': false,
  }]},
};

void main() {
  test('DEF-F3 opaque revision is strict', () {
    expect(consultationSyncRevision('a' * 64), 'a' * 64);
    for (final bad in [null, 1, 'A' * 64, 'x' * 64, 'a' * 63]) {
      expect(() => consultationSyncRevision(bad), throwsFormatException);
    }
  });
  test('DEF-F3 server instant is UTC and invalid clock denied', () {
    final now = consultationServerInstant(1797264000)!;
    expect(now.isUtc, isTrue);
    expect(now.millisecondsSinceEpoch, 1797264000000);
    expect(consultationServerInstant(-1), isNull);
    expect(consultationServerInstant('1797264000'), isNull);
    validateConsultationClock({'server_now': 1797264000, 'clinic_timezone': 'Africa/Lagos'});
    expect(() => validateConsultationClock({'server_now': 1797264000}), throwsFormatException);
    expect(() => validateConsultationClock({'server_now': 1797264000, 'clinic_timezone': 'invalid zone'}), throwsFormatException);
  });
  test('DEF-F3 staff communication destinations independent and scoped', () {
    expect(chatFStaged, isTrue);
    for (final role in ['admin', 'doctor', 'nurse']) {
      final ids = homeDestinationsFor(role: role, clinicContextId: 3).map((d) => d.id).toSet();
      expect(ids, containsAll(['chat', 'communication_calls', 'communication_invitations', 'communication_consultations']));
      expect(homeDestinationsFor(role: role, clinicContextId: null).any((d) => d.id.startsWith('communication_')), isFalse);
    }
    for (final role in ['patient', 'receptionist', 'super_admin']) {
      expect(homeDestinationsFor(role: role, clinicContextId: 3).any((d) => d.id.startsWith('communication_')), isFalse);
    }
  });
  test('DEF-F3 My care is single entry without diagnostic or unconditional transfusion', () {
    final paths = homeDestinationsFor(role: 'patient', clinicContextId: 3).map((d) => d.id).toSet();
    expect(paths, contains('patient_portal'));
    expect(paths.intersection({'health', 'patient_appointments', 'patient_prescriptions', 'patient_billing', 'patient_messages', 'my_transfusions'}), isEmpty);
  });
  for (final empty in [false, true]) {
    test('DEF-F3 released history ${empty ? 'empty' : 'nonempty'} uses patient-only GET', () async {
      final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
      var reads = 0;
      final client = MockClient((request) async {
        reads++; expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/blood-bank/my/transfusions');
        return bb.response(history(empty: empty));
      }); addTearDown(client.close);
      expect(await bb.source(client, guard, () async => bb.ready(role: 'patient')).hasReleasedPatientHistory(), !empty);
      expect(reads, 1);
    });
  }
  test('DEF-F3 staff cannot request patient-history eligibility', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final client = MockClient((_) async => throw StateError('unexpected request')); addTearDown(client.close);
    await expectLater(bb.source(client, guard, () async => bb.ready()).hasReleasedPatientHistory(), throwsException);
  });
  test('DEF-F3 ongoing transfusion cannot grant a patient entry', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final client = MockClient((_) async => bb.response(history(status: 'in_progress'))); addTearDown(client.close);
    await expectLater(bb.source(client, guard, () async => bb.ready(role: 'patient')).hasReleasedPatientHistory(), throwsFormatException);
  });
  testWidgets('DEF-F3 verified released link disappears on guard invalidation', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final client = MockClient((_) async => bb.response(history())); addTearDown(client.close);
    var opened = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PatientReleasedTransfusionEntry(
      source: bb.source(client, guard, () async => bb.ready(role: 'patient')),
      onOpen: () async { opened++; },
    ))));
    await tester.pumpAndSettle();
    final link = find.byKey(const ValueKey('my-released-transfusions'));
    expect(link, findsOneWidget); await tester.tap(link); expect(opened, 1);
    guard.markSignedOut(); await tester.pump(); expect(link, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('DEF-F3 late eligibility response after signout discarded', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable(); addTearDown(guard.dispose);
    final response = Completer<void>();
    final client = MockClient((_) async { await response.future; return bb.response(history()); }); addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PatientReleasedTransfusionEntry(
      source: bb.source(client, guard, () async => bb.ready(role: 'patient')), onOpen: () async {},
    )))); await tester.pump();
    guard.markSignedOut(); response.complete(); await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('my-released-transfusions')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
