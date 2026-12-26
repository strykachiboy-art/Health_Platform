import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_feature_frame.dart';
import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_layout.dart';
import 'package:clinic_system_pro/features/patient_portal/presentation/patient_portal_screen.dart';

class _Source implements PatientPortalDataSource, PatientPortalServiceActions {
  int loads = 0, books = 0, cancels = 0, checkouts = 0, sends = 0, reads = 0;
  @override
  Future<PatientPortalView> load() async {
    loads++;
    return const PatientPortalView(name: 'Synthetic Patient', clinicians: [],
      appointments: [
        {'id': 11, 'status': 'confirmed', 'scheduled_start': '2099-01-01T10:00:00Z',
          'appointment_type': 'in_person'},
      ],
      prescriptions: [
        {'id': 12, 'status': 'active', 'issued_at': '2026-12-01'},
      ],
      invoices: [
        {'id': 5, 'invoice_number': 'INV-5', 'status': 'issued',
          'total_amount': '200.00', 'amount_paid': '0.00', 'currency': 'NGN'},
      ]);
  }
  @override
  Future<void> book({required int staffId, required DateTime startUtc,
    required String appointmentType, required String idempotencyKey}) async { books++; }
  @override
  Future<void> cancel(int appointmentId) async { cancels++; }
  @override
  Future<Map<String, dynamic>> prescriptionDetail(int id) async => {
    'id': id, 'status': 'active', 'items': [
      {'medicine': 'Synthetic medicine', 'dosage': 'As prescribed'},
    ],
  };
  @override
  Future<Map<String, dynamic>> invoiceDetail(int id) async => {
    'invoice_number': 'INV-$id', 'status': 'issued', 'total_amount': '200.00',
    'amount_paid': '0.00', 'outstanding_balance': '200.00', 'currency': 'NGN',
    'sandbox_checkout_available': false, 'items': [], 'payments': [],
  };
  @override
  Future<Map<String, dynamic>> checkout(int invoiceId, String idempotencyKey) async {
    checkouts++;
    return {};
  }
  @override
  Future<List<Map<String, dynamic>>> careConversations() async => [
    {'id': 7, 'title': 'Approved care conversation'},
  ];
  @override
  Future<List<Map<String, dynamic>>> careMessages(int conversationId) async {
    reads++;
    return [{'content': 'Synthetic care message', 'sender_is_me': false}];
  }
  @override
  Future<void> sendCareMessage(int conversationId, String content) async { sends++; }
}

Finder dest(String name) => find.byKey(ValueKey('ui22-nav-$name'));
Future<void> open(WidgetTester tester, String area) async {
  await tester.tap(dest(area));
  await tester.pumpAndSettle();
}

Future<void> _mount(WidgetTester tester, _Source source, double width,
    {Brightness brightness = Brightness.dark}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 850);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: PatientPortalScreen(source: source),
  ));
  await tester.pumpAndSettle();
}

void main() {
  test('UI22 staged configuration is requested for focused tests', () {
    expect(patientPortalWorkspaceStaged, isTrue);
  });

  for (final width in [360.0, 390.0, 430.0, 768.0, 1024.0, 1280.0, 1440.0, 1920.0]) {
    testWidgets('UI22 $width one navigation and owned overview', (tester) async {
      final source = _Source();
      await _mount(tester, source, width);
      expect(find.text('Welcome, Synthetic Patient'), findsOneWidget);
      expect(find.byKey(ValueKey(width >= 1000 ? 'ui22-desktop-navigation' :
        'ui22-mobile-navigation')), findsOneWidget);
      expect(find.byKey(ValueKey(width >= 1000 ? 'ui22-mobile-navigation' :
        'ui22-desktop-navigation')), findsNothing);
      for (final area in PatientCareArea.values) {
        expect(dest(area.name), findsOneWidget);
      }
      expect(source.loads, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('UI22 visit form retains server eligibility and resize selection', (tester) async {
    final source = _Source();
    await _mount(tester, source, 1440);
    await open(tester, 'visits');
    expect(find.textContaining('Appointment #11'), findsOneWidget);
    expect(find.text('Cancel request'), findsNothing);
    expect(find.byKey(const ValueKey('s12-book')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('s12-book'))).onPressed, isNull);
    tester.view.physicalSize = const Size(390, 850);
    await tester.pumpAndSettle();
    expect(find.text('My visits'), findsOneWidget);
    expect(source.loads, 1);
    expect(source.books + source.cancels, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI22 records open existing prescription details', (tester) async {
    final source = _Source();
    await _mount(tester, source, 1440, brightness: Brightness.light);
    await open(tester, 'records');
    expect(find.text('Released results'), findsOneWidget);
    await tester.tap(find.text('Prescription #12'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic medicine'), findsOneWidget);
    expect(find.text('Prescription record'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI22 billing retains invoice amount and unavailable payment guard', (tester) async {
    final source = _Source();
    await _mount(tester, source, 1440);
    await open(tester, 'billing');
    await tester.tap(find.text('INV-5'));
    await tester.pumpAndSettle();
    expect(find.text('Balance summary'), findsOneWidget);
    expect(find.text('200.00 NGN'), findsWidgets);
    expect(find.text('Paystack TEST checkout'), findsNothing);
    expect(source.checkouts, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI22 messages opens actual owned thread and survives resize', (tester) async {
    final source = _Source();
    await _mount(tester, source, 1440);
    await open(tester, 'messages');
    await tester.tap(find.byKey(const ValueKey('s13-care-conversation-7')));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic care message'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Draft');
    tester.view.physicalSize = const Size(390, 850);
    await tester.pumpAndSettle();
    expect(find.text('Draft'), findsOneWidget);
    expect(source.reads, 1);
    expect(source.sends, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI22 real authenticated frame hides duplicate shell and clears on invalidation', (tester) async {
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final source = _Source();
    await tester.pumpWidget(MaterialApp(home: AuthenticatedFeatureFrame(
      location: '/patient-portal',
      sessionNavigationGuard: guard,
      loadSession: () async => AuthSessionState.ready(AuthTokenResponse(
        accessToken: 'synthetic-token', refreshToken: 'synthetic-refresh',
        userId: 22, role: 'patient', clinicContextId: 3)),
      child: PatientPortalScreen(source: source),
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ui22-patient-shell')), findsOneWidget);
    expect(find.byKey(const ValueKey('p22-feature-shell')), findsNothing);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Welcome, Synthetic Patient'), findsNothing);
    expect(find.byKey(const ValueKey('p22-feature-session-unavailable')), findsOneWidget);
  });

}
