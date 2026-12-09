import 'package:clinic_system_pro/features/storage/data/storage_observation.dart';
import 'package:flutter_test/flutter_test.dart';

const bases = <String,String>{
  'chat_attachment':'authenticated_plaintext_receipt',
  'approved_capture':'authenticated_plaintext_receipt',
  'unclassified_private_media':'authenticated_plaintext_without_matching_receipt',
  'private_media_review':'reference_anomalies_only',
  'generated_reports':'confined_regular_file_length_no_content_digest',
  'clinic_branding':'database_blob_digest',
  'organization_branding':'organization_shared_not_clinic_billable',
  'profile_images':'user_scoped_ownership_unresolved',
  'laboratory_documents':'reference_only_no_managed_file_provenance',
  'radiology_pacs':'external_archive_not_measured',
  'other_clinical_documents':'writer_coverage_unverified',
  'backups':'separate_physical_capacity_not_measured',
  'temporary_files':'excluded_from_logical_usage',
};
Map<String,dynamic> receipt({int clinic = 7,int stamp = 1796800000,int bytes = 768,String id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}) => {
  'schema_version':1,'clinic_id':clinic,'scope':'partial_clinic_observation_v1',
  'full_clinic_usage_verified':false,'commercial_enforcement_ready':false,
  'known_measured_bytes':bytes,'observed_at':stamp,'observation_id':id,
  'categories':<String,dynamic>{for (final entry in bases.entries) entry.key:<String,dynamic>{
    'basis':entry.value,'measured_bytes':entry.key == 'chat_attachment' ? bytes : const {'approved_capture','unclassified_private_media','generated_reports','clinic_branding'}.contains(entry.key) ? 0 : null,
    'verified_objects':entry.key == 'chat_attachment' ? 1 : 0,'unresolved_references':0,'missing_files':0,'invalid_or_conflicting':0,'unmatched_files':0,'scan_limited':false,'root_available':null,
    if (entry.key == 'organization_branding') 'organization_shared_bytes':123,
  }},
  'pilot_quota':<String,dynamic>{'scope':'private_chat_v1','status':'counter_consistent','allocated_bytes':1024,'accounted_bytes':768,'remaining_bytes':256,'overage_bytes':0,'warning_percent':75,'revision':1,'receipt_mismatches':0},
};
Map<String,dynamic> envelope(List<Map<String,dynamic>> rows,{int clinic = 7}) => {'data':<String,dynamic>{'clinic_id':clinic,'status':rows.isEmpty?'not_measured':'historical_partial','full_clinic_usage_verified':false,'commercial_enforcement_ready':false,'observations':rows}};
Map<String,dynamic> bucket(Map<String,dynamic> row,String key) => (row['categories'] as Map<String,dynamic>)[key] as Map<String,dynamic>;
Map<String,dynamic> quota(Map<String,dynamic> row) => row['pilot_quota'] as Map<String,dynamic>;
void main() {
  test('empty observation is not measured', () { expect(StorageOverview.parse(envelope([]),7).observations,isEmpty); });
  test('partial receipt excludes shared and unknown data', () {
    final result = StorageOverview.parse(envelope([receipt()]),7).observations.single;
    expect(result.knownBytes,768); expect(result.categories['organization_branding']!.sharedBytes,123);
    expect(result.categories['radiology_pacs']!.measuredBytes,isNull); expect(result.quota.remaining,256);
  });
  for (final key in ['clinic_id','schema_version','scope','commercial_enforcement_ready','full_clinic_usage_verified','known_measured_bytes','observation_id','observed_at']) {
    test('reject changed $key', () { final row=receipt();row[key]=true;expect(() => StorageOverview.parse(envelope([row]),7),throwsFormatException); });
  }
  test('reject foreign envelope', () {expect(() => StorageOverview.parse(envelope([],clinic:8),7),throwsFormatException);});
  test('reject duplicate history identities', () {expect(() => StorageOverview.parse(envelope([receipt(),receipt()]),7),throwsFormatException);});
  test('reject unsorted history', () {expect(() => StorageOverview.parse(envelope([receipt(stamp:1),receipt(stamp:2,id:'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb')]),7),throwsFormatException);});
  test('reject null-to-zero external archive', () {final row=receipt();bucket(row,'radiology_pacs')['measured_bytes']=0;expect(() => StorageOverview.parse(envelope([row]),7),throwsFormatException);});
  test('reject unknown extra fields', () {final row=receipt()..['file_path']='untrusted';expect(() => StorageOverview.parse(envelope([row]),7),throwsFormatException);});
  test('reject quota counter inconsistency', () {final row=receipt();quota(row)['remaining_bytes']=257;expect(() => StorageOverview.parse(envelope([row]),7),throwsFormatException);});
  test('reject incorrect threshold', () {final row=receipt();quota(row)['warning_percent']=50;expect(() => StorageOverview.parse(envelope([row]),7),throwsFormatException);});
  test('counter mismatch never has remaining capacity', () {final row=receipt();quota(row).addAll({'status':'counter_mismatch','remaining_bytes':null,'overage_bytes':null,'warning_percent':null});expect(StorageOverview.parse(envelope([row]),7).observations.single.quota.remaining,isNull);});
  test('zero allocation with overage', () {final row=receipt();quota(row).addAll({'allocated_bytes':0,'remaining_bytes':0,'overage_bytes':768,'warning_percent':100});expect(StorageOverview.parse(envelope([row]),7).observations.single.quota.overage,768);});
  test('not allocated preserves null values', () {final row=receipt();quota(row).addAll({'status':'not_allocated','allocated_bytes':null,'accounted_bytes':null,'remaining_bytes':null,'overage_bytes':null,'warning_percent':null,'revision':null,'receipt_mismatches':null});expect(StorageOverview.parse(envelope([row]),7).observations.single.quota.allocated,isNull);});
  test('reject history above bound', () {expect(() => StorageOverview.parse(envelope(List.generate(31,(_) => receipt())),7),throwsFormatException);});
  test('binary unit labels distinguish unknown and zero', () {expect(storageBytes(null),'Not measured');expect(storageBytes(0),'0 B');expect(storageBytes(1024),'1.00 KiB');});
}
