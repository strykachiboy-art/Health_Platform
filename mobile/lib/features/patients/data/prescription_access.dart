import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/consultations/data/consultation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_consultation.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

/// Reuses existing authenticated reads. No URL or local identity grants access.
class PrescriptionAccess {
  const PrescriptionAccess(this.reader);
  final PatientPrescriptionRemoteDataSource reader;
  SpecializedPicker get picker => SpecializedPicker(
    api: reader.apiClient,
    load: reader.loadSession,
    guard: reader.sessionNavigationGuard,
  );

  Future<AuthTokenResponse> doctor(int revision) =>
      picker.session(revision, const {'doctor'});
  Future<void> verify(AuthTokenResponse actor, int revision) async {
    if (!SpecializedPicker.same(actor, await doctor(revision))) {
      throw const FormatException('Prescription session changed.');
    }
  }

  Future<Patient> patient(
    int id,
    AuthTokenResponse actor,
    int revision, {
    bool requireActive = true,
  }) async {
    await verify(actor, revision);
    final result = await PatientRemoteDataSource(
      apiClient: reader.apiClient,
      loadAccessToken: () async => actor.accessToken,
      loadSession: reader.loadSession,
      sessionNavigationGuard: reader.sessionNavigationGuard,
    ).fetchPatient(patientId: id);
    await verify(actor, revision);
    if (result.id != id ||
        result.clinicId != actor.clinicContextId ||
        (requireActive && !result.isActive)) {
      throw const FormatException('Patient is unavailable for this workflow.');
    }
    return result;
  }

  Future<PatientConsultation> consultation(
    int patientId,
    int id,
    AuthTokenResponse actor,
    int revision,
  ) async {
    await verify(actor, revision);
    final result = await ConsultationRemoteDataSource(
      apiClient: reader.apiClient,
      loadSession: reader.loadSession,
      sessionNavigationGuard: reader.sessionNavigationGuard,
    ).getForPatient(patientId: patientId, consultationId: id);
    await verify(actor, revision);
    if (result.id != id ||
        result.patientId != patientId ||
        result.clinicId != actor.clinicContextId) {
      throw const FormatException('Consultation scope mismatch.');
    }
    return result;
  }
}
