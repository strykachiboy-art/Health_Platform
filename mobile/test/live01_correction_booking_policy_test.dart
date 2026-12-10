import 'package:clinic_system_pro/features/patient_portal/data/live01_booking_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_screen.dart';

class _PortalFixture implements PatientPortalDataSource {
  int writes = 0;
  @override
  Future<PatientPortalView> load() async => PatientPortalView(
    name: 'Synthetic Patient', patientId: 1, userId: 7,
    clinicians: const [{'id': 3, 'name': 'Synthetic Clinician'}],
    appointments: [
      {'id': 1, 'status': 'scheduled', 'scheduled_start': DateTime.now().toUtc().subtract(const Duration(days: 1)).toIso8601String(), 'appointment_type': 'in_person'},
      {'id': 2, 'status': 'scheduled', 'scheduled_start': DateTime.now().toUtc().add(const Duration(days: 2)).toIso8601String(), 'appointment_type': 'in_person'},
    ], prescriptions: const [], invoices: const [],
  );
  @override
  Future<void> book({required int staffId, required DateTime startUtc, required String appointmentType, required String idempotencyKey}) async { writes++; }
  @override
  Future<void> cancel(int appointmentId) async { writes++; }
}


void main() {
  final now = DateTime.utc(2026, 12, 10, 12);
  Map<String, dynamic> row(Object? start, {String status = 'scheduled', Object? id = 1}) =>
      {'id': id, 'status': status, 'scheduled_start': start};
  test('naive server timestamp is UTC, not device local time', () {
    expect(live01PortalUtc('2026-12-10T12:00:00'), now);
  });
  test('explicit offset normalized', () {
    expect(live01PortalUtc('2026-12-10T13:00:00+01:00'), now);
  });
  test('expired request cannot cancel', () {
    expect(live01PatientCanCancel(row('2026-12-09T12:00:00'), now), isFalse);
  });
  test('exact two hour cutoff denies', () {
    expect(live01PatientCanCancel(row('2026-12-10T14:00:00'), now), isFalse);
  });
  test('beyond cutoff permits scheduled request', () {
    expect(live01PatientCanCancel(row('2026-12-10T14:00:01Z'), now), isTrue);
  });
  test('confirmed or completed request cannot cancel', () {
    for (final status in ['confirmed', 'completed', 'cancelled', 'no_show']) {
      expect(live01PatientCanCancel(row('2026-12-11T12:00:00', status: status), now), isFalse);
    }
  });
  test('missing and malformed time or ID fails closed', () {
    expect(live01PatientCanCancel(row(null), now), isFalse);
    expect(live01PatientCanCancel(row('invalid'), now), isFalse);
    expect(live01PatientCanCancel(row('2026-12-11T12:00:00', id: 0), now), isFalse);
  });
  test('booking before 15 minute window explains disabled action', () {
    expect(live01BookingTimeError(now.add(const Duration(minutes: 14)), now), isNotNull);
  });
  test('booking exact 15 minute boundary eligible', () {
    expect(live01BookingTimeError(now.add(const Duration(minutes: 15)), now), isNull);
  });
  test('booking maximum 90 days boundary', () {
    expect(live01BookingTimeError(now.add(const Duration(days: 90)), now), isNull);
    expect(live01BookingTimeError(now.add(const Duration(days: 90, seconds: 1)), now), isNotNull);
  });
  testWidgets('portal shows reason and only eligible cancellation', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final source = _PortalFixture();
    await tester.pumpWidget(MaterialApp(home: PatientPortalScreen(source: source)));
    await tester.pumpAndSettle();
    expect(find.text('Cancel request'), findsOneWidget);
    expect(find.text('Choose an eligible clinician.'), findsOneWidget);
    final button = find.byKey(const ValueKey('s12-book'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(source.writes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
