import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/dashboard/data/dashboard_remote_data_source.dart';
import 'package:clinic_system_pro/features/printing/presentation/rad7_printing_screen.dart';
import 'package:clinic_system_pro/features/printing/presentation/clinic_print_action.dart';

void main() {
  for (final allow in [false, true]) {
    testWidgets(
      allow
          ? 'WIN07 staged printing follows build gate and requires a record'
          : 'printing is visibly locked and sends no network requests',
      (tester) async {
        var calls = 0;
        final mock = MockClient((req) async {
          calls++;
          throw StateError('No printing network request authorized: ${req.url}');
        });
        final api = ApiClient(
          config: const BackendConfig(
            baseUrl: 'http://127.0.0.1:5000',
            allowInsecureHttp: true,
          ),
          client: mock,
        );
        final guard = SessionNavigationGuard()..markSessionAvailable();
        addTearDown(() {
          api.close();
          mock.close();
          guard.dispose();
        });
        final dashboard = DashboardRemoteDataSource(
          apiClient: api,
          sessionNavigationGuard: guard,
          loadSession: () async => const AuthSessionState.ready(
            AuthTokenResponse(
              accessToken: 'token',
              refreshToken: 'refresh',
              userId: 3,
              role: 'doctor',
              clinicContextId: 2,
            ),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Rad7PrintingScreen(
              dashboard: dashboard,
              guard: guard,
              allowStagedPrinting: allow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final staged = allow && clinicPrintStaged;
        expect(
          find.byKey(const ValueKey('rad7-print-release-locked')),
          staged ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Radiology PRIVATE UNSIGNED working note'),
          findsOneWidget,
        );
        if (staged) {
          final print = find.byKey(const ValueKey('clinic-print-current'));
          final preview = find.byKey(const ValueKey('clinic-preview-current'));
          expect(tester.widget<FilledButton>(print).onPressed, isNull);
          expect(tester.widget<OutlinedButton>(preview).onPressed, isNull);
          await tester.enterText(
            find.byKey(const ValueKey('rad7-print-record-id')),
            '42',
          );
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(print).onPressed, isNotNull);
          expect(tester.widget<OutlinedButton>(preview).onPressed, isNotNull);
          // Merely selecting a valid ID cannot dispatch a request.
          expect(calls, 0);
          await tester.ensureVisible(print);
          await tester.tap(print);
          await tester.pumpAndSettle();
          expect(find.text('Print current authorized copy?'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
        } else {
          final action = tester.widget<FilledButton>(find.byType(FilledButton));
          expect(action.onPressed, isNull);
          await tester.enterText(
            find.byKey(const ValueKey('rad7-print-record-id')),
            '42',
          );
          await tester.pumpAndSettle();
          expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
              isNull);
          expect(find.byKey(const ValueKey('clinic-print-current')), findsNothing);
        }
        expect(calls, 0);

        guard.invalidate();
        await tester.pumpAndSettle();
        expect(find.text('Radiology PRIVATE UNSIGNED working note'), findsNothing);
        expect(calls, 0);
        expect(find.byKey(const ValueKey('clinic-print-current')), findsNothing);
      },
    );
  }
}
