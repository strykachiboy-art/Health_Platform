import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/wd09_privileged_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09_privileged_read_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';

AuthSessionState ready({String role = 'super_admin'}) => AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'final-test',
    refreshToken: 'refresh',
    userId: 55,
    role: role,
    clinicContextId: 7,
  ),
);
Wd09PrivilegedReadRemoteDataSource source(
  MockClient client,
  SessionNavigationGuard guard, {
  String role = 'super_admin',
}) => Wd09PrivilegedReadRemoteDataSource(
  apiClient: ApiClient(
    config: const BackendConfig(
      baseUrl: 'http://127.0.0.1:5000',
      allowInsecureHttp: true,
    ),
    client: client,
  ),
  loadSession: () async => ready(role: role),
  sessionNavigationGuard: guard,
);
http.Response accountPage({
  int id = 8,
  String email = 'staff@example.com',
  int page = 1,
}) => http.Response(
  jsonEncode({
    'success': true,
    'data': {
      'items': [
        {
          'id': id,
          'email': email,
          'role': 'doctor',
          'is_active': true,
          'clinic_id': 7,
        },
      ],
      'pagination': {'page': page, 'per_page': 20, 'total': 1, 'pages': 1},
    },
  }),
  200,
);
Map<String, dynamic> selection(Map<String, dynamic> row) => {
  'success': true,
  'data': {
    'clinic_id': 7,
    'page': 1,
    'per_page': 25,
    'has_next': false,
    'items': [row],
  },
};
Map<String, dynamic> supplier({int? clinic = 7, bool active = false}) => {
  'id': 12,
  'clinic_id': clinic,
  'label': 'Supplier',
  'is_active': active,
};
Map<String, dynamic> user({
  int clinic = 7,
  bool active = true,
  String role = 'doctor',
}) => {
  'id': 21,
  'clinic_id': clinic,
  'label': 'doctor@example.com',
  'is_active': active,
  'role': role,
};
void main() {
  test('FINAL server account email search uses bounded encoded GET', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/access-control/users');
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '20',
        'search': 'staff@',
      });
      expect(request.headers['authorization'], 'Bearer final-test');
      return accountPage();
    });
    addTearDown(client.close);
    expect(
      (await source(client, guard).loadUserSearchPage(term: 'staff@'))
          .items
          .single
          .id,
      8,
    );
  });
  test('FINAL exact user identity must match server row', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      expect(request.url.queryParameters, {
        'page': '1',
        'per_page': '20',
        'exact_id': '9',
      });
      return accountPage();
    });
    addTearDown(client.close);
    await expectLater(
      source(client, guard).loadUserSearchPage(term: '#9'),
      throwsFormatException,
    );
  });
  test('FINAL invalid user search never issues GET', () async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return accountPage();
    });
    addTearDown(client.close);
    final reader = source(client, guard);
    for (final input in ['#0', '#a', '#2147483648']) {
      expect(() => reader.loadUserSearchPage(term: input), throwsArgumentError);
    }
    expect(calls, 0);
  });
  testWidgets(
    'FINAL account directory clears stale page then submits server query',
    (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final queries = <String?>[];
      final client = MockClient((request) async {
        queries.add(request.url.queryParameters['search']);
        return request.url.queryParameters.containsKey('search')
            ? accountPage(id: 9, email: 'other@example.com')
            : accountPage();
      });
      addTearDown(client.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Wd09PrivilegedReadScreen(
              kind: Wd09ReadKind.users,
              source: source(client, guard),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('staff@example.com'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'other@');
      await tester.pump();
      expect(find.text('staff@example.com'), findsNothing);
      await tester.tap(find.text('Search accounts'));
      await tester.pumpAndSettle();
      expect(find.text('other@example.com'), findsOneWidget);
      expect(queries, [null, 'other@']);
    },
  );
  test(
    'FINAL inactive supplier selection rejects active shared and foreign rows',
    () {
      expect(
        strictCloseSelectionPage(
          selection(supplier()),
          clinicId: 7,
          page: 1,
          linkedUsers: false,
          exactId: 12,
        ).items.single.id,
        12,
      );
      for (final row in [
        supplier(active: true),
        supplier(clinic: null),
        supplier(clinic: 8),
      ]) {
        expect(
          () => strictCloseSelectionPage(
            selection(row),
            clinicId: 7,
            page: 1,
            linkedUsers: false,
          ),
          throwsFormatException,
        );
      }
    },
  );
  test('FINAL linked user selection rejects inactive foreign patient and platform users', () {
    expect(
      strictCloseSelectionPage(
        selection(user()),
        clinicId: 7,
        page: 1,
        linkedUsers: true,
        exactId: 21,
      ).items.single.label,
      'doctor@example.com',
    );
    for (final row in [
      user(active: false),
      user(clinic: 8),
      user(role: 'patient'),
      user(role: 'super_admin'),
    ]) {
      expect(
        () => strictCloseSelectionPage(
          selection(row),
          clinicId: 7,
          page: 1,
          linkedUsers: true,
        ),
        throwsFormatException,
      );
    }
    expect(
      () => strictCloseSelectionPage(
        selection(user()),
        clinicId: 7,
        page: 1,
        linkedUsers: true,
        exactId: 99,
      ),
      throwsFormatException,
    );
  });
}
