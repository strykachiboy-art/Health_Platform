import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/support_profile/presentation/support_radiology_navigation.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/theme/workspace_status_colors.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
}

void main() {
  for (final ivory in [false, true]) {
    testWidgets('semantic warning and error contrast in ${ivory ? 'ivory' : 'graphite'}', (tester) async {
      final graphite = applyPremiumWorkspaceTheme(ThemeData.dark());
      await tester.pumpWidget(MaterialApp(
        theme: ivory ? ivoryWorkspaceTheme(graphite) : graphite,
        home: Builder(builder: (context) {
          for (final tone in WorkspaceStatusTone.values) {
            final pair = workspaceStatusColors(context, tone);
            expect(_contrast(pair.foreground, pair.background), greaterThanOrEqualTo(4.5));
            expect(_contrast(pair.foreground, Theme.of(context).colorScheme.surface),
                greaterThanOrEqualTo(4.5));
          }
          return const SizedBox.shrink();
        }),
      ));
      expect(tester.takeException(), isNull);
    });
  }

  test('assigned acquisition navigation rejects stale or unscoped identities and other paths', () {
    AuthTokenResponse actor({String role = 'support_staff', int? clinic = 7,
        String? tenant = 'test-tenant', int userId = 8}) => AuthTokenResponse(
      role: role, clinicContextId: clinic, tenantId: tenant, userId: userId,
      accessToken: 'synthetic-access', refreshToken: 'synthetic-refresh',
    );
    bool allowed(AuthTokenResponse candidate, String route, {bool ready = true}) =>
        supportAssignedRadiologyAllowed(actor: candidate, uri: Uri.parse(route), sessionReady: ready);
    expect(allowed(actor(), supportAssignedRadiologyPath), supportAssignedRadiologyStaged);
    expect(allowed(actor(), supportAssignedRadiologyPath, ready: false), isFalse);
    expect(allowed(actor(clinic: null), supportAssignedRadiologyPath), isFalse);
    expect(allowed(actor(tenant: null), supportAssignedRadiologyPath), isFalse);
    expect(allowed(actor(tenant: ''), supportAssignedRadiologyPath), isFalse);
    expect(allowed(actor(userId: 0), supportAssignedRadiologyPath), isFalse);
    expect(allowed(actor(role: 'doctor'), supportAssignedRadiologyPath), isFalse);
    for (final route in ['/rad01-f1?x=1', '/rad01-f1#x', '/rad01-f1/consultation/1/2',
      '/rad01-f3/copies', '/radiology', '/patients', '/support-administration']) {
      expect(allowed(actor(), route), isFalse);
    }
  });
}
