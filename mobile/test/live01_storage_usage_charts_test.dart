import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation.dart';
import 'package:clinic_system_pro/features/storage/presentation/storage_usage_charts.dart';
import 'package:clinic_system_pro/features/storage/presentation/storage_dashboard.dart';

import 'features/storage/storage_observation_test.dart' as fixture;

StorageOverview _overview({Map<String, dynamic>? row}) => StorageOverview.parse(
  fixture.envelope([row ?? fixture.receipt(), fixture.receipt(stamp: 1796790000, bytes: 512, id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')]), 7,
);

Future<void> _show(WidgetTester tester, StorageOverview data, {int selected = 0, Brightness brightness = Brightness.light}) async {
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: StorageUsageCharts(observations: data.observations, selected: data.observations[selected]))),
  ));
  await tester.pumpAndSettle();
}

void main() {
  for (final width in [320.0, 1100.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('charts render measured history and quota at $width $brightness', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 1000);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await _show(tester, _overview(), brightness: brightness);
        expect(find.byKey(const ValueKey('storage-trend-chart')), findsOneWidget);
        expect(find.text('Selected observation: 768 B'), findsOneWidget);
        expect(find.byKey(const ValueKey('storage-share-chat_attachment')), findsOneWidget);
        expect(find.text('768 B · 100.0%'), findsOneWidget);
        expect(find.byKey(const ValueKey('storage-share-organization_branding')), findsNothing);
        expect(find.byKey(const ValueKey('storage-share-radiology_pacs')), findsNothing);
        expect(find.byKey(const ValueKey('storage-pilot-capacity-chart')), findsOneWidget);
        expect(find.text('768 B / 1.00 KiB · 75.0%'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
  testWidgets('historical selection uses selected receipt not latest', (tester) async {
    await _show(tester, _overview(), selected: 1);
    expect(find.text('Selected observation: 512 B'), findsOneWidget);
    expect(find.text('512 B · 100.0%'), findsOneWidget);
    expect(find.text('Selected observation: 768 B'), findsNothing);
  });
  testWidgets('zero measured usage does not manufacture a chart denominator', (tester) async {
    await _show(tester, _overview(row: fixture.receipt(bytes: 0)));
    expect(find.textContaining('No positive measured bytes'), findsOneWidget);
    expect(find.byKey(const ValueKey('storage-share-chat_attachment')), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('counter mismatch hides capacity chart', (tester) async {
    final receipt = fixture.receipt();
    fixture.quota(receipt).addAll({'status': 'counter_mismatch', 'remaining_bytes': null, 'overage_bytes': null, 'warning_percent': null});
    await _show(tester, _overview(row: receipt));
    expect(find.byKey(const ValueKey('storage-pilot-capacity-chart')), findsNothing);
    expect(find.text('Capacity chart unavailable: quota counter mismatch.'), findsOneWidget);
  });
  testWidgets('no allocation does not display a false zero capacity', (tester) async {
    final receipt = fixture.receipt();
    fixture.quota(receipt).addAll({'status': 'not_allocated', 'allocated_bytes': null, 'accounted_bytes': null, 'remaining_bytes': null, 'overage_bytes': null, 'warning_percent': null, 'revision': null, 'receipt_mismatches': null});
    await _show(tester, _overview(row: receipt));
    expect(find.byKey(const ValueKey('storage-pilot-capacity-chart')), findsNothing);
    expect(find.text('Capacity chart unavailable: no pilot allocation recorded.'), findsOneWidget);
  });
  testWidgets('one observation is not called a trend', (tester) async {
    final data = StorageOverview.parse(fixture.envelope([fixture.receipt()]), 7);
    await _show(tester, data);
    expect(find.text('More observations are needed to show a trend.'), findsOneWidget);
  });
  testWidgets('no measurements dashboard renders no charts', (tester) async {
    final data = StorageOverview.parse(fixture.envelope([]), 7);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StorageOverviewView(data: data))));
    await tester.pumpAndSettle();
    expect(find.byType(StorageUsageCharts), findsNothing);
    expect(find.textContaining('Usage is unknown, not zero.'), findsOneWidget);
  });
}
