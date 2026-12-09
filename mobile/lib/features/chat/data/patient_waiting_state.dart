/// Presentation state derived only from the B2 consultation response. Session
/// admission is not evidence of transport connectivity or device readiness.
enum PatientWaitingState {
  consentRequired,
  invitationRequired,
  scheduled,
  clinicianDecisionsPending,
  awaitingHost,
  admissionEligible,
  closed,
  unverified;

  static PatientWaitingState fromWire(Map<String, dynamic> row) {
    final role = row['my_role'];
    final status = row['status'];
    final mine = row['my_status'];
    final start = row['scheduled_start'];
    final end = row['scheduled_end'];
    if (row['media_connected'] != false ||
        row['media_available'] != false ||
        row['automatic_recording'] != false ||
        !const ['host', 'clinician', 'patient'].contains(role) ||
        !const ['audio', 'video'].contains(row['media_kind']) ||
        start is! int || end is! int || start <= 0 || end <= start ||
        end > 253402300799) {
      return unverified;
    }
    return switch (row['waiting_room_state']) {
      'closed' => closed,
      'consent_required' when status == 'invited' => consentRequired,
      'invitation_required' when role == 'clinician' && mine == 'invited' &&
          const ['invited', 'consented'].contains(status) => invitationRequired,
      'scheduled' when status == 'consented' => scheduled,
      'clinician_decisions_pending' when status == 'consented' &&
          const ['host', 'patient'].contains(role) => clinicianDecisionsPending,
      'awaiting_host' when status == 'consented' &&
          (role == 'patient' || mine == 'accepted') => awaitingHost,
      'admission_eligible' when status == 'open' &&
          (role == 'patient' ? mine == 'open' : mine == 'accepted') => admissionEligible,
      _ => unverified,
    };
  }

  bool get canRequestAdmission => this == admissionEligible;
  bool get canStart => this == awaitingHost;
  bool get shouldRefresh => this != closed && this != unverified;

  String get label => switch (this) {
    consentRequired => 'Consent required',
    invitationRequired => 'Invitation response required',
    scheduled => 'Scheduled consultation',
    clinicianDecisionsPending => 'Clinician responses pending',
    awaitingHost => 'Awaiting host',
    admissionEligible => 'Ready to request admission',
    closed => 'Consultation closed',
    unverified => 'Readiness not verified',
  };

  String get description => switch (this) {
    consentRequired => 'The patient must give explicit consent before the consultation can open.',
    invitationRequired => 'Respond to your authorized invitation before joining.',
    scheduled => 'Consent is recorded. The appointment window has not opened.',
    clinicianDecisionsPending => 'The server is waiting for clinician invitation decisions.',
    awaitingHost => 'The clinician must start the consultation. This is not a live connection.',
    admissionEligible => 'The server permits an admission request. Device and transport checks are still required.',
    closed => 'This consultation cannot admit media.',
    unverified => 'Refresh the authorized consultation before requesting media.',
  };
}

/// Reject foreign, older, or changed-lineage detail responses before replacing
/// a selected consultation. Waiting state may change without a version bump
/// as the appointment time window progresses.
bool samePatientConsultation(Map<String, dynamic> previous, Map<String, dynamic> next) {
  final priorVersion = previous['version'];
  final version = next['version'];
  return priorVersion is int && priorVersion > 0 && version is int &&
      version >= priorVersion &&
      PatientWaitingState.fromWire(next) != PatientWaitingState.unverified &&
      const ['id', 'my_role', 'media_kind', 'appointment_id', 'scheduled_start', 'scheduled_end']
          .every((key) => previous[key] == next[key]);
}
