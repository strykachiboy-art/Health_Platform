import 'package:clinic_system_pro/presentation/widgets/workspace_loaded_pager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('loaded pages are bounded, ordered and clamped without fabricated rows', () {
    final loaded = List<int>.generate(19, (i) => i + 1);
    final last = LoadedWorkspacePage(loaded, 100, 8);
    expect(last.rows, [17, 18, 19]);
    expect(last.index, 2);
    expect(last.pageCount, 3);
    expect(last.total, 19);
    expect(LoadedWorkspacePage(loaded, -2, 8).rows, loaded.take(8));
    expect(LoadedWorkspacePage(<int>[], 100, 8).rows, isEmpty);
  });

  testWidgets('loaded next is separate from acquiring a new server page', (tester) async {
    var prev = 0, next = 0, fetch = 0;
    Future<void> mount(int index, bool enabled, bool hasMore) async {
      final window = LoadedWorkspacePage([1, 2, 3], index, 2);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
        child: SizedBox(width: 240, child: WorkspaceLoadedPager(
          prefix: 'proof', start: window.start, end: window.end,
          total: window.total, index: window.index, pageCount: window.pageCount,
          enabled: enabled, hasMore: hasMore, fetching: !enabled,
          onPrevious: () => prev++, onNext: () => next++, onFetch: () => fetch++,
        )),
      ))));
    }
    await mount(0, true, true);
    await tester.tap(find.byKey(const ValueKey('proof-next')));
    expect(next, 1);
    expect(fetch, 0);
    await mount(1, true, true);
    await tester.tap(find.byKey(const ValueKey('proof-next')));
    expect(fetch, 1);
    await tester.tap(find.byKey(const ValueKey('proof-previous')));
    expect(prev, 1);
    await mount(1, false, true);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('proof-next'))).onPressed, isNull);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('proof-previous'))).onPressed, isNull);
    await mount(1, true, false);
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('proof-next'))).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });
}
