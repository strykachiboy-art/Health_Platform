import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/routing/app_router.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/backend_health/data/backend_health_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/operational_ambulance_client.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_read_screen.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/operational_ambulance_workspace.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_read.dart';

const _config = BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true);
const _root = '/api/v1/ambulance/trips';
final _lead = {'staff_id':12, 'position':'lead_doctor', 'label':'Doctor A', 'eligible':true};
final _dispatcher = {'staff_id':13, 'position':'dispatcher', 'label':'Dispatcher B', 'eligible':true};
final _nurse = {'staff_id':14, 'position':'receiving_nurse', 'label':'Nurse C', 'eligible':true};

AuthSessionState _session(String role) => AuthSessionState.ready(AuthTokenResponse(
  accessToken:'token', refreshToken:'refresh', userId:11, role:role,
  clinicContextId:3, tenantId:'synthetic'));

http.Response _ok(Object data) => http.Response(jsonEncode({'success':true,'data':data}),200);

Map<String,dynamic> _tripTeam({
  int version = 1, int? arriving, int? handover,
  List<Map<String,Object>>? members,
}) => {
  'trip_id':9,'clinic_id':3,'version':version,'status':'en_route_to_destination',
  'driver_id':20,'paramedic_id':21,
  'members':members ?? [_lead,_dispatcher,_nurse],
  'milestones':{'approaching_at':null,'arrived_at':arriving,'handed_over_at':handover},
};

class _ExactTransport extends http.BaseClient {
  _ExactTransport(this.handle);
  final http.Response Function(http.Request) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final reply = handle(request as http.Request);
    return SynchronousFuture(http.StreamedResponse(
      Stream<List<int>>.fromIterable([reply.bodyBytes]), reply.statusCode,
      contentLength:reply.bodyBytes.length, request:request));
  }
}

Finder _key(String k) => find.byKey(ValueKey(k));
// Modal workflows may legitimately keep an indeterminate progress indicator
// active behind the dialog. Await the actual expected widget/state, with a
// bounded real-I/O yield and finite route animation, not global frame quiescence.
Future<void> _step(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds:16));
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds:3));
  });
  await tester.pump();
}

Future<void> _wait(WidgetTester tester, Finder finder) async {
  for (var i=0; i<200 && finder.evaluate().length != 1; i++) {
    await _step(tester);
  }
  expect(finder,findsOneWidget);
  await tester.pump(const Duration(milliseconds:300));
  await _step(tester);
  expect(finder,findsOneWidget);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _wait(tester,finder);
  await tester.ensureVisible(finder);
  await _step(tester);
  expect(finder.hitTestable(),findsOneWidget);
  await tester.tap(finder);
  // This is a bounded transition advance. Exact outcomes are asserted by the
  // calling test, including network-backed selectors, confirmation and readback.
  for (var i=0; i<8; i++) {
    await _step(tester);
  }
  await tester.pump(const Duration(milliseconds:250));
  await _step(tester);
}

void _windowsWidgetTest(String description, Future<void> Function(WidgetTester) body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      // Flutter verifies foundation debug invariants before addTearDown runs.
      // Reset the platform override inside this callback, including on failure.
      debugDefaultTargetPlatformOverride=null;
    }
  });
}
void _protect(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio=1; tester.view.physicalSize=size;
  debugDefaultTargetPlatformOverride=TargetPlatform.windows;
  const channel=MethodChannel('clinic_system_pro/protected_media');
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (_) => SynchronousFuture<Object?>(true));
  addTearDown(() {
    tester.view.resetPhysicalSize(); tester.view.resetDevicePixelRatio();
    messenger.setMockMethodCallHandler(channel,null);
  });
}
Future<void> _loadVisualFonts(WidgetTester tester) async {
  final textDir=Platform.environment['CSP_UI20B_FONT_DIR'];
  final iconFile=Platform.environment['CSP_UI20B_ICON_FONT'];
  expect(textDir,isNotNull);expect(iconFile,isNotNull);
  await tester.runAsync(() async {
    final fonts=FontLoader('CSPVisualReview');
    for (final file in ['segoeui.ttf','segoeuib.ttf']) {
      final bytes=await File('$textDir${Platform.pathSeparator}$file').readAsBytes();
      fonts.addFont(Future.value(bytes.buffer.asByteData(bytes.offsetInBytes,bytes.lengthInBytes)));
    }
    await fonts.load();
    final iconBytes=await File(iconFile!).readAsBytes();
    final icons=FontLoader('MaterialIcons')
      ..addFont(Future.value(iconBytes.buffer.asByteData(iconBytes.offsetInBytes,iconBytes.lengthInBytes)));
    await icons.load();
  });
}

Future<SessionNavigationGuard> _host(WidgetTester tester, String role,
    _ExactTransport transport, {bool ivory=false, int? tripId=9,
    bool visual=false, double textScale=1, Size size=const Size(1440,900)}) async {
  _protect(tester,size);
  if(visual) await _loadVisualFonts(tester);
  final guard=SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);addTearDown(transport.close);
  final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:_config,client:transport),
    loadSession:() => SynchronousFuture(_session(role)),sessionNavigationGuard:guard);
  final base=ThemeData(brightness:ivory?Brightness.light:Brightness.dark,
    fontFamily:visual?'CSPVisualReview':null);
  await tester.pumpWidget(MaterialApp(
    theme:ivory ? ivoryWorkspaceTheme(base) : applyPremiumWorkspaceTheme(base),
    builder:(context,child) => MediaQuery(data:MediaQuery.of(context).copyWith(
      textScaler:TextScaler.linear(textScale)),child:child!),
    home:RepaintBoundary(key: const ValueKey('ui20b-rendered-screen'),
      child:OperationalAmbulanceWorkspace(read:read,tripId:tripId,transport:transport)),
  ));
  return guard;
}

// Only the dedicated visual-review lane requests real widget-rendered PNGs.
Future<void> _capture(WidgetTester tester, String name) async {
  final directory=Platform.environment['CSP_UI20B_VISUAL_DIR'];
  expect(directory,isNotNull,reason:'visual-review runner must supply an evidence directory');
  await tester.pumpAndSettle();
  final render=tester.renderObject<RenderRepaintBoundary>(_key('ui20b-rendered-screen'));
  await tester.runAsync(() async {
    final image=await render.toImage(pixelRatio:1);
    try {
      final data=await image.toByteData(format:ui.ImageByteFormat.png);
      if(data==null) throw StateError('PNG capture unavailable');
      await File('$directory${Platform.pathSeparator}$name.png').writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes),flush:true);
    } finally {image.dispose();}
  });
  expect(tester.takeException(),isNull);
}

void main() {
  if (!ambulanceOperationalUiStaged) {
    _windowsWidgetTest('UI20B flag off retains the existing protected workflow', (tester) async {
      var reads=0;
      final transport=_ExactTransport((r) {
        expect(r.method,'GET');expect(r.url.path,'$_root/9/operational-team');reads++;
        return _ok(_tripTeam(arriving:100));
      });
      await _host(tester,'nurse',transport);
      await _wait(tester,find.text('Current server team loaded.'));
      expect(reads,1);
      expect(find.text('Ambulance communications and receiving team'),findsOneWidget);
      expect(_key('ui20b-receiving-tab'),findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    return;
  }

  if (const bool.fromEnvironment('CSP_UI20B_VISUAL_CAPTURE')) {
    for(final size in const [Size(390,820),Size(1366,768),Size(1440,900),Size(1920,1080)]) {
      for(final ivory in [false,true]) {
        _windowsWidgetTest('UI20B visual review ${size.width.toInt()} ivory=$ivory', (tester) async {
          final selected=[
            {'staff_id':12,'position':'lead_doctor','label':'Dr Ada Okafor','eligible':true},
            {'staff_id':15,'position':'support_doctor','label':'Dr Samuel Adeyemi','eligible':true},
            {'staff_id':14,'position':'receiving_nurse','label':'Nurse Kemi Bello','eligible':true},
            {'staff_id':13,'position':'dispatcher','label':'Ife Nwosu','eligible':true},
            {'staff_id':16,'position':'coordinator','label':'Amara Eze','eligible':true},
            {'staff_id':17,'position':'additional_crew','label':'Tunde John','eligible':true},
          ];
          final transport=_ExactTransport((r) {
            if(r.method=='GET') {
              expect(r.url.path,'$_root/9/operational-team');
              return _ok(_tripTeam(members:selected,
                arriving:DateTime.utc(2026,12,26,8,42).millisecondsSinceEpoch~/1000));
            }
            expect(r.url.path,'$_root/operational-team-options');
            final body=jsonDecode(r.body) as Map<String,dynamic>;
            final kind=body['kind'];
            expect(kind=='lead_doctor'||kind=='dispatcher',isTrue);
            final doctor=kind=='lead_doctor';
            return _ok({'clinic_id':3,'kind':kind,'page':1,'has_next':false,
              'items':[{'id':doctor?12:13,'clinic_id':3,
                'label':doctor?'Dr Ada Okafor':'Ife Nwosu'}]});
          });
          await _host(tester,'ambulance_coordinator',transport,ivory:ivory,size:size,visual:true);
          await _wait(tester,find.text('Current server team loaded.'));
          final suffix='${size.width.toInt()}x${size.height.toInt()}_${ivory?'ivory':'graphite'}';
          await _capture(tester,'ui20b_receiving_$suffix');
          if(size.width<600) {
            await tester.ensureVisible(find.text('Arrival and handover'));
            await tester.pumpAndSettle();
            await _capture(tester,'ui20b_handover_$suffix');
          }
          await _tap(tester,_key('ui20b-duty-tab'));
          await _tap(tester,_key('win11-duty-doctor'));
          await _wait(tester,_key('ui20b-option-12'));
          await _tap(tester,_key('ui20b-option-12'));
          await _wait(tester,find.text('Duty doctor: Dr Ada Okafor'));
          await _tap(tester,_key('win11-duty-dispatcher'));
          await _wait(tester,_key('ui20b-option-13'));
          await _tap(tester,_key('ui20b-option-13'));
          await _wait(tester,find.text('Duty dispatcher: Ife Nwosu'));
          expect(tester.widget<FilledButton>(_key('ui20b-create-duty')).onPressed,isNull);
          await tester.ensureVisible(_key('ui20b-duty-tab'));
          await tester.pumpAndSettle();
          await _capture(tester,'ui20b_duty_$suffix');
          if(size.width<600) {
            await tester.ensureVisible(_key('ui20b-create-duty'));
            await tester.pumpAndSettle();
            await _capture(tester,'ui20b_duty_review_$suffix');
          }
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  }

  for (final size in const [Size(390,820),Size(768,900),Size(1366,768),Size(1440,900),Size(1920,1080)]) {
    for(final ivory in [false,true]) {
      _windowsWidgetTest('receiving team fits ${size.width} ivory=$ivory and denies manager actions', (tester) async {
        var reads=0;
        final transport=_ExactTransport((r) {
          expect(r.method,'GET');expect(r.url.path,'$_root/9/operational-team');reads++;
          return _ok(_tripTeam(arriving:100));
        });
        final guard=await _host(tester,'nurse',transport,ivory:ivory,size:size);
        await _wait(tester,find.text('Current server team loaded.'));
        expect(find.text('Doctor A'),findsOneWidget);
        expect(find.text('Nurse C'),findsOneWidget);
        expect(find.text('Confirm clinical handover'),findsOneWidget);
        expect(_key('ui20b-duty-tab'),findsNothing);
        expect(_key('ui20b-add'),findsNothing);
        expect(_key('ui20b-save-roster'),findsNothing);
        expect(find.text('Confirm arrival'),findsNothing);
        expect(find.byType(TextField),findsNothing);
        expect(reads,1);
        expect(tester.takeException(),isNull);
        guard.invalidate();
        await tester.pumpAndSettle();
        expect(find.text('Nurse C'),findsNothing);
        expect(find.text('Confirm clinical handover'),findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  _windowsWidgetTest('full sixteen-person desktop roster has bounded scrolling and review controls', (tester) async {
    final members=[_lead,_dispatcher,
      for(var i=0;i<14;i++)
        {'staff_id':100+i,'position':'support_doctor','label':'Doctor ${100+i}','eligible':true},
    ];
    final transport=_ExactTransport((r) {
      expect(r.method,'GET');return _ok(_tripTeam(members:members));
    });
    await _host(tester,'ambulance_coordinator',transport,size:const Size(1366,768));
    await _wait(tester,find.text('Current server team loaded.'));
    expect(_key('ui20b-roster-list'),findsOneWidget);
    await tester.ensureVisible(_key('ui20b-roster-list'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(_key('ui20b-member-113'),120,
      scrollable:find.descendant(of:_key('ui20b-roster-list'),matching:find.byType(Scrollable)));
    expect(find.text('Doctor 113'),findsOneWidget);
    await tester.ensureVisible(_key('ui20b-save-roster'));
    await tester.pumpAndSettle();
    expect(_key('ui20b-save-roster').hitTestable(),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('compact large-text view retains complete roster and handover action', (tester) async {
    final transport=_ExactTransport((r) {
      expect(r.method,'GET');return _ok(_tripTeam(arriving:100));
    });
    await _host(tester,'nurse',transport,ivory:true,textScale:1.35,size:const Size(390,820));
    await _wait(tester,find.text('Current server team loaded.'));
    expect(find.text('Nurse C'),findsOneWidget);
    await tester.ensureVisible(find.text('Confirm clinical handover'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm clinical handover').hitTestable(),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('manager removes a required member, restores via verified selector and submits exactly once', (tester) async {
    var requests=0, posts=0;
    var team=_tripTeam();
    final transport=_ExactTransport((r) {
      requests++;
      if(r.url.path=='$_root/operational-team-options') {
        expect(r.method,'POST');
        expect(jsonDecode(r.body),{'kind':'lead_doctor','q':'','page':1});
        return _ok({'clinic_id':3,'kind':'lead_doctor','page':1,'has_next':false,
          'items':[{'id':22,'clinic_id':3,'label':'Doctor D'}]});
      }
      expect(r.url.path,'$_root/9/operational-team');
      if(r.method=='POST') {
        posts++;
        expect(jsonDecode(r.body),{
          'expected_version':1,'use_duty_roster':false,'members':[
            {'staff_id':13,'position':'dispatcher'},
            {'staff_id':14,'position':'receiving_nurse'},
            {'staff_id':22,'position':'lead_doctor'},
          ],
        });
        team=_tripTeam(version:2,members:[
          _dispatcher,_nurse,
          {'staff_id':22,'position':'lead_doctor','label':'Doctor D','eligible':true},
        ]);
      } else {
        expect(r.method,'GET');
      }
      return _ok(team);
    });
    await _host(tester,'ambulance_coordinator',transport);
    await _wait(tester,find.text('Current server team loaded.'));
    await _tap(tester,_key('ui20b-remove-12'));
    expect(tester.widget<FilledButton>(_key('ui20b-save-roster')).onPressed,isNull);
    await _tap(tester,_key('ui20b-add'));
    await _wait(tester,_key('ui20b-option-22'));
    await _tap(tester,_key('ui20b-option-22'));
    await _wait(tester,find.text('Doctor D'));
    expect(tester.widget<FilledButton>(_key('ui20b-save-roster')).onPressed,isNotNull);
    await _tap(tester,_key('ui20b-save-roster'));
    expect(posts,0);
    await _tap(tester,find.text('Confirm'));
    await _wait(tester,find.text('Server confirmed the operation.'));
    expect(posts,1);
    expect(requests,4);
    expect(find.text('Doctor D'),findsOneWidget);
    expect(find.text('Doctor A'),findsNothing);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('duty scheduling is separate, uses eligible selectors and blocks incomplete window', (tester) async {
    final requests=<String>[];
    final transport=_ExactTransport((r) {
      requests.add(r.url.path);
      if(r.method=='GET') return _ok(_tripTeam());
      expect(r.url.path,'$_root/operational-team-options');
      final body=jsonDecode(r.body) as Map<String,dynamic>;
      final kind=body['kind'];
      expect(body,{'kind':kind,'q':'','page':1});
      final doctor=kind=='lead_doctor';
      expect(doctor || kind=='dispatcher',isTrue);
      return _ok({'clinic_id':3,'kind':kind,'page':1,'has_next':false,
        'items':[{'id':doctor?12:13,'clinic_id':3,'label':doctor?'Doctor A':'Dispatcher B'}]});
    });
    await _host(tester,'ambulance_coordinator',transport);
    await _wait(tester,find.text('Current server team loaded.'));
    await _tap(tester,_key('ui20b-duty-tab'));
    expect(_key('ui20b-create-duty'),findsOneWidget);
    await _tap(tester,_key('win11-duty-doctor'));
    await _wait(tester,_key('ui20b-option-12'));
    await _tap(tester,_key('ui20b-option-12'));
    await _wait(tester,find.text('Duty doctor: Doctor A'));
    await _tap(tester,_key('win11-duty-dispatcher'));
    await _wait(tester,_key('ui20b-option-13'));
    await _tap(tester,_key('ui20b-option-13'));
    await _wait(tester,find.text('Duty dispatcher: Dispatcher B'));
    expect(tester.widget<FilledButton>(_key('ui20b-create-duty')).onPressed,isNull);
    expect(requests.where((p)=>p.endsWith('operational-duty-coverage')),isEmpty);
    await _tap(tester,_key('ui20b-receiving-tab'));
    expect(find.text('Nurse C'),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('dispatcher cannot schedule duty coverage', (tester) async {
    final transport=_ExactTransport((r) {
      expect(r.method,'GET');return _ok(_tripTeam());
    });
    await _host(tester,'ambulance_dispatcher',transport);
    await _wait(tester,find.text('Current server team loaded.'));
    expect(_key('ui20b-duty-tab'),findsNothing);
    expect(_key('ui20b-assign-duty'),findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('driver must attest stationary before even preselected trip is read', (tester) async {
    var reads=0;
    final transport=_ExactTransport((r) {
      expect(r.method,'GET');expect(r.url.path,'$_root/9/operational-team');reads++;
      return _ok(_tripTeam());
    });
    await _host(tester,'driver',transport,size:const Size(390,820));
    await _wait(tester,_key('ui20b-stationary'));
    expect(reads,0);expect(find.text('Doctor A'),findsNothing);
    await _tap(tester,_key('ui20b-stationary'));
    await _wait(tester,find.text('Current server team loaded.'));
    expect(reads,1);expect(find.text('Doctor A'),findsOneWidget);
    await _tap(tester,_key('ui20b-stationary'));
    expect(find.text('Doctor A'),findsNothing);
    expect(find.text('Confirm arrival'),findsNothing);
    expect(reads,1);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('arrival action uses exact version and readback; never grants handover to crew', (tester) async {
    var posts=0;
    var team=_tripTeam();
    final transport=_ExactTransport((r) {
      if(r.method=='POST') {
        expect(r.url.path,'$_root/9/operational-milestone');
        expect(jsonDecode(r.body),{'action':'arrived','expected_version':1,'confirm':true});
        posts++;
        team=_tripTeam(arriving:100);
        return _ok({'trip_id':9,'clinic_id':3,'version':1,
          'approaching_at':null,'arrived_at':100,'handed_over_at':null});
      }
      expect(r.url.path,'$_root/9/operational-team');
      return _ok(team);
    });
    await _host(tester,'paramedic',transport);
    await _wait(tester,find.text('Current server team loaded.'));
    expect(find.text('Confirm clinical handover'),findsNothing);
    await _tap(tester,find.text('Confirm arrival'));
    await _tap(tester,find.text('Confirm'));
    await _wait(tester,find.text('Server confirmed the operation.'));
    expect(posts,1);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton,'Confirm arrival')).onPressed,isNull);
    expect(find.text('Confirm clinical handover'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('foreign role receives no operational data or action', (tester) async {
    var calls=0;
    final transport=_ExactTransport((r) {
      calls++;return http.Response('{"success":false}',403);
    });
    await _host(tester,'accountant',transport);
    await _wait(tester,find.text('Operational access unavailable or session changed. Reopen after verification.'));
    expect(calls,0);expect(_key('win11-trip'),findsNothing);
    expect(_key('ui20b-save-roster'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('coverage sends precisely selected staff and local interval converted to UTC once', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();
    var sends=0;
    final start=DateTime.utc(2027,1,5,8);
    final end=start.add(const Duration(hours:8));
    final a=start.millisecondsSinceEpoch~/1000;
    final b=end.millisecondsSinceEpoch~/1000;
    final transport=_ExactTransport((r) {
      sends++;
      expect(r.method,'POST');
      expect(r.url.path,'$_root/operational-duty-coverage');
      expect(jsonDecode(r.body),{'er_staff_id':12,'dispatcher_staff_id':13,'starts_at':a,'ends_at':b});
      return _ok({'id':4,'starts_at':a,'ends_at':b});
    });
    final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:_config,client:transport),
      loadSession:() async => _session('ambulance_coordinator'),sessionNavigationGuard:guard);
    final api=ChatFScopedClient(read,client:transport);
    addTearDown(() {api.dispose();guard.dispose();transport.close();});
    final client=OperationalAmbulanceClient(api);
    await client.coverage(12,13,start,end);
    expect(sends,1);
    await expectLater(client.coverage(12,13,end,start),throwsFormatException);
    await expectLater(client.coverage(12,12,start,end),throwsFormatException);
    expect(sends,1);
  });

  test('legacy reconciliation retains both distinct checked versions', () async {
    final guard=SessionNavigationGuard()..markSessionAvailable();
    var sends=0;
    final transport=_ExactTransport((r) {
      sends++;
      expect(r.method,'POST');
      expect(r.url.path,'$_root/9/operational-team/reconcile-legacy');
      expect(jsonDecode(r.body),{'expected_version':0,'expected_legacy_version':7,'members':[
        {'staff_id':12,'position':'lead_doctor'}, {'staff_id':13,'position':'dispatcher'},
        {'staff_id':14,'position':'receiving_nurse'},
      ]});
      return _ok(_tripTeam());
    });
    final read=ClinicChatReadRemoteDataSource(apiClient:ApiClient(config:_config,client:transport),
      loadSession:() async => _session('admin'),sessionNavigationGuard:guard);
    final api=ChatFScopedClient(read,client:transport);
    addTearDown(() {api.dispose();guard.dispose();transport.close();});
    final client=OperationalAmbulanceClient(api);
    const members=[
      OperationalMember(12,'lead_doctor','Doctor A'),
      OperationalMember(13,'dispatcher','Dispatcher B'),
      OperationalMember(14,'receiving_nurse','Nurse C'),
    ];
    expect((await client.assign(9,0,members,legacyVersion:7)).version,1);
    await expectLater(client.assign(9,1,members,legacyVersion:7),throwsFormatException);
    expect(sends,1);
  });

  _windowsWidgetTest('unconfirmed roster submission clears protected data and locks repeat actions', (tester) async {
    var posts=0;
    final transport=_ExactTransport((r) {
      expect(r.url.path,'$_root/9/operational-team');
      if(r.method=='POST') {
        posts++;return http.Response('{"success":false}',500);
      }
      expect(r.method,'GET');
      return _ok(_tripTeam());
    });
    await _host(tester,'ambulance_coordinator',transport);
    await _wait(tester,find.text('Current server team loaded.'));
    await _tap(tester,_key('ui20b-save-roster'));
    await _tap(tester,find.text('Confirm'));
    await _wait(tester,find.text('Write outcome unconfirmed. Read back the server state; writes locked for this session.'));
    expect(posts,1);
    expect(find.text('Doctor A'),findsNothing);
    expect(_key('ui20b-save-roster'),findsNothing);
    await _tap(tester,_key('ui20b-duty-tab'));
    expect(tester.widget<FilledButton>(_key('ui20b-create-duty')).onPressed,isNull);
    expect(posts,1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('ambulance workspace owns the same receiving-team entry', (tester) async {
    _protect(tester,const Size(1440,900));
    var calls=0;
    final client=MockClient((r) async {calls++;return http.Response('{"success":false}',403);});
    addTearDown(client.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final api=ApiClient(config:_config,client:client);
    final reader=PatientPrescriptionRemoteDataSource(apiClient:api,
      loadSession:() async => _session('ambulance_coordinator'),sessionNavigationGuard:guard);
    final router=createAppRouter(healthDataSource:BackendHealthRemoteDataSource(apiClient:api),
      loginScreen:const Scaffold(body:Text('Sign in')),sessionNavigationGuard:guard,
      patientPrescriptionDataSource:reader);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig:router));
    router.go('/ambulance');
    await tester.pumpAndSettle();
    await _tap(tester,_key('ui20b-hub-operational'));
    await _wait(tester,_key('win11-trip'));
    expect(find.byType(OperationalAmbulanceWorkspace),findsOneWidget);
    expect(calls,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  _windowsWidgetTest('active trip exposes operational view and not legacy test-only calling', (tester) async {
    _protect(tester,const Size(1440,900));
    final trip={
      'id':9,'clinic_id':3,'vehicle_id':4,'patient_id':17,'driver_id':20,'paramedic_id':21,
      'admission_id':null,'trip_type':'emergency_pickup','status':'en_route_to_destination',
      'pickup_address':'Clinic gate','pickup_lat':null,'pickup_lng':null,
      'destination_address':'Ward entrance','destination_lat':null,'destination_lng':null,
      'requested_at':'2026-11-10T10:00:00','dispatched_at':null,'pickup_at':null,
      'completed_at':null,'cancelled_at':null,'cancellation_reason':null,'notes':null,'invoice_id':null,
    };
    final client=MockClient((r) async {
      expect(r.method,'GET');
      if(r.url.path.endsWith('/9')) return _ok(trip);
      expect(r.url.path,_root);
      return _ok({'items':[trip],'page':1,'per_page':8,'total':1,'pages':1,'has_next':false,'has_prev':false});
    });
    addTearDown(client.close);
    final guard=SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source=AmbulanceReadRemoteDataSource(apiClient:ApiClient(config:_config,client:client),
      loadSession:() async => _session('ambulance_coordinator'),sessionNavigationGuard:guard);
    await tester.pumpWidget(MaterialApp(home:AmbulanceReadScreen(dataSource:source,initialKind:AmbulanceReadKind.trips)));
    await _wait(tester,_key('p23i-s05-trip-9'));
    await _tap(tester,_key('p23i-s05-trip-9'));
    expect(_key('ui20b-trip-operational'),findsOneWidget);
    expect(_key('ambulance-communications-entry'),findsNothing);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
