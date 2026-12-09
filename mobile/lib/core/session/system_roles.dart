/// Canonical B5 role catalogue. A cached role is not a server access grant.
const permanentSystemRoles = <String>{
  'super_admin', 'admin', 'doctor', 'nurse', 'patient', 'pharmacist',
  'lab_technician', 'receptionist', 'accountant', 'paramedic', 'emt',
  'driver', 'ambulance_dispatcher', 'ambulance_coordinator', 'support_staff',
};

bool isPermanentSystemRole(String role) => permanentSystemRoles.contains(role.trim().toLowerCase());

/// Preserve ability to sign out from an old secure session; never map it to
/// the new role or accept it as an authorization identity.
bool isRetiredSystemRole(String role) => role.trim().toLowerCase() == 'other';
