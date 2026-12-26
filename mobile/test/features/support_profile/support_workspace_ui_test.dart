import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/support_profile/data/support_profile_source.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_profile_screen.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support_profile_test.dart' as fixture;

class _Client extends http.BaseClient {
  _Client(this.reply);
  final http.Response Function(http.BaseRequest, String) reply;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = await request.finalize().bytesToString();
    final response = reply(request, body);
    return http.StreamedResponse(Stream<List<int>>.value(response.bodyBytes),
      response.statusCode, headers: response.headers, request: request);
  }
}

class _Rig {
  _Rig({this.role = supportRole, this.clinic = 7});
  final String role;
  final int? clinic;
  bool granted = true;
  bool deviceActive = true;
  bool failDevice = false;
  bool denyRecord = false;
  int reads = 0;
  int writes = 0;
  int version = 3;
  List<Map<String, Object>> policy = [];
  final guard = SessionNavigationGuard()..markSessionAvailable();
  final requests = <String>[];

  http.Response reply(http.BaseRequest request, String body) {
    expect(request.headers['authorization'], 'Bearer access');
    expect(request.followRedirects, isFalse);
    final path = request.url.path;
    requests.add(path);
    switch (path) {
      case '${fixture.root}/me':
        return fixture.ok(fixture.workspace(grants: granted
          ? [{'capability':'assets.review','record_id':9}] : []));
      case '${fixture.root}/me/profile':
        return fixture.ok(fixture.profile());
      case '${fixture.root}/me/notifications':
        return fixture.ok({'unread_count':2,'content_available':false});
      case '${fixture.root}/me/devices':
        return fixture.ok({'items':[fixture.device(active:deviceActive)]});
      case '${fixture.root}/records/assets.review/9':
        reads++;
        return denyRecord ? http.Response('',403) : fixture.ok(fixture.record());
      case '${fixture.root}/me/devices/6/deactivate':
        writes++;
        expect(request.method,'POST');
        expect(jsonDecode(body), {'reason':'Reviewed device'});
        if (failDevice) return http.Response('',503);
        deviceActive = false;
        return fixture.ok({'id':6,'is_active':false});
      case '${fixture.root}/catalogue':
        return fixture.ok(fixture.catalogue());
      case '${fixture.root}/staff/11':
        return fixture.ok(fixture.inspect(version:version,grants:policy));
      case '${fixture.root}/staff/11/classification':
        writes++;
        expect(request.method,'POST');
        expect(jsonDecode(body),{'department_id':4,'designation':'facilities_biomedical','reason':'Reviewed classification'});
        version++;
        return fixture.ok({'review_id':10,'token_version':version,'designation':'facilities_biomedical','department_id':4},201);
      case '${fixture.root}/staff/11/policy':
        writes++;
        expect(request.method,'PUT');
        expect(jsonDecode(body),{'review_id':10,'expected_token_version':version,
          'items':[],'reason':'Reviewed revocation'});
        policy=[];
        version++;
        return fixture.ok({'policy_id':15,'token_version':version,'grants':[]});
      case '${fixture.root}/legacy-reconciliation':
        return fixture.ok({'legacy_accounts':2,'legacy_memberships':3,
          'unassigned_legacy_accounts':1,'physical_retirement_ready':false});
      case '${fixture.root}/legacy-reconciliation/7':
        return fixture.ok({'legacy_accounts':1,'legacy_memberships':1,
          'clinic_id':7,'physical_retirement_ready':false});
      case '${fixture.root}/onboard':
        writes++;
        expect(request.method,'POST');
        expect(jsonDecode(body),{'clinic_id':7,'department_id':4,
          'email':'synthetic@example.com','password':'Synthetic-pass-123',
          'first_name':'Ada','last_name':'Obi','reason':'Reviewed hire'});
        return fixture.ok({'user_id':42,'staff_id':43,'role':supportRole,
          'token_version':0,'designation':'restricted_support','grants':[]},201);
      default:
        throw StateError('Unexpected route $path');
    }
  }
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i=0;i<200;i++) {
    await tester.pump(const Duration(milliseconds:16));
    if (ready()) return;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:10)));
  }
  expect(ready(),isTrue);
}

Future<_Rig> _mount(WidgetTester tester,{String role=supportRole,int? clinic=7,
    double width=1440, bool ivory=false, _Rig? rig}) async {
  final r=rig ?? _Rig(role:role,clinic:clinic);
  final client=_Client(r.reply);
  final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);
  addTearDown(r.guard.dispose);
  addTearDown(api.close);
  addTearDown(client.close);
  final source=SupportProfileSource(api,() async=>AuthSessionState.ready(fixture.actor(role,clinic)),r.guard);
  tester.view.devicePixelRatio=1;
  tester.view.physicalSize=Size(width,900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final graphite=ThemeData.dark();
  await tester.pumpWidget(MaterialApp(theme:ivory ? ivoryWorkspaceTheme(graphite) : graphite,
    home:SupportProfileScreen(source:source,administrative:role!=supportRole)));
  await _until(tester,()=>find.byType(LinearProgressIndicator).evaluate().isEmpty);
  expect(find.byType(SupportDesk),findsOneWidget);
  expect(tester.takeException(),isNull);
  return r;
}

Finder get _grant => find.byKey(const ValueKey('ui23-grant-assets.review:9'));
Finder get _profile => find.widgetWithText(ChoiceChip,'My profile & devices');
Finder _field(String label) => find.widgetWithText(TextField,label);
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
}
Future<void> _enter(WidgetTester tester, String label, String text) async {
  final field=_field(label);
  await tester.ensureVisible(field);
  await tester.enterText(field,text);
  await tester.pump();
}

void main() {
  testWidgets('UI23 staged dedicated route rejects clinical and generic notification deep links',(tester) async {
    final rig=_Rig();
    final client=_Client(rig.reply);
    final api=ApiClient(config:const BackendConfig(baseUrl:'https://clinic.example'),client:client);
    addTearDown(rig.guard.dispose);
    addTearDown(api.close);
    addTearDown(client.close);
    Future<AuthSessionState> load() async => AuthSessionState.ready(fixture.actor());
    final router=createAppRouter(
      healthDataSource:BackendHealthRemoteDataSource(apiClient:api),
      loginScreen:const Scaffold(body:Text('Login sentinel')),
      loadHomeSession:load,
      dashboardDataSource:DashboardRemoteDataSource(apiClient:api,loadSession:load,
        sessionNavigationGuard:rig.guard),
      sessionNavigationGuard:rig.guard);
    addTearDown(router.dispose);
    tester.view.physicalSize=const Size(1440,900);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp.router(routerConfig:router));
    await _until(tester,()=>_grant.evaluate().isNotEmpty);
    for(final path in ['/patients','/notifications','/account','/support-administration','/home']) {
      router.go(path);
      await tester.pump();
      await _until(tester,()=>_grant.evaluate().isNotEmpty &&
        router.routerDelegate.currentConfiguration.uri.path=='/support-profile');
      expect(find.byType(SupportDesk),findsOneWidget);
    }
    expect(rig.requests.every((p)=>p.startsWith('${fixture.root}/me')),isTrue);
  });

  testWidgets('UI23 compact record desk uses one scroll and verified details at desktop and mobile widths',(tester) async {
    final rig=await _mount(tester);
    expect(find.byType(SupportSplit),findsOneWidget);
    expect(find.text('Monitor'),findsNothing);
    expect(rig.reads,0);
    await _tap(tester,_grant);
    await _until(tester,()=>find.text('Monitor').evaluate().isNotEmpty);
    expect(rig.reads,1);
    for(final width in [1920.0,1280.0,1024.0,768.0,430.0,390.0,360.0]) {
      tester.view.physicalSize=Size(width,900);
      await tester.pump();
      expect(find.text('Monitor'),findsOneWidget);
      expect(find.byKey(const ValueKey('ui23-workspace-scroll')),findsOneWidget);
      expect(tester.takeException(),isNull,reason:'width $width');
    }
    expect(_grant,findsNothing);
    await _tap(tester,find.text('Back to records'));
    expect(_grant,findsOneWidget);
    expect(rig.reads,1);
  });

  testWidgets('UI23 Ivory verified profile and devices adapt without an inbox or edits',(tester) async {
    await _mount(tester,ivory:true);
    await _tap(tester,_profile);
    expect(find.text('Verified profile'),findsOneWidget);
    expect(find.text('Unread: 2'),findsOneWidget);
    expect(find.text('Registered devices'),findsOneWidget);
    expect(find.text('Edit profile'),findsNothing);
    expect(find.text('Notification history'),findsNothing);
    for(final width in [1920.0,1024.0,768.0,430.0,390.0,360.0]) {
      tester.view.physicalSize=Size(width,900);
      await tester.pump();
      expect(find.byType(SupportSplit),findsOneWidget);
      expect(tester.takeException(),isNull,reason:'width $width');
    }
  });

  testWidgets('UI23 refresh rechecks selected grant and retains verified detail',(tester) async {
    final rig=await _mount(tester);
    await _tap(tester,_grant);
    await _until(tester,()=>find.text('Monitor').evaluate().isNotEmpty);
    await _tap(tester,find.byTooltip('Refresh verified data'));
    await _until(tester,()=>find.text('Monitor').evaluate().isNotEmpty);
    expect(rig.reads,2);
    rig.granted=false;
    await _tap(tester,find.byTooltip('Refresh verified data'));
    await _until(tester,()=>find.text('No operational records are currently approved.').evaluate().isNotEmpty);
    expect(find.text('Monitor'),findsNothing);
    expect(rig.reads,2);
  });

  testWidgets('UI23 denied detail clears previous sensitive record',(tester) async {
    final rig=await _mount(tester);
    await _tap(tester,_grant);
    await _until(tester,()=>find.text('Monitor').evaluate().isNotEmpty);
    rig.denyRecord=true;
    await _tap(tester,_grant);
    await _until(tester,()=>find.text('Request unavailable. Refresh to verify current access.').evaluate().isNotEmpty);
    expect(find.text('Monitor'),findsNothing);
    expect(_grant,findsNothing);
  });

  testWidgets('UI23 invalidation clears profile identity and count',(tester) async {
    final rig=await _mount(tester);
    await _tap(tester,_profile);
    expect(find.text('Unread: 2'),findsOneWidget);
    rig.guard.invalidate();
    await tester.pump();
    expect(find.text('Unread: 2'),findsNothing);
    expect(find.text('synthetic@example.com'),findsNothing);
    expect(find.text('Session changed. Refresh or sign in again.'),findsOneWidget);
  });

  testWidgets('UI23 device reason and explicit confirmation precede exact write',(tester) async {
    final rig=await _mount(tester);
    await _tap(tester,_profile);
    await _tap(tester,find.text('Deactivate'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    expect(rig.writes,0);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Confirm')).onPressed,isNull);
    await _enter(tester,'Device deactivation audit reason','Reviewed device');
    await _tap(tester,find.text('Confirm'));
    await _until(tester,()=>find.text('Device deactivation confirmed.').evaluate().isNotEmpty);
    expect(rig.writes,1);
    expect(find.text('Deactivate'),findsNothing);
  });

  testWidgets('UI23 failed device write never replays or fabricates success',(tester) async {
    final rig=await _mount(tester,rig:_Rig()..failDevice=true);
    await _tap(tester,_profile);
    await _tap(tester,find.text('Deactivate'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    await _enter(tester,'Device deactivation audit reason','Reviewed device');
    await _tap(tester,find.text('Confirm'));
    await _until(tester,()=>find.text('Outcome not confirmed. Do not repeat this action; reconcile with the server first.').evaluate().isNotEmpty);
    expect(rig.writes,1);
    expect(find.text('Device deactivation confirmed.'),findsNothing);
    await _tap(tester,find.byTooltip('Refresh verified data'));
    await _until(tester,()=>find.text('Deactivate').evaluate().isNotEmpty);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton,'Deactivate')).onPressed,isNull);
    expect(rig.writes,1);
  });

  testWidgets('UI23 staff inspection is explicit; editing target clears reviewed policy',(tester) async {
    final rig=await _mount(tester,role:'admin');
    expect(find.text('Classification'),findsNothing);
    expect(_profile,findsNothing);
    await _enter(tester,'Support staff ID','11');
    await _tap(tester,find.text('Inspect staff policy'));
    await _until(tester,()=>find.text('Classification').evaluate().isNotEmpty);
    expect(find.text('Explicit record grants'),findsOneWidget);
    expect(rig.writes,0);
    await _enter(tester,'Support staff ID','12');
    expect(find.text('Classification'),findsNothing);
    expect(find.text('Explicit record grants'),findsNothing);
    expect(rig.writes,0);
  });

  testWidgets('UI23 classification requires audit reason and verified readback',(tester) async {
    final rig=await _mount(tester,role:'admin');
    await _enter(tester,'Support staff ID','11');
    await _tap(tester,find.text('Inspect staff policy'));
    await _until(tester,()=>find.text('Classification').evaluate().isNotEmpty);
    await _enter(tester,'Audit reason for classification or policy replacement','Reviewed classification');
    await _tap(tester,find.text('Review classification'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    expect(rig.writes,0);
    await _tap(tester,find.text('Confirm'));
    await _until(tester,()=>find.text('Classification confirmed. Prior grants cleared; support session must sign in again.').evaluate().isNotEmpty);
    expect(rig.writes,1);
  });

  testWidgets('UI23 exact proposed policy revocation requires confirmation and readback',(tester) async {
    final rig=await _mount(tester,role:'admin',rig:_Rig(role:'admin')
      ..policy=[{'capability':'assets.review','record_id':9}]);
    await _enter(tester,'Support staff ID','11');
    await _tap(tester,find.text('Inspect staff policy'));
    await _until(tester,()=>find.text('Explicit record grants').evaluate().isNotEmpty);
    expect(find.text('Current: 1 · Proposed: 1'),findsOneWidget);
    await _tap(tester,find.byTooltip('Remove grant'));
    expect(find.text('Current: 1 · Proposed: 0'),findsOneWidget);
    await _enter(tester,'Audit reason for classification or policy replacement','Reviewed revocation');
    await _tap(tester,find.text('Replace reviewed policy'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    expect(find.text('Revoke every current grant for Staff #11?'),findsOneWidget);
    expect(rig.writes,0);
    await _tap(tester,find.text('Confirm'));
    await _until(tester,()=>find.text('Policy confirmed. Older support sessions are revoked.').evaluate().isNotEmpty);
    expect(rig.writes,1);
    expect(find.text('Current: 0 · Proposed: 0'),findsOneWidget);
  });

  testWidgets('UI23 access revocation dismisses a pending device confirmation',(tester) async {
    final rig=await _mount(tester);
    await _tap(tester,_profile);
    await _tap(tester,find.text('Deactivate'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    await _enter(tester,'Device deactivation audit reason','Reviewed device');
    rig.guard.invalidate();
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds:350));
    expect(find.text('Confirm reviewed action'),findsNothing);
    expect(find.text('Synthetic device'),findsNothing);
    expect(rig.writes,0);
  });

  testWidgets('UI23 Super Admin census and onboarding remain separate from clinic grants',(tester) async {
    final rig=await _mount(tester,role:'super_admin',clinic:null,ivory:true);
    expect(find.text('Legacy role reconciliation'),findsOneWidget);
    expect(find.text('Explicit record grants'),findsNothing);
    expect(find.text('Inspect staff policy'),findsNothing);
    expect(rig.requests.contains('${fixture.root}/legacy-reconciliation'),isTrue);
    await _enter(tester,'Verified clinic ID','7');
    await _enter(tester,'Verified department ID','4');
    await _enter(tester,'First name','Ada');
    await _enter(tester,'Last name','Obi');
    await _enter(tester,'Email','synthetic@example.com');
    await _enter(tester,'Initial password (12–128 characters)','Synthetic-pass-123');
    await _enter(tester,'Audit reason','Reviewed hire');
    expect(tester.widget<TextField>(_field('Initial password (12–128 characters)')).obscureText,isTrue);
    await _tap(tester,find.text('Create restricted support account'));
    await _until(tester,()=>find.text('Confirm reviewed action').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds:350));
    expect(rig.writes,0);
    await _tap(tester,find.text('Confirm'));
    await _until(tester,()=>find.text('Confirmed onboarding receipt').evaluate().isNotEmpty);
    expect(rig.writes,1);
    expect(tester.widget<TextField>(_field('Initial password (12–128 characters)')).controller!.text,isEmpty);
  });

  testWidgets('UI23 selected clinic onboarding locks clinic input and uses scoped census',(tester) async {
    final rig=await _mount(tester,role:'super_admin',clinic:7,width:390);
    final input=tester.widget<TextField>(_field('Verified clinic ID'));
    expect(input.readOnly,isTrue);
    expect(input.controller!.text,'7');
    expect(rig.requests.contains('${fixture.root}/legacy-reconciliation/7'),isTrue);
    expect(rig.requests.contains('${fixture.root}/legacy-reconciliation'),isFalse);
    expect(tester.takeException(),isNull);
  });
}
