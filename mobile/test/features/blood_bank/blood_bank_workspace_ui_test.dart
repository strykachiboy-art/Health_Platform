import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/blood_bank/data/blood_bank_contract.dart';
import 'package:clinic_system_pro/features/blood_bank/presentation/blood_bank_workspace.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';

import 'blood_bank_contract_test.dart' show policyRow, unitRow;
import 'blood_bank_source_test.dart' show ready, source, response;

void main() {
  for (final width in specialtyWorkspaceStaged
      ? const [320.0, 390.0, 768.0, 1440.0, 1920.0]
      : const [1440.0]) {
    testWidgets('Blood Bank fits $width without clinical authority for admin', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final paths = <String>[];
      final client = MockClient((req) async {
        expect(req.method, 'GET');
        paths.add(req.url.path);
        return response(policyRow());
      });
      final src = source(client, guard, () async => ready(role: 'admin'));
      await tester.pumpWidget(MaterialApp(home: BloodBankWorkspace(source: src)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Stock summary'), findsOneWidget);
      expect(find.text('Bedside blood barcode verification'), findsNothing);
      expect(paths, hasLength(1));
      expect(paths.single, endsWith('/offline-policy'));
      expect(find.byKey(const ValueKey('bb-section-Inventory')),
        specialtyWorkspaceStaged ? findsOneWidget : findsNothing);
      await tester.pumpWidget(const SizedBox());
      guard.dispose();
      client.close();
    });
  }
  if (!specialtyWorkspaceStaged) return;
  testWidgets('inventory selects only a loaded component and revocation clears identity', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final guard = SessionNavigationGuard()..markSessionAvailable();
    final client = MockClient((req) async {
      expect(req.method, 'GET');
      if (req.url.path.endsWith('/offline-policy')) return response(policyRow());
      expect(req.url.path, endsWith('/units'));
      return response({'clinic_id': 3, 'total': 1, 'items': [unitRow()]});
    });
    final src = source(client, guard, () async => ready(role: 'admin'));
    final session = await tester.runAsync(src.open);
    await tester.pumpWidget(MaterialApp(home: BbOperation(session: session!, action: BbAction.inventory)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('bb-no-selection')), findsOneWidget);
    expect(find.text('DIN-1'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('bb-result-row-0')));
    await tester.pumpAndSettle();
    expect(find.text('DIN-1'), findsOneWidget);
    guard.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('DIN-1'), findsNothing);
    expect(find.byKey(const ValueKey('bb-result-row-0')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    guard.dispose();
    client.close();
  });
}
