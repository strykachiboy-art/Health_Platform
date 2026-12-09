import 'package:clinic_system_pro/features/chat/presentation/communication_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../data/patient_waiting_state_test.dart' as fixtures;

void main() {
  for (final brightness in Brightness.values) {
    for (final width in [320.0, 1100.0]) {
      testWidgets('waiting room fits $width $brightness', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var refreshed = 0;
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(body: SingleChildScrollView(child: PatientWaitingPanel(row: fixtures.waitingRow(), onRefresh: () => refreshed++))),
        ));
        expect(find.text('Awaiting host'), findsOneWidget);
        expect(find.text('Camera and microphone not connected'), findsOneWidget);
        expect(find.text('Appointment #77'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('patient-waiting-refresh')));
        await tester.tap(find.byKey(const ValueKey('patient-waiting-refresh')));
        expect(refreshed, 1);
        expect(tester.takeException(), isNull);
      });
    }
  }
  testWidgets('missing server contract cannot show ready state', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PatientWaitingPanel(
      row: fixtures.waitingRow(waiting: 'admission_eligible', status: 'open')..remove('media_connected'), onRefresh: null,
    ))));
    expect(find.text('Readiness not verified'), findsOneWidget);
    expect(find.text('Ready to request admission'), findsNothing);
    expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('patient-waiting-refresh'))).onPressed, isNull);
  });
  for (final (started, stopped, connected, label) in <(bool, bool, bool, String)>[
    (false, false, false, 'Not connected'),
    (true, false, false, 'Connection unconfirmed'),
    (true, false, true, 'Server-confirmed media'),
    (true, true, true, 'Media stopped'),
    (false, false, true, 'Not connected'),
  ]) {
    testWidgets('media panel $label ($started/$stopped/$connected)', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MediaConnectionPanel(
        video: true, started: started, stopped: stopped, busy: false, connected: connected, notice: 'Synthetic status',
      ))));
      expect(find.text(label), findsOneWidget);
      if (label != 'Server-confirmed media') expect(find.text('Server-confirmed media'), findsNothing);
    });
  }
}
