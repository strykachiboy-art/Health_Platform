import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_feature_frame.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_profile_screen.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_radiology_navigation.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f1_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _root='/api/v1/access-control/support-profile';
AuthSessionState session(String role)=>AuthSessionState.ready(AuthTokenResponse(accessToken:'access',refreshToken:'refresh',userId:8,role:role,clinicContextId:7,tenantId:'12345678-1234-1234-1234-123456789012'));
http.Response envelope(Object? data)=>http.Response(jsonEncode({'success':true,'data':data}),200,headers:{'content-type':'application/json'});
http.Response answer(String path)=>switch(path){
  '$_root/me'=>envelope({'staff_id':11,'designation':'restricted_support','department_id':null,'grants':[]}),
  '$_root/me/profile'=>envelope({'user_id':8,'staff_id':11,'clinic_id':7,'role':supportRole,'email':'synthetic@example.com','first_name':'Ada','last_name':'Obi','phone':null}),
  '$_root/me/notifications'=>envelope({'unread_count':2,'content_available':false}),
  '$_root/me/devices'=>envelope({'items':[]}),
  _=>throw StateError('Unexpected route: $path'),
};
// Keep widget tests on a deterministic in-memory streamed transport. The
// real SupportProfileSource still consumes and validates every response.
class _WidgetSupportClient extends http.BaseClient {
  _WidgetSupportClient(this.paths);
  final List<String> paths;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request.method, 'GET');
    expect(request.followRedirects, isFalse);
    expect(request.headers['authorization'], 'Bearer access');
    expect(request.headers['cache-control'], 'no-store');
    paths.add(request.url.path);
    final response = answer(request.url.path);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}

// An indeterminate progress indicator can keep pumpAndSettle alive forever.
// Await verified content, not the absence of animation. A real-async yield
// lets streamed transport work finish even if it leaves the fake-clock zone.
Future<void> _pumpUntil(WidgetTester tester, bool Function() ready,
    String reason) async {
  for (var frame = 0; frame < 200; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (ready()) return;
    await tester.runAsync(() => Future<void>.delayed(
      const Duration(milliseconds: 10),
    ));
  }
  expect(ready(), isTrue, reason: reason);
}

bool _workspaceReady() =>
    find.byType(SupportProfileScreen).evaluate().length == 1 &&
    find.text('Restricted support').evaluate().length == 1 &&
    find.byType(LinearProgressIndicator).evaluate().isEmpty;

void main(){
  if (supportAssignedRadiologyStaged) {
    testWidgets('UI28 support worklist is reachable but specialist paths remain denied', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      addTearDown(guard.dispose);
      final paths = <String>[];
      final client = _WidgetSupportClient(paths);
      addTearDown(client.close);
      final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example'), client: client);
      addTearDown(api.close);
      Future<AuthSessionState> load() async => session(supportRole);
      final router = createAppRouter(
        healthDataSource: BackendHealthRemoteDataSource(apiClient: api),
        loginScreen: const Scaffold(body: Text('Login sentinel')),
        loadHomeSession: load,
        dashboardDataSource: DashboardRemoteDataSource(apiClient: api, loadSession: load, sessionNavigationGuard: guard),
        sessionNavigationGuard: guard,
      );
      addTearDown(router.dispose);
      tester.view.physicalSize = const Size(1440, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await _pumpUntil(tester, _workspaceReady, 'Support profile must load');
      final entry = find.byKey(const ValueKey('ui28-support-assigned-radiology'));
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await _pumpUntil(tester,
          () => find.byType(Rad01F1Workspace).evaluate().length == 1,
          'The existing assigned worklist must actually mount');
      // A pushed page can retain its underlying declarative match-list URI.
      // Check the exact matched location on the live frame owning this child.
      final worklist = find.byType(Rad01F1Workspace);
      final worklistFrame = find.ancestor(
        of: worklist, matching: find.byType(AuthenticatedFeatureFrame),
      );
      expect(worklistFrame, findsOneWidget);
      expect(tester.widget<AuthenticatedFeatureFrame>(worklistFrame).location,
          supportAssignedRadiologyPath);
      expect(find.byKey(const ValueKey('ui28-support-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('p22-feature-shell')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('ui28-support-back')));
      await _pumpUntil(tester, _workspaceReady, 'Return to support profile');
      for (final path in [
        '/rad01-f1?clinic=9', '/rad01-f1#unsafe',
        '/rad01-f1/consultation/4/7', '/radiology',
        '/radiology-staged/7', '/rad01-f3/copies', '/patients/4',
      ]) {
        router.go(path);
        await tester.pump();
        await _pumpUntil(tester, () => _workspaceReady() &&
            router.routerDelegate.currentConfiguration.uri.path == '/support-profile',
            'Denied route must return to dedicated support profile: $path');
        expect(find.byType(Rad01F1Workspace), findsNothing);
      }
      router.go(supportAssignedRadiologyPath);
      await _pumpUntil(tester,
          () => find.byType(Rad01F1Workspace).evaluate().length == 1,
          'Exact assigned route is available');
      expect(router.routerDelegate.currentConfiguration.uri.path,
          supportAssignedRadiologyPath);
      expect(find.byKey(const ValueKey('ui28-support-back')), findsOneWidget);
      guard.invalidate();
      await _pumpUntil(tester,
          () => find.text('Login sentinel').evaluate().length == 1 &&
              find.byType(Rad01F1Workspace).evaluate().isEmpty,
          'Sign out destroys the acquisition child');
      expect(paths.every((path) => path.startsWith('$_root/me')), isTrue);
    });
  }
  testWidgets('F1 support session deep links land only in the dedicated workspace',(tester) async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final paths=<String>[];final client=_WidgetSupportClient(paths);addTearDown(client.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);addTearDown(api.close);
    Future<AuthSessionState> load()async=>session(supportRole);
    final router=createAppRouter(healthDataSource:BackendHealthRemoteDataSource(apiClient:api),loginScreen:const Scaffold(body:Text('Login sentinel')),loadHomeSession:load,dashboardDataSource:DashboardRemoteDataSource(apiClient:api,loadSession:load,sessionNavigationGuard:guard),sessionNavigationGuard:guard);
    addTearDown(router.dispose);
    tester.view.physicalSize=const Size(1200,1600);tester.view.devicePixelRatio=1;addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp.router(routerConfig:router));
    await _pumpUntil(tester, () => _workspaceReady() && router.routerDelegate.currentConfiguration.uri.path == '/support-profile', 'Initial verified support workspace must load');
    for(final path in ['/patients','/notifications','/account','/support-administration','/home']){
      router.go(path);
      await tester.pump();
      await _pumpUntil(tester, () => _workspaceReady() && router.routerDelegate.currentConfiguration.uri.path == '/support-profile', 'Deep link must resolve to verified support workspace: $path');
      expect(find.byType(SupportProfileScreen),findsOneWidget,reason:path);
    }
    expect(paths,isNotEmpty);expect(paths.every((p)=>p.startsWith('$_root/me')),isTrue);
    expect(paths.toSet(), {'$_root/me','$_root/me/profile','$_root/me/notifications','$_root/me/devices'});
    expect(find.text('Restricted support'),findsOneWidget);
    guard.invalidate();
    await _pumpUntil(tester, () => find.byType(SupportProfileScreen).evaluate().isEmpty && find.text('Login sentinel').evaluate().length == 1, 'Invalidated session must leave support workspace');
    expect(find.byType(SupportProfileScreen),findsNothing);expect(find.text('Login sentinel'),findsOneWidget);
  });
  testWidgets('F1 retired cached role reaches only explicit session recovery',(tester) async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);var calls=0;
    final client=MockClient((_)async{calls++;throw StateError('Unexpected HTTP');});addTearDown(client.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);addTearDown(api.close);
    Future<AuthSessionState> load()async=>session('other');
    final router=createAppRouter(healthDataSource:BackendHealthRemoteDataSource(apiClient:api),loginScreen:const Scaffold(body:Text('Login sentinel')),loadHomeSession:load,dashboardDataSource:DashboardRemoteDataSource(apiClient:api,loadSession:load,sessionNavigationGuard:guard),sessionNavigationGuard:guard);
    addTearDown(router.dispose);await tester.pumpWidget(MaterialApp.router(routerConfig:router));await tester.pumpAndSettle();router.go('/patients');await tester.pumpAndSettle();expect(find.text('Login sentinel'),findsOneWidget);expect(calls,0);
  });
  testWidgets('F1 signed out support deep links cannot open any support screen',(tester) async {
    final guard=SessionNavigationGuard();addTearDown(guard.dispose);var calls=0;
    final client=MockClient((_)async{calls++;throw StateError('Unexpected HTTP');});addTearDown(client.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);addTearDown(api.close);
    Future<AuthSessionState> load()async=>const AuthSessionState.signedOut();
    final router=createAppRouter(healthDataSource:BackendHealthRemoteDataSource(apiClient:api),loginScreen:const Scaffold(body:Text('Login sentinel')),loadHomeSession:load,dashboardDataSource:DashboardRemoteDataSource(apiClient:api,loadSession:load,sessionNavigationGuard:guard),sessionNavigationGuard:guard);
    addTearDown(router.dispose);await tester.pumpWidget(MaterialApp.router(routerConfig:router));
    for(final path in ['/support-profile','/support-administration']){router.go(path);await tester.pumpAndSettle();expect(find.text('Login sentinel'),findsOneWidget);expect(find.byType(SupportProfileScreen),findsNothing);}expect(calls,0);
  });
  testWidgets('F1 mounted workspace clears sensitive state on guard invalidation',(tester) async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final paths=<String>[];final client=_WidgetSupportClient(paths);addTearDown(client.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);addTearDown(api.close);
    tester.view.physicalSize=const Size(1200,1600);tester.view.devicePixelRatio=1;addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final source=SupportProfileSource(api,()async=>session(supportRole),guard);
    await tester.pumpWidget(MaterialApp(home:SupportProfileScreen(source:source,administrative:false)));
    await _pumpUntil(tester, () => _workspaceReady() && find.text('Unread: 2').evaluate().length == 1, 'Verified profile and unread count must load before invalidation');
    expect(paths.toSet(), {'$_root/me','$_root/me/profile','$_root/me/notifications','$_root/me/devices'});
    expect(find.text('Restricted support'),findsOneWidget);expect(find.text('Unread: 2'),findsOneWidget);
    guard.invalidate();await tester.pump();
    expect(find.text('Restricted support'),findsNothing);expect(find.text('Unread: 2'),findsNothing);expect(find.text('Session changed. Refresh or sign in again.'),findsOneWidget);
  });
  testWidgets('F1 late workspace response never restores invalidated data',(tester) async {
    final guard=SessionNavigationGuard()..markSessionAvailable();addTearDown(guard.dispose);
    final pending=Completer<http.Response>();var began=false;final client=MockClient((r){began=true;return pending.future;});addTearDown(client.close);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);addTearDown(api.close);
    tester.view.physicalSize=const Size(1200,1600);tester.view.devicePixelRatio=1;addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final source=SupportProfileSource(api,()async=>session(supportRole),guard);
    await tester.pumpWidget(MaterialApp(home:SupportProfileScreen(source:source,administrative:false)));await tester.pump();expect(began,isTrue);
    guard.invalidate();pending.complete(answer('$_root/me'));await tester.pumpAndSettle();expect(find.text('Restricted support'),findsNothing);
  });
}
