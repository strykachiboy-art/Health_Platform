/// Client presentation policy mirrors the existing server contracts. Never a
/// substitute for backend authorization, assignment or lifecycle checks.
class PatientWorkspacePolicy {
  const PatientWorkspacePolicy(this.role);
  final String? role;
  static const directory = {
    'admin',
    'doctor',
    'nurse',
    'receptionist',
    'pharmacist',
    'lab_technician',
    'paramedic',
    'emt',
  };
  static const demographics = {'admin', 'receptionist'};
  static const status = {'admin'};
  static const timeline = {'doctor', 'nurse'};
  static const vitals = {'admin', 'doctor', 'nurse'};
  static const consultations = {'admin', 'doctor', 'nurse'};
  static const prescriptions = {'doctor', 'pharmacist'};
  static const admission = {'admin', 'doctor', 'nurse', 'receptionist'};
  static const medrec = {'doctor', 'nurse', 'pharmacist'};
  static const labs = {
    'admin',
    'doctor',
    'nurse',
    'receptionist',
    'lab_technician',
  };
  static const actions = {'doctor', 'nurse', 'pharmacist', 'lab_technician'};
  static const alerts = {
    'admin',
    'doctor',
    'nurse',
    'pharmacist',
    'lab_technician',
    'paramedic',
    'emt',
  };
  static const allergyWrite = {'doctor', 'nurse', 'pharmacist'};
  bool permits(Set<String> roles) => roles.contains(role?.trim().toLowerCase());
  bool get canEdit => permits(demographics);
  bool get canSetStatus => permits(status);
  bool canWrite(
    Set<String> roles, {
    required bool active,
    required bool emergency,
  }) => active && !emergency && permits(roles);
}
