import 'package:clinic_system_pro/features/storage/data/storage_observation.dart';
import 'package:clinic_system_pro/features/storage/presentation/storage_dashboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'storage_observation_test.dart' as fixture;

void main() {
  for (final width in [320.0,1100.0]) {
    for (final brightness in [Brightness.light,Brightness.dark]) {
      testWidgets('storage responsive $width $brightness', (tester) async {
        tester.view.devicePixelRatio=1;
        tester.view.physicalSize=Size(width,1000);
        addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
        final data=StorageOverview.parse(fixture.envelope([fixture.receipt()]),7);
        await tester.pumpWidget(MaterialApp(theme:ThemeData(brightness:brightness),home:Scaffold(body:StorageOverviewView(data:data))));
        await tester.pumpAndSettle();
        expect(find.text('Known measured storage'),findsOneWidget);
        expect(find.text('Private-media allocation'),findsOneWidget);
        expect(find.text('Partial coverage · Historical observations'),findsOneWidget);
        expect(tester.takeException(),isNull);
      });
    }
  }
  testWidgets('empty history does not invent usage', (tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:StorageOverviewView(data:StorageOverview.parse(fixture.envelope([]),7)))));
    await tester.pumpAndSettle();expect(find.text('No storage measurements recorded. Usage is unknown, not zero.'),findsOneWidget);expect(find.text('Known measured storage'),findsNothing);
  });
  testWidgets('select historical observation', (tester) async {
    tester.view.devicePixelRatio=1;tester.view.physicalSize=const Size(1100,1000);
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final data=StorageOverview.parse(fixture.envelope([fixture.receipt(),fixture.receipt(stamp:1796790000,bytes:2048,id:'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')]),7);
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:StorageOverviewView(data:data))));
    await tester.pumpAndSettle();
    final measured = find.ancestor(
      of: find.text('Known measured storage'),
      matching: find.byWidgetPredicate((widget) =>
          widget is Column && widget.children.any((child) =>
              child is Text && child.data == 'Known measured storage')),
    );
    Finder measuredValue(String value) =>
        find.descendant(of: measured, matching: find.text(value));
    expect(measured, findsOneWidget);
    expect(measuredValue('768 B'), findsOneWidget);
    expect(measuredValue('2.00 KiB'), findsNothing);
    final dropdown=tester.widget<DropdownButton<int>>(find.byKey(const ValueKey('storage-observation-select')));
    dropdown.onChanged!(1);await tester.pumpAndSettle();
    expect(measured, findsOneWidget);
    expect(measuredValue('2.00 KiB'), findsOneWidget);
    expect(measuredValue('768 B'), findsNothing);
    expect(tester.widget<DropdownButton<int>>(find.byKey(
        const ValueKey('storage-observation-select'))).value, 1);
    expect(tester.takeException(),isNull);
  });
}
