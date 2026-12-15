import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_history.dart';
import 'package:clinic_system_pro/features/storage/data/storage_observation.dart';

String get _revision => List.filled(64,'a').join();
Map<String,dynamic> _day(String date)=>{'date_from':date,'date_to':date,'days':1};
Map<String,dynamic> _metric(String key)=>{
  'key':key,'label':key,'source':'retained.event','kind':'recorded_event','currency':null,
  'current':1,'previous':0,'difference':1,'change_percent':null,
  'current_series':[{'date_from':'2026-12-14','date_to':'2026-12-14','days':1,'value':1}],
  'previous_series':[{'date_from':'2026-12-13','date_to':'2026-12-13','days':1,'value':0}],
};
Map<String,dynamic> _history(String role,bool expanded)=>{'success':true,'data':{
  'schema_version':1,'role':role,'clinic_id':role=='super_admin'?null:3,
  'timezone':'Africa/Lagos','preset':'today','current_period':_day('2026-12-14'),
  'previous_period':_day('2026-12-13'),'comparison':'immediately_preceding_equal_calendar_days',
  'as_of_utc':'2026-12-14T13:30:00+00:00','current_period_includes_partial_day':true,
  'coverage':'retained_records_only_not_point_in_time_snapshots',
  if(expanded) 'detail':'expanded',if(expanded) 'refresh_revision':_revision,
  'metrics':[for(final key in historyExpectedKeys(role,expanded:expanded)) _metric(key)],
  'unavailable':['historical_occupancy'],
}};
DashboardHistory _parse(Map<String,dynamic> raw,String role,bool expanded)=>DashboardHistory.fromEnvelope(raw,
  role:role,clinicId:role=='super_admin'?null:3,preset:'today',expanded:expanded);
Map<String,dynamic> _storage()=>{'data':{
  'schema_version':1,'clinic_id':3,'timezone':'Africa/Lagos','preset':'today',
  'comparison':'immediately_preceding_equal_calendar_days','coverage':'retained_partial_observations_not_continuous_history',
  'full_clinic_usage_verified':false,'commercial_enforcement_ready':false,
  'actual_growth_bytes':null,'physical_capacity_bytes':null,'refresh_revision':_revision,
  'current_period':{..._day('2026-12-14'),'truncated':false,'status':'not_measured','observations':[]},
  'previous_period':{..._day('2026-12-13'),'truncated':false,'status':'not_measured','observations':[]},
}};
void main(){
  for(final role in historyRoleMetrics.keys){
    test('$role retains strict legacy and expanded allowlists',(){
      expect(_parse(_history(role,false),role,false).metrics.map((m)=>m.key).toSet(),historyRoleMetrics[role]);
      final expanded=_parse(_history(role,true),role,true);
      expect(expanded.metrics.map((m)=>m.key).toSet(),historyExpectedKeys(role,expanded:true));
      expect(expanded.refreshRevision,_revision);
      expect(()=>_parse(_history(role,true),role,false),throwsFormatException);
    });
  }
  test('support remains unavailable',(){expect(historyAvailableFor('support_staff',3),isFalse);});
  test('expanded admin rejects missing keys, foreign role data and malformed revision',(){
    final missing=_history('admin',true);final metrics=missing['data']['metrics'] as List;metrics.removeLast();
    expect(()=>_parse(missing,'admin',true),throwsFormatException);
    final foreign=_history('admin',true);(foreign['data']['metrics'] as List).add(_metric('notes_signed'));
    expect(()=>_parse(foreign,'admin',true),throwsFormatException);
    final revision=_history('admin',true);revision['data']['refresh_revision']='bad';
    expect(()=>_parse(revision,'admin',true),throwsFormatException);
  });
  test('storage accepts genuine empty windows, not invented capacity',(){
    final result=StoragePeriodOverview.parse(_storage(),3,'today');
    expect(result.current.overview.observations,isEmpty);
    expect(result.previous.overview.observations,isEmpty);
    expect(result.current.days,1);
    final fake=_storage();fake['data']['physical_capacity_bytes']=0;
    expect(()=>StoragePeriodOverview.parse(fake,3,'today'),throwsFormatException);
  });
  test('storage rejects foreign clinic, reversed comparison and false truncation',(){
    expect(()=>StoragePeriodOverview.parse(_storage(),7,'today'),throwsFormatException);
    final dates=_storage();dates['data']['previous_period']['date_to']='2026-12-14';
    expect(()=>StoragePeriodOverview.parse(dates,3,'today'),throwsFormatException);
    final truncation=_storage();truncation['data']['current_period']['truncated']=true;
    expect(()=>StoragePeriodOverview.parse(truncation,3,'today'),throwsFormatException);
  });
}
