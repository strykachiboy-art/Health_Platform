import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f1_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_workstation_shell.dart';
import 'rad01_f1_source_test.dart' as f1;
import 'rad01_integration_contract_test.dart' as fixture;

const _shell = ValueKey('rad01-ui02-workstation');
const _selected = ValueKey('rad01-ui02-selected-exam');
const _search = ValueKey('rad01-ui02-search');
const _exam7 = ValueKey('rad01-ui02-exam-7');
const _exam8 = ValueKey('rad01-ui02-exam-8');

Map<String, dynamic> _second() => {
  ...fixture.row(), 'id': 8, 'exam_id': 8, 'patient_id': 3,
  'imaging_order_id': 5, 'label': 'SYNTHETIC-EXAM-B',
};

List<Rad01ExamRow> _rows() => [fixture.row(), _second()].map((raw) =>
  Rad01ExamRow.parse(raw, clinicId: 1, capability: Rad01Capability.owner,
    stationCode: 'TEST_CT')).toList(growable: false);

Future<void> _size(WidgetTester tester, double width) async {
  await tester.binding.setSurfaceSize(Size(width, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Future<void> _tapVisible(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  if (!rad01WorkstationUiStaged) {
    testWidgets('flag off preserves existing F1 workspace and gate', (tester) async {
      final h = f1.Harness((r) async => throw StateError('Unexpected request'),
          state: f1.actor(role: 'support_staff'));
      await tester.pumpWidget(MaterialApp(home: Rad01F1Workspace(source: h.source)));
      await tester.pumpAndSettle();
      expect(find.byKey(_shell), findsNothing);
      expect(find.byKey(const ValueKey('rad01-f1-boundary')), findsOneWidget);
      expect(find.text('Read assigned examinations'),
          rad01F1Staged ? findsOneWidget : findsNothing);
      expect(h.calls, 0);
      await tester.pumpWidget(const SizedBox());
    });
    return;
  }

  for (final width in [320.0, 390.0, 768.0, 1440.0, 1920.0]) {
    testWidgets('assigned workstation fits ${width.toInt()} and never auto selects',
        (tester) async {
      await _size(tester, width);
      final rows = _rows();
      Rad01ExamRow? selected;
      await tester.pumpWidget(MaterialApp(home: StatefulBuilder(
        builder: (context, update) => Rad01WorkstationShell(
          connected: true, busy: false, writesHeld: false, clinicId: 1,
          rows: rows, selected: selected, controls: const [], actions: null,
          page: 1, hasNext: false, onRefresh: null, onPrevious: null, onNext: null,
          onSelect: (exam) => update(() => selected = exam),
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(_selected), findsNothing);
      expect(find.byKey(_exam7), findsOneWidget);
      await _tapVisible(tester, find.byKey(_exam8));
      expect(identical(selected, rows[1]), isTrue);
      expect(find.byKey(_selected), findsOneWidget);
      expect(find.text('Patient #3 · Clinic #1'), findsOneWidget);
      expect(find.byKey(const ValueKey('rad01-ui02-held-image')), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
      if (width < 760) {
        await _tapVisible(tester, find.byKey(const ValueKey('rad01-ui02-back-to-queue')));
        expect(find.byKey(_exam7), findsOneWidget);
        expect(find.byKey(_selected), findsNothing);
      } else {
        expect(find.byKey(_exam7), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('filter is limited to current page and revoked data is cleared', (tester) async {
    await _size(tester, 1440);
    var rows = _rows();
    var connected = true;
    var page = 1;
    Rad01ExamRow? selected;
    late StateSetter setParent;
    await tester.pumpWidget(MaterialApp(home: StatefulBuilder(builder: (context, update) {
      setParent = update;
      return Rad01WorkstationShell(
        connected: connected, busy: false, writesHeld: false, clinicId: connected ? 1 : null,
        rows: rows, selected: selected, controls: const [], actions: null, page: page,
        hasNext: false, onRefresh: null, onPrevious: null, onNext: null,
        onSelect: (exam) => update(() => selected = exam),
      );
    })));
    await tester.enterText(find.byKey(_search), 'synthetic-exam-b');
    await tester.pumpAndSettle();
    expect(find.byKey(_exam7), findsNothing);
    expect(find.byKey(_exam8), findsOneWidget);
    expect(find.text('1 of 2 exams on page 1'), findsOneWidget);
    expect(selected, isNull);
    setParent(() { rows = _rows(); page = 2; });
    await tester.pumpAndSettle();
    expect(find.byKey(_exam7), findsOneWidget);
    expect(find.text('2 of 2 exams on page 2'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(_search)).controller!.text, isEmpty);
    await _tapVisible(tester, find.byKey(_exam8));
    setParent(() => connected = false);
    await tester.pumpAndSettle();
    expect(find.byKey(_exam8), findsNothing);
    expect(find.byKey(_selected), findsNothing);
    expect(find.byKey(_search), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('authorized support read selects exact row and clears on sign out', (tester) async {
    await _size(tester, 1440);
    final h = f1.Harness((r) async {
      expect(r.method, 'GET');
      expect(r.url.path, '/api/v1/radiology/integration/worklist');
      expect(r.url.queryParameters['station_code'], 'TEST_CT');
      expect(r.url.queryParameters['capability'], 'acquire');
      return f1.jsonReply(f1.page([
        {...fixture.row(), 'capability': 'acquire'},
        {..._second(), 'capability': 'acquire'},
      ]));
    }, state: f1.actor(role: 'support_staff'));
    await tester.pumpWidget(MaterialApp(home: Rad01F1Workspace(source: h.source)));
    await tester.pumpAndSettle();
    expect(find.byKey(_shell), findsOneWidget);
    expect(find.text('Independent review'), findsNothing);
    final station = find.byWidgetPredicate((w) => w is TextField &&
        w.decoration?.labelText == 'Configured synthetic station code');
    await tester.enterText(station, 'TEST_CT');
    final read = find.text('Read assigned examinations');
    await tester.ensureVisible(read);
    await tester.runAsync(() async {
      await tester.tap(read);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var step = 0; step < 100 && (find.byKey(_exam8).evaluate().isEmpty ||
        find.byType(LinearProgressIndicator).evaluate().isNotEmpty); step++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byKey(_selected), findsNothing);
    await _tapVisible(tester, find.byKey(_exam8));
    expect(find.text('Patient #3 · Clinic #1'), findsOneWidget);
    expect(find.text('Cancel with current version'), findsNothing);
    expect(h.calls, 1);
    expect(h.posts, 0);
    await tester.enterText(station, 'OTHER_CT');
    await tester.pumpAndSettle();
    expect(find.byKey(_exam8), findsNothing);
    expect(find.byKey(_selected), findsNothing);
    h.guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(find.text('Read assigned examinations'), findsNothing);
    expect(find.byKey(_search), findsNothing);
    expect(h.calls, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('doctor workstation at 320 retains existing workflow navigation', (tester) async {
    await _size(tester, 320);
    final h = f1.Harness((r) async => throw StateError('Unexpected request'));
    await tester.pumpWidget(MaterialApp(home: Rad01F1Workspace(source: h.source)));
    await tester.pumpAndSettle();
    expect(find.byKey(_shell), findsOneWidget);
    expect(find.text('Managed worklist'), findsOneWidget);
    expect(find.text('Load station registry'), findsOneWidget);
    expect(h.calls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unapproved role cannot read or expose controls', (tester) async {
    final h = f1.Harness((r) async => throw StateError('Unexpected request'),
        state: f1.actor(role: 'admin'));
    await tester.pumpWidget(MaterialApp(home: Rad01F1Workspace(source: h.source)));
    await tester.pumpAndSettle();
    expect(find.byKey(_shell), findsOneWidget);
    expect(find.text('Read assigned examinations'), findsNothing);
    expect(find.byKey(_search), findsNothing);
    expect(h.calls, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
