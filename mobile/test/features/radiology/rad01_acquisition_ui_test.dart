import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f2_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_acquisition_shell.dart';
import 'rad01_f1_source_test.dart' as f1;
import 'rad01_f2_operations_test.dart' as f2;

const _shell = ValueKey('rad01-ui02b-workstation');
const _exam = ValueKey('rad01-ui02b-exam');
const _viewport = ValueKey('rad01-ui02b-viewport');
const _pixels = ValueKey('rad01-ui02b-pixels');
const _open = ValueKey('rad01-ui02b-open');
const _previous = ValueKey('rad01-ui02b-previous');
const _next = ValueKey('rad01-ui02b-next');
const _close = ValueKey('rad01-ui02b-close');

Future<void> _size(WidgetTester tester, double width) async {
  await tester.binding.setSurfaceSize(Size(width, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Future<void> _wait(WidgetTester tester, bool Function() done) async {
  await tester.pump();
  for (var i=0; i<100 && !done(); i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue, reason: 'Expected authorized read must complete within bounded wait.');
}

bool _settled(Finder target) =>
    target.evaluate().isNotEmpty && find.byType(LinearProgressIndicator).evaluate().isEmpty;

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.runAsync(() async {
    await tester.tap(target);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump();
}

Future<void> _mount(WidgetTester tester, f1.Harness harness, String cap) async {
  late Rad01F1Session s;
  late Rad01ExamRow e;
  await tester.runAsync(() async {
    s=await harness.source.connect();
    e=await f2.select(s,cap);
  });
  await tester.pumpWidget(MaterialApp(home: Rad01F2Workspace(session:s,exam:e)));
}

f1.Harness _support() => f1.Harness((r) async {
  expect(r.method,'GET');
  if (r.url.path.endsWith('/worklist')) {
    return f1.jsonReply(f1.page([f2.row('acquire')]));
  }
  expect(r.url.path,'${f2.root}/operation-state');
  return f1.jsonReply(f1.staged(f2.op('acquire',device:false,study:'not_validated',count:0)));
},state:f1.actor(role:'support_staff'));

void main() {
  if (!rad01AcquisitionUiStaged) {
    testWidgets('acquisition flag off preserves legacy and F2 authority', (tester) async {
      final h=_support();
      if (!rad01F1Staged) {
        await tester.runAsync(() async {
          await expectLater(h.source.connect(),throwsA(isA<Rad01Unavailable>()));
        });
        expect(h.calls,0);
        expect(h.posts,0);
        return;
      }
      await _mount(tester,h,'acquire');
      if (rad01F2Staged) {
        await _wait(tester, () => _settled(find.text('Record configured synthetic device evidence')));
        expect(h.calls,2);
      } else {
        await tester.pumpAndSettle();
        expect(find.text('Record configured synthetic device evidence'),findsNothing);
        expect(h.calls,1);
      }
      expect(find.byKey(_shell),findsNothing);
      expect(find.byKey(const ValueKey('rad01-f2-boundary')),findsOneWidget);
      expect(h.posts,0);
      await tester.pumpWidget(const SizedBox());
    });
    return;
  }

  for (final width in [320.0,390.0,768.0,1440.0,1920.0]) {
    testWidgets('acquisition shell fits ${width.toInt()} without fabricated pixels', (tester) async {
      await _size(tester,width);
      final e=Rad01ExamRow.parse(f2.row('interpret'),clinicId:1,capability:Rad01Capability.interpret);
      final o=Rad01Operation.parse(f1.staged(f2.op('interpret')),e);
      await tester.pumpWidget(MaterialApp(home:Rad01AcquisitionShell(
        operation:o,busy:false,writesHeld:false,notice:null,onRefresh:null,
        operations:const [],reporting:const [],image:null,study:null,slice:0,
        onOpen:null,onPrevious:null,onNext:null,onClose:null,
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(_shell),findsOneWidget);
      expect(find.byKey(_exam),findsOneWidget);
      expect(find.byKey(_viewport),findsOneWidget);
      expect(find.byKey(_pixels),findsNothing);
      expect(find.byKey(_next),findsNothing);
      expect(find.byKey(_previous),findsNothing);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('CT reads exact ordered frames and closes in memory preview', (tester) async {
    await _size(tester,1440);
    final frames=<String>[];
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) {
        return f1.jsonReply(f1.page([f2.row('interpret')]));
      }
      if (r.url.path.endsWith('/operation-state')) {
        return f1.jsonReply(f1.staged(f2.op('interpret')));
      }
      if (r.url.path=='${f2.viewer}/descriptor') {
        return f2.secured(utf8.encode(jsonEncode(f2.descriptor())),'application/json');
      }
      if (r.url.path=='${f2.viewer}/studies/${f2.uid}/metadata') {
        return f2.secured(utf8.encode(jsonEncode([
          f2.meta('2.25.790',2),f2.meta(f2.sop,1),
        ])),'application/dicom+json');
      }
      final expected='${f2.viewer}/studies/${f2.uid}/series/${f2.series}/instances/';
      expect(r.url.path,anyOf('$expected${f2.sop}/frames/1','${expected}2.25.790/frames/1'));
      frames.add(r.url.path);
      return f2.frameReply();
    });
    await _mount(tester,h,'interpret');
    await _wait(tester,()=>_settled(find.byKey(_open)));
    expect(find.byKey(_pixels),findsNothing);
    await _tap(tester,find.byKey(_open));
    await _wait(tester,()=>_settled(find.byKey(_pixels)));
    expect(find.text('1/2'),findsOneWidget);
    expect(tester.widget<RawImage>(find.byKey(_pixels)).image!.width,2);
    expect(tester.widget<OutlinedButton>(find.byKey(_previous)).onPressed,isNull);
    await _tap(tester,find.byKey(_next));
    await _wait(tester,()=>_settled(find.byKey(_pixels)) && find.text('2/2').evaluate().isNotEmpty);
    expect(tester.widget<OutlinedButton>(find.byKey(_next)).onPressed,isNull);
    expect(frames,[
      '${f2.viewer}/studies/${f2.uid}/series/${f2.series}/instances/${f2.sop}/frames/1',
      '${f2.viewer}/studies/${f2.uid}/series/${f2.series}/instances/2.25.790/frames/1',
    ]);
    await _tap(tester,find.byKey(_close));
    expect(find.byKey(_pixels),findsNothing);
    expect(find.byKey(_next),findsNothing);
    expect(h.posts,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('SC preview is a single image and logout clears pixels and report entry', (tester) async {
    await _size(tester,390);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) {
        return f1.jsonReply(f1.page([f2.row('interpret',modality:'xray')]));
      }
      if (r.url.path.endsWith('/operation-state')) {
        return f1.jsonReply(f1.staged(f2.op('interpret',modality:'xray',count:1)));
      }
      expect(r.url.path,'${f2.root}/studies/9/instance');
      return f2.secured(f2.scFixture(),'application/dicom');
    });
    await _mount(tester,h,'interpret');
    await _wait(tester,()=>_settled(find.byKey(_open)));
    await _tap(tester,find.byKey(_open));
    await _wait(tester,()=>_settled(find.byKey(_pixels)));
    expect(find.byKey(_previous),findsNothing);
    expect(find.byKey(_next),findsNothing);
    expect(find.text('Read specialist report state'),findsOneWidget);
    expect(h.calls,3);
    h.guard.markSignedOut();
    await tester.pumpAndSettle();
    expect(find.byKey(_pixels),findsNothing);
    expect(find.byKey(_exam),findsNothing);
    expect(find.text('Read specialist report state'),findsNothing);
    expect(h.posts,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('support acquisition scope cannot expose preview or specialist report', (tester) async {
    await _size(tester,1440);
    final h=_support();
    await _mount(tester,h,'acquire');
    await _wait(tester,()=>_settled(find.text('Record configured synthetic device evidence')));
    expect(find.text('Dispatch to staged archive'),findsNothing);
    expect(find.byKey(_open),findsNothing);
    expect(find.text('Read specialist report state'),findsNothing);
    expect(find.text('Review frozen result'),findsNothing);
    expect(h.calls,2);
    expect(h.posts,0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('quarantined study offers neither retrieval nor specialist report', (tester) async {
    await _size(tester,1440);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) {
        return f1.jsonReply(f1.page([f2.row('interpret')]));
      }
      expect(r.url.path,'${f2.root}/operation-state');
      return f1.jsonReply(f1.staged(f2.op('interpret',study:'quarantined',count:0)));
    });
    await _mount(tester,h,'interpret');
    await _wait(tester,()=>_settled(find.byKey(_exam)));
    expect(find.text('Quarantined — image retrieval and reporting unavailable.'),findsOneWidget);
    expect(find.byKey(_open),findsNothing);
    expect(find.byKey(_pixels),findsNothing);
    expect(find.text('Read specialist report state'),findsNothing);
    expect(h.calls,2);
    expect(h.posts,0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('revocation during SC response never renders late pixels', (tester) async {
    await _size(tester,1440);
    final pending=Completer<http.Response>();
    var requested=false;
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) {
        return f1.jsonReply(f1.page([f2.row('interpret',modality:'xray')]));
      }
      if (r.url.path.endsWith('/operation-state')) {
        return f1.jsonReply(f1.staged(f2.op('interpret',modality:'xray',count:1)));
      }
      expect(r.url.path,'${f2.root}/studies/9/instance');
      requested=true;
      return pending.future;
    });
    await _mount(tester,h,'interpret');
    await _wait(tester,()=>_settled(find.byKey(_open)));
    await _tap(tester,find.byKey(_open));
    await _wait(tester,()=>requested);
    h.guard.markSignedOut();
    await tester.pump();
    expect(find.byKey(_exam),findsNothing);
    await tester.runAsync(() async {
      pending.complete(f2.secured(f2.scFixture(),'application/dicom'));
      await Future<void>.delayed(const Duration(milliseconds:100));
    });
    await tester.pumpAndSettle();
    expect(find.byKey(_pixels),findsNothing);
    expect(find.byKey(_exam),findsNothing);
    expect(find.byKey(_open),findsNothing);
    expect(h.posts,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
