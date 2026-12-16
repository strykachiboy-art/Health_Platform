import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_integration_contract.dart';

Map<String,dynamic> row({bool consumer = false}) => {
  'exam_id':7,'id':7,'label':'SYNTHETIC-EXAM','clinic_id':1,'patient_id':2,
  'imaging_order_id':4,'admission_id':null,'consultation_id':3,
  'order_version':1,'exam_version':2,'modality':'ct','status':'scheduled',
  'order_status':'active','station_code':'TEST_CT','scheduled_at_utc':'2026-12-16T08:00:00+00:00',
  'scheduled_at_clinic':'2026-12-16T09:00:00+01:00','clinic_timezone':'Africa/Lagos',
  'capability':'owner','synthetic_only':true,'archive_verified':false,
  'diagnostic_report_signed':false,'released_to_chart':false,'diagnostic_use_authorized':false,
  if(consumer)'synthetic_chart_recorded':false,
};
Map<String,dynamic> selection(List<Map<String,dynamic>> rows) => {'success':true,'data':{'clinic_id':1,'page':1,'per_page':30,'has_next':false,'items':rows}};
Rad01SelectionPage parse(List<Map<String,dynamic>> rows,{bool consumer = false}) => Rad01SelectionPage.parse(selection(rows),clinicId:1,capability:Rad01Capability.owner,page:1,perPage:30,patientId:consumer?2:null,stationCode:consumer?null:'TEST_CT');
Map<String,dynamic> staged(Map<String,dynamic> data) => {'success':true,'synthetic_only':true,'diagnostic_report_signed':false,'released_to_chart':false,'data':{'synthetic_only':true,...data}};
Map<String,dynamic> copySummary() => {'exam_id':7,'record_version':1,'released_at':'2026-12-16T08:00:00Z','synthetic_only':true};
Map<String,dynamic> copyDetail() => {...copySummary(),'report_id':8,'modality':'ct','staged_finalized':true,'staged_patient_released':true,'archive_verified':false,'diagnostic_report_signed':false,'released_to_chart':false,'finalized_at':'2026-12-16T07:00:00Z','report_text':'SYNTHETIC test report'};
Rad01CopySummary selected() => Rad01CopySummary.parseList(staged({'items':[copySummary()]})).single;
void main() {
  test('outpatient retains actual consultation and no fabricated admission', () {
    final r = parse([row()]).items.single;
    expect(r.admissionId,isNull); expect(r.consultationId,3); expect(r.clinicTimezone,'Africa/Lagos');
  });
  test('inpatient accepts admission with optional consultation', () {
    final r = parse([row()..addAll({'admission_id':11,'consultation_id':null})]).items.single;
    expect(r.admissionId,11); expect(r.consultationId,isNull);
  });
  test('rejects absent encounter lineage', () => expect(() => parse([row()..['consultation_id']=null]),throwsFormatException));
  test('rejects missing explicit admission field', () => expect(() => parse([row()..remove('admission_id')]),throwsFormatException));
  test('rejects zero admission', () => expect(() => parse([row()..['admission_id']=0]),throwsFormatException));
  test('rejects wrong clinic, duplicate identities, role capability mismatch', () {
    expect(() => parse([row()..['clinic_id']=2]),throwsFormatException);
    expect(() => parse([row(),row()]),throwsFormatException);
    expect(() => parse([row()..['capability']='interpret']),throwsFormatException);
  });
  test('rejects station and timestamp disagreement', () {
    expect(() => parse([row()..['station_code']='OTHER']),throwsFormatException);
    expect(() => parse([row()..['scheduled_at_clinic']='2026-12-16T08:00:00+01:00']),throwsFormatException);
    expect(() => parse([row()..['scheduled_at_utc']='2026-12-16T08:00:00']),throwsFormatException);
  });
  test('rejects forged clinical assertions', () {
    for(final k in ['diagnostic_report_signed','archive_verified','released_to_chart','diagnostic_use_authorized']) {
      expect(() => parse([row()..[k]=true]),throwsFormatException);
    }
  });
  test('rejects contradictory page identity', () {
    final raw=selection([row()]); (raw['data'] as Map)['page']=2;
    expect(() => Rad01SelectionPage.parse(raw,clinicId:1,capability:Rad01Capability.owner,page:1,perPage:30,stationCode:'TEST_CT'),throwsFormatException);
  });
  test('consumer metadata is not chart release', () {
    final d=row(consumer:true)..addAll({'synthetic_chart_recorded':true,'record_version':3,'content_sha256':List.filled(64,'a').join(),'critical':true,'acknowledged':true});
    final r=parse([d],consumer:true).items.single;
    expect(r.chartRecorded,true); expect(r.recordVersion,3); expect(r.critical,true);
  });
  test('consumer rejects wrong patient or unexpected report text', () {
    expect(() => parse([row(consumer:true)..['patient_id']=4],consumer:true),throwsFormatException);
    expect(() => parse([row(consumer:true)..['report_text']='secret'],consumer:true),throwsFormatException);
    expect(() => parse([row(consumer:true)..['record_version']=1],consumer:true),throwsFormatException);
  });
  test('copy validates selected version and synthetic receipt', () {
    final copy=Rad01Copy.parse(staged(copyDetail()),selected());
    expect(copy.reportId,8); expect(copy.text,'SYNTHETIC test report');
  });
  test('copy rejects stale, withdrawn or non-synthetic result', () {
    expect(() => Rad01Copy.parse(staged(copyDetail()..['record_version']=2),selected()),throwsFormatException);
    expect(() => Rad01Copy.parse(staged(copyDetail()..['staged_patient_released']=false),selected()),throwsFormatException);
    expect(() => Rad01Copy.parse(staged(copyDetail()..['report_text']='Clinical result'),selected()),throwsFormatException);
  });
  test('copy list rejects duplicate and malformed envelopes', () {
    expect(() => Rad01CopySummary.parseList(staged({'items':[copySummary(),copySummary()]})),throwsFormatException);
    final raw=staged({'items':[copySummary()]})..remove('released_to_chart');
    expect(() => Rad01CopySummary.parseList(raw),throwsFormatException);
  });
}
