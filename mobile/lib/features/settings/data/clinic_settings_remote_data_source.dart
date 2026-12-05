import 'dart:async';

import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

class ClinicSettingsModel {
  const ClinicSettingsModel({
    required this.id,
    required this.clinicId,
    this.defaultCurrency,
    required this.language,
    required this.dateFormat,
    required this.timeFormat,
    required this.featureFlags,
    required this.isEnabled,
    required this.version,
  });

  final int id;
  final int clinicId;
  final String? defaultCurrency;
  final String language;
  final String dateFormat;
  final String timeFormat;
  final Map<String, bool> featureFlags;
  final bool isEnabled;
  final int version;

  factory ClinicSettingsModel.fromJson(
    Map<String, dynamic> json, {
    required int expectedClinicId,
  }) {
    final clinicId = json['clinic_id'];
    if (clinicId is! int || clinicId != expectedClinicId) {
      throw const FormatException('Clinic settings clinic ID mismatch.');
    }
    final flags = json['feature_flags'];
    final featureFlags = <String, bool>{};
    if (flags is Map) {
      for (final entry in flags.entries) {
        if (entry.key is String && entry.value is bool) {
          featureFlags[entry.key as String] = entry.value as bool;
        }
      }
    }
    return ClinicSettingsModel(
      id: json['id'] as int,
      clinicId: clinicId,
      defaultCurrency: json['default_currency'] as String?,
      language: json['language'] as String? ?? 'en',
      dateFormat: json['date_format'] as String? ?? 'YYYY-MM-DD',
      timeFormat: json['time_format'] as String? ?? '24h',
      featureFlags: featureFlags,
      isEnabled: json['is_enabled'] as bool? ?? true,
      version: json['version'] as int? ?? 1,
    );
  }
}

class ClinicSettingsRemoteDataSource {
  const ClinicSettingsRemoteDataSource({
    required this.apiClient,
    required this.loadSession,
    this.sessionNavigationGuard,
  });

  final ApiClient apiClient;
  final Future<AuthSessionState> Function() loadSession;
  final SessionNavigationGuard? sessionNavigationGuard;

  Future<AuthTokenResponse> _requireSession(int revision) async {
    final guard = sessionNavigationGuard;
    if (guard != null &&
        (guard.revision != revision || !guard.canAccessProtectedRoutes)) {
      throw StateError('Clinic settings session unavailable.');
    }
    final state = await loadSession();
    final session = state.session;
    if (state.disposition != AuthSessionDisposition.ready ||
        session == null ||
        session.userId <= 0 ||
        session.clinicContextId == null ||
        session.clinicContextId! <= 0 ||
        session.accessToken.isEmpty ||
        (guard != null &&
            (guard.revision != revision ||
                !guard.canAccessProtectedRoutes))) {
      throw StateError('Clinic settings session unavailable.');
    }
    return session;
  }

  Future<ClinicSettingsModel> fetchSettings() async {
    final guard = sessionNavigationGuard;
    final revision = guard?.revision ?? 0;
    final session = await _requireSession(revision);
    final response = await apiClient.getJson(
      'api/v1/settings/clinic',
      bearerToken: session.accessToken,
    );
    if (response['success'] != true ||
        response['data'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid clinic settings response.');
    }
    return ClinicSettingsModel.fromJson(
      response['data'] as Map<String, dynamic>,
      expectedClinicId: session.clinicContextId!,
    );
  }

  Future<ClinicSettingsModel> updateSettings({
    required int expectedVersion,
    Map<String, bool>? featureFlags,
    String? defaultCurrency,
    String? language,
  }) async {
    final guard = sessionNavigationGuard;
    final revision = guard?.revision ?? 0;
    final session = await _requireSession(revision);

    final body = <String, dynamic>{
      'expected_version': expectedVersion,
    };
    if (featureFlags != null) {
      body['feature_flags'] = featureFlags;
    }
    if (defaultCurrency != null) {
      body['default_currency'] = defaultCurrency;
    }
    if (language != null) {
      body['language'] = language;
    }

    final response = await apiClient.patchJson(
      'api/v1/settings/clinic',
      body: body,
      bearerToken: session.accessToken,
    );
    if (response['success'] != true ||
        response['data'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid clinic settings update response.');
    }
    return ClinicSettingsModel.fromJson(
      response['data'] as Map<String, dynamic>,
      expectedClinicId: session.clinicContextId!,
    );
  }
}
