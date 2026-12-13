// Mirrors the bounded REL01 backend e0a2617b4b303df4215b303635bb857acddeef52.
// These are conservative client affordances; Flask remains the authorization authority.
const rel01AppointmentReaders = <String>{'doctor', 'nurse', 'receptionist'};
const rel01AppointmentSchedulers = <String>{'doctor', 'receptionist'};
const rel01ReportTypes = <String, Set<String>>{
  'admin': {'overview', 'staff', 'inventory'},
  'accountant': {'billing'},
  'receptionist': {'appointments'},
  'pharmacist': {'pharmacy'},
  'lab_technician': {'lab'},
};
String rel01Role(String value) => value.trim().toLowerCase();
bool rel01CanSchedule(String role) => rel01AppointmentSchedulers.contains(rel01Role(role));
bool rel01CanCompleteAppointment(String role) => rel01Role(role) == 'doctor';
Set<String> rel01ReportTypesFor(String role) => rel01ReportTypes[rel01Role(role)] ?? const <String>{};
bool rel01AllowsRoute(String path, String role) {
  final r = rel01Role(role);
  bool under(String root) => path == root || path.startsWith('$root/');
  if (under('/appointments')) {
    if (const {'/appointments/create', '/appointments/change', '/appointments/sync'}.contains(path)) {
      return rel01CanSchedule(r);
    }
    return rel01AppointmentReaders.contains(r);
  }
  if (path == '/pending-work') return rel01CanSchedule(r);
  if (under('/billing')) return r == 'accountant';
  if (under('/surgery')) return r == 'doctor' || r == 'nurse';
  if (under('/consultations')) {
    if (path == '/consultations/templates' || path == '/consultations/my-workspace') return r == 'doctor';
    return r == 'doctor' || r == 'nurse';
  }
  if (under('/clinical-orders')) return r != 'admin';
  if (under('/reports')) return rel01ReportTypesFor(r).isNotEmpty;
  return true;
}
