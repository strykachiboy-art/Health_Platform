// ignore_for_file: prefer_initializing_formals

import 'package:clinic_system_pro/features/patients/data/patient_workspace_policy.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/authenticated_session_access.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import 'models/patient.dart';
import 'models/patient_page.dart';

/// A patient read from a previous user or clinic must never become visible.
/// Client-side checks are defense in depth; Flask remains authoritative.
class PatientReadSessionMismatchException implements Exception {
  const PatientReadSessionMismatchException();

  @override
  String toString() => 'Patient read session changed or is unavailable.';
}

/// A scoped backend payload must not contain another clinic or patient.
class PatientReadScopeViolationException implements Exception {
  const PatientReadScopeViolationException();

  @override
  String toString() => 'Patient response did not match the authorized scope.';
}

/// Data access for the existing Flask patient endpoints.
class PatientRemoteDataSource {
  const PatientRemoteDataSource({
    required ApiClient apiClient,
    required AuthenticatedAccessTokenLoader loadAccessToken,
    Future<AuthSessionState> Function()? loadSession,
    SessionNavigationGuard? sessionNavigationGuard,
  }) : _apiClient = apiClient,
       _loadAccessToken = loadAccessToken,
       _loadSession = loadSession,
       _sessionNavigationGuard = sessionNavigationGuard;

  final ApiClient _apiClient;
  final AuthenticatedAccessTokenLoader _loadAccessToken;
  final Future<AuthSessionState> Function()? _loadSession;
  final SessionNavigationGuard? _sessionNavigationGuard;

  /// The same guard used to scope patient reads. The chart clears on revision changes.
  SessionNavigationGuard? get sessionNavigationGuard => _sessionNavigationGuard;

  /// Legacy read-only adapters may omit both dependencies. No mutation or
  /// privileged presentation is permitted through that seam.
  bool get hasWorkspaceSession =>
      _sessionNavigationGuard != null || _loadSession != null;

  Future<String?> workspaceRole({int? clinicId}) async {
    final guard = _sessionNavigationGuard;
    final loader = _loadSession;
    if (guard == null && loader == null) {
      return null;
    }
    if (guard == null || loader == null || !guard.canAccessProtectedRoutes) {
      throw const PatientReadSessionMismatchException();
    }
    final revision = guard.revision;
    final actor = await _requireReadSession(loader);
    if (!guard.canAccessProtectedRoutes ||
        guard.revision != revision ||
        (clinicId != null && actor.clinicContextId != clinicId)) {
      throw const PatientReadSessionMismatchException();
    }
    return actor.role.trim().toLowerCase();
  }

  static bool _sameSession(AuthTokenResponse before, AuthTokenResponse after) =>
      before.userId == after.userId &&
      before.clinicContextId == after.clinicContextId &&
      before.tenantId == after.tenantId &&
      before.role.trim().toLowerCase() == after.role.trim().toLowerCase() &&
      before.accessToken == after.accessToken &&
      before.refreshToken == after.refreshToken;

  static Future<AuthTokenResponse> _requireReadSession(
    Future<AuthSessionState> Function() loader,
  ) async {
    try {
      final state = await loader();
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0 ||
          session.clinicContextId == null ||
          session.clinicContextId! <= 0 ||
          session.role.trim().isEmpty ||
          session.accessToken.trim().isEmpty ||
          session.accessToken.trim() != session.accessToken ||
          session.refreshToken.trim().isEmpty) {
        throw const PatientReadSessionMismatchException();
      }
      return session;
    } on Object {
      // No tokens, patient details, or tenant identifiers in exception output.
      throw const PatientReadSessionMismatchException();
    }
  }

  Future<T> _scopedRead<T>(
    Future<T> Function(String bearerToken) request, {
    void Function(T result, int expectedClinicId)? validate,
    Set<String>? allowedRoles,
    int? requiredClinicId,
  }) async {
    final guard = _sessionNavigationGuard;
    final loader = _loadSession;
    if (guard == null && loader == null) {
      // Existing test/legacy adapter seam; production always injects both.
      if (allowedRoles != null) {
        throw const PatientReadSessionMismatchException();
      }
      return request(await _loadAccessToken());
    }
    if (guard == null || loader == null) {
      throw const PatientReadSessionMismatchException();
    }
    final revision = guard.revision;
    if (!guard.canAccessProtectedRoutes) {
      throw const PatientReadSessionMismatchException();
    }
    final before = await _requireReadSession(loader);
    if (!guard.canAccessProtectedRoutes || guard.revision != revision) {
      throw const PatientReadSessionMismatchException();
    }
    // Billing discovery has its own minimal, accountant-only adapter.
    // Never use clinical patient endpoints for a scoped accountant session.
    if (before.role.trim().toLowerCase() == 'accountant' ||
        (allowedRoles != null &&
            !PatientWorkspacePolicy(before.role).permits(allowedRoles)) ||
        (requiredClinicId != null &&
            before.clinicContextId != requiredClinicId)) {
      throw const PatientReadSessionMismatchException();
    }
    final result = await request(before.accessToken);
    if (!guard.canAccessProtectedRoutes || guard.revision != revision) {
      throw const PatientReadSessionMismatchException();
    }
    final after = await _requireReadSession(loader);
    if (!guard.canAccessProtectedRoutes ||
        guard.revision != revision ||
        !_sameSession(before, after)) {
      throw const PatientReadSessionMismatchException();
    }
    validate?.call(result, before.clinicContextId!);
    return result;
  }

  Future<PatientPage> fetchPatients({
    String? search,
    int page = 1,
    int perPage = 25,
    bool activeOnly = true,
    int? exactId,
  }) async {
    if (page < 1) {
      throw ArgumentError.value(page, 'page', 'Must be at least 1.');
    }
    if (perPage < 1 || perPage > 500) {
      throw ArgumentError.value(
        perPage,
        'perPage',
        'Must be between 1 and 500.',
      );
    }

    final normalizedSearch = search?.trim();
    if (exactId != null &&
        (exactId <= 0 ||
            exactId > 2147483647 ||
            (normalizedSearch != null && normalizedSearch.isNotEmpty))) {
      throw ArgumentError.value(exactId, 'exactId');
    }
    if (normalizedSearch != null && normalizedSearch.length > 255) {
      throw ArgumentError.value(
        search,
        'search',
        'Must be at most 255 characters.',
      );
    }

    final query = <String, String>{
      'page': '$page',
      'per_page': '$perPage',
      'active_only': '$activeOnly',
      if (exactId != null) 'exact_id': '$exactId',
      if (normalizedSearch != null && normalizedSearch.isNotEmpty)
        'search': normalizedSearch,
    };
    final path = Uri(
      path: 'api/v1/patients',
      queryParameters: query,
    ).toString();

    return _scopedRead<PatientPage>(
      (bearerToken) async {
        final envelope = await _apiClient.getJson(
          path,
          bearerToken: bearerToken,
        );
        return PatientPage.fromJson(_dataFromEnvelope(envelope));
      },
      validate: (result, clinicId) {
        if (result.page != page ||
            result.perPage != perPage ||
            result.items.any((patient) => patient.clinicId != clinicId) ||
            (exactId != null &&
                (result.total > 1 ||
                    result.items.any((patient) => patient.id != exactId)))) {
          throw const PatientReadScopeViolationException();
        }
      },
    );
  }

  Future<Patient> fetchPatient({
    required int patientId,
    int? emergencyAccessId,
  }) async {
    if (patientId <= 0) {
      throw ArgumentError.value(patientId, 'patientId', 'Must be positive.');
    }
    if (emergencyAccessId != null && emergencyAccessId <= 0) {
      throw ArgumentError.value(
        emergencyAccessId,
        'emergencyAccessId',
        'Must be positive when provided.',
      );
    }

    return _scopedRead<Patient>(
      (bearerToken) async {
        final envelope = await _apiClient.getJson(
          'api/v1/patients/$patientId',
          bearerToken: bearerToken,
          additionalHeaders: emergencyAccessId == null
              ? null
              : <String, String>{'X-Emergency-Access-ID': '$emergencyAccessId'},
        );
        return Patient.fromJson(_dataFromEnvelope(envelope));
      },
      validate: (result, clinicId) {
        if (result.id != patientId || result.clinicId != clinicId) {
          throw const PatientReadScopeViolationException();
        }
      },
    );
  }

  /// Sets a patient's active status through the existing status endpoint.
  ///
  /// The backend remains the authority for role permissions, clinic ownership,
  /// audit logging, and the resulting patient state.
  Future<Patient> setPatientStatus({
    required int patientId,
    required bool isActive,
    String? reason,
    int? expectedClinicId,
  }) async {
    if (patientId <= 0) {
      throw ArgumentError('patientId must be positive.');
    }

    if (reason != null &&
        (reason.trim().isEmpty ||
            reason.length > 255 ||
            reason.codeUnits.any((c) => c < 32 || c == 127))) {
      throw ArgumentError('Invalid status reason.');
    }
    return _scopedRead<Patient>(
      (token) async {
        final envelope = await _apiClient.patchJson(
          'api/v1/patients/$patientId/status',
          body: <String, dynamic>{
            'is_active': isActive,
            if (reason != null) 'reason': reason.trim(),
          },
          bearerToken: token,
        );
        return Patient.fromJson(_dataFromEnvelope(envelope));
      },
      allowedRoles: PatientWorkspacePolicy.status,
      requiredClinicId: expectedClinicId,
      validate: (result, clinic) {
        if (result.id != patientId ||
            result.clinicId != clinic ||
            result.isActive != isActive) {
          throw const PatientReadScopeViolationException();
        }
      },
    );
  }

  Future<Patient> createPatient({
    required String firstName,
    required String lastName,
    DateTime? dateOfBirth,
    String? gender,
    String? bloodType,
    String? phone,
    String? email,
    String? address,
    String? allergies,
    String? chronicConditions,
    String? emiratesId,
    String? umrn,
  }) async {
    final normalizedFirstName = firstName.trim();
    final normalizedLastName = lastName.trim();

    if (normalizedFirstName.isEmpty || normalizedFirstName.length > 80) {
      throw ArgumentError(
        'firstName must contain between 1 and 80 characters.',
      );
    }

    if (normalizedLastName.isEmpty || normalizedLastName.length > 80) {
      throw ArgumentError('lastName must contain between 1 and 80 characters.');
    }

    if (dateOfBirth != null) {
      final today = DateTime.now();
      final birthDay = DateTime(
        dateOfBirth.year,
        dateOfBirth.month,
        dateOfBirth.day,
      );
      final todayOnly = DateTime(today.year, today.month, today.day);

      if (birthDay.isAfter(todayOnly)) {
        throw ArgumentError('dateOfBirth cannot be in the future.');
      }
    }

    const validGenders = <String>{'male', 'female', 'other'};
    const validBloodTypes = <String>{
      'A+',
      'A-',
      'B+',
      'B-',
      'AB+',
      'AB-',
      'O+',
      'O-',
      'unknown',
    };

    if (gender != null && !validGenders.contains(gender)) {
      throw ArgumentError('gender contains an unsupported value.');
    }

    if (bloodType != null && !validBloodTypes.contains(bloodType)) {
      throw ArgumentError('bloodType contains an unsupported value.');
    }

    final body = <String, dynamic>{
      'first_name': normalizedFirstName,
      'last_name': normalizedLastName,
      if (dateOfBirth != null) 'date_of_birth': _dateOnly(dateOfBirth),
      'gender': ?gender,
      'blood_type': ?bloodType,
    };

    _addOptionalString(body, 'phone', phone, maxLength: 30);
    _addOptionalString(body, 'email', email);
    _addOptionalString(body, 'address', address, maxLength: 255);
    _addOptionalString(body, 'allergies', allergies);
    _addOptionalString(body, 'chronic_conditions', chronicConditions);
    _addOptionalString(body, 'emirates_id', emiratesId, maxLength: 50);
    _addOptionalString(body, 'umrn', umrn, maxLength: 50);

    return _scopedRead<Patient>(
      (token) async {
        final envelope = await _apiClient.postJson(
          'api/v1/patients',
          body: body,
          bearerToken: token,
        );
        return Patient.fromJson(_dataFromEnvelope(envelope));
      },
      allowedRoles: PatientWorkspacePolicy.demographics,
      validate: (result, clinic) {
        if (result.clinicId != clinic) {
          throw const PatientReadScopeViolationException();
        }
      },
    );
  }

  static void _addOptionalString(
    Map<String, dynamic> body,
    String field,
    String? value, {
    int? maxLength,
  }) {
    if (value == null) return;

    final normalized = value.trim();
    if (normalized.isEmpty) return;

    if (maxLength != null && normalized.length > maxLength) {
      throw ArgumentError(
        'Optional patient field exceeds its maximum allowed length.',
      );
    }

    body[field] = normalized;
  }

  Future<Patient> updatePatient({
    required int patientId,
    required Map<String, dynamic> updates,
    int? expectedClinicId,
  }) async {
    if (patientId <= 0) {
      throw ArgumentError('patientId must be positive.');
    }
    if (updates.isEmpty) {
      throw ArgumentError('At least one patient field must be changed.');
    }

    const editableFields = <String>{
      'first_name',
      'last_name',
      'date_of_birth',
      'gender',
      'blood_type',
      'phone',
      'email',
      'address',
      'allergies',
      'chronic_conditions',
      'emirates_id',
      'umrn',
    };
    if (updates.keys.any((field) => !editableFields.contains(field))) {
      throw ArgumentError('The update contains an unsupported patient field.');
    }

    final body = <String, dynamic>{};
    for (final entry in updates.entries) {
      final field = entry.key;
      final value = entry.value;

      if (field == 'first_name' || field == 'last_name') {
        if (value is! String) {
          throw ArgumentError('$field must be a string.');
        }
        final normalized = value.trim();
        if (normalized.isEmpty || normalized.length > 80) {
          throw ArgumentError(
            '$field must contain between 1 and 80 characters.',
          );
        }
        body[field] = normalized;
        continue;
      }

      if (field == 'date_of_birth') {
        if (value == null) {
          body[field] = null;
          continue;
        }
        if (value is! DateTime) {
          throw ArgumentError('date_of_birth must be a date or null.');
        }
        final date = DateTime(value.year, value.month, value.day);
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        if (date.isAfter(today)) {
          throw ArgumentError('date_of_birth cannot be in the future.');
        }
        body[field] = _dateOnly(date);
        continue;
      }

      if (field == 'gender') {
        if (value == null) {
          body[field] = null;
          continue;
        }
        if (value is! String) {
          throw ArgumentError('gender must be a string or null.');
        }
        final normalized = value.trim().toLowerCase();
        if (normalized.isEmpty) {
          body[field] = null;
        } else if (const <String>{
          'male',
          'female',
          'other',
        }.contains(normalized)) {
          body[field] = normalized;
        } else {
          throw ArgumentError('gender contains an unsupported value.');
        }
        continue;
      }

      if (field == 'blood_type') {
        if (value == null) {
          body[field] = null;
          continue;
        }
        if (value is! String) {
          throw ArgumentError('blood_type must be a string or null.');
        }
        final normalized = _normalizeBloodType(value);
        if (normalized == null) {
          if (value.trim().isEmpty) {
            body[field] = null;
          } else {
            throw ArgumentError('blood_type contains an unsupported value.');
          }
        } else {
          body[field] = normalized;
        }
        continue;
      }

      if (value == null) {
        body[field] = null;
        continue;
      }
      if (value is! String) {
        throw ArgumentError('$field must be a string or null.');
      }

      final normalized = value.trim();
      if (field == 'phone' && normalized.length > 30) {
        throw ArgumentError('phone must be at most 30 characters.');
      }
      if (field == 'address' && normalized.length > 255) {
        throw ArgumentError('address must be at most 255 characters.');
      }
      if ((field == 'emirates_id' || field == 'umrn') &&
          normalized.length > 50) {
        throw ArgumentError('$field must be at most 50 characters.');
      }
      if (field == 'email' &&
          normalized.isNotEmpty &&
          !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(normalized)) {
        throw ArgumentError('email must be a valid email address.');
      }
      body[field] = normalized.isEmpty ? null : normalized;
    }

    return _scopedRead<Patient>(
      (token) async {
        final envelope = await _apiClient.patchJson(
          'api/v1/patients/$patientId',
          body: body,
          bearerToken: token,
        );
        return Patient.fromJson(_dataFromEnvelope(envelope));
      },
      allowedRoles: PatientWorkspacePolicy.demographics,
      requiredClinicId: expectedClinicId,
      validate: (result, clinic) {
        if (result.id != patientId || result.clinicId != clinic) {
          throw const PatientReadScopeViolationException();
        }
      },
    );
  }

  static String _dateOnly(DateTime value) {
    final year = value.year.toString().padLeft(4, '0');
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  static String? _normalizeBloodType(String value) {
    return switch (value.trim().toUpperCase()) {
      'A+' || 'A_POS' || 'A_POSITIVE' => 'A+',
      'A-' || 'A_NEG' || 'A_NEGATIVE' => 'A-',
      'B+' || 'B_POS' || 'B_POSITIVE' => 'B+',
      'B-' || 'B_NEG' || 'B_NEGATIVE' => 'B-',
      'AB+' || 'AB_POS' || 'AB_POSITIVE' => 'AB+',
      'AB-' || 'AB_NEG' || 'AB_NEGATIVE' => 'AB-',
      'O+' || 'O_POS' || 'O_POSITIVE' => 'O+',
      'O-' || 'O_NEG' || 'O_NEGATIVE' => 'O-',
      'UNKNOWN' => 'unknown',
      _ => null,
    };
  }

  Map<String, dynamic> _dataFromEnvelope(Map<String, dynamic> envelope) {
    if (envelope['success'] != true) {
      throw const FormatException(
        'Patient API response did not indicate success.',
      );
    }
    final data = envelope['data'];
    if (data is! Map<String, dynamic>) {
      throw const FormatException(
        'Patient API response data must be a JSON object.',
      );
    }
    return data;
  }
}
