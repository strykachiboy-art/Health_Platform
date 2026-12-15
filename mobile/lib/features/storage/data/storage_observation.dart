/// Read-only B4 historical receipt. Never interprets partial measurements as a
/// full clinic bill or a live allocation. Integers beyond JS's exact range are
/// rejected rather than silently rounded on Flutter Web.
const storageCategories = <String, String>{
  'chat_attachment': 'Chat attachments',
  'approved_capture': 'Approved captures',
  'unclassified_private_media': 'Unclassified private media',
  'private_media_review': 'Private media reconciliation',
  'generated_reports': 'Generated reports',
  'clinic_branding': 'Clinic branding',
  'organization_branding': 'Organization branding (shared)',
  'profile_images': 'Personal profile images',
  'laboratory_documents': 'Laboratory documents',
  'radiology_pacs': 'Radiology / PACS',
  'other_clinical_documents': 'Other clinical documents',
  'backups': 'Backups (separate capacity)',
  'temporary_files': 'Temporary files (excluded)',
};
const _measured = {'chat_attachment', 'approved_capture', 'unclassified_private_media', 'generated_reports', 'clinic_branding'};
const _bases = <String, String>{
  'chat_attachment': 'authenticated_plaintext_receipt',
  'approved_capture': 'authenticated_plaintext_receipt',
  'unclassified_private_media': 'authenticated_plaintext_without_matching_receipt',
  'private_media_review': 'reference_anomalies_only',
  'generated_reports': 'confined_regular_file_length_no_content_digest',
  'clinic_branding': 'database_blob_digest',
  'organization_branding': 'organization_shared_not_clinic_billable',
  'profile_images': 'user_scoped_ownership_unresolved',
  'laboratory_documents': 'reference_only_no_managed_file_provenance',
  'radiology_pacs': 'external_archive_not_measured',
  'other_clinical_documents': 'writer_coverage_unverified',
  'backups': 'separate_physical_capacity_not_measured',
  'temporary_files': 'excluded_from_logical_usage',
};
const _maxExact = 9007199254740991;
Never _invalid() => throw const FormatException('Storage receipt not verified.');
Map<String, dynamic> _object(Object? value) {
  if (value is! Map<String, dynamic>) _invalid();
  return value;
}
void _keys(Map<String, dynamic> map, Set<String> keys) {
  if (map.length != keys.length || !keys.every(map.containsKey)) _invalid();
}
int _number(Object? value) {
  if (value is! int || value < 0 || value > _maxExact) _invalid();
  return value;
}
int? _optional(Object? value) => value == null ? null : _number(value);
void _holds(Map<String, dynamic> map) {
  if (map['full_clinic_usage_verified'] != false || map['commercial_enforcement_ready'] != false) _invalid();
}

class StorageCategory {
  const StorageCategory._(this.measuredBytes, this.sharedBytes, this.objects, this.unresolved, this.missing, this.conflicts, this.unmatched, this.limited, this.rootAvailable);
  final int? measuredBytes, sharedBytes;
  final int objects, unresolved, missing, conflicts, unmatched;
  final bool limited;
  final bool? rootAvailable;
  factory StorageCategory.parse(String name, Object? value) {
    final map = _object(value);
    _keys(map, {'basis', 'measured_bytes', 'verified_objects', 'unresolved_references', 'missing_files', 'invalid_or_conflicting', 'unmatched_files', 'scan_limited', 'root_available', if (name == 'organization_branding') 'organization_shared_bytes'});
    if (map['basis'] != _bases[name] || map['scan_limited'] is! bool || (map['root_available'] != null && map['root_available'] is! bool)) _invalid();
    final bytes = _optional(map['measured_bytes']);
    final shared = _optional(map['organization_shared_bytes']);
    final missing = _number(map['missing_files']);
    final conflicts = _number(map['invalid_or_conflicting']);
    final unresolved = _number(map['unresolved_references']);
    if ((!_measured.contains(name) && bytes != null) || (map['root_available'] == false && bytes != null) || missing > unresolved || conflicts > unresolved || (missing + conflicts) > unresolved) _invalid();
    return StorageCategory._(bytes, shared, _number(map['verified_objects']), unresolved, missing, conflicts, _number(map['unmatched_files']), map['scan_limited'] as bool, map['root_available'] as bool?);
  }
}

class StoragePilotQuota {
  const StoragePilotQuota._(this.status, this.allocated, this.accounted, this.remaining, this.overage, this.warning, this.revision, this.receiptMismatches);
  final String status;
  final int? allocated, accounted, remaining, overage, warning, revision, receiptMismatches;
  factory StoragePilotQuota.parse(Object? value) {
    final map = _object(value);
    _keys(map, {'scope','status','allocated_bytes','accounted_bytes','remaining_bytes','overage_bytes','warning_percent','revision','receipt_mismatches'});
    final status = map['status'];
    if (map['scope'] != 'private_chat_v1' || status is! String || !const {'not_allocated','counter_consistent','counter_mismatch'}.contains(status)) _invalid();
    final a = _optional(map['allocated_bytes']);
    final u = _optional(map['accounted_bytes']);
    final r = _optional(map['remaining_bytes']);
    final o = _optional(map['overage_bytes']);
    final w = _optional(map['warning_percent']);
    final rev = _optional(map['revision']);
    final mismatches = _optional(map['receipt_mismatches']);
    if (status == 'not_allocated') {
      if ([a,u,r,o,w,rev,mismatches].any((v) => v != null)) _invalid();
    } else {
      if (a == null || u == null || rev == null || rev == 0) _invalid();
      if (status == 'counter_consistent') {
        if (r != (a >= u ? a - u : 0) || o != (u > a ? u - a : 0)) _invalid();
        // BigInt avoids overflow or lossy floating point in threshold checks.
        int? expected;
        if (a == 0) {
          expected = u > 0 ? 100 : null;
        } else {
          for (final level in [100, 90, 75, 50]) {
            if (BigInt.from(u) * BigInt.from(100) >= BigInt.from(a) * BigInt.from(level)) {
              expected = level;
              break;
            }
          }
        }
        if (w != expected) _invalid();
      } else if (r != null || o != null || w != null) {
        _invalid();
      }
    }
    return StoragePilotQuota._(status,a,u,r,o,w,rev,mismatches);
  }
}

class StorageObservation {
  const StorageObservation._(this.id, this.observedAt, this.knownBytes, this.categories, this.quota);
  final String id;
  final DateTime observedAt;
  final int knownBytes;
  final Map<String, StorageCategory> categories;
  final StoragePilotQuota quota;
  factory StorageObservation.parse(Object? value, int clinic) {
    final map = _object(value);
    _keys(map, {'schema_version','clinic_id','scope','full_clinic_usage_verified','commercial_enforcement_ready','known_measured_bytes','categories','pilot_quota','observed_at','observation_id'});
    _holds(map);
    final id = map['observation_id'];
    if (map['schema_version'] != 1 || map['clinic_id'] != clinic || map['scope'] != 'partial_clinic_observation_v1' || id is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) _invalid();
    final seconds = _number(map['observed_at']);
    if (seconds > 253402300799) _invalid();
    final raw = _object(map['categories']);
    _keys(raw, storageCategories.keys.toSet());
    final categories = {for (final name in storageCategories.keys) name: StorageCategory.parse(name,raw[name])};
    final known = _number(map['known_measured_bytes']);
    final sum = categories.values.fold(BigInt.zero, (total, item) => total + BigInt.from(item.measuredBytes ?? 0));
    if (sum != BigInt.from(known)) _invalid();
    return StorageObservation._(id,DateTime.fromMillisecondsSinceEpoch(seconds * 1000,isUtc: true),known,Map.unmodifiable(categories),StoragePilotQuota.parse(map['pilot_quota']));
  }
}

class StoragePeriod {
  const StoragePeriod(this.from,this.to,this.days,this.truncated,this.overview);
  final DateTime from,to;
  final int days;
  final bool truncated;
  final StorageOverview overview;
  static DateTime date(Object? raw) {
    if (raw is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) _invalid();
    final d=DateTime.tryParse('${raw}T00:00:00Z');
    if (d==null || d.toIso8601String().substring(0,10)!=raw) _invalid();
    return d;
  }
  factory StoragePeriod.parse(Object? raw,int clinic) {
    final m=_object(raw);
    _keys(m,{'date_from','date_to','days','truncated','status','observations'});
    final from=date(m['date_from']),to=date(m['date_to']);
    final days=m['days'],truncated=m['truncated'];
    if (days is! int || days<1 || days>366 || to.difference(from).inDays+1!=days || truncated is! bool) _invalid();
    final overview=StorageOverview.parse({'data':{'clinic_id':clinic,'status':m['status'],
      'full_clinic_usage_verified':false,'commercial_enforcement_ready':false,'observations':m['observations']}},clinic);
    if (truncated && overview.observations.length!=30) _invalid();
    return StoragePeriod(from,to,days,truncated,overview);
  }
}

const storagePresets=<String,String>{
  'today':'Today','yesterday':'Yesterday','last_7_days':'Last 7 days',
  'last_30_days':'Last 30 days','current_month':'This month','previous_month':'Previous month',
  'current_year':'This year','previous_year':'Previous year','custom':'Custom range',
};

class StoragePeriodOverview {
  const StoragePeriodOverview(this.current,this.previous,this.zone,this.preset,this.revision);
  final StoragePeriod current,previous;
  final String zone,preset,revision;
  factory StoragePeriodOverview.parse(Object? raw,int clinic,String preset,{String? from,String? to}) {
    final envelope=_object(raw); _keys(envelope,{'data'});
    final m=_object(envelope['data']);
    _keys(m,{'schema_version','clinic_id','timezone','preset','current_period','previous_period',
      'comparison','coverage','full_clinic_usage_verified','commercial_enforcement_ready',
      'actual_growth_bytes','physical_capacity_bytes','refresh_revision'});
    _holds(m);
    final zone=m['timezone'],revision=m['refresh_revision'];
    if (clinic<=0 || m['clinic_id']!=clinic || m['schema_version']!=1 || m['preset']!=preset ||
        !storagePresets.containsKey(preset) || zone is! String || zone.isEmpty || zone.length>100 ||
        revision is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(revision) ||
        m['comparison']!='immediately_preceding_equal_calendar_days' ||
        m['coverage']!='retained_partial_observations_not_continuous_history' ||
        m['actual_growth_bytes']!=null || m['physical_capacity_bytes']!=null) {
      _invalid();
    }
    final a=StoragePeriod.parse(m['current_period'],clinic),b=StoragePeriod.parse(m['previous_period'],clinic);
    if (a.days!=b.days || b.to.add(const Duration(days:1))!=a.from ||
        (preset=='custom' ? from==null || to==null || StoragePeriod.date(from)!=a.from || StoragePeriod.date(to)!=a.to : from!=null || to!=null)) {
      _invalid();
    }
    final fixed={'today':1,'yesterday':1,'last_7_days':7,'last_30_days':30}[preset];
    if (fixed!=null && a.days!=fixed) _invalid();
    final ids=<String>{};
    for(final row in [...a.overview.observations,...b.overview.observations]) {
      if (!ids.add(row.id)) _invalid();
    }
    return StoragePeriodOverview(a,b,zone,preset,revision);
  }
}

class StorageOverview {
  const StorageOverview._(this.clinic, this.observations);
  final int clinic;
  final List<StorageObservation> observations;
  factory StorageOverview.parse(Object? value, int clinic) {
    final envelope = _object(value);
    _keys(envelope, {'data'});
    final map = _object(envelope['data']);
    _keys(map, {'clinic_id','status','full_clinic_usage_verified','commercial_enforcement_ready','observations'});
    _holds(map);
    final raw = map['observations'];
    if (clinic <= 0 || map['clinic_id'] != clinic || raw is! List || raw.length > 30 || map['status'] != (raw.isEmpty ? 'not_measured' : 'historical_partial')) _invalid();
    final observations = raw.map((row) => StorageObservation.parse(row,clinic)).toList();
    final seen = <String>{};
    for (var i = 0; i < observations.length; i++) {
      final row = observations[i];
      if (!seen.add(row.id)) _invalid();
      if (i > 0) {
        final previous = observations[i-1];
        if (row.observedAt.isAfter(previous.observedAt) || (row.observedAt == previous.observedAt && row.id.compareTo(previous.id) >= 0)) _invalid();
      }
    }
    return StorageOverview._(clinic,List.unmodifiable(observations));
  }
}

/// No implied capacity when allocation or reconciliation is unknown.
String storageQuotaLabel(StoragePilotQuota quota) {
  final allocated = quota.allocated;
  final accounted = quota.accounted;
  if (quota.status != 'counter_consistent' || allocated == null || accounted == null) {
    return 'Recorded consumption unverified';
  }
  if (allocated == 0) {
    return accounted == 0 ? 'Zero allocation; percentage not applicable' : 'Usage exceeds zero allocation';
  }
  final percent = accounted / allocated * 100;
  return 'Recorded pilot consumption: ${percent.toStringAsFixed(1)}%';
}

String storageReviewLabel(StorageObservation row) {
  final review = row.categories.values.where((c) => c.unresolved > 0 || c.unmatched > 0 || c.limited || c.rootAvailable == false).length;
  return '$review categories have recorded reconciliation or coverage flags.';
}

String storageBytes(int? bytes) {
  if (bytes == null) return 'Not measured';
  if (bytes < 1024) return '$bytes B';
  const units = ['KiB','MiB','GiB','TiB','PiB'];
  var value = bytes / 1024;
  var index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  return '${value.toStringAsFixed(2)} ${units[index]}';
}
