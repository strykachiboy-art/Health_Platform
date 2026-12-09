import 'package:clinic_system_pro/features/chat/data/patient_waiting_state.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> waitingRow({String waiting = 'awaiting_host', String role = 'patient', String status = 'consented', String? mine}) => {
  'id': 42, 'version': 2, 'appointment_id': 77,
  'scheduled_start': 1796800000, 'scheduled_end': 1796803600,
  'my_role': role, 'my_status': mine ?? (role == 'patient' ? status : 'accepted'),
  'status': status, 'media_kind': 'video', 'waiting_room_state': waiting,
  'media_available': false, 'media_connected': false, 'automatic_recording': false,
};

void main() {
  final cases = <(Map<String, dynamic>, PatientWaitingState)>[
    (waitingRow(waiting: 'consent_required', status: 'invited'), PatientWaitingState.consentRequired),
    (waitingRow(waiting: 'invitation_required', role: 'clinician', mine: 'invited'), PatientWaitingState.invitationRequired),
    (waitingRow(waiting: 'scheduled'), PatientWaitingState.scheduled),
    (waitingRow(waiting: 'clinician_decisions_pending'), PatientWaitingState.clinicianDecisionsPending),
    (waitingRow(), PatientWaitingState.awaitingHost),
    (waitingRow(waiting: 'admission_eligible', status: 'open'), PatientWaitingState.admissionEligible),
    (waitingRow(waiting: 'closed', status: 'withdrawn'), PatientWaitingState.closed),
  ];
  for (final (row, expected) in cases) {
    test('B2 wire state ${expected.name}', () {
      final result = PatientWaitingState.fromWire(row);
      expect(result, expected);
      expect(result.canRequestAdmission, expected == PatientWaitingState.admissionEligible);
      expect(result.canStart, expected == PatientWaitingState.awaitingHost);
    });
  }
  for (final (key, value) in <(String, Object?)>[
    ('waiting_room_state', null), ('waiting_room_state', 'connected'),
    ('media_connected', true), ('media_available', true),
    ('automatic_recording', true), ('scheduled_end', 1),
    ('my_role', 'foreign'), ('media_kind', 'unknown'),
  ]) {
    test('invalid $key=$value fails closed', () {
      final row = waitingRow(waiting: 'admission_eligible', status: 'open')..[key] = value;
      expect(PatientWaitingState.fromWire(row), PatientWaitingState.unverified);
      expect(PatientWaitingState.fromWire(row).canRequestAdmission, isFalse);
    });
  }
  test('closed or pending clinician cannot request admission', () {
    expect(PatientWaitingState.fromWire(waitingRow(waiting: 'admission_eligible', status: 'open', role: 'clinician', mine: 'invited')), PatientWaitingState.unverified);
    expect(PatientWaitingState.fromWire(waitingRow(waiting: 'admission_eligible', status: 'withdrawn')), PatientWaitingState.unverified);
  });
  test('additional clinician never receives a pending-roster readiness claim', () {
    expect(PatientWaitingState.fromWire(waitingRow(waiting: 'clinician_decisions_pending', role: 'clinician')), PatientWaitingState.unverified);
  });
  test('same-version scheduled-to-awaiting-host update is valid', () {
    expect(samePatientConsultation(waitingRow(waiting: 'scheduled'), waitingRow()), isTrue);
    expect(samePatientConsultation(waitingRow(), waitingRow(waiting: 'admission_eligible', status: 'open')..['version'] = 3), isTrue);
  });
  for (final (key, value) in <(String, Object?)>[
    ('id', 43), ('version', 1), ('my_role', 'host'),
    ('appointment_id', 78), ('media_kind', 'audio'), ('scheduled_start', 1796800001),
  ]) {
    test('detail rejects changed $key', () {
      expect(samePatientConsultation(waitingRow(), waitingRow()..[key] = value), isFalse);
    });
  }
}
