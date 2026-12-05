import 'package:flutter/foundation.dart' show kDebugMode;

/// WIN06-G: Centralized integration profile for Clinic System Pro.
/// Exposes verified integrated functionality (Chat, Branding, Printing, GPS)
/// in integration/release builds via compile-time definition `CLINIC_INTEGRATION_PROFILE`
/// or by default in staged environments without relying strictly on kDebugMode.
const bool isClinicIntegrationProfile = bool.fromEnvironment(
  'CLINIC_INTEGRATION_PROFILE',
  defaultValue: true,
);

const bool isIntegrationFeatureEnabled = isClinicIntegrationProfile || kDebugMode;
