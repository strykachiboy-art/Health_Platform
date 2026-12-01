import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_call_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';

// Preserve the real scoped client's streamed-response parsing without relying
// on MockClient's additional request/response reconstruction in widget fake time.
class _FixtureTransport extends http.BaseClient {
  _FixtureTransport(this.handle);
  final http.Response Function(http.Request) handle;
  int sends = 0;
  int chunks = 0;
  String stage = 'not sent';

  String get diagnostics => 'HTTP sends=$sends chunks=$chunks stage=$stage';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends++;
    stage = "entered";
    if (request is! http.Request) {
      throw StateError('Expected an explicit HTTP request');
    }
    final reply = handle(request);
    stage = 'headers ready';
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([reply.bodyBytes]).map((chunk) {
        chunks++;
        stage = 'body consumed';
        return chunk;
      }),
      reply.statusCode,
      contentLength: reply.bodyBytes.length,
      headers: reply.headers,
      request: request,
    ));
  }
}

Future<void> _awaitText(WidgetTester tester, String text, String Function() diagnostics) async {
  final target = find.text(text);
  // Drain fake timers/microtasks and give real platform callbacks a turn.
  // Never pump inside runAsync; never perform actual network I/O here.
  for (var i = 0; i < 120 && target.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (target.evaluate().isEmpty) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
    }
  }
  expect(target, findsOneWidget, reason: 'Expected server/UI state: $text; '
      '${diagnostics()}; visible text: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).whereType<String>().join(" | ")}');
  await tester.pumpAndSettle();
}

void _desktopViewport(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1000, 1400);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  const protection=MethodChannel('clinic_system_pro/protected_media');
  testWidgets('assigned crew reviews then sends one call request; session loss clears controls',(tester) async {
    expect(chatFStaged,isTrue,reason:'Run this test with CSP_CHAT_F_STAGED=true');
    _desktopViewport(tester);
    debugDefaultTargetPlatformOverride=TargetPlatform.windows;
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var protectionChecks = 0;
    var sessionReads = 0;
    messenger.setMockMethodCallHandler(protection, (call) {
      protectionChecks++;
      expect(call.method, 'isProtected');
      return SynchronousFuture<Object?>(true);
    });
    final guard=SessionNavigationGuard()..markSessionAvailable();
    var calls=0;
    var reads=0;
    final transport=_FixtureTransport((request) {
      expect(request.headers['authorization'],'Bearer token');
      expect(request.followRedirects,isFalse);
      Map<String,dynamic> data;
      if(request.url.path=='/api/v1/ambulance/trips/9/call-team'){
        expect(request.method,'GET');
        reads++;
        data={'trip_id':9,'team_version':1,'er_staff_id':20,'dispatcher_staff_id':21,'requester_contact_available':true};
      } else {
        expect(request.url.path,'/api/v1/ambulance/trips/9/calls');
        expect(request.method,'POST');
        final b=jsonDecode(request.body) as Map<String,dynamic>;
        expect(b['target'],'er');expect(b['request_key'],isA<String>());calls++;
        data={'id':15,'clinic_id':3,'ambulance_trip_id':9,'kind':'call','media_kind':'audio','status':'ringing','my_status':'accepted','version':1};
      }
      return http.Response(jsonEncode({'success':true,'data':data}),200);
    });
    addTearDown((){guard.dispose();transport.close();messenger.setMockMethodCallHandler(protection,null);debugDefaultTargetPlatformOverride=null;});
    final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),loadSession:() { sessionReads++; return SynchronousFuture(const AuthSessionState.ready(AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:11,role:'driver',clinicContextId:3,tenantId:'synthetic'))); },sessionNavigationGuard:guard);
    await tester.pumpWidget(MaterialApp(home:AmbulanceCallWorkspace(read:read,tripId:9,transport:transport)));
    String diagnostics() => 'protection=$protectionChecks sessions=$sessionReads reads=$reads calls=$calls ${transport.diagnostics}';
    await _awaitText(tester, 'Current server call team loaded.', diagnostics);
    expect(reads, 1);
    expect(protectionChecks, greaterThanOrEqualTo(2));
    expect(transport.chunks, 1);
    expect(find.text('Call ER doctor'),findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Call ER doctor')).onPressed, isNotNull);
    expect(find.text('Call driver'),findsNothing);
    expect(find.text('Assign manual team'),findsNothing);
    await tester.ensureVisible(find.text('Call ER doctor'));
    await tester.tap(find.text('Call ER doctor'));await tester.pumpAndSettle();
    expect(calls,0);await tester.tap(find.text('Confirm'));
    await _awaitText(tester, 'Server confirmed the operation.', diagnostics);
    expect(transport.sends, 2);
    expect(transport.chunks, 2);
    expect(calls,1);expect(find.textContaining('Call #15'),findsOneWidget);
    guard.markSignedOut();await tester.pumpAndSettle();
    expect(find.text('Call ER doctor'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride=null;
  });
  for (final role in ['doctor','ambulance_dispatcher','admin','patient']) {
    testWidgets('role boundary for $role', (tester) async {
      _desktopViewport(tester);
      debugDefaultTargetPlatformOverride=TargetPlatform.windows;
      final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var protectionChecks = 0;
      var sessionReads = 0;
      messenger.setMockMethodCallHandler(protection, (call) {
        protectionChecks++;
        expect(call.method, 'isProtected');
        return SynchronousFuture<Object?>(true);
      });
      final guard=SessionNavigationGuard()..markSessionAvailable();
      var reads=0;
      final transport=_FixtureTransport((request) {
        expect(request.headers['authorization'],'Bearer token');
        expect(request.followRedirects,isFalse);
        expect(request.method,'GET');
        expect(request.url.path,'/api/v1/ambulance/trips/9/call-team');
        reads++;
        return http.Response(jsonEncode({'success':true,'data':{'trip_id':9,'team_version':1,'er_staff_id':20,'dispatcher_staff_id':21,'requester_contact_available':false}}),200);
      });
      addTearDown(() { guard.dispose(); transport.close(); messenger.setMockMethodCallHandler(protection,null); debugDefaultTargetPlatformOverride=null; });
      final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),loadSession:() { sessionReads++; return SynchronousFuture(AuthSessionState.ready(AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:11,role:role,clinicContextId:3,tenantId:'synthetic'))); },sessionNavigationGuard:guard);
      await tester.pumpWidget(MaterialApp(home:AmbulanceCallWorkspace(read:read,tripId:9,transport:transport)));
      await _awaitText(tester, role == 'patient'
          ? 'Session changed or protection unavailable. Reopen this workspace.'
          : 'Current server call team loaded.',
          () => 'protection=$protectionChecks sessions=$sessionReads reads=$reads ${transport.diagnostics}');
      expect(transport.chunks, role == 'patient' ? 0 : 1);
      expect(protectionChecks, role == 'patient' ? 0 : greaterThanOrEqualTo(2));
      expect(reads,role=='patient'?0:1);
      expect(find.text('Call ER doctor'),findsNothing);
      expect(find.text('Call driver'),['doctor','ambulance_dispatcher'].contains(role)?findsOneWidget:findsNothing);
      expect(find.text('Assign manual team'),['admin','ambulance_dispatcher'].contains(role)?findsOneWidget:findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride=null;
    });
  }
}
