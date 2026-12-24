import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/networking/role_gap_procurement_policy.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/features/inventory/presentation/role_gap_procurement_workspace.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_stock_screen.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd09cf_operations_screen.dart';
import '../../problems/problem_contract_test.dart' as f;
import '../../../role_gap_procurement_test.dart' as fixtures;

const _origin = BackendConfig(baseUrl: 'https://clinic.example');

// The production procurement adapter reads a streamed HTTP response with
// a timeout. Keep the synthetic response in-process and let both the real
// event loop and Flutter's fake clock advance, as in the reception suite.
class _ScopedTransport extends http.BaseClient {
  _ScopedTransport(this.handle);
  final Future<http.Response> Function(http.Request) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request) {
      throw StateError('Expected synthetic HTTP request');
    }
    expect(request.url.origin, 'https://clinic.example');
    expect(request.followRedirects, isFalse);
    expect(request.headers['Authorization'], 'Bearer bound-token');
    expect(request.headers['Cache-Control'], 'no-store');
    request.finalize();
    final response = await handle(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes), response.statusCode,
      contentLength: response.bodyBytes.length, headers: response.headers,
      request: request,
    );
  }
}

Future<void> _waitFor(WidgetTester t, bool Function() done, String reason) async {
  for (var step = 0; step < 100; step++) {
    await t.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await t.pump(const Duration(milliseconds: 50));
    if (done()) {
      return;
    }
  }
  expect(done(), isTrue, reason: reason);
}

Future<void> _settleScoped(WidgetTester t) async {
  await _waitFor(t, () =>
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text('Checking clinic access…').evaluate().isEmpty &&
      !t.binding.hasScheduledFrame,
      'Scoped procurement I/O and animations must finish during the bounded wait.');
  expect(t.takeException(), isNull);
}

Future<void> _tapScoped(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pump();
  await t.runAsync(() async {
    await t.tap(target);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await t.pump();
}

class _Harness {
  _Harness(http.Client mock, {this.role = 'pharmacist'})
      : guard = SessionNavigationGuard()..markSessionAvailable(),
        api = ApiClient(config: _origin, client: mock) {
    addTearDown(mock.close);
    addTearDown(guard.dispose);
  }
  final String role;
  final SessionNavigationGuard guard;
  final ApiClient api;
  Widget get procurement => MaterialApp(theme: ThemeData.dark(), home:
    RoleGapProcurementWorkspace(read: ClinicChatReadRemoteDataSource(
      apiClient: api, loadSession: () async => f.ready(role:role), sessionNavigationGuard: guard)));
  Widget get pharmacy => MaterialApp(theme: ThemeData.dark(), home:
    PharmacyStockScreen.inventory(dataSource: PharmacyInventoryRemoteDataSource(
      apiClient: api, loadSession: () async => f.ready(role:role), sessionNavigationGuard: guard)));
  Widget get general => MaterialApp(theme: ThemeData.dark(), home: Scaffold(
    body: Wd09cfOperationsScreen(inventoryOnly: true, source: Wd09cfOperationsRemoteDataSource(
      apiClient: api, loadSession: () async => f.ready(role:role), sessionNavigationGuard: guard,
      gate: Wd09cfOneShotGate()))));
}

void _size(WidgetTester t, double width, {double height = 1100}) {
  t.view.physicalSize = Size(width,height);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

Map<String,dynamic> _purchase({int id=5, String state='approved'}) =>
    {...fixtures.order(state:state, revision:2), 'id':id};
Map<String,dynamic> _page(List<Map<String,dynamic>> rows,{int number=1,bool next=false}) =>
    {'page':number,'has_next':next,'items':rows};
Map<String,dynamic> _drug(int id) => {'id':id,'clinic_id':3,'name':'Drug $id',
  'category':'analgesic','strength':'500 mg','is_controlled':false,'is_active':true};
http.Response _json(Map<String,dynamic> data) =>
    http.Response(jsonEncode({'success':true,'data':data}),200,
      headers:{'content-type':'application/json'});

void main() {
  if (!inventoryWorkspaceStaged || !roleGapProcurementStaged) {
    testWidgets('disabled UI or transport preserves guarded legacy access', (t) async {
      var calls = 0;
      final h = _Harness(_ScopedTransport((r) async {
        calls++;
        return f.ok(_page([_purchase()]));
      }));
      await t.pumpWidget(h.procurement);
      await _settleScoped(t);
      if (!roleGapProcurementStaged) {
        expect(calls,0);
        expect(find.text('Procurement access unavailable.'),findsOneWidget);
      } else {
        expect(find.text('Procurement and stock controls'),findsOneWidget);
        expect(find.byKey(const ValueKey('ui16-order-5')),findsNothing);
        expect(calls,1);
        expect(find.text('Current server evidence loaded.'),findsOneWidget);
      }
    });
    return;
  }
  for (final width in [320.0,390.0,768.0,1440.0,1920.0]) {
    testWidgets('workspace fits $width without automatic detail selection', (t) async {
      _size(t,width);
      final paths = <String>[];
      final h = _Harness(_ScopedTransport((r) async {
        paths.add(r.url.path);
        expect(r.method,'GET');
        return f.ok(_page([_purchase()]));
      }));
      await t.pumpWidget(h.procurement);
      await _settleScoped(t);
      expect(find.byKey(const ValueKey('ui16-order-5')),findsOneWidget);
      expect(paths,['/api/v1/inventory/purchase-orders']);
      expect(t.takeException(),isNull);
    });
  }
  testWidgets('exact purchase selection and scoped page filters', (t) async {
    _size(t,1440,height:1600);
    final paths = <String>[];
    final h = _Harness(_ScopedTransport((r) async {
      paths.add(r.url.path);
      expect(r.method,'GET');
      if(r.url.path.endsWith('/5')) return f.ok(_purchase());
      return f.ok(_page([_purchase(),_purchase(id:6,state:'requested')]));
    }));
    await t.pumpWidget(h.procurement);
    await _settleScoped(t);
    await _tapScoped(t, find.byKey(const ValueKey('ui16-order-5')));
    await _settleScoped(t);
    expect(paths.last,'/api/v1/inventory/purchase-orders/5');
    expect(find.text('Receive delivery'),findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('ui16-search-false')),'6');
    await _settleScoped(t);
    // Both rows share supplier #6; changing the search must clear detail.
    expect(find.text('Receive delivery'),findsNothing);
    expect(paths.length,2);
    expect(t.takeException(),isNull);
  });
  testWidgets('server next replaces the page and removes selected record', (t) async {
    _size(t,1440,height:1200);
    final pages=<String>[];
    final h=_Harness(_ScopedTransport((r) async {
      if(r.url.path.endsWith('/5')) return f.ok(_purchase());
      final page=r.url.queryParameters['page']!;
      pages.add(page);
      return f.ok(page=='1'
        ? _page(List.generate(30,(i)=>_purchase(id:5+i)),next:true)
        : _page([_purchase(id:81)],number:2));
    }));
    await t.pumpWidget(h.procurement);
    await _settleScoped(t);
    await _tapScoped(t, find.byKey(const ValueKey('ui16-order-5')));
    await _settleScoped(t);
    await _tapScoped(t, find.byTooltip('Next page'));
    await _settleScoped(t);
    expect(pages,['1','2']);
    expect(find.byKey(const ValueKey('ui16-order-5')),findsNothing);
    expect(find.byKey(const ValueKey('ui16-order-81')),findsOneWidget);
    expect(find.text('Receive delivery'),findsNothing);
  });
  testWidgets('accountant cannot see stock or purchase writes', (t) async {
    _size(t,1440,height:1600);
    final h=_Harness(_ScopedTransport((r) async {
      expect(r.method,'GET');
      if(r.url.path.endsWith('/5')) return f.ok(_purchase());
      return f.ok(_page([_purchase()]));
    }), role:'accountant');
    await t.pumpWidget(h.procurement);
    await _settleScoped(t);
    expect(find.text('Stock dispositions'),findsNothing);
    expect(find.text('General inventory'),findsNothing);
    expect(find.text('Pharmacy stock & catalogue'),findsNothing);
    expect(find.byTooltip('New purchase request'),findsNothing);
    await _tapScoped(t, find.byKey(const ValueKey('ui16-order-5')));
    await _settleScoped(t);
    expect(find.text('Receive delivery'),findsNothing);
    expect(find.text('cancel'),findsNothing);
  });
  testWidgets('review requires explicit confirmation and revocation hides evidence', (t) async {
    _size(t,1440,height:1600);
    var posts=0;
    final h=_Harness(_ScopedTransport((r) async {
      if(r.method=='POST') posts++;
      if(r.url.path.endsWith('/5')) return f.ok(_purchase(state:'requested'));
      return f.ok(_page([_purchase(state:'requested')]));
    }),role:'admin');
    await t.pumpWidget(h.procurement);
    await _settleScoped(t);
    await _tapScoped(t, find.byKey(const ValueKey('ui16-order-5')));
    await _settleScoped(t);
    await t.tap(find.text('approve'));
    await _settleScoped(t);
    await t.enterText(find.byType(TextField).last,'Separate review');
    await t.tap(find.text('Review'));
    await _settleScoped(t);
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton,'Confirm once')).onPressed,isNull);
    h.guard.invalidate();
    await _settleScoped(t);
    expect(find.text('Separate review'),findsNothing);
    expect(find.text('Session changed'),findsOneWidget);
    expect(posts,0);
  });
  testWidgets('late purchase read cannot restore a revoked record', (t) async {
    _size(t,1440);
    final pending=Completer<http.Response>();
    var detailRequested=false;
    final h=_Harness(_ScopedTransport((r) async {
      if(r.url.path.endsWith('/5')) {
        detailRequested=true;
        return pending.future;
      }
      return f.ok(_page([_purchase()]));
    }));
    await t.pumpWidget(h.procurement);
    await _settleScoped(t);
    await _tapScoped(t, find.byKey(const ValueKey('ui16-order-5')));
    await _waitFor(t, () => detailRequested, 'The selected detail GET must be in flight before revocation.');
    h.guard.invalidate();
    pending.complete(f.ok(_purchase()));
    await _settleScoped(t);
    expect(find.byKey(const ValueKey('ui16-order-5')),findsNothing);
    expect(find.text('Receive delivery'),findsNothing);
  });
  testWidgets('pharmacy uses server page navigation and no fabricated stock', (t) async {
    _size(t,1440);
    final pages=<String>[];
    final h=_Harness(MockClient((r) async {
      expect(r.method,'GET');
      final page=r.url.queryParameters['page']!;
      pages.add(page);
      return _json({'items': page=='1' ? List.generate(20,(i)=>_drug(i+1)) : [_drug(21)],
        'total':21,'page':int.parse(page),'per_page':20});
    }));
    await t.pumpWidget(h.pharmacy);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('p23h-s03a-drug-1')),findsOneWidget);
    expect(find.byKey(const ValueKey('p23h-s03a-stock-title')),findsNothing);
    await t.tap(find.byTooltip('Next page'));
    await t.pumpAndSettle();
    expect(pages,['1','2']);
    expect(find.byKey(const ValueKey('p23h-s03a-drug-21')),findsOneWidget);
    expect(find.byKey(const ValueKey('p23h-s03a-drug-1')),findsNothing);
    expect(t.takeException(),isNull);
  });
  testWidgets('general inventory operations only expose existing item actions', (t) async {
    _size(t,1100);
    final h=_Harness(MockClient((r) async => throw StateError('Unexpected HTTP')));
    await t.pumpWidget(h.general);
    await t.pumpAndSettle();
    final dropdown=t.widget<DropdownButton<Wd09cfAction>>(find.byKey(const ValueKey('wd09cf-action-select')));
    expect(dropdown.items!.map((e)=>e.value).toSet(),{Wd09cfAction.inventoryCreate,Wd09cfAction.inventoryUpdate});
    expect(find.text('General inventory · Item management'),findsOneWidget);
  });
}
