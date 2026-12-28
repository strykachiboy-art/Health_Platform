import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operations_remote_data_source.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/wd05_administration_hub.dart';

AuthSessionState _actor({String role = 'admin', int clinic = 7}) => AuthSessionState.ready(
  AuthTokenResponse(accessToken: 'test-access', refreshToken: 'test-refresh', userId: 41,
    role: role, clinicContextId: clinic, tenantId: '11111111-1111-1111-1111-111111111111'));
SessionNavigationGuard _guard() {
  final guard = SessionNavigationGuard()..markSessionAvailable();
  addTearDown(guard.dispose);
  return guard;
}
SaWorkspaceRemote _source(SessionNavigationGuard guard, MockClient client, {String role = 'admin'}) {
  final api = ApiClient(config: const BackendConfig(baseUrl: 'http://127.0.0.1:5000', allowInsecureHttp: true), client: client);
  addTearDown(api.close);
  return SaWorkspaceRemote(apiClient: api, loadSession: () async => _actor(role: role),
    guard: guard, gate: Wd09cfOneShotGate(), staging: true, adminMode: true);
}
http.Response _reply(Object data) => http.Response(jsonEncode(data), 200, headers: {'content-type': 'application/json'});
Map<String, dynamic> _asset(int id, {int clinic = 7, String? name}) => {
  'id': id, 'clinic_id': clinic, 'name': name ?? 'Test asset $id',
  'asset_tag': 'SYN-$id', 'status': 'active', 'category': 'vehicle', 'location': 'Test depot',
};
http.Response _assets(int page) => _reply({'success': true, 'page': page, 'per_page': 20, 'total': 21,
  'items': [_asset(page == 1 ? 31 : 32)]});
void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
Future<void> _mount(WidgetTester tester, SaWorkspaceRemote source) async {
  await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: FacilitiesWorkspaceScreen(source: source)));
  await tester.pumpAndSettle();
}
Future<void> _tap(WidgetTester tester, String value) async {
  final finder = find.byKey(ValueKey(value));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
void main() {
  if (!facilitiesWorkspaceStaged) {
    testWidgets('Facilities flag off denies direct entry and hides hub link', (tester) async {
      final guard = _guard();
      var calls = 0;
      await _mount(tester, _source(guard, MockClient((_) async { calls++; return _assets(1); })));
      expect(find.byKey(const ValueKey('facilities-unavailable')), findsOneWidget);
      expect(wd05AdministrationLinks(role: 'admin', clinicContextId: 7).any((x) => x.id == 'facilities'), isFalse);
      expect(calls, 0);
    });
    return;
  }
  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('Facilities register fits $width without auto-selection', (tester) async {
      _size(tester, width);
      final guard = _guard();
      var calls = 0;
      await _mount(tester, _source(guard, MockClient((request) async {
        calls++;
        expect(request.method, 'GET');
        expect(request.url.path, '/api/v1/assets');
        return _assets(1);
      })));
      expect(find.text('Test asset 31'), findsOneWidget);
      expect(find.text('Asset #31'), findsNothing);
      expect(find.byKey(const ValueKey('facilities-wide-panes')), width >= 1000 ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
      expect(calls, 1);
      if (finalWorkspacePolishStaged && width >= 1000) {
        final bounds = tester.getRect(find.byKey(const ValueKey('facilities-wide-panes')));
        final left = tester.getRect(find.byKey(const ValueKey('facilities-worklist-panel')));
        final right = tester.getRect(find.byKey(const ValueKey('facilities-inspector-panel')));
        expect(left.top, closeTo(right.top, 0.01));
        expect(left.bottom, lessThan(bounds.bottom - 24));
        expect(right.bottom, lessThan(bounds.bottom - 24));
        final asset = tester.getRect(find.byKey(const ValueKey('wd05-admin-read-item-31')));
        final next = tester.getRect(find.byKey(const ValueKey('wd05-admin-read-next')));
        expect(next.top, greaterThanOrEqualTo(asset.bottom));
        expect(next.top - asset.bottom, lessThan(100));
      }
    });
  }
  if (finalWorkspacePolishStaged) {
    testWidgets('long facilities panes scroll independently with adjacent footer', (tester) async {
      _size(tester, 1440);
      var pagerTaps = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: FacilitiesLayout(
        title: 'Synthetic facilities', subtitle: 'Geometry only',
        primaryTitle: 'Worklist', secondaryTitle: 'Inspector',
        primary: [for (var i = 0; i < 45; i++) Text('Asset row $i')],
        secondary: [for (var i = 0; i < 45; i++) Text('Detail row $i')],
        footer: TextButton(onPressed: () => pagerTaps++, child: const Text('Next server page')),
      ))));
      await tester.pumpAndSettle();
      final left = find.byKey(const ValueKey('facilities-worklist-scroll'));
      final right = find.byKey(const ValueKey('facilities-inspector-scroll'));
      final leftPosition = tester.state<ScrollableState>(find.descendant(of: left, matching: find.byType(Scrollable))).position;
      final rightPosition = tester.state<ScrollableState>(find.descendant(of: right, matching: find.byType(Scrollable))).position;
      final footer = find.text('Next server page');
      final footerBefore = tester.getRect(footer);
      await tester.drag(right, const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(rightPosition.pixels, greaterThan(0));
      expect(leftPosition.pixels, 0);
      expect(tester.getRect(footer), footerBefore);
      await tester.drag(left, const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(leftPosition.pixels, greaterThan(0));
      expect(tester.getRect(footer), footerBefore);
      await tester.tap(footer);
      expect(pagerTaps, 1);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('Exact asset detail and server pagination clear selection', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final requests = <String>[];
    await _mount(tester, _source(guard, MockClient((request) async {
      expect(request.method, 'GET');
      requests.add(request.url.path);
      if (request.url.path.endsWith('/31')) return _reply({'success': true, 'asset': _asset(31)});
      return _assets(int.parse(request.url.queryParameters['page']!));
    })));
    await _tap(tester, 'wd05-admin-read-item-31');
    expect(find.text('Asset #31'), findsOneWidget);
    expect(find.text('Category: vehicle'), findsOneWidget);
    await _tap(tester, 'wd05-admin-read-next');
    expect(find.text('Test asset 32'), findsOneWidget);
    expect(find.text('Asset #31'), findsNothing);
    expect(requests, ['/api/v1/assets', '/api/v1/assets/31', '/api/v1/assets']);
  });
  testWidgets('Foreign asset detail fails closed', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    await _mount(tester, _source(guard, MockClient((request) async {
      if (request.url.path.endsWith('/31')) return _reply({'success': true, 'asset': _asset(31, clinic: 99, name: 'Foreign asset')});
      return _assets(1);
    })));
    await _tap(tester, 'wd05-admin-read-item-31');
    expect(find.text('Foreign asset'), findsNothing);
    expect(find.text('Asset #31'), findsNothing);
    expect(find.byKey(const ValueKey('wd05-admin-read-error')), findsOneWidget);
  });
  testWidgets('Revocation removes workspace and rejects late detail', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final pending = Completer<http.Response>();
    await _mount(tester, _source(guard, MockClient((request) async {
      if (request.url.path.endsWith('/31')) return pending.future;
      return _assets(1);
    })));
    await tester.tap(find.byKey(const ValueKey('wd05-admin-read-item-31')));
    await tester.pump();
    guard.invalidate();
    await tester.pumpAndSettle();
    pending.complete(_reply({'success': true, 'asset': _asset(31, name: 'Late asset')}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('facilities-unavailable')), findsOneWidget);
    expect(find.text('Late asset'), findsNothing);
    expect(find.text('Test asset 31'), findsNothing);
  });
  testWidgets('Direct non-admin entry cannot issue a request', (tester) async {
    final guard = _guard();
    var calls = 0;
    await _mount(tester, _source(guard, MockClient((_) async { calls++; return _assets(1); }), role: 'accountant'));
    expect(find.byKey(const ValueKey('facilities-unavailable')), findsOneWidget);
    expect(calls, 0);
  });
  test('Facilities hub navigation is scoped and remains separate from existing clinic workspace', () {
    final admin = wd05AdministrationLinks(role: 'admin', clinicContextId: 7);
    expect(admin.singleWhere((x) => x.id == 'facilities').path, '/administration/clinic-workspace?scope=facilities');
    expect(admin.singleWhere((x) => x.id == 'clinic_workspace').path, '/administration/clinic-workspace');
    for (final role in ['accountant', 'doctor', 'nurse', 'patient', 'super_admin', 'receptionist']) {
      expect(wd05AdministrationLinks(role: role, clinicContextId: 7).any((x) => x.id == 'facilities'), isFalse);
    }
    expect(wd05AdministrationLinks(role: 'admin', clinicContextId: null).any((x) => x.id == 'facilities'), isFalse);
  });
  testWidgets('Asset actions expose only the authorized asset family', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    await _mount(tester, _source(guard, MockClient((request) async { expect(request.method, 'GET'); return _assets(1); })));
    await _tap(tester, 'facilities-actions');
    final dropdown = tester.widget<DropdownButton<Wd09cfAction>>(find.byKey(const ValueKey('wd09cf-action-select')));
    expect(dropdown.items!.map((e) => e.value).toSet(), facilitiesAssetActions);
    expect(find.byKey(const ValueKey('wd09cf-review-submit')), findsOneWidget);
  });
  testWidgets('All contract desks isolate their authorized operations', (tester) async {
    _size(tester, 1920);
    final guard = _guard();
    var calls = 0;
    await _mount(tester, _source(guard, MockClient((request) async {
      calls++; expect(request.method, 'GET'); return _assets(1);
    })));
    for (final desk in [FacilitiesDesk.maintenance, FacilitiesDesk.theatres,
      FacilitiesDesk.suppliers, FacilitiesDesk.patients]) {
      await _tap(tester, 'facilities-desk-${desk.name}');
      final dropdown = tester.widget<DropdownButton<SaOperation>>(find.byKey(const ValueKey('sa-operation')));
      expect(dropdown.items!.map((e) => e.value).toSet(), desk.operations.toSet());
      expect(dropdown.value, desk.operations.first);
    }
    expect(calls, 1);
  });
  testWidgets('Supplier worklist uses server page and selected inspector only', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final pages = <int>[];
    await _mount(tester, _source(guard, MockClient((request) async {
      expect(request.method, 'GET');
      if (request.url.path == '/api/v1/inventory/suppliers') {
        final page = int.tryParse(request.url.queryParameters['page'] ?? '') ?? 1;
        pages.add(page);
        return _reply({'success': true, 'data': {'items': [
          {'id': page == 1 ? 11 : 12, 'clinic_id': 7, 'name': 'Supplier page $page',
            'is_active': true, 'updated_at': '2030-01-01T00:00:00Z'},
        ], 'page': page, 'per_page': 20, 'total': 21}});
      }
      return _assets(1);
    })));
    await _tap(tester, 'facilities-desk-suppliers');
    await _tap(tester, 'sa-request');
    expect(find.text('Supplier page 1'), findsOneWidget);
    await tester.ensureVisible(find.text('Supplier page 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Supplier page 1'));
    await tester.pumpAndSettle();
    expect(find.text('Open exact record detail'), findsOneWidget);
    await _tap(tester, 'facilities-sa-next');
    expect(find.text('Supplier page 2'), findsOneWidget);
    expect(find.text('Supplier page 1'), findsNothing);
    expect(find.text('Open exact record detail'), findsNothing);
    expect(pages, [1, 2]);
  });
  testWidgets('Ward selection reads only beds of the exact parent', (tester) async {
    _size(tester, 1440);
    final guard = _guard();
    final requests = <String>[];
    await _mount(tester, _source(guard, MockClient((request) async {
      expect(request.method, 'GET');
      requests.add(request.url.path);
      if (request.url.path == '/api/v1/wards') {
        return _reply({'items': [{'id': 18, 'clinic_id': 7, 'name': 'Synthetic ward', 'ward_type': 'general', 'capacity': 2}],
          'page': 1, 'per_page': 25, 'total': 1});
      }
      if (request.url.path == '/api/v1/wards/18/beds') {
        return _reply({'items': [{'id': 22, 'ward_id': 18, 'bed_number': 'B22', 'status': 'available'}],
          'page': 1, 'per_page': 25, 'total': 1});
      }
      return _assets(1);
    })));
    await _tap(tester, 'facilities-desk-wards');
    await tester.tap(find.text('Synthetic ward'));
    await tester.pumpAndSettle();
    expect(find.text('Bed B22'), findsOneWidget);
    expect(requests, ['/api/v1/assets', '/api/v1/wards', '/api/v1/wards/18/beds']);
    await _tap(tester, 'facilities-actions');
    final dropdown = tester.widget<DropdownButton<SaOperation>>(find.byKey(const ValueKey('sa-operation')));
    expect(dropdown.items!.map((e) => e.value).toSet(), FacilitiesDesk.wards.operations.toSet());
  });
}
