import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _short = ValueKey('short-panel');
const _long = ValueKey('long-panel');
const _footer = ValueKey('page-footer');

Widget _panel(Key key, int rows) => workspaceContentPanel(Material(
  key: key,
  child: Column(
    mainAxisSize: workspacePanelAxis(true),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 40, child: Text('Worklist')),
      Flexible(
        fit: workspacePanelFit,
        child: ListView.builder(
          primary: false,
          shrinkWrap: finalWorkspacePolishStaged,
          itemExtent: 40,
          itemCount: rows,
          itemBuilder: (_, index) => Text('Record $index'),
        ),
      ),
      const SizedBox(height: 36, key: _footer, child: Text('Page controls')),
    ],
  ),
));

Widget _layout() => MaterialApp(home: Scaffold(body: Center(
  child: SizedBox(
    width: 700,
    height: 400,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _panel(_short, 2)),
        const SizedBox(width: 12),
        Expanded(child: _panel(_long, 30)),
      ],
    ),
  ),
)));

void main() {
  test('polish is subordinate to the profile and premium theme', () {
    expect(finalWorkspacePolishStaged,
      const bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
      const bool.fromEnvironment('CSP_PREMIUM_WORKSPACE_THEME_STAGED') &&
      const bool.fromEnvironment('CSP_FINAL_WORKSPACE_POLISH_STAGED'));
    expect(workspacePanelAxis(false), MainAxisSize.min);
  });

  testWidgets('short and long surfaces retain independent height', (tester) async {
    await tester.pumpWidget(_layout());
    final short = tester.getRect(find.byKey(_short));
    final long = tester.getRect(find.byKey(_long));
    expect(short.width, long.width);
    expect(short.top, long.top);
    expect(long.height, 400);
    expect(short.height, finalWorkspacePolishStaged ? 156 : 400);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long worklist remains scrollable with a reachable footer', (tester) async {
    await tester.pumpWidget(_layout());
    final list = find.descendant(of: find.byKey(_long), matching: find.byType(Scrollable));
    final footer = find.descendant(of: find.byKey(_long), matching: find.byKey(_footer));
    expect(footer, findsOneWidget);
    expect(tester.getRect(footer).bottom, lessThanOrEqualTo(tester.getRect(find.byKey(_long)).bottom));
    await tester.scrollUntilVisible(find.descendant(
      of: find.byKey(_long), matching: find.text('Record 29')),
      160, scrollable: list, maxScrolls: 30);
    await tester.pumpAndSettle();
    expect(footer, findsOneWidget);
    expect(tester.getRect(footer).bottom, lessThanOrEqualTo(tester.getRect(find.byKey(_long)).bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact lane is bounded without stretching the short panel', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: SizedBox(width: 300, height: 240, child: _panel(_short, 1)),
    ))));
    final rect = tester.getRect(find.byKey(_short));
    expect(rect.width, 300);
    expect(rect.height, finalWorkspacePolishStaged ? 116 : 240);
    expect(tester.takeException(), isNull);
  });
}
