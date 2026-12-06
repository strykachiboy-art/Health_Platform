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
import 'package:clinic_system_pro/features/ambulance/presentation/operational_ambulance_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';

class _Transport extends http.BaseClient {
  _Transport(this.handle);
  final http.Response Function(http.Request) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final reply=handle(request as http.Request);
    return SynchronousFuture(http.StreamedResponse(Stream<List<int>>.fromIterable([reply.bodyBytes]),reply.statusCode,contentLength:reply.bodyBytes.length,request:request));
  }
}

void main() {
  testWidgets('receiving nurse reads own team, no raw IDs, session invalidation clears names', (tester) async {
    expect(ambulanceOperationalStaged,isTrue);
    debugDefaultTargetPlatformOverride=TargetPlatform.windows;
    try {
    tester.view.devicePixelRatio=1;tester.view.physicalSize=const Size(1000,1400);
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    const channel=MethodChannel('clinic_system_pro/protected_media');
    final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,(call) => SynchronousFuture<Object?>(true));
    final guard=SessionNavigationGuard()..markSessionAvailable();
    var reads=0;
    final transport=_Transport((r) {
      expect(r.method,'GET');expect(r.url.path,'/api/v1/ambulance/trips/9/operational-team');reads++;
      return http.Response(jsonEncode({'success':true,'data':{'trip_id':9,'clinic_id':3,'version':1,'status':'en_route_to_destination','driver_id':20,'paramedic_id':21,'members':[{'staff_id':12,'position':'lead_doctor','label':'Doctor A','eligible':true},{'staff_id':13,'position':'dispatcher','label':'Dispatcher B','eligible':true},{'staff_id':14,'position':'receiving_nurse','label':'Nurse C','eligible':true}],'milestones':{'approaching_at':null,'arrived_at':100,'handed_over_at':null}}}),200);
    });
    addTearDown(() {guard.dispose();transport.close();messenger.setMockMethodCallHandler(channel,null);debugDefaultTargetPlatformOverride=null;});
    final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:transport),loadSession:() => SynchronousFuture(const AuthSessionState.ready(AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:11,role:'nurse',clinicContextId:3,tenantId:'synthetic'))),sessionNavigationGuard:guard);
    await tester.pumpWidget(MaterialApp(home:OperationalAmbulanceWorkspace(read:read,tripId:9,transport:transport)));
    for(var i=0;i<120 && find.text('Current server team loaded.').evaluate().isEmpty;i++) {
      await tester.pump(const Duration(milliseconds:16));
      await tester.runAsync(() async {await Future<void>.delayed(const Duration(milliseconds:5));});
    }
    await tester.pumpAndSettle();
    expect(reads,1);expect(find.text('Nurse C'),findsOneWidget);
    expect(find.text('Confirm clinical handover'),findsOneWidget);
    expect(find.text('Search and add staff'),findsNothing);
    expect(find.byType(TextField),findsNothing);
    guard.markSignedOut();await tester.pumpAndSettle();
    expect(find.text('Nurse C'),findsNothing);expect(find.text('Confirm clinical handover'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride=null;
    }
  });
}
