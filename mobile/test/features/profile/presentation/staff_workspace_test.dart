import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/profile/data/staff_directory_remote.dart';
import 'package:clinic_system_pro/features/profile/presentation/staff_directory_screen.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';

const root = '/api/v1/profile/staff-directory';
AuthTokenResponse actor({String role = 'doctor', int clinic = 3}) =>
    AuthTokenResponse(
      accessToken: 'staff-token',
      refreshToken: 'refresh',
      userId: 7,
      role: role,
      clinicContextId: clinic,
      tenantId: '12345678-1234-1234-1234-123456789abc',
    );
Map<String, dynamic> row({
  int id = 12,
  int clinic = 3,
  bool self = false,
  bool photo = false,
  String name = 'Amina',
}) => {
  'id': id,
  'clinic_id': clinic,
  'first_name': name,
  'last_name': 'Bello',
  'role': self ? 'doctor' : 'nurse',
  'status': 'active',
  'specialty': 'Emergency',
  'departments': ['Emergency care'],
  'phone': self ? '12345' : null,
  'is_self': self,
  'has_avatar': photo,
};
http.Response response(Map<String, dynamic> data) =>
    http.Response(jsonEncode({'success': true, 'data': data}), 200);
http.Response page(List<Map<String, dynamic>> rows, {int clinic = 3}) =>
    response({
      'clinic_id': clinic,
      'page': 1,
      'per_page': 20,
      'has_next': false,
      'items': rows,
    });
StaffDirectoryRemote source(
  MockClient client,
  SessionNavigationGuard guard, {
  AuthTokenResponse? session,
}) {
  final api = ApiClient(
    config: const BackendConfig(baseUrl: 'https://clinic.example'),
    client: client,
  );
  addTearDown(api.close);
  return StaffDirectoryRemote(
    api,
    () async => AuthSessionState.ready(session ?? actor()),
    guard,
  );
}

SessionNavigationGuard makeGuard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}

void main() {
  test('SW role navigation is restricted to classified clinic staff', () {
    for (final role in [
      ...staffDirectoryRoles,
      'patient',
      'super_admin',
      'support_staff',
      'unknown',
    ]) {
      expect(
        homeDestinationsFor(
          role: role,
          clinicContextId: 3,
        ).any((r) => r.path == '/staff-directory'),
        staffDirectoryRoles.contains(role),
      );
      expect(
        homeDestinationsFor(
          role: role,
          clinicContextId: null,
        ).any((r) => r.path == '/staff-directory'),
        isFalse,
      );
    }
  });
  test('SW server query encodes exact ID department and role', () async {
    final g = makeGuard();
    final client = MockClient((req) async {
      expect(req.url.path, root);
      expect(req.url.queryParameters, {
        'exact_id': '12',
        'department': 'Emergency care',
        'role': 'nurse',
        'page': '1',
        'per_page': '20',
      });
      return page([row()]);
    });
    addTearDown(client.close);
    final s = source(client, g);
    final result = await s.search(
      await s.open(),
      search: '#12',
      department: 'Emergency care',
      role: 'nurse',
    );
    expect(result.items.single.name, 'Amina Bello');
  });
  test('SW disallowed session and malformed ID never send HTTP', () async {
    final g = makeGuard();
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return page([]);
    });
    addTearDown(client.close);
    for (final role in ['patient', 'super_admin', 'support_staff', 'unknown']) {
      await expectLater(
        source(client, g, session: actor(role: role)).open(),
        throwsStateError,
      );
    }
    final s = source(client, g);
    await expectLater(
      s.search(await s.open(), search: '#oops'),
      throwsFormatException,
    );
    expect(requests, 0);
  });
  test('SW wrong clinic and duplicate staff reject the full page', () async {
    final g = makeGuard();
    var mode = 0;
    final client = MockClient(
      (_) async => mode == 0 ? page([row(clinic: 4)]) : page([row(), row()]),
    );
    addTearDown(client.close);
    final s = source(client, g);
    final session = await s.open();
    await expectLater(s.search(session), throwsFormatException);
    mode = 1;
    await expectLater(s.search(session), throwsFormatException);
  });
  test('SW exact detail identity and private contact validation', () async {
    final g = makeGuard();
    var mode = 0;
    final client = MockClient(
      (_) async => response(
        mode == 0 ? row(id: 99) : row()
          ..['phone'] = 'private',
      ),
    );
    addTearDown(client.close);
    final s = source(client, g);
    final a = await s.open();
    await expectLater(s.profile(a, 12), throwsFormatException);
    mode = 1;
    await expectLater(s.profile(a, 12), throwsFormatException);
  });
  test('SW owner-only scoped edit and confirmed response', () async {
    final g = makeGuard();
    var self = false, patches = 0;
    final client = MockClient((req) async {
      if (req.method == 'PATCH') {
        patches++;
        expect(req.url.path, '$root/12');
        expect(jsonDecode(req.body), {
          'first_name': 'Amina Updated',
          'last_name': 'Bello',
          'phone': '12345',
        });
        return response(row(self: true, name: 'Amina Updated'));
      }
      return response(row(self: self));
    });
    addTearDown(client.close);
    final s = source(client, g);
    final a = await s.open();
    final colleague = await s.profile(a, 12);
    await expectLater(
      s.editOwn(a, colleague, firstName: 'Wrong', lastName: 'Bello', phone: ''),
      throwsStateError,
    );
    expect(patches, 0);
    self = true;
    final own = await s.profile(a, 12);
    expect(
      (await s.editOwn(
        a,
        own,
        firstName: 'Amina Updated',
        lastName: 'Bello',
        phone: '12345',
      )).firstName,
      'Amina Updated',
    );
    expect(patches, 1);
  });
  test('SW protected photo is bounded and no redirect is allowed', () async {
    final g = makeGuard();
    final raw = Uint8List.fromList([
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
      ...List<int>.filled(16, 0),
    ]);
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/avatar')) {
        expect(req.url.path, '$root/12/avatar');
        expect(req.followRedirects, isFalse);
        expect(req.headers['cache-control'], 'no-store');
        return http.Response.bytes(
          raw,
          200,
          headers: {'content-type': 'image/png'},
        );
      }
      return response(row(photo: true));
    });
    addTearDown(client.close);
    final s = source(client, g);
    final a = await s.open();
    expect(await s.avatar(a, await s.profile(a, 12)), raw);
  });
  test('SW in-flight session change rejects response', () async {
    final g = makeGuard();
    final client = MockClient((_) async {
      g.markSignedOut();
      return page([row()]);
    });
    addTearDown(client.close);
    final s = source(client, g);
    final a = await s.open();
    await expectLater(s.search(a), throwsStateError);
  });
  testWidgets('SW 350ms debounce and stale cards cannot be selected', (
    tester,
  ) async {
    final g = makeGuard();
    final calls = <String?>[];
    final client = MockClient((req) async {
      expect(req.url.path, root);
      calls.add(req.url.queryParameters['q']);
      return page([row(name: calls.length == 1 ? 'Amina' : 'Chinedu')]);
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(home: StaffDirectoryScreen(source: source(client, g))),
    );
    await tester.pumpAndSettle();
    expect(calls, [null]);
    await tester.enterText(
      find.byKey(const ValueKey('staff-directory-search')),
      'Ch',
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester
          .widget<ListTile>(
            find.descendant(
              of: find.byKey(const ValueKey('staff-card-12')),
              matching: find.byType(ListTile),
            ),
          )
          .onTap,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('staff-directory-search')),
      'Chinedu',
    );
    await tester.pump(const Duration(milliseconds: 349));
    expect(calls, [null]);
    await tester.pump(const Duration(milliseconds: 2));
    await tester.pumpAndSettle();
    expect(calls, [null, 'Chinedu']);
    expect(find.text('Chinedu Bello'), findsOneWidget);
  });
  testWidgets('SW colleague profile is read only and logout clears PHI', (
    tester,
  ) async {
    final g = makeGuard();
    final client = MockClient(
      (req) async => req.url.path == root ? page([row()]) : response(row()),
    );
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(home: StaffDirectoryScreen(source: source(client, g))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('staff-card-12')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('staff-profile-12')), findsOneWidget);
    expect(find.byKey(const ValueKey('staff-edit-own')), findsNothing);
    g.markSignedOut();
    await tester.pumpAndSettle();
    expect(find.text('Amina Bello'), findsNothing);
    expect(find.textContaining('Session or clinic changed'), findsOneWidget);
  });
  testWidgets('SW delayed old search cannot overwrite newer query', (
    tester,
  ) async {
    final g = makeGuard();
    final old = Completer<http.Response>();
    var oldStarted = false;
    final client = MockClient((req) async {
      final q = req.url.queryParameters['q'];
      if (q == 'Old') {
        oldStarted = true;
        return old.future;
      }
      return page([row(name: q ?? 'Initial')]);
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(home: StaffDirectoryScreen(source: source(client, g))),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('staff-directory-search')),
      'Old',
    );
    await tester.pump(const Duration(milliseconds: 351));
    await tester.pump();
    expect(oldStarted, isTrue);
    await tester.enterText(
      find.byKey(const ValueKey('staff-directory-search')),
      'New',
    );
    await tester.pump(const Duration(milliseconds: 351));
    await tester.pumpAndSettle();
    expect(find.text('New Bello'), findsOneWidget);
    old.complete(page([row(name: 'Old')]));
    await tester.pumpAndSettle();
    expect(find.text('Old Bello'), findsNothing);
    expect(find.text('New Bello'), findsOneWidget);
  });
}
