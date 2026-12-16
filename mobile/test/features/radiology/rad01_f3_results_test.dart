import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart';
import 'package:clinic_system_pro/features/radiology/presentation/rad01_f3_workspace.dart';
import 'package:clinic_system_pro/features/home/presentation/authenticated_home_screen.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/models/clinical_order_summary.dart';
import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';
import 'package:clinic_system_pro/features/unified_search/data/search_source.dart';
import '../unified_search/search_contract_test.dart' as search;
import '../problems/problem_contract_test.dart' as fixtures;
import 'rad01_f1_source_test.dart' as h;
import 'rad01_f2_operations_test.dart' as f;
import 'rad01_integration_contract_test.dart' as i;

const _boundary = {'synthetic_only':true, 'archive_verified':false,'diagnostic_use_authorized':false,
  'critical_delivery_confirmed':false,'diagnostic_report_signed':false,'released_to_chart':false};
const _text = 'SYNTHETIC result one';
Map<String,dynamic> _decision({bool critical = false, bool ack = false, bool chart = false}) => {
  'report_id':8,'record_version':1,'content_sha256':f.digest,'synthetic_only':true,
  'critical':critical,'acknowledged':ack,'synthetic_escalated':false,'synthetic_chart_recorded':chart,
  'critical_delivery_confirmed':false,'diagnostic_report_signed':false,'released_to_chart':false,
};
Map<String,dynamic> _view({String cap = 'owner',bool critical = false,bool ack = false,
    bool chart = false,bool copy = false}) => {
  ..._boundary,'exam_id':7,'clinic_id':1,'patient_id':2,'imaging_order_id':4,'admission_id':null,
  'consultation_id':3,'exam_version':2,'order_version':1,'publication_id':9,'modality':'ct',
  'capability':cap,'report_id':8,'record_version':1,'content_sha256':f.digest,
  'chart_state':chart ? 'active' : 'none','copy_state':copy ? 'active' : 'none',
  if (cap != 'withdrawal') ...{'report_text':_text,'finalized_at':'2026-12-16T10:00:00Z',
    'decision':cap == 'interpret' ? null : _decision(critical:critical,ack:ack,chart:chart)},
  'actions':[
    if (cap == 'interpret') 'result-classify'
    else if (chart) ...[if (copy) 'withdraw-copy' else if (cap == 'owner') 'copy-preview','withdraw-chart']
    else if (cap == 'owner') critical && !ack ? 'acknowledge' : 'chart-decision',
  ],
};

Future<(Rad01F1Session,Rad01Result)> _start(h.Harness harness,{String cap='owner'}) async {
  final s = await harness.source.connect();
  return (s,await s.reviewResult(await f.select(s,cap)));
}

class _Device implements ClinicPrintDevice {
  int layouts = 0;
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> present(Future<Uint8List> Function() layout) async {
    await layout();
    layouts++;
    return true;
  }
}

Future<void> _print(int version, bool success) async {
  final harness = h.Harness((_) async => throw StateError('unexpected'),state:h.actor(role:'patient'));
  final recipient = await harness.source.recipient();
  final device = _Device();
  final service = ClinicPrintService(api:harness.api,guard:harness.guard,loadSession:recipient.printSession,
    device:device,clientFactory:() => MockClient((request) async {
      expect(request.url.path,'/api/v1/radiology/integration/me/copies/7/pdf');
      return http.Response.bytes(utf8.encode('%PDF-1.7\nsynthetic\n%%EOF\n'),200,headers:{
        'content-type':'application/pdf','cache-control':'private, no-store, max-age=0',
        'content-disposition':'attachment; filename="staged-radiology-copy.pdf"',
        'x-content-type-options':'nosniff','x-source-sha256':f.digest,
        'x-radiology-scope':'synthetic-nondiagnostic-only','x-rad01-exam':'7','x-rad01-version':'$version',
      });
    }));
  final result = service.printCurrent(source:ClinicPrintSource.stagedRadiology,id:7,
    integratedVersion:1,active:() => true);
  if (success) { expect(await result,isTrue); } else { await expectLater(result,throwsA(isA<ClinicPrintUnavailable>())); }
  expect(device.layouts,success ? 1 : 0);
}

void main() {
  if (!rad01F3Staged) {
    test('F3 off blocks patient access and home entry',() async {
      final x = h.Harness((_) async => throw StateError('unexpected'),state:h.actor(role:'patient'));
      await expectLater(x.source.recipient(),throwsA(isA<Rad01Unavailable>()));
      expect(homeDestinationsFor(role:'patient',clinicContextId:1).any((d) => d.id=='rad01_f3_copies'),isFalse);
      expect(x.calls,0);
    });
    return;
  }
  test('F3 home entry is patient and clinic scoped',(){
    for (final role in ['doctor','nurse','admin','patient']) {
      expect(homeDestinationsFor(role:role,clinicContextId:1).any((d) => d.id=='rad01_f3_copies'),role=='patient');
    }
  });
  test('F3 ordered history carries patient and exact order',() async {
    final x = h.Harness((r) async {
      expect(r.url.path,'/api/v1/radiology/integration/patients/2/records');
      expect(r.url.queryParameters['order_id'],'4');
      return h.jsonReply(h.page([i.row(consumer:true)]));
    });
    final s = await x.source.connect();
    expect((await s.records(2,order:4)).items.single.consultationId,3);
  });
  test('F3 history rejects wrong patient and order',() async {
    final x = h.Harness((_) async => h.jsonReply(h.page([i.row(consumer:true)])));
    final s = await x.source.connect();
    await expectLater(s.records(5),throwsA(anything));
    await expectLater(s.records(2,order:6),throwsA(anything));
    expect(x.posts,0);
  });
  test('F3 authority and clinical contradictions fail closed',(){
    final e = i.parse([i.row()]).items.single;
    for (final patch in <Map<String,dynamic>>[
      {'patient_id':4},{'clinic_id':2},{'consultation_id':6},{'order_version':2},{'admission_id':1},
      {'decision':null},{'decision':_decision(ack:true)},{'exam_id':8},{'modality':'mri'},
      {'actions':['escalate']},{'actions':['chart-decision','chart-decision']},{'copy_state':'active'},
      {'critical_delivery_confirmed':true},{'released_to_chart':true},{'archive_verified':true},
      {'report_text':'clinical text'},{'record_version':1.0},{'diagnostic_report_signed':true},
      {'study_instance_uid':'hidden'},{'content_sha256':'bad'},
    ]) {
      expect(() => Rad01Result.parse(h.staged({..._view(),...patch}),e),throwsA(anything));
    }
  });
  test('F3 withdrawal receives no report or classification',(){
    final e = i.parse([i.row()]).items.single;
    final d = _view(cap:'withdrawal',chart:true,copy:true);
    expect(Rad01Result.parse(h.staged(d),e,safety:true).text,isNull);
    expect(() => Rad01Result.parse(h.staged({...d,'report_text':_text}),e,safety:true),throwsA(anything));
  });
  test('F3 specialist classifies one frozen version',() async {
    var classified = false;
    final x = h.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return h.jsonReply(h.page([f.row('interpret')])); }
      if (r.method == 'POST') {
        expect(jsonDecode(r.body),{'action':'result-classify','payload':{
          'publication_id':9,'expected_version':1,'is_critical':true,'content_sha256':f.digest}});
        classified = true;
        return h.jsonReply(h.staged(_decision(critical:true)));
      }
      return h.jsonReply(h.staged({..._view(cap:'interpret'),
        if (classified) ...{'decision':_decision(critical:true),'actions':[]}}));
    });
    final (s,r) = await _start(x,cap:'interpret');
    expect((await s.decide(r,'result-classify',critical:true)).critical,isTrue);
    await expectLater(s.decide(r,'result-classify',critical:false),throwsA(anything));
    expect(x.posts,1);
  });
  test('F3 critical decision blocks chart until acknowledged',() async {
    var ack = false;
    final x = h.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return h.jsonReply(h.page([f.row('owner')])); }
      if (r.method == 'POST') {
        expect(jsonDecode(r.body)['action'],'acknowledge');
        ack = true;
        return h.jsonReply(h.staged(_decision(critical:true,ack:true)));
      }
      return h.jsonReply(h.staged(_view(critical:true,ack:ack)));
    });
    final (s,r) = await _start(x);
    await expectLater(s.decide(r,'chart-decision'),throwsA(anything));
    expect((await s.decide(r,'acknowledge')).actions,contains('chart-decision'));
    expect(x.posts,1);
  });
  test('F3 stale report blocks submit before any write',() async {
    var changed = false;
    final x = h.Harness((r) async => h.jsonReply(r.url.path.endsWith('/worklist') ?
      h.page([f.row('owner')]) : h.staged({..._view(),if (changed) 'report_text':'SYNTHETIC changed'})));
    final (s,r) = await _start(x);
    changed = true;
    await expectLater(s.decide(r,'chart-decision'),throwsA(anything));
    expect(x.posts,0);
  });
  test('F3 lost readback holds writes without replay',() async {
    var sent = false;
    final x = h.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return h.jsonReply(h.page([f.row('owner')])); }
      if (r.method == 'POST') {
        sent = true;
        return h.jsonReply(h.staged(_decision(chart:true)));
      }
      return h.jsonReply(h.staged(_view()),code:sent ? 503 : 200);
    });
    final (s,r) = await _start(x);
    await expectLater(s.decide(r,'chart-decision'),throwsA(isA<Rad01Uncertain>()));
    expect(s.writesHeld,isTrue);
    await expectLater(s.decide(r,'chart-decision'),throwsA(anything));
    expect(x.posts,1);
  });
  test('F3 patient copy needs matching one use preview',() async {
    var sent = false;
    final x = h.Harness((r) async {
      if (r.url.path.endsWith('/worklist')) { return h.jsonReply(h.page([f.row('owner')])); }
      if (r.method == 'POST') {
        final body = jsonDecode(r.body);
        if (body['action'] == 'copy-preview') {
          return h.jsonReply(h.staged({...f.frozen(_text,1),'preview_sha256':f.digest}));
        }
        expect(body['payload'],{'publication_id':9,'preview_sha256':f.digest});
        sent = true;
        return h.jsonReply(h.staged({...f.frozen(_text,1),'staged_patient_released':true}));
      }
      return h.jsonReply(h.staged(_view(chart:true,copy:sent)));
    });
    final (s,r) = await _start(x);
    await expectLater(s.decide(r,'copy'),throwsA(anything));
    final p = await s.previewCopy(r);
    expect((await s.decide(r,'copy',preview:p)).copy,'active');
    await expectLater(s.decide(r,'copy',preview:p),throwsA(anything));
    expect(x.posts,2);
  });
  test('F3 recipient SC detail bound to current account',() async {
    final x = h.Harness((r) async => h.jsonReply(h.staged(r.url.path.endsWith('/copies') ?
        {'items':[i.copySummary()]} : {...i.copyDetail(),'modality':'xray'})),state:h.actor(role:'patient'));
    final p = await x.source.recipient();
    final row = (await p.copies()).single;
    expect((await p.detail(row)).modality,'xray');
    x.auth = h.actor(role:'patient',token:'other');
    await expectLater(p.detail(row),throwsA(anything));
    expect(x.calls,2);
  });
  test('F3 clinician cannot request patient-only copies',() async {
    final x = h.Harness((_) async => throw StateError('no network'));
    await expectLater(x.source.recipient(),throwsA(anything));
    expect(x.calls,0);
  });
  test('F3 recipient list rejects report content and withdrawn version',() async {
    var leak = true;
    final x = h.Harness((r) async => h.jsonReply(h.staged(r.url.path.endsWith('/copies') ?
        {'items':[if (leak) i.copyDetail() else i.copySummary()]} : {...i.copyDetail(),'record_version':2})),
        state:h.actor(role:'patient'));
    final p = await x.source.recipient();
    await expectLater(p.copies(),throwsA(anything));
    leak = false;
    await expectLater(p.detail((await p.copies()).single),throwsA(anything));
  });
  test('F3 matching PDF goes to guarded device',() => _print(1,true));
  test('F3 wrong PDF version never reaches device',() => _print(2,false));
  test('F3 meeting attaches only issued reference and verifies entry',() async {
    var done = false;
    final x = h.Harness((r) async {
      if (r.method == 'POST') {
        expect(jsonDecode(r.body),{'expected_version':1,'exam_id':7});
        done = true;
        return h.jsonReply(h.staged({..._boundary,'session_id':3,'exam_id':7,'entry_id':42,'session_version':2}));
      }
      return h.jsonReply(h.staged({..._boundary,'session_id':3,'clinic_id':1,'patient_id':2,
        'admission_id':5,'session_version':done ? 2 : 1,'items':[
          {'exam_id':7,'label':'SYNTHETIC-EXAM','entry_id':done ? 42 : null}]}));
    });
    final s = await x.source.connect();
    final m = await s.meetingOptions(3);
    final next = await s.attachReference(m,m.options.single);
    expect(next.options.single.entry,42);
    await expectLater(s.attachReference(next,next.options.single),throwsA(anything));
    expect(x.posts,1);
  });
  test('F3 outpatient search routes doctor to scoped record',() async {
    final x = search.Harness(MockClient((_) async => fixtures.ok(search.page([{
      ...search.hit(type:'imaging_order',id:4,patient:2,status:'active'),'admission_id':null,
      'consultation_id':3,'rad01_lineage':'managed_outpatient'}]))));
    final s = await x.source.open();
    final page = await s.read(SearchFilters('Synthetic',resourceType:'imaging_order'));
    expect(page.items.single.routeFor('doctor'),'/rad01-f3/patient/2/order/4');
    expect(page.items.single.routeFor('nurse'),isNull);
  });
  test('F3 unified order requires managed consultation lineage',(){
    final row = <String,dynamic>{'order_type':'imaging','source_entity_type':'ImagingOrder',
      'source_entity_id':4,'clinic_id':1,'patient_id':2,'admission_id':null,'consultation_id':3,
      'ordered_by_staff_id':8,'ordered_at':'2026-11-07T10:00:00+00:00','priority':'routine',
      'status':'active','source_status':'active','display_name':'Chest X-ray','instructions':'After review',
      'scheduled_at':null,'due_at':null,'completed_at':null,'cancelled_at':null,
      'details':<String,dynamic>{'study':'chest'},'rad01_lineage':'managed_outpatient'};
    ClinicalOrderSummary parse() => ClinicalOrderSummary.fromJson(row,expectedClinicId:1,expectedPatientId:2);
    expect(parse().consultationId,3);
    row['consultation_id'] = null;
    expect(parse,throwsFormatException);
    row['consultation_id'] = 3;
    row.remove('rad01_lineage');
    expect(parse,throwsFormatException);
  });
  testWidgets('F3 imaging history clears on sign out',(tester) async {
    final x = h.Harness((_) async => h.jsonReply(h.page([i.row(consumer:true)])));
    await tester.pumpWidget(MaterialApp(home:Rad01F3Workspace(source:x.source,patientId:2)));
    for (var n=0;n<100 && find.text('Review result').evaluate().isEmpty;n++) {
      await tester.runAsync(() async { await Future<void>.delayed(const Duration(milliseconds:40)); });
      await tester.pump(const Duration(milliseconds:40));
    }
    expect(find.text('Review result'),findsOneWidget);
    x.guard.markSignedOut();
    await tester.pump();
    expect(find.text('Review result'),findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
