import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:clinic_system_pro/features/auth/presentation/password_recovery_screens.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_feature_frame.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_models.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_read_actions.dart';
import 'package:clinic_system_pro/features/notifications/data/notification_remote_data_source.dart';
import 'package:clinic_system_pro/features/notifications/presentation/notification_inbox_screen.dart';
import 'package:clinic_system_pro/features/notifications/presentation/staged_notification_panel.dart';
import 'package:clinic_system_pro/features/shared_application/presentation/shared_application_layout.dart';

import '../notifications/notification_inbox_widget_test.dart' as receipts;

void _viewport(WidgetTester tester, double width, {double height = 900}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
}

Future<AuthSessionState> _session() async => const AuthSessionState.ready(
  AuthTokenResponse(
    accessToken: 'synthetic-access',
    refreshToken: 'synthetic-refresh',
    userId: 41,
    clinicContextId: 3,
    role: 'doctor',
  ),
);

class _CountSource extends NotificationRemoteDataSource {
  _CountSource(ApiClient api, SessionNavigationGuard guard)
      : super(apiClient: api, sessionNavigationGuard: guard, loadSession: _session);

  int reads = 0;
  int total = 4;
  Completer<ClinicNotificationPage>? pending;
  @override
  Future<ClinicNotificationPage> list({
    int page = 1, int perPage = 20, bool unreadOnly = false,
  }) async {
    expectSync(unreadOnly, isTrue);
    expectSync(perPage, 1);
    reads++;
    final delayed = pending;
    if (delayed != null) return delayed.future;
    return ClinicNotificationPage(items: [], page: 1, perPage: 1,
      total: total, pages: total, hasNext: total > 1, hasPrev: false);
  }
}

void main() {
  setUp(() {
    expect(sharedApplicationStaged, isTrue);
  });

  testWidgets('adaptive account sections preserve entered text when resizing', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    _viewport(tester, 1440);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: SharedApplicationSplit(
        primary: SharedApplicationPanel(title: 'Identity', icon: Icons.person_outline,
          children: [Text('Verified identity')]),
        secondary: SharedApplicationPanel(title: 'Clinic', icon: Icons.business_outlined,
          children: [TextField(key: ValueKey('clinic-input'))]),
      )),
    )));
    final split = find.byKey(const ValueKey('ui25-adaptive-split'));
    expect(tester.widget<Flex>(split).direction, Axis.horizontal);
    await tester.enterText(find.byKey(const ValueKey('clinic-input')), '3');
    _viewport(tester, 390);
    await tester.pumpAndSettle();
    expect(tester.widget<Flex>(split).direction, Axis.vertical);
    expect(find.text('3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recovery supports eligible Google patients without revealing account existence', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    _viewport(tester, 1440);
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expectSync(request.url.path, '/api/v1/auth/password-reset/request');
      return http.Response(jsonEncode({'success': true}), 202);
    });
    addTearDown(client.close);
    final source = AuthRemoteDataSource(apiClient: ApiClient(
      config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true),
      client: client,
    ));
    await tester.pumpWidget(MaterialApp(home: ForgotPasswordScreen(authRemoteDataSource: source)));
    expect(find.textContaining('registered with Google'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('auth-r01-forgot-email')), 'patient@example.test');
    await tester.tap(find.byKey(const ValueKey('auth-r01-forgot-submit')));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.textContaining('If an eligible account exists'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('auth-r01-forgot-submit'))).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide inbox selects metadata then verifies the detail, revocation clears it', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    _viewport(tester, 1440);
    var reads = 0;
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/notifications/')) {
        return http.Response(jsonEncode(receipts.listing()), 200);
      }
      reads++;
      return http.Response(jsonEncode({'success': true, 'data': receipts.record()}), 200);
    });
    addTearDown(client.close);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = receipts.sourceFor(client, guard);
    await tester.pumpWidget(MaterialApp(home: NotificationInboxScreen(
      source: source, actions: NotificationReadActions(source), enableCategoryFilter: true,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('p24a-notification-5')));
    await tester.pumpAndSettle();
    expect(reads, 0);
    expect(find.text('Appointment at clinic on Thursday'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ui25-open-notification-detail')));
    await tester.pumpAndSettle();
    expect(reads, greaterThanOrEqualTo(1));
    expect(find.text('Appointment at clinic on Thursday'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Appointment at clinic on Thursday'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('verified badge uses one reader with chat disabled and rejects a delayed old-session count', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example.test'),
      client: MockClient((_) async => throw StateError('No real HTTP')));
    final source = _CountSource(api, guard);
    final hints = ValueNotifier<int>(0);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StagedNotificationPanel(
      source: source, chat: null, openInbox: () {},
      openCall: (_, _) => fail('Chat disabled'),
      refreshHints: hints,
      child: const SharedNotificationIcon(),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('4'), findsOneWidget);
    expect(source.reads, 1);
    final delayed = Completer<ClinicNotificationPage>();
    source.pending = delayed;
    hints.value++;
    await tester.pump();
    guard.invalidate();
    await tester.pump();
    delayed.complete(ClinicNotificationPage(items: [], page: 1, perPage: 1,
      total: 9, pages: 9, hasNext: true, hasPrev: false));
    await tester.pumpAndSettle();
    expect(find.text('9'), findsNothing);
    expect(find.text('4'), findsNothing);
    expect(find.text('—'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    hints.dispose();
    guard.dispose();
    api.close();
  });

  testWidgets('offline bell hides a previously verified count, zero is distinct from unknown', (tester) async {
    Widget surface(bool online, int? count) => MaterialApp(home: Scaffold(
      body: SharedConnectivityScope(online: online, child: SharedUnreadScope(
        count: count, child: const SharedNotificationIcon(),
      )),
    ));
    await tester.pumpWidget(surface(true, 0));
    expect(find.text('0'), findsOneWidget);
    await tester.pumpWidget(surface(false, 0));
    expect(find.text('0'), findsNothing);
    expect(find.text('—'), findsOneWidget);
    await tester.pumpWidget(surface(true, null));
    expect(find.text('—'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('global bell opens inbox without destroying existing draft, then closes on back', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    _viewport(tester, 1440);
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final router = GoRouter(initialLocation: '/work', routes: [
      ShellRoute(
        builder: (_, state, child) => AuthenticatedFeatureFrame(
          location: state.uri.path, loadSession: _session,
          sessionNavigationGuard: guard, child: child,
        ),
        routes: [
          GoRoute(path: '/work', builder: (_, _) => const Scaffold(
            body: TextField(key: ValueKey('workflow-draft')),
          )),
          GoRoute(path: '/notifications', builder: (_, _) => const Scaffold(
            body: Text('Inbox route'),
          )),
        ],
      ),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('workflow-draft')), 'Draft');
    await tester.tap(find.byKey(const ValueKey('csp-global-notifications')));
    await tester.pumpAndSettle();
    expect(find.text('Inbox route'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Draft'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Draft'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
