import 'dart:async';
import 'dart:convert';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_history.dart';
import 'package:clinic_system_pro/features/dashboard/presentation/dashboard_history_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _tenant='d68603b0-7b60-4d0c-8732-e4d10d083155';
AuthTokenResponse _session(String role,{int? clinic=3,int user=10,String token='dash-test'})=>AuthTokenResponse(accessToken:token,refreshToken:'refresh-test',userId:user,role:role,clinicContextId:clinic,tenantId:role=='super_admin'?null:_tenant);
Map<String,dynamic> _period(String d)=>{'date_from':d,'date_to':d,'days':1};
Map<String,dynamic> _metric(String key,{String? currency})=>{
  'key':key,'label':key,'source':'verified.event','kind':'recorded_event','currency':currency,
  'current':currency==null?3:'9007199254740993.123',
  'previous':currency==null?1:'0.000','difference':currency==null?2:'9007199254740993.123',
  'change_percent':currency==null?'200.00':null,
  'current_series':[{'date_from':'2026-12-13','date_to':'2026-12-13','days':1,'value':currency==null?3:'9007199254740993.123'}],
  'previous_series':[{'date_from':'2026-12-12','date_to':'2026-12-12','days':1,'value':currency==null?1:'0.000'}],
};
Map<String,dynamic> _data(String role,{int? clinic=3,String preset='today'})=>{
  'schema_version':1,'role':role,'clinic_id':clinic,'timezone':'Africa/Lagos','preset':preset,
  'current_period':_period('2026-12-13'),'previous_period':_period('2026-12-12'),
  'comparison':'immediately_preceding_equal_calendar_days','as_of_utc':'2026-12-13T13:30:00+00:00',
  'current_period_includes_partial_day':true,'coverage':'retained_records_only_not_point_in_time_snapshots',
  'metrics':[for(final key in historyRoleMetrics[role]!) _metric(key)],'unavailable':['historical_occupancy'],
};
Map<String,dynamic> _envelope(Map<String,dynamic> data)=>{'success':true,'data':data};
DashboardHistory _parse(Map<String,dynamic> data,{String role='admin',int? clinic=3,String preset='today',DateTime? from,DateTime? to})=>DashboardHistory.fromEnvelope(_envelope(data),role:role,clinicId:clinic,preset:preset,dateFrom:from,dateTo:to);
DashboardRemoteDataSource _source(MockClient mock,SessionNavigationGuard guard,{String role='admin',Future<AuthSessionState> Function()? loader})=>DashboardRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:mock),loadSession:loader??() async=>AuthSessionState.ready(_session(role)),sessionNavigationGuard:guard);
SessionNavigationGuard _guard(){final g=SessionNavigationGuard()..markSessionAvailable();addTearDown(g.dispose);return g;}
http.Response _response(Map<String,dynamic> d)=>http.Response(jsonEncode(_envelope(d)),200);

void main(){
  test('DEF-F1 expanded request opts in and validates full role scope',() async{
    final g=_guard();
    final mock=MockClient((request) async{
      expect(request.method,'GET');
      expect(request.url.queryParameters,{'preset':'today','detail':'expanded'});
      final d=_data('admin');
      d['detail']='expanded';
      d['refresh_revision']=List.filled(64,'a').join();
      d['metrics']=[for(final key in historyExpectedKeys('admin',expanded:true)) _metric(key)];
      return _response(d);
    });addTearDown(mock.close);
    final model=await _source(mock,g).fetchHistory(expectedRole:'admin',expectedClinicId:3,expanded:true);
    expect(model.metrics.map((m)=>m.key).toSet(),historyExpectedKeys('admin',expanded:true));
  });
  testWidgets('DEF-F1 verified history remains during same-period refresh and clears on revocation',(tester) async{
    final g=_guard();final pending=Completer<http.Response>();var requests=0;
    final mock=MockClient((_) async{requests++;return requests==1?_response(_data('admin')):await pending.future;});
    addTearDown(mock.close);
    await tester.pumpWidget(MaterialApp(home:DashboardHistoryScreen(source:_source(mock,g),role:'admin',clinicId:3,guard:g)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsOneWidget);
    await tester.tap(find.byTooltip('Refresh analytics'));await tester.pump();await tester.pump(const Duration(milliseconds:50));
    expect(requests,2);
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsOneWidget);
    g.invalidate();pending.complete(_response(_data('admin')));await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsNothing);
    expect(find.byKey(const ValueKey('dash-hist-session-cleared')),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  group('DASH-HIST exact historical contract',(){
    for(final role in historyRoleMetrics.keys){
      test('$role accepts only its reviewed metric set',(){
        final clinic=role=='super_admin'?null:3;
        final model=_parse(_data(role,clinic:clinic),role:role,clinic:clinic);
        expect(model.metrics.map((m)=>m.key).toSet(),historyRoleMetrics[role]);
        expect(model.current.days,1);
      });
    }
    test('unsupported and unbound roles unavailable',(){
      expect(historyAvailableFor('support_staff',3),isFalse);
      expect(historyAvailableFor('admin',null),isFalse);
      expect(historyAvailableFor('super_admin',3),isFalse);
      expect(historyAvailableFor('super_admin',null),isTrue);
    });
    test('different clinic, role and preset rejected',(){
      expect(()=>_parse(_data('admin',clinic:9)),throwsFormatException);
      expect(()=>_parse(_data('doctor')),throwsFormatException);
      expect(()=>_parse(_data('admin',preset:'yesterday')),throwsFormatException);
    });
    test('custom dates must match readback',(){
      final d=_data('admin',preset:'custom');
      expect(_parse(d,preset:'custom',from:DateTime(2026,12,13),to:DateTime(2026,12,13)).current.days,1);
      expect(()=>_parse(d,preset:'custom',from:DateTime(2026,12,12),to:DateTime(2026,12,13)),throwsFormatException);
    });
    test('cross-role metrics and duplicate keys rejected',(){
      final d=_data('admin');final metrics=d['metrics'] as List<dynamic>;
      metrics.add(_metric('notes_signed'));expect(()=>_parse(d),throwsFormatException);
      metrics.removeLast();metrics.add(metrics.first);expect(()=>_parse(d),throwsFormatException);
    });
    test('gaps and inconsistent totals rejected',(){
      final d=_data('admin');final m=(d['metrics'] as List<dynamic>).first as Map<String,dynamic>;
      m['current_series']=<dynamic>[];expect(()=>_parse(d),throwsFormatException);
      m['current_series']=[{'date_from':'2026-12-13','date_to':'2026-12-13','days':1,'value':2}];expect(()=>_parse(d),throwsFormatException);
    });
    test('exact money strings and separate currencies',(){
      final d=_data('accountant');(d['metrics'] as List<Map<String,dynamic>>).addAll(<Map<String,dynamic>>[_metric('successful_payments_NGN',currency:'NGN'),_metric('successful_payments_USD',currency:'USD')]);
      final money=_parse(d,role:'accountant').metrics.where((m)=>m.currency!=null).toList();
      expect(money.map((m)=>m.currency),['NGN','USD']);
      expect(money.first.current.text,'9007199254740993.123');
      expect(money.first.changePercent,isNull);
    });
    test('money numbers cannot be coerced from double',(){
      final d=_data('accountant');final m=_metric('successful_payments_NGN',currency:'NGN')..['current']=1.0;
      (d['metrics'] as List<dynamic>).add(m);expect(()=>_parse(d,role:'accountant'),throwsFormatException);
    });
    test('same-length contiguous comparison required',(){
      final d=_data('admin')..['previous_period']=_period('2026-12-11');expect(()=>_parse(d),throwsFormatException);
    });
    test('invalid dates and schema rejected',(){
      final d=_data('admin')..['current_period']=_period('2026-02-30');expect(()=>_parse(d),throwsFormatException);
      expect(()=>_parse(_data('admin')..['schema_version']=2),throwsFormatException);
    });
  });
  test('authenticated GET uses exact calendar dates',() async{
    final g=_guard();final mock=MockClient((request) async{
      expect(request.method,'GET');expect(request.url.path,'/api/v1/dashboard/history');
      expect(request.url.queryParameters,{'preset':'custom','date_from':'2026-12-13','date_to':'2026-12-13'});
      expect(request.headers['authorization'],'Bearer dash-test');return _response(_data('admin',preset:'custom'));
    });addTearDown(mock.close);
    final model=await _source(mock,g).fetchHistory(expectedRole:'admin',expectedClinicId:3,preset:'custom',dateFrom:DateTime(2026,12,13),dateTo:DateTime(2026,12,13));
    expect(model.role,'admin');
  });
  test('invalid range or support role sends no request',() async{
    final g=_guard();var calls=0;final mock=MockClient((_) async{calls++;return http.Response('{}',500);});addTearDown(mock.close);
    await expectLater(_source(mock,g).fetchHistory(expectedRole:'admin',expectedClinicId:3,preset:'custom',dateFrom:DateTime(2026,12,13),dateTo:DateTime(2026,12,12)),throwsArgumentError);
    await expectLater(_source(mock,g,role:'support_staff').fetchHistory(expectedRole:'support_staff',expectedClinicId:3),throwsA(isA<DashboardSessionMismatchException>()));expect(calls,0);
  });
  test('changed user or token during request discards data',() async{
    final g=_guard();var current=_session('admin');
    final mock=MockClient((_) async{current=_session('admin',user:99,token:'new');return _response(_data('admin'));});addTearDown(mock.close);
    await expectLater(_source(mock,g,loader:() async=>AuthSessionState.ready(current)).fetchHistory(expectedRole:'admin',expectedClinicId:3),throwsA(isA<DashboardSessionMismatchException>()));
  });
  test('revoked navigation during request discards data',() async{
    final g=_guard();final mock=MockClient((_) async{g.invalidate();return _response(_data('admin'));});addTearDown(mock.close);
    await expectLater(_source(mock,g).fetchHistory(expectedRole:'admin',expectedClinicId:3),throwsA(isA<DashboardSessionMismatchException>()));
  });
  testWidgets('history view shows dates and clears immediately on invalidation',(tester) async{
    final g=_guard();final mock=MockClient((_) async=>_response(_data('admin')));addTearDown(mock.close);
    await tester.pumpWidget(MaterialApp(home:DashboardHistoryScreen(source:_source(mock,g),role:'admin',clinicId:3,guard:g)));await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsOneWidget);
    expect(find.byKey(const ValueKey('dash-hist-metric-patients_registered')),findsOneWidget);
    g.invalidate();await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-session-cleared')),findsOneWidget);
    expect(find.byKey(const ValueKey('dash-hist-metric-patients_registered')),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('history view fails closed on foreign response',(tester) async{
    final g=_guard();final mock=MockClient((_) async=>_response(_data('admin',clinic:9)));addTearDown(mock.close);
    await tester.pumpWidget(MaterialApp(home:DashboardHistoryScreen(source:_source(mock,g),role:'admin',clinicId:3,guard:g)));await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-error')),findsOneWidget);
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('late response after session invalidation never renders',(tester) async{
    final g=_guard();final response=Completer<http.Response>();final mock=MockClient((_)=>response.future);addTearDown(mock.close);
    await tester.pumpWidget(MaterialApp(home:DashboardHistoryScreen(source:_source(mock,g),role:'admin',clinicId:3,guard:g)));await tester.pump();
    g.invalidate();response.complete(_response(_data('admin')));await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dash-hist-session-cleared')),findsOneWidget);
    expect(find.byKey(const ValueKey('dash-hist-zone')),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
