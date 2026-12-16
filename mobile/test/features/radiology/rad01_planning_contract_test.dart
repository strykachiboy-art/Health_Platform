import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_planning_contract.dart';

Map<String,dynamic> envelope(Map<String,dynamic> data) => {
  'success':true,'ris_foundation_only':true,'mwl_published':false,
  'archive_verified':false,'diagnostic_report_signed':false,'released_to_chart':false,
  'critical_result_delivery_authorized':false,'data':data,
};
Map<String,dynamic> orderRow() => {
  'id':21,'clinic_id':2,'patient_id':3,'consultation_id':4,'admission_id':null,
  'ordered_by_staff_id':5,'study_name':'Synthetic CT','label':'Synthetic CT',
  'modality':'ct','body_site':'Head','indication':'Synthetic test','priority':'routine',
  'status':'active','version':1,'lineage':'outpatient_consultation',
  'synthetic_only':true,'ris_established':false,'archive_verified':false,
  'diagnostic_report_signed':false,'released_to_chart':false,
};
Rad01OutpatientOrder order(Map<String,dynamic> d) => Rad01OutpatientOrder.fromReceipt(
  envelope(d),clinicId:2,patientId:3,consultationId:4);
Map<String,dynamic> examRow() => {
  'id':31,'exam_id':31,'imaging_order_id':21,'clinic_id':2,'patient_id':3,
  'admission_id':null,'consultation_id':4,'accession_number':'RAD-SYNTHETIC',
  'label':'RAD-SYNTHETIC','issuer_namespace':'CSP-CLINIC-2','status':'planned',
  'order_status':'active','version':1,'order_version':1,'modality':'ct',
  'station_code':null,'scheduled_at_utc':null,'scheduled_at_clinic':null,
  'clinic_timezone':'Africa/Lagos','synthetic_only':true,'planning_only':true,
  'worklist_published':false,'archive_verified':false,'diagnostic_report_signed':false,
  'mwl_published':false,'physical_station_verified':false,'released_to_chart':false,
  'diagnostic_use_authorized':false,'clinical_acquisition_authorized':false,
};
Map<String,dynamic> stations() => {'clinic_id':2,'modality':'ct','synthetic_registry':true,
  'physical_station_verified':false,'stations':['CT01']};
Rad01OutpatientExam exam(Map<String,dynamic> d) => Rad01OutpatientExam.fromReceipt(envelope(d),order(orderRow()));
void main() {
  test('canonical outpatient order with explicit null admission', () {
    expect(order(orderRow()).consultationId,4);
  });
  for (final entry in <String,Object?>{'clinic_id':9,'patient_id':9,'consultation_id':9,
    'admission_id':8,'ris_established':'false','diagnostic_report_signed':true}.entries) {
    test('reject order ${entry.key}', () {
      expect(()=>order({...orderRow(),entry.key:entry.value}),throwsFormatException);
    });
  }
  test('missing admission is not explicit outpatient lineage', () {
    expect(()=>order(orderRow()..remove('admission_id')),throwsFormatException);
  });
  test('versioned cancellation without examination', () {
    order({...orderRow(),'version':2,'status':'cancelled'}).requireCancelledFrom(order(orderRow()));
  });
  test('stale cancellation rejected', () {
    expect(()=>order({...orderRow(),'status':'cancelled'}).requireCancelledFrom(order(orderRow())),throwsFormatException);
  });
  test('selection duplicate rejected', () {
    expect(()=>Rad01OrderPage.parse({'success':true,'data':{'clinic_id':2,'page':1,
      'per_page':30,'has_next':false,'items':[orderRow(),orderRow()]}},
      clinicId:2,patientId:3,consultationId:4,page:1,perPage:30),throwsFormatException);
  });
  test('station registry is synthetic and scoped', () {
    expect(Rad01StationOptions.parse(envelope(stations()),clinicId:2,modality:'ct').codes,['CT01']);
  });
  test('reject asserted physical verification', () {
    expect(()=>Rad01StationOptions.parse(envelope({...stations(),'physical_station_verified':true}),clinicId:2,modality:'ct'),throwsFormatException);
  });
  test('establish exact canonical exam', () {
    exam(examRow()).requireEstablishedFrom(order(orderRow()));
  });
  test('schedule exact version and clinic-local offset', () {
    final scheduled = exam({...examRow(),'status':'scheduled','version':2,'station_code':'CT01',
      'scheduled_at_utc':'2026-12-20T11:00:00+00:00','scheduled_at_clinic':'2026-12-20T12:00:00+01:00'});
    scheduled.requireScheduledFrom(exam(examRow()),Rad01StationOptions.parse(envelope(stations()),clinicId:2,modality:'ct'),
        'CT01',DateTime.parse('2026-12-20T11:00:00Z'));
  });
  test('reject contradictory schedule timestamps', () {
    expect(()=>exam({...examRow(),'status':'scheduled','version':2,'station_code':'CT01',
      'scheduled_at_utc':'2026-12-20T11:00:00Z','scheduled_at_clinic':'2026-12-20T13:00:00+01:00'}),throwsFormatException);
  });
  test('atomic cancellation increments both versions', () {
    exam({...examRow(),'status':'cancelled','order_status':'cancelled','version':2,'order_version':2}).requireCancelledFrom(exam(examRow()));
  });
  test('reject synthetic exam pretending to authorize diagnostics', () {
    expect(()=>exam({...examRow(),'diagnostic_use_authorized':true}),throwsFormatException);
  });
}
