import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_directory_screen.dart';

Map<String, dynamic> _patientJson() => {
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
  'address': 'Private test address',
  'allergies': 'Private test allergy',
  'chronic_conditions': 'Private test condition',
  'emirates_id': null,
  'umrn': 'UMRN-7',
  'is_active': true,
  'created_at': '2026-01-01T10:00:00+00:00',
  'updated_at': '2026-01-02T10:00:00+00:00',
};

Map<String, dynamic> _pageEnvelope({List<Map<String, dynamic>>? items}) => {
  'success': true,
  'data': {
    'items': items ?? [_patientJson()],
    'total': items?.length ?? 1,
    'page': 1,
    'per_page': 25,
  },
};

PatientRemoteDataSource _dataSource(MockClient client) =>
    PatientRemoteDataSource(
      apiClient: ApiClient(
        config: const BackendConfig(
          baseUrl: 'http://127.0.0.1:5000',
          allowInsecureHttp: true,
        ),
        client: client,
      ),
      loadAccessToken: () async => 'test-token',
    );

void main() {
  testWidgets(
    'C02 invalid local patient ID does not issue a GET or blame backend',
    (tester) async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response(jsonEncode(_pageEnvelope()), 200);
      });
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: PatientDirectoryScreen(dataSource: _dataSource(client)),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 1);
      for (final value in ['id:invalid', 'id:0', 'id:-7']) {
        await tester.enterText(
          find.byKey(const ValueKey('patient-search-field')),
          value,
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
        expect(
          find.text('Enter a valid clinical Patient ID, for example id:123.'),
          findsOneWidget,
        );
        expect(
          find.text(
            'The backend returned incomplete or malformed patient data.',
          ),
          findsNothing,
        );
        expect(find.text('Ada Lovelace'), findsNothing);
        expect(calls, 1);
      }
    },
  );
}
