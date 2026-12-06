import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/settings/presentation/clinic_settings_screen.dart';

import 'clinic_settings_remote_data_source_test.dart' as fixtures;

void main() {
  testWidgets('renders grouped chat policy controls and only saves after review', (tester) async {
    var raw = fixtures.settingsJson();
    var writes = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/departments')) return fixtures.departmentResponse();
      if (req.method == 'PATCH') {
        writes++;
        expect(req.url.queryParameters['expected_version'], '2');
        raw = {...raw, ...(jsonDecode(req.body) as Map<String, dynamic>), 'version': 3};
      }
      return fixtures.settingsResponse(raw);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: ClinicSettingsScreen(dataSource: fixtures.source(client, guard))));
    await tester.pumpAndSettle();
    expect(find.text('Communication permissions'), findsOneWidget);
    final toggle = find.byKey(const ValueKey('win10-chat-chat_enabled'));
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(writes, 0);
    final review = find.byKey(const ValueKey('win10-chat-review'));
    await tester.scrollUntilVisible(review, 300, scrollable: find.byType(Scrollable).first, maxScrolls: 30);
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Review clinic chat policy'), findsOneWidget);
    expect(find.text('Enable clinic chat: Disabled'), findsOneWidget);
    expect(writes, 0);
    await tester.tap(find.byKey(const ValueKey('win10-chat-confirm')));
    await tester.pumpAndSettle();
    expect(writes, 1);
    await tester.scrollUntilVisible(find.text('Server confirmed policy update and readback (v3).'), -300, scrollable: find.byType(Scrollable).first, maxScrolls: 30);
    await tester.pumpAndSettle();
    expect(find.text('Server confirmed policy update and readback (v3).'), findsOneWidget);
  });

  testWidgets('session invalidation removes editable clinic policy', (tester) async {
    final client = MockClient((req) async => req.url.path.endsWith('/departments') ? fixtures.departmentResponse() : fixtures.settingsResponse(fixtures.settingsJson()));
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    await tester.pumpWidget(MaterialApp(home: ClinicSettingsScreen(dataSource: fixtures.source(client, guard))));
    await tester.pumpAndSettle();
    expect(find.text('Communication permissions'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Clinic settings access locked. Sign in again.'), findsOneWidget);
    expect(find.byKey(const ValueKey('win10-chat-chat_enabled')), findsNothing);
  });
}
