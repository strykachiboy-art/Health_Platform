import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f2_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f3_workspace.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_reporting_shell.dart';
import 'rad01_f1_source_test.dart' as f1;
import 'rad01_f2_operations_test.dart' as f2;
import 'rad01_integration_contract_test.dart' as fixture;

const _shell=ValueKey('rad01-ui02c-result');
const _report=ValueKey('rad01-ui02c-report');
const _specialist=ValueKey('rad01-ui02c-specialist');
const _editor=ValueKey('rad01-ui02c-draft-editor');
const _draftPreview=ValueKey('rad01-ui02c-draft-preview');
const _frozen=ValueKey('rad01-ui02c-frozen-specialist');
const _confirm=ValueKey('rad01-ui02c-confirm');
const _text='SYNTHETIC result one';
const _boundary={'synthetic_only':true,'archive_verified':false,'diagnostic_use_authorized':false,
  'critical_delivery_confirmed':false,'diagnostic_report_signed':false,'released_to_chart':false};

Map<String,dynamic> _decision({bool critical=false,bool ack=false,bool chart=false}) => {
  'report_id':8,'record_version':1,'content_sha256':f2.digest,'synthetic_only':true,
  'critical':critical,'acknowledged':ack,'synthetic_escalated':false,'synthetic_chart_recorded':chart,
  'critical_delivery_confirmed':false,'diagnostic_report_signed':false,'released_to_chart':false,
};

Map<String,dynamic> _view({String cap='owner',bool critical=false,bool ack=false,
    bool chart=false,bool copy=false}) => {
  ..._boundary,'exam_id':7,'clinic_id':1,'patient_id':2,'imaging_order_id':4,'admission_id':null,
  'consultation_id':3,'exam_version':2,'order_version':1,'publication_id':9,'modality':'ct',
  'capability':cap,'report_id':8,'record_version':1,'content_sha256':f2.digest,
  'chart_state':chart?'active':'none','copy_state':copy?'active':'none',
  if (cap!='withdrawal') ...{
    'report_text':_text,'finalized_at':'2026-12-16T10:00:00Z',
    'decision':cap=='interpret'?null:_decision(critical:critical,ack:ack,chart:chart),
  },
  'actions':[
    if (cap=='interpret') 'result-classify'
    else if (chart) ...[if (copy) 'withdraw-copy' else if (cap=='owner') 'copy-preview','withdraw-chart']
    else if (cap=='owner') critical&&!ack?'acknowledge':'chart-decision',
  ],
};

Future<void> _size(WidgetTester t,double w) async {
  await t.binding.setSurfaceSize(Size(w,900));
  addTearDown(() => t.binding.setSurfaceSize(null));
}
Future<void> _wait(WidgetTester t,bool Function() done) async {
  await t.pump();
  for (var i=0;i<100&&!done();i++) {
    await t.runAsync(() async { await Future<void>.delayed(const Duration(milliseconds:50)); });
    await t.pump(const Duration(milliseconds:50));
  }
  expect(done(),isTrue,reason:'Current authorized read must complete within bounded wait.');
}
bool _settled(Finder target) => target.evaluate().isNotEmpty &&
    find.byType(LinearProgressIndicator).evaluate().isEmpty;
Future<void> _tap(WidgetTester t,Finder target) async {
  await t.ensureVisible(target);
  await t.pump();
  await t.runAsync(() async {
    await t.tap(target);
    await Future<void>.delayed(const Duration(milliseconds:50));
  });
  await t.pump();
}
Future<void> _selected(WidgetTester t,f1.Harness h,{bool f2Route=false,String cap='owner',bool safety=false}) async {
  late Rad01F1Session s;
  late Rad01ExamRow e;
  await t.runAsync(() async {
    s=await h.source.connect();e=await f2.select(s,cap);
  });
  await t.pumpWidget(MaterialApp(home:f2Route
    ? Rad01F2Workspace(session:s,exam:e)
    : Rad01F3Workspace(source:h.source,session:s,exam:e,safety:safety)));
}
Future<void> _finish(WidgetTester t) async {
  expect(t.takeException(),isNull);
  await t.pumpWidget(const SizedBox());
}

void main() {
  if (!rad01ReportingUiStaged) {
    testWidgets('reporting flag off retains legacy and F3 authority',(t) async {
      final h=f1.Harness((r) async {
        expect(r.method,'GET');
        expect(r.url.path,'/api/v1/radiology/integration/patients/2/records');
        return f1.jsonReply(f1.page([fixture.row(consumer:true)]));
      });
      await t.pumpWidget(MaterialApp(home:Rad01F3Workspace(source:h.source,patientId:2)));
      if (rad01F3Staged) {
        await _wait(t,()=>_settled(find.text('Review result')));
        expect(h.calls,1);
      } else {
        await t.pumpAndSettle();
        expect(find.text('Imaging access unavailable.'),findsOneWidget);
        expect(h.calls,0);
      }
      expect(find.byKey(_shell),findsNothing);
      expect(h.posts,0);
      await _finish(t);
    });
    return;
  }

  for (final w in [320.0,390.0,768.0,1440.0,1920.0]) {
    testWidgets('result shell fits ${w.toInt()} and binds exact frozen report',(t) async {
      await _size(t,w);
      final e=Rad01ExamRow.parse(f2.row('owner'),clinicId:1,capability:Rad01Capability.owner);
      final r=Rad01Result.parse(f1.staged(_view()),e);
      final scroll=ScrollController();
      addTearDown(scroll.dispose);
      await t.pumpWidget(MaterialApp(home:Rad01ResultWorkspaceShell(
        title:'Result review',available:true,busy:false,writesHeld:false,notice:null,
        result:r,records:null,previewActive:false,actions:const [],confirmation:const [],
        scroll:scroll,onRefresh:null,onReview:null,onSafety:null,onPrevious:null,onNext:null,
      )));
      await t.pumpAndSettle();
      expect(find.byKey(_shell),findsOneWidget);
      expect(find.text('Report #8 · Record v1'),findsOneWidget);
      expect(find.byKey(_report),findsOneWidget);
      expect(t.widget<Text>(find.byKey(_report)).data,_text);
      expect(find.byType(RawImage),findsNothing);
      await _finish(t);
    });
  }

  testWidgets('specialist saves exact draft reviews saved revision and freezes once',(t) async {
    await _size(t,1440);
    var state='no_draft',rev=0;
    int? version;String? text;
    final actions=<String>[];
    final h=f1.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('interpret')])); }
      if (r.url.path.endsWith('/operation-state')) { return f1.jsonReply(f1.staged(f2.op('interpret'))); }
      if (r.url.path.endsWith('/report-state')) {
        return f1.jsonReply(f1.staged(f2.report(state:state,rev:rev,version:version,text:text)));
      }
      expect(r.method,'POST');
      final body=jsonDecode(r.body) as Map<String,dynamic>;
      final action=body['action'] as String,payload=body['payload'] as Map<String,dynamic>;
      expect(payload['publication_id'],9);
      actions.add(action);
      switch (action) {
        case 'draft':
          expect(payload['expected_version'],rev);
          text=payload['content'] as String;rev++;state='private_draft';
          return f1.jsonReply(f1.staged({'report_id':8,'version':rev,'content_sha256':f2.digest,'diagnostic_report_signed':false}));
        case 'review-preview':
          return f1.jsonReply(f1.staged({'draft_revision':rev,'report_text':text,'preview_sha256':f2.digest,'diagnostic_report_signed':false}));
        case 'freeze':
          expect(payload['expected_version'],1);expect(payload['preview_sha256'],f2.digest);
          state='frozen';version=1;
          return f1.jsonReply(f1.staged(f2.frozen(text!,1)));
        default:throw StateError('Unexpected action');
      }
    });
    await _selected(t,h,f2Route:true,cap:'interpret');
    await _wait(t,()=>_settled(find.text('Read specialist report state')));
    await _tap(t,find.text('Read specialist report state'));
    await _wait(t,()=>_settled(find.byKey(_editor)));
    expect(find.byKey(_specialist),findsOneWidget);
    await t.ensureVisible(find.byKey(_editor));
    await t.enterText(find.byKey(_editor),'SYNTHETIC saved draft');
    await t.pump();
    await _tap(t,find.text('Save private draft'));
    await t.pumpAndSettle();
    await _tap(t,find.text('Confirm once'));
    await _wait(t,()=>_settled(find.text('Review exact draft preview')));
    expect(actions,['draft']);
    await t.ensureVisible(find.byKey(_editor));
    await t.enterText(find.byKey(_editor),'SYNTHETIC unsaved edit');
    await t.pump();
    final review=find.widgetWithText(OutlinedButton,'Review exact draft preview');
    expect(t.widget<OutlinedButton>(review).onPressed,isNull);
    expect(actions,['draft']);
    await t.enterText(find.byKey(_editor),'SYNTHETIC saved draft');
    await t.pump();
    await _tap(t,review);
    await _wait(t,()=>_settled(find.byKey(_draftPreview)));
    expect(t.widget<Text>(find.byKey(_draftPreview)).data,'SYNTHETIC saved draft');
    expect(find.byKey(_editor),findsNothing);
    expect(actions,['draft','review-preview']);
    await _tap(t,find.text('Freeze reviewed version once'));
    await t.pumpAndSettle();
    await _tap(t,find.text('Confirm once'));
    await _wait(t,()=>_settled(find.byKey(_frozen)));
    expect(actions,['draft','review-preview','freeze']);
    expect(find.text('Draft revision 1 · Record v1'),findsOneWidget);
    expect(find.text('Freeze reviewed version once'),findsNothing);
    expect(h.posts,3);
    await _finish(t);
  });

  testWidgets('SC active patient copy hides specialist amendment controls',(t) async {
    await _size(t,1440);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('interpret',modality:'xray')])); }
      if (r.url.path.endsWith('/operation-state')) { return f1.jsonReply(f1.staged(f2.op('interpret',modality:'xray',count:1))); }
      expect(r.url.path,'${f2.root}/report-state');
      return f1.jsonReply(f1.staged(f2.report(state:'frozen',rev:1,version:1,text:_text,released:true,modality:'xray')));
    });
    await _selected(t,h,f2Route:true,cap:'interpret');
    await _wait(t,()=>_settled(find.text('Read specialist report state')));
    await _tap(t,find.text('Read specialist report state'));
    await _wait(t,()=>_settled(find.byKey(_specialist)));
    expect(find.text('SC / X-ray · Frozen (unsigned)'),findsOneWidget);
    expect(find.byKey(_editor),findsNothing);
    expect(find.text('Append amendment'),findsNothing);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('copy issue requires exact preview and explicit confirmation',(t) async {
    await _size(t,1440);
    var issued=false;
    final actions=<String>[];
    final h=f1.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('owner')])); }
      if (r.method=='POST') {
        final b=jsonDecode(r.body) as Map<String,dynamic>;
        final action=b['action'] as String;actions.add(action);
        if (action=='copy-preview') {
          expect(b['payload'],{'publication_id':9});
          return f1.jsonReply(f1.staged({...f2.frozen(_text,1),'preview_sha256':f2.digest}));
        }
        expect(action,'copy');expect(b['payload'],{'publication_id':9,'preview_sha256':f2.digest});
        issued=true;
        return f1.jsonReply(f1.staged({...f2.frozen(_text,1),'staged_patient_released':true}));
      }
      expect(r.url.path,'${f2.root}/result-review');
      return f1.jsonReply(f1.staged(_view(chart:true,copy:issued)));
    });
    await _selected(t,h);
    await _wait(t,()=>_settled(find.text('Preview patient copy')));
    expect(find.text('Issue this patient copy'),findsNothing);
    await _tap(t,find.text('Preview patient copy'));
    await _wait(t,()=>_settled(find.text('Issue this patient copy')));
    expect(find.text('Patient copy preview'),findsOneWidget);
    expect(actions,['copy-preview']);
    await _tap(t,find.text('Issue this patient copy'));
    await _wait(t,()=>_settled(find.byKey(_confirm)));
    expect(actions,['copy-preview']);
    await _tap(t,find.byKey(_confirm));
    await _wait(t,()=>_settled(find.text('Withdraw patient copy')));
    expect(actions,['copy-preview','copy']);
    expect(find.text('Issue this patient copy'),findsNothing);
    expect(h.posts,2);
    await _finish(t);
  });

  testWidgets('critical result blocks chart action until acknowledged',(t) async {
    await _size(t,1440);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('owner')])); }
      return f1.jsonReply(f1.staged(_view(critical:true)));
    });
    await _selected(t,h);
    await _wait(t,()=>_settled(find.text('Acknowledge critical result')));
    expect(find.text('Record staged chart decision'),findsNothing);
    expect(find.text('Preview patient copy'),findsNothing);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('safety withdrawal hides report content and classification',(t) async {
    await _size(t,390);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('owner')])); }
      expect(r.url.queryParameters['capability'],'withdrawal');
      return f1.jsonReply(f1.staged(_view(cap:'withdrawal',chart:true,copy:true)));
    });
    await _selected(t,h,safety:true);
    await _wait(t,()=>_settled(find.text('Withdraw patient copy')));
    expect(find.byKey(_report),findsNothing);
    expect(find.text(_text),findsNothing);
    expect(find.text('Classification'),findsNothing);
    expect(find.text('Report withheld'),findsOneWidget);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('late result is discarded after session revocation',(t) async {
    await _size(t,1440);
    final pending=Completer<http.Response>();
    var requested=false;
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('owner')])); }
      requested=true;return pending.future;
    });
    await _selected(t,h);
    await _wait(t,()=>requested);
    h.guard.markSignedOut();
    await t.pump();
    expect(find.text('Imaging access unavailable.'),findsOneWidget);
    await t.runAsync(() async {
      pending.complete(f1.jsonReply(f1.staged(_view())));
      await Future<void>.delayed(const Duration(milliseconds:100));
    });
    await t.pumpAndSettle();
    expect(find.byKey(_report),findsNothing);
    expect(find.text('Record staged chart decision'),findsNothing);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('background mask requires explicit refreshed result',(t) async {
    await _size(t,1440);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/worklist')) { return f1.jsonReply(f1.page([f2.row('owner')])); }
      return f1.jsonReply(f1.staged(_view()));
    });
    await _selected(t,h);
    await _wait(t,()=>_settled(find.byKey(_report)));
    expect(h.calls,2);
    // No frame is required while the platform is paused. On resume the
    // old record must be absent until a fresh explicit read.
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.byKey(_report),findsNothing);
    expect(h.calls,2);
    await _tap(t,find.byTooltip('Refresh access and status'));
    await _wait(t,()=>_settled(find.byKey(_report)));
    expect(h.calls,3);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('history opens only explicitly selected scoped result',(t) async {
    await _size(t,1440);
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      if (r.url.path.endsWith('/records')) {
        expect(r.url.path,'/api/v1/radiology/integration/patients/2/records');
        expect(r.url.queryParameters['order_id'],'4');
        return f1.jsonReply(f1.page([fixture.row(consumer:true)]));
      }
      expect(r.url.path,'${f2.root}/result-review');
      return f1.jsonReply(f1.staged(_view()));
    });
    await t.pumpWidget(MaterialApp(home:Rad01F3Workspace(source:h.source,patientId:2,orderId:4)));
    await _wait(t,()=>_settled(find.text('Review result')));
    expect(h.calls,1);
    expect(find.byKey(_report),findsNothing);
    await _tap(t,find.text('Review result'));
    await _wait(t,()=>_settled(find.byKey(_report)));
    await t.pumpAndSettle();
    expect(h.calls,2);
    expect(h.posts,0);
    await _finish(t);
  });

  testWidgets('patient copy route remains separate legacy patient UI',(t) async {
    final h=f1.Harness((r) async {
      expect(r.method,'GET');
      expect(r.url.path,'/api/v1/radiology/integration/me/copies');
      return f1.jsonReply(f1.staged({'items':[fixture.copySummary()]}));
    },state:f1.actor(role:'patient'));
    await t.pumpWidget(MaterialApp(home:Rad01F3Workspace(source:h.source)));
    await _wait(t,()=>_settled(find.textContaining('Imaging copy • Exam')));
    expect(find.byKey(_shell),findsNothing);
    expect(h.calls,1);
    expect(h.posts,0);
    await _finish(t);
  });
}
