import 'dart:convert';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/authenticated_session_access.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';

const _token = 'test-access-token';

Map<String, dynamic> patientJson() => {
  'id': 7,
  'clinic_id': 3,
  'patient_number': 'PT-0007',
  'first_name': 'Ada',
  'last_name': 'Lovelace',
  'date_of_birth': '1815-12-10',
  'gender': 'FEMALE',
  'blood_type': 'O_POSITIVE',
  'phone': '+2348000000000',
  'email': 'ada@example.test',
  'address': 'Test address',
  'allergies': 'Peanuts',
  'chronic_conditions': 'None',
  'emirates_id': null,
  'umrn': 'UMRN-7',
  'is_active': true,
  'created_at': '2026-01-01T10:00:00+00:00',
  'updated_at': '2026-01-02T10:00:00+00:00',
};

Map<String, dynamic> pageJson({
  List<Map<String, dynamic>>? items,
  int page = 1,
}) => {
  'success': true,
  'data': {
    'items': items ?? [patientJson()],
    'total': 1,
    'page': page,
    'per_page': 25,
  },
};

PatientRemoteDataSource dataSource(
  MockClient client, {
  AuthenticatedAccessTokenLoader? loadAccessToken,
  bool scoped = false,
}) {
  return PatientRemoteDataSource(
    apiClient: ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: client,
    ),
    loadAccessToken: loadAccessToken ?? () async => _token,
    loadSession: scoped
        ? () async => AuthSessionState.ready(
            AuthTokenResponse(
              accessToken: _token,
              refreshToken: 'test-refresh',
              userId: 42,
              role: 'admin',
              clinicContextId: 3,
            ),
          )
        : null,
    sessionNavigationGuard: scoped
        ? (SessionNavigationGuard()..markSessionAvailable())
        : null,
  );
}

void main() {
  group('PatientRemoteDataSource', () {
    test('fetchPatients encodes search, pagination, active-only and shared session token', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/patients');
        expect(request.url.queryParameters, {
          'search': 'Ada Lovelace',
          'page': '2',
          'per_page': '25',
          'active_only': 'true',
        });
        expect(request.headers['authorization'], 'Bearer $_token');
        return http.Response(jsonEncode(pageJson(page: 2)), 200);
      });
      addTearDown(client.close);

      final page = await dataSource(client)
          .fetchPatients(search: '  Ada Lovelace  ', page: 2);

      expect(page.total, 1);
      expect(page.page, 2);
      expect(page.items.single.fullName, 'Ada Lovelace');
      expect(page.items.single.patientNumber, 'PT-0007');
      expect(page.items.single.phone, '+2348000000000');
    });

    test('fetchPatient parses details from the existing endpoint', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/patients/7');
        expect(request.headers['authorization'], 'Bearer $_token');
        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          200,
        );
      });
      addTearDown(client.close);

      final patient = await dataSource(client).fetchPatient(patientId: 7);

      expect(patient.id, 7);
      expect(patient.dateOfBirth, DateTime(1815, 12, 10));
      expect(patient.allergies, 'Peanuts');
    });

    test('fetchPatient sends emergency access header only when explicitly supplied', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/patients/7');
        expect(request.headers['x-emergency-access-id'], '17');
        expect(request.headers['authorization'], 'Bearer $_token');

        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          200,
        );
      });
      addTearDown(client.close);

      final patient = await dataSource(client)
          .fetchPatient(patientId: 7, emergencyAccessId: 17);

      expect(patient.id, 7);
    });

    test('fetchPatient rejects invalid emergency access ID before session and HTTP', () async {
      var sessionLoads = 0;
      var requests = 0;

      final client = MockClient((request) async {
        requests++;
        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          200,
        );
      });
      addTearDown(client.close);

      final source = dataSource(
        client,
        loadAccessToken: () async {
          sessionLoads++;
          return _token;
        },
      );

      await expectLater(
        source.fetchPatient(patientId: 7, emergencyAccessId: 0),
        throwsArgumentError,
      );

      expect(sessionLoads, 0);
      expect(requests, 0);
    });

    for (final desiredStatus in <bool>[true, false]) {
      test(
        'setPatientStatus sends is_active=$desiredStatus and parses response',
        () async {
          final client = MockClient((request) async {
            expect(request.method, 'PATCH');
            expect(request.url.path, '/api/v1/patients/7/status');
            expect(request.headers['authorization'], 'Bearer $_token');
            expect(jsonDecode(request.body), {'is_active': desiredStatus});
            final responsePatient = patientJson()
              ..['is_active'] = desiredStatus;
            return http.Response(
              jsonEncode({'success': true, 'data': responsePatient}),
              200,
            );
          });
          addTearDown(client.close);

          final patient = await dataSource(
            client,
            scoped: true,
          ).setPatientStatus(patientId: 7, isActive: desiredStatus);

          expect(patient.id, 7);
          expect(patient.isActive, desiredStatus);
        },
      );
    }

    test(
      'rejects a malformed success envelope instead of accepting partial data',
      () async {
        final client = MockClient((request) async {
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        });
        addTearDown(client.close);

        await expectLater(
          dataSource(client).fetchPatient(patientId: 7),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'preserves typed unauthorized response for session-aware UI',
      () async {
        final client = MockClient((request) async {
          return http.Response(jsonEncode({'success': false}), 401);
        });
        addTearDown(client.close);

        await expectLater(
          dataSource(client).fetchPatients(),
          throwsA(
            isA<ApiException>()
                .having(
                  (error) => error.kind,
                  'kind',
                  ApiFailureKind.httpStatus,
                )
                .having((error) => error.statusCode, 'statusCode', 401),
          ),
        );
      },
    );

    test('session unavailable fails before issuing an HTTP request', () async {
      var requests = 0;

      final client = MockClient((request) async {
        requests++;
        return http.Response(jsonEncode(pageJson()), 200);
      });
      addTearDown(client.close);

      final source = dataSource(
        client,
        loadAccessToken: () async {
          throw const AuthenticatedSessionUnavailableException(
            AuthenticatedSessionAccessFailure.signedOut,
          );
        },
      );

      await expectLater(
        source.fetchPatients(),
        throwsA(
          isA<AuthenticatedSessionUnavailableException>().having(
            (error) => error.failure,
            'failure',
            AuthenticatedSessionAccessFailure.signedOut,
          ),
        ),
      );

      expect(requests, 0);
    });

    test('updatePatient PATCHes only supplied editable fields', () async {
      final client = MockClient((request) async {
        expect(request.method, 'PATCH');
        expect(request.url.path, '/api/v1/patients/7');
        expect(request.headers['authorization'], 'Bearer $_token');
        expect(jsonDecode(request.body), {
          'first_name': 'Grace',
          'phone': null,
        });
        final updated = patientJson()
          ..['first_name'] = 'Grace'
          ..['phone'] = null;
        return http.Response(
          jsonEncode({'success': true, 'data': updated}),
          200,
        );
      });
      addTearDown(client.close);

      final patient = await dataSource(client, scoped: true).updatePatient(
        patientId: 7,
        updates: {'first_name': ' Grace ', 'phone': null},
      );

      expect(patient.fullName, 'Grace Lovelace');
      expect(patient.phone, isNull);
    });

    test(
      'updatePatient rejects protected or unknown fields before request',
      () async {
        var requests = 0;
        final client = MockClient((request) async {
          requests++;
          return http.Response(
            jsonEncode({'success': true, 'data': patientJson()}),
            200,
          );
        });
        addTearDown(client.close);

        await expectLater(
          dataSource(
            client,
            scoped: true,
          ).updatePatient(patientId: 7, updates: {'is_active': false}),
          throwsArgumentError,
        );
        expect(requests, 0);
      },
    );

    test('updatePatient rejects empty updates and invalid patient IDs before request', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          200,
        );
      });
      addTearDown(client.close);
      final source = dataSource(client, scoped: true);

      await expectLater(
        source.updatePatient(patientId: 7, updates: const {}),
        throwsArgumentError,
      );
      await expectLater(
        source.updatePatient(patientId: 0, updates: {'first_name': 'Grace'}),
        throwsArgumentError,
      );
      expect(requests, 0);
    });

    test(
      'createPatient sends the existing API contract and parses HTTP 201',
      () async {
        final client = MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/v1/patients');
          expect(request.headers['authorization'], 'Bearer $_token');
          expect(request.headers['content-type'], 'application/json');

          expect(jsonDecode(request.body), {
            'first_name': 'Ada',
            'last_name': 'Lovelace',
            'date_of_birth': '1990-02-03',
            'gender': 'female',
            'blood_type': 'O+',
            'phone': '+2348000000000',
            'email': 'ada@example.test',
            'address': 'Test address',
            'chronic_conditions': 'Asthma',
            'emirates_id': 'ID-7',
            'umrn': 'UMRN-7',
          });

          return http.Response(
            jsonEncode({'success': true, 'data': patientJson()}),
            201,
          );
        });
        addTearDown(client.close);

        final patient = await dataSource(client, scoped: true).createPatient(
          firstName: ' Ada ',
          lastName: ' Lovelace ',
          dateOfBirth: DateTime(1990, 2, 3),
          gender: 'female',
          bloodType: 'O+',
          phone: ' +2348000000000 ',
          email: ' ada@example.test ',
          address: ' Test address ',
          allergies: '  ',
          chronicConditions: ' Asthma ',
          emiratesId: ' ID-7 ',
          umrn: ' UMRN-7 ',
        );

        expect(patient.id, 7);
        expect(patient.patientNumber, 'PT-0007');
        expect(patient.fullName, 'Ada Lovelace');
      },
    );

    test('createPatient omits absent and blank optional fields', () async {
      final client = MockClient((request) async {
        expect(jsonDecode(request.body), {
          'first_name': 'Ada',
          'last_name': 'Lovelace',
        });
        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          201,
        );
      });
      addTearDown(client.close);

      await dataSource(client, scoped: true).createPatient(
        firstName: 'Ada',
        lastName: 'Lovelace',
        phone: ' ',
        email: '',
        address: null,
      );
    });

    test('createPatient rejects invalid required names before HTTP', () async {
      var requestCount = 0;
      final client = MockClient((request) async {
        requestCount++;
        return http.Response(
          jsonEncode({'success': true, 'data': patientJson()}),
          201,
        );
      });
      addTearDown(client.close);

      await expectLater(
        dataSource(
          client,
          scoped: true,
        ).createPatient(firstName: '  ', lastName: 'Lovelace'),
        throwsArgumentError,
      );

      expect(requestCount, 0);
    });

    test(
      '422 responses expose sanitized field errors, not submitted values',
      () async {
        const invalidEmail = 'not-an-email-sensitive-input';
        final client = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'success': false,
              'error': 'Validation failed',
              'details': [
                {
                  'loc': ['body', 'email'],
                  'msg': 'value is not a valid email address',
                  'type': 'value_error',
                  'input': invalidEmail,
                },
              ],
            }),
            422,
          );
        });
        addTearDown(client.close);

        await expectLater(
          dataSource(client, scoped: true).createPatient(
            firstName: 'Ada',
            lastName: 'Lovelace',
            email: invalidEmail,
          ),
          throwsA(
            isA<ApiException>()
                .having((error) => error.statusCode, 'statusCode', 422)
                .having(
                  (error) => error.serverMessage,
                  'serverMessage',
                  'Validation failed',
                )
                .having((error) => error.validationErrors, 'validationErrors', {
                  'email': 'value is not a valid email address',
                })
                .having(
                  (error) => error.toString().contains(invalidEmail),
                  'does not expose the submitted value',
                  isFalse,
                ),
          ),
        );
      },
    );
  });
}
