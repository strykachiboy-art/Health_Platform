/// Historical event aggregates only. Monetary values retain their exact text.
const historyPresets = <String, String>{
  'today': 'Today', 'yesterday': 'Yesterday', 'last_7_days': 'Last 7 days',
  'last_30_days': 'Last 30 days', 'current_month': 'This month',
  'previous_month': 'Previous month', 'current_year': 'This year',
  'previous_year': 'Previous year', 'custom': 'Custom range',
};
const _appointment = {'appointments_created', 'appointments_cancelled'};
const _trips = {'trips_requested', 'trips_completed'};
const historyRoleMetrics = <String, Set<String>>{
  'super_admin': {'clinics_created'},
  'admin': {'patients_registered', ..._appointment, 'staff_registered', 'admissions'},
  'receptionist': {'patients_registered', ..._appointment},
  'doctor': {..._appointment, 'consultations_started', 'consultations_finalized', 'lab_orders_created', 'prescriptions_issued'},
  'nurse': {'notes_signed', 'tasks_completed'},
  'pharmacist': {'batches_received', 'dispensing_retained'},
  'lab_technician': {'lab_orders_created', 'lab_orders_completed'},
  'driver': _trips, 'paramedic': _trips, 'emt': _trips,
  'ambulance_dispatcher': _trips, 'ambulance_coordinator': _trips,
  'accountant': {'invoices_created', 'successful_payments'},
  'patient': {..._appointment, 'visits_started', 'invoices_created', 'successful_payments'},
};

const historyExpandedAdditions = <String, Set<String>>{
  'super_admin': {'organizations_created'},
  'admin': {'lab_orders_created', 'lab_orders_completed', 'wards_created', 'discharges', 'vitals_recorded'},
  'doctor': {'lab_orders_completed', 'vitals_recorded'},
  'nurse': {'care_plans_created', 'handoffs_acknowledged', 'vitals_recorded'},
  'receptionist': <String>{},
  'pharmacist': {'drug_records_created'},
  'lab_technician': {'specimens_collected', 'lab_orders_processed', 'lab_orders_verified'},
  'accountant': {'payment_records_created'},
  'patient': {'payment_records_created'},
  'driver': {'trips_dispatched', 'trips_picked_up', 'trips_cancelled'},
  'paramedic': {'trips_dispatched', 'trips_picked_up', 'trips_cancelled'},
  'emt': {'trips_dispatched', 'trips_picked_up', 'trips_cancelled'},
  'ambulance_dispatcher': {'trips_dispatched', 'trips_picked_up', 'trips_cancelled'},
  'ambulance_coordinator': {'trips_dispatched', 'trips_picked_up', 'trips_cancelled'},
};

Set<String> historyExpectedKeys(String role, {bool expanded = false}) =>
    {...(historyRoleMetrics[role] ?? const <String>{}), if (expanded) ...(historyExpandedAdditions[role] ?? const <String>{})};

bool historyAvailableFor(String role, int? clinicId) =>
    historyRoleMetrics.containsKey(role) &&
    (role == 'super_admin' ? clinicId == null : (clinicId ?? 0) > 0);

Never _invalid() => throw const FormatException('Invalid historical analytics response.');
Map<String, dynamic> _object(Object? v) => v is Map<String, dynamic> ? v : _invalid();
String _text(Object? v, {int max = 200}) =>
    v is String && v.isNotEmpty && v.trim() == v && v.length <= max ? v : _invalid();
List<dynamic> _list(Object? v, int max) => v is List<dynamic> && v.length <= max ? v : _invalid();
String historyDate(DateTime d) => DateTime.utc(d.year, d.month, d.day).toIso8601String().substring(0, 10);
DateTime _date(Object? v) {
  final s = _text(v, max: 10);
  final d = DateTime.tryParse('${s}T00:00:00Z');
  if (d == null || historyDate(d) != s) _invalid();
  return d;
}

class HistoryPeriod {
  const HistoryPeriod(this.from, this.to, this.days);
  final DateTime from, to;
  final int days;
  String get label => '${historyDate(from)} – ${historyDate(to)}';
  factory HistoryPeriod.parse(Object? raw) {
    final m = _object(raw);
    final a = _date(m['date_from']), b = _date(m['date_to']);
    final days = m['days'];
    if (days is! int || days < 1 || days > 366 || b.difference(a).inDays + 1 != days) _invalid();
    return HistoryPeriod(a,b,days);
  }
}

class HistoryValue {
  const HistoryValue._(this.text, this.exact);
  final String text;
  // Fixed-point integer for validation; only chart geometry uses double.
  final BigInt exact;
  factory HistoryValue.parse(Object? raw, {required bool money, bool signed = false}) {
    if (money ? raw is! String : raw is! int) _invalid();
    final text = raw.toString();
    if (text.length > 64 || !RegExp(r'^-?[0-9]+(?:\.[0-9]{1,12})?$').hasMatch(text)) _invalid();
    final parts = text.replaceFirst('-', '').split('.');
    final n = BigInt.parse(parts.first + (parts.length == 2 ? parts[1] : '').padRight(12,'0'));
    final exact = text.startsWith('-') ? -n : n;
    if (!signed && exact.isNegative) _invalid();
    return HistoryValue._(text, exact);
  }
}

class HistoryBucket {
  const HistoryBucket(this.period, this.value);
  final HistoryPeriod period;
  final HistoryValue value;
}

List<HistoryBucket> _series(Object? raw, HistoryPeriod period, bool money, HistoryValue total) {
  final step = period.days <= 31 ? 1 : period.days <= 93 ? 7 : 14;
  final result = <HistoryBucket>[];
  var next = period.from;
  var sum = BigInt.zero;
  for (final item in _list(raw, 31)) {
    final m = _object(item);
    final p = HistoryPeriod.parse(m);
    final remaining = period.to.difference(next).inDays + 1;
    if (p.from != next || p.days != (remaining < step ? remaining : step)) _invalid();
    final value = HistoryValue.parse(m['value'],money: money);
    result.add(HistoryBucket(p,value)); sum += value.exact;
    next = p.to.add(const Duration(days:1));
  }
  if (next != period.to.add(const Duration(days:1)) || sum != total.exact) _invalid();
  return List.unmodifiable(result);
}

class HistoryMetric {
  const HistoryMetric._(this.key,this.label,this.source,this.currency,this.current,this.previous,this.difference,this.changePercent,this.currentSeries,this.previousSeries);
  final String key,label,source;
  final String? currency,changePercent;
  final HistoryValue current,previous,difference;
  final List<HistoryBucket> currentSeries,previousSeries;
  factory HistoryMetric.parse(Object? raw, String role, HistoryPeriod current, HistoryPeriod previous, {bool expanded = false}) {
    final m = _object(raw);
    final key = _text(m['key']), label = _text(m['label']), source = _text(m['source']);
    final currency = m['currency'];
    final code = currency == null ? null : _text(currency,max:3);
    if (code != null && !RegExp(r'^[A-Z]{3}$').hasMatch(code)) _invalid();
    if (m['kind'] != 'recorded_event' || (code == null
      ? !historyExpectedKeys(role, expanded: expanded).contains(key)
      : !({'accountant','patient'}.contains(role) && key == 'successful_payments_$code'))) {
      _invalid();
    }
    final a = HistoryValue.parse(m['current'],money: code != null);
    final b = HistoryValue.parse(m['previous'],money: code != null);
    final delta = HistoryValue.parse(m['difference'],money: code != null,signed:true);
    if (delta.exact != a.exact-b.exact) _invalid();
    final String? percent = m['change_percent'] == null ? null : _text(m['change_percent'],max:64);
    if ((percent == null) != (b.exact == BigInt.zero) || (percent != null && !RegExp(r'^-?[0-9]+(?:\.[0-9]{1,2})?$').hasMatch(percent))) _invalid();
    return HistoryMetric._(key,label,source,code,a,b,delta,percent,_series(m['current_series'],current,code!=null,a),_series(m['previous_series'],previous,code!=null,b));
  }
}

class DashboardHistory {
  const DashboardHistory._(this.role,this.clinicId,this.timezone,this.preset,this.current,this.previous,this.asOf,this.partialDay,this.metrics,this.unavailable,this.refreshRevision);
  final String role,timezone,preset;
  final int? clinicId;
  final HistoryPeriod current,previous;
  final DateTime asOf;
  final bool partialDay;
  final String? refreshRevision;
  final List<HistoryMetric> metrics;
  final List<String> unavailable;
  factory DashboardHistory.fromEnvelope(Map<String,dynamic> raw, {required String role, required int? clinicId, required String preset, DateTime? dateFrom, DateTime? dateTo, bool expanded = false}) {
    final m = _object(raw['data']);
    if (raw['success'] != true || m['schema_version'] != 1 || !historyAvailableFor(role,clinicId) || m['role'] != role || m['clinic_id'] != clinicId || m['preset'] != preset || !historyPresets.containsKey(preset) || m['comparison'] != 'immediately_preceding_equal_calendar_days' || m['coverage'] != 'retained_records_only_not_point_in_time_snapshots') _invalid();
    final revision = m['refresh_revision'];
    if (expanded) {
      if (m['detail'] != 'expanded' || revision is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(revision)) _invalid();
    } else if (m.containsKey('detail') || m.containsKey('refresh_revision')) {
      _invalid();
    }
    final current = HistoryPeriod.parse(m['current_period']), previous = HistoryPeriod.parse(m['previous_period']);
    if (current.days != previous.days || previous.to.add(const Duration(days:1)) != current.from || (preset=='custom' && (dateFrom == null || dateTo == null || historyDate(dateFrom)!=historyDate(current.from) || historyDate(dateTo)!=historyDate(current.to)))) _invalid();
    final fixedDays = {'today':1,'yesterday':1,'last_7_days':7,'last_30_days':30}[preset];
    if (fixedDays != null && current.days != fixedDays) _invalid();
    final zone = _text(m['timezone'],max:100);
    final stamp = _text(m['as_of_utc'],max:64);
    final asOf = DateTime.tryParse(stamp);
    final partial = m['current_period_includes_partial_day'];
    if (asOf == null || !asOf.isUtc || !RegExp(r'(Z|\+00:00)$').hasMatch(stamp) || partial is! bool) _invalid();
    final metrics = _list(m['metrics'],256).map((x)=>HistoryMetric.parse(x,role,current,previous,expanded: expanded)).toList();
    final keys = metrics.map((x)=>x.key).toSet();
    if (keys.length != metrics.length || !keys.containsAll(historyExpectedKeys(role, expanded: expanded))) _invalid();
    final unavailable = _list(m['unavailable'],64).map((x)=>_text(x)).toList();
    return DashboardHistory._(role,clinicId,zone,preset,current,previous,asOf,partial,List.unmodifiable(metrics),List.unmodifiable(unavailable),revision as String?);
  }
}
