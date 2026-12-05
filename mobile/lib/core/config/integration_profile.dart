import 'package:flutter/foundation.dart' show kDebugMode;

/// WIN06-G: Centralized integration profile for Clinic System Pro.
/// Exposes verified integrated functionality (Chat, Branding, Printing, GPS)
/// in integration/release builds via compile-time definition `CLINIC_INTEGRATION_PROFILE`
/// only when explicitly selected; ordinary debug builds remain supported.
const bool isClinicIntegrationProfile = bool.fromEnvironment(
  'CLINIC_INTEGRATION_PROFILE',
  defaultValue: false,
);

const bool isIntegrationFeatureEnabled = isClinicIntegrationProfile || kDebugMode;
