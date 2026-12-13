import 'package:clinic_system_pro/features/chat/presentation/chat_lazy_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('CHAT-PERF-01 lazily builds variable-height rows', (tester) async {
    var builds = 0;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatLazyList(
      controller: controller,
      header: const [Text('header')],
      footer: const [Text('footer')],
      rowIds: List.generate(200, (i) => 'row-$i'),
      rowBuilder: (_, i) {
        builds++;
        return SizedBox(height: 65.0 + (i % 4) * 35, child: Text('item $i'));
      },
    ))));
    await tester.pumpAndSettle();
    expect(find.text('header'), findsOneWidget);
    expect(find.text('item 0'), findsOneWidget);
    expect(builds, lessThan(30));
    expect(find.text('item 199'), findsNothing);
    followChatEnd(controller, () => true);
    await tester.pumpAndSettle();
    expect(find.text('item 199'), findsOneWidget);
    expect(find.text('footer'), findsOneWidget);
    expect(controller.position.extentAfter, lessThanOrEqualTo(0.5));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('CHAT-PERF-01 cancelled follow does not move the viewport', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatLazyList(
      controller: controller,
      header: const [], footer: const [],
      rowIds: List.generate(100, (i) => 'row-$i'),
      rowBuilder: (_, i) => SizedBox(height: 90, child: Text('item $i')),
    ))));
    await tester.pumpAndSettle();
    controller.jumpTo(120);
    await tester.pumpAndSettle();
    followChatEnd(controller, () => false);
    await tester.pumpAndSettle();
    expect(controller.offset, 120);
    expect(find.text('item 99'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('CHAT-PERF-01 clearing rows removes private content', (tester) async {
    Widget view(List<String> ids) => MaterialApp(home: Scaffold(body: ChatLazyList(
      header: const [], footer: const [], rowIds: ids,
      rowBuilder: (_, i) => Text(ids[i]),
    )));
    await tester.pumpWidget(view(['private message 1','private message 2']));
    await tester.pumpAndSettle();
    expect(find.text('private message 1'), findsOneWidget);
    await tester.pumpWidget(view([]));
    await tester.pumpAndSettle();
    expect(find.text('private message 1'), findsNothing);
    expect(find.text('private message 2'), findsNothing);
  });

  testWidgets('CHAT-PERF-01 empty page retains controls', (tester) async {
    var clicks = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatLazyList(
      header: const [Text('Search')],
      footer: [TextButton(onPressed: () { clicks++; }, child: const Text('Next page'))],
      rowIds: const [], rowBuilder: (_, _) => throw StateError('empty row'),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Search'), findsOneWidget);
    await tester.tap(find.text('Next page'));
    expect(clicks, 1);
  });
}
