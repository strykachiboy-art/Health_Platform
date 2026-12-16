import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_authority_contract.dart';
Map<String,dynamic> exam()=>{'id':5,'exam_id':5,'clinic_id':1,'label':'RAD-TEST','modality':'ct','status':'scheduled','exam_version':2,'order_version':1,'can_approve':true,'synthetic_only':true,'diagnostic_report_signed':false,'released_to_chart':false};
Map<String,dynamic> approve()=>{'staff_id':8,'label':'Synthetic specialist','capability':'interpret','operation':'approve','expires_at':null};
Map<String,dynamic> revoke()=>{'staff_id':9,'label':'Existing acquire grant #9','capability':'acquire','operation':'revoke','expires_at':'2030-01-01T00:00:00Z'};
Map<String,dynamic> options(List<Object?> rows)=>{'success':true,'synthetic_only':true,'diagnostic_report_signed':false,'released_to_chart':false,'data':{...exam(),'items':rows}};
Rad01ReviewExam selected()=>Rad01ReviewExam.parse(exam(),clinicId:1);
void main(){
  test('positive exact approval DTO and version',(){final v=Rad01AuthorityOptions.parse(options([approve()]),selected());final now=DateTime.utc(2030);final expiry=now.add(const Duration(hours:1));expect(v.actionBody(v.items.single,expiresAt:expiry,now:now),{'action':'approve','payload':{'target_staff_id':8,'expected_exam_version':2,'expected_order_version':1,'expires_at':expiry.toIso8601String()}});});
  test('revocation independent of expiration',(){final v=Rad01AuthorityOptions.parse(options([revoke()]),selected());expect(v.actionBody(v.items.single,now:DateTime.utc(2031)),{'action':'revoke','payload':{'target_staff_id':9}});});
  test('reject foreign clinic',(){expect(()=>Rad01ReviewExam.parse(exam()..['clinic_id']=2,clinicId:1),throwsFormatException);});
  test('reject stale exam revision',(){final r=options([approve()]);(r['data'] as Map)['exam_version']=3;expect(()=>Rad01AuthorityOptions.parse(r,selected()),throwsFormatException);});
  test('reject duplicate targets',(){expect(()=>Rad01AuthorityOptions.parse(options([approve(),approve()]),selected()),throwsFormatException);});
  test('reject fabricated clinical release',(){final r=options([approve()]);r['released_to_chart']=true;expect(()=>Rad01AuthorityOptions.parse(r,selected()),throwsFormatException);});
  test('reject arbitrary option from another selection',(){final a=Rad01AuthorityOptions.parse(options([approve()]),selected());final b=Rad01AuthorityOptions.parse(options([approve()]),selected());expect(()=>a.actionBody(b.items.single,expiresAt:DateTime.utc(2030,1,1,1),now:DateTime.utc(2030)),throwsFormatException);});
  test('reject approval beyond 24 hours',(){final a=Rad01AuthorityOptions.parse(options([approve()]),selected());expect(()=>a.actionBody(a.items.single,expiresAt:DateTime.utc(2030,1,2,1),now:DateTime.utc(2030)),throwsFormatException);});
  test('reject credential reference or extra fields',(){expect(()=>Rad01AuthorityOptions.parse(options([approve()..['credential_reference']='test']),selected()),throwsFormatException);});
  test('reject approval if exam no longer active',(){final r=options([approve()]);(r['data'] as Map)['can_approve']=false;expect(()=>Rad01AuthorityOptions.parse(r,selected()),throwsFormatException);});
}
