import 'package:flutter/foundation.dart' as foundation;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/notifications/presentation/staged_notification_panel.dart';

void main() {
  testWidgets('Windows notification controls keep labels and actions without tooltips', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      var inbox = 0;
      var refresh = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Row(children: [
        StagedNotificationAction(label: 'Notification inbox', icon: Icons.notifications_outlined, onPressed: () => inbox++),
        StagedNotificationAction(label: 'Refresh live notifications', icon: Icons.refresh, onPressed: () => refresh++),
      ]))));
      expect(find.byTooltip('Notification inbox'), findsNothing);
      expect(find.byTooltip('Refresh live notifications'), findsNothing);
      expect(find.bySemanticsLabel('Notification inbox'), findsWidgets);
      expect(find.bySemanticsLabel('Refresh live notifications'), findsWidgets);
      await tester.tap(find.byIcon(Icons.notifications_outlined));
      await tester.tap(find.byIcon(Icons.refresh));
      expect(inbox, 1);
      expect(refresh, 1);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body:
        StagedNotificationAction(label: 'Refresh live notifications', icon: Icons.refresh, onPressed: null),
      )));
      expect(tester.widget<IconButton>(find.byType(IconButton)).onPressed, isNull);
      expect(find.bySemanticsLabel('Refresh live notifications'), findsWidgets);
    } finally {
      semantics.dispose();
    }
  }, variant: const TargetPlatformVariant({foundation.TargetPlatform.windows}));

  testWidgets('Other platforms retain notification tooltips', (tester) async {
    var presses = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Row(children: [
      StagedNotificationAction(label: 'Notification inbox', icon: Icons.notifications_outlined, onPressed: () => presses++),
      StagedNotificationAction(label: 'Refresh live notifications', icon: Icons.refresh, onPressed: () => presses++),
    ]))));
    expect(find.byTooltip('Notification inbox'), findsOneWidget);
    expect(find.byTooltip('Refresh live notifications'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.notifications_outlined));
    await tester.tap(find.byIcon(Icons.refresh));
    expect(presses, 2);
  }, variant: const TargetPlatformVariant({foundation.TargetPlatform.android}));
}
