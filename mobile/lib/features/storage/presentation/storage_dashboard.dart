import '../../administration/presentation/clinic_governance_layout.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../data/storage_observation.dart';
import '../data/storage_observation_remote.dart';
import 'storage_usage_charts.dart';

class StorageDashboard extends StatefulWidget {
  const StorageDashboard({super.key, required this.remote, this.embedded = false});
  final bool embedded;
  final StorageObservationRemote remote;
  @override
  State<StorageDashboard> createState() => _StorageDashboardState();
}

class _StorageDashboardState extends State<StorageDashboard> {
  StorageOverview? _data;
  StoragePeriodOverview? _period;
  String _preset='latest';
  DateTimeRange? _custom;
  DateTime? _clinicToday;
  bool _previous=false;
  bool _loading = false;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    widget.remote.source.guard.addListener(_clear);
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant StorageDashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.remote, widget.remote)) {
      oldWidget.remote.source.guard.removeListener(_clear);
      widget.remote.source.guard.addListener(_clear);
      _clear();
      unawaited(_load());
    }
  }
  void _clear() {
    _generation++;
    if (!mounted) return;
    setState(() { _data = null; _period=null; _preset='latest'; _custom=null; _clinicToday=null; _previous=false; _loading = false; });
  }
  Future<void> _load() async {
    if (_loading || !widget.remote.current) return;
    final generation = ++_generation;
    final remote = widget.remote;
    final preset=_preset,custom=_custom;
    setState(() { _loading = true; });
    StorageOverview? value;
    StoragePeriodOverview? period;
    try {
      if (preset=='latest') { value=await remote.read(); }
      else {
        period=await remote.readPeriod(preset,from:preset=='custom'?_date(custom!.start):null,to:preset=='custom'?_date(custom!.end):null);
        value=period.current.overview;
      }
    } on Object { value = null; period=null; }
    if (!mounted || generation != _generation || !identical(remote,widget.remote)) return;
    setState(() {
      if (!remote.current || value==null) { _data=null; _period=null; }
      else if (period==null || _period?.revision!=period.revision) { _data=value; _period=period; }
      if (remote.current && preset=='today' && period!=null) _clinicToday=period.current.to;
      _loading=false;
    });
  }
  String _date(DateTime d)=>DateTime.utc(d.year,d.month,d.day).toIso8601String().substring(0,10);
  Future<void> _choose(String? next) async {
    if (next==null || _loading || !widget.remote.current) return;
    if (next=='custom') {
      final today=_clinicToday;
      if (today==null) return;
      final g=_generation;
      final range=await showDateRangePicker(context:context,firstDate:DateTime(2000),
        lastDate:DateTime(today.year,today.month,today.day),initialDateRange:_custom);
      if (!mounted || g!=_generation || !widget.remote.current || range==null) return;
      if (StoragePeriod.date(_date(range.end)).difference(StoragePeriod.date(_date(range.start))).inDays>=366) return;
      _custom=range;
    }
    setState(() { _preset=next; _data=null; _period=null; _previous=false; });
    await _load();
  }
  @override
  void dispose() {
    _generation++;
    widget.remote.source.guard.removeListener(_clear);
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final period=widget.remote.current?_period:null;
    final data = widget.remote.current ? (_previous && period!=null?period.previous.overview:_data) : null;
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('Storage intelligence'), actions: [
        IconButton(tooltip: 'Refresh storage history', onPressed: _loading || !widget.remote.current ? null : () => unawaited(_load()), icon: const Icon(Icons.refresh)),
      ]),
      body: Column(children:[
        if (widget.embedded) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [
          Expanded(child: Text('Storage intelligence', style: Theme.of(context).textTheme.titleLarge)),
          IconButton(tooltip: 'Refresh storage history', onPressed: _loading || !widget.remote.current ? null : () => unawaited(_load()), icon: const Icon(Icons.refresh)),
        ])),
        if(widget.remote.current) Padding(padding:const EdgeInsets.symmetric(horizontal:16,vertical:8),child:
          DropdownButton<String>(isExpanded:true,value:_preset,
            items:[const DropdownMenuItem(value:'latest',child:Text('Latest observations')),
              for(final e in storagePresets.entries) DropdownMenuItem(value:e.key,enabled:e.key!='custom'||_clinicToday!=null,child:Text(e.value))],
            onChanged:_loading?null:(v)=>unawaited(_choose(v)))),
        if(_preset=='custom' && _custom!=null) TextButton(onPressed:_loading?null:()=>unawaited(_choose('custom')),child:Text('${_date(_custom!.start)} – ${_date(_custom!.end)}')),
        if(period!=null) ...[
          Text('Clinic reporting timezone: ${period.zone}'),
          SwitchListTile(title:const Text('Previous equal-length period'),value:_previous,onChanged:(v)=>setState(()=>_previous=v)),
          Text('${_date((_previous?period.previous:period.current).from)} – ${_date((_previous?period.previous:period.current).to)}'),
          if((_previous?period.previous:period.current).truncated) const Text('Only the latest 30 observations in this period are available.'),
          const Text('Actual growth and physical capacity are not measured.'),
        ],
        if(_loading && data!=null) const LinearProgressIndicator(),
        Expanded(child:_loading && data==null && widget.remote.current
          ? const Center(child:CircularProgressIndicator())
          : data==null
            ? const Center(child:Padding(padding:EdgeInsets.all(24),child:Text('Storage overview unavailable. Check your authorized clinic session and staged service readiness.',textAlign:TextAlign.center)))
            : StorageOverviewView(data:data)),
      ]),
    );
  }
}

class _Surface extends StatelessWidget {
  const _Surface({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(color: colors.surfaceContainerLow, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: colors.outlineVariant)), child: Padding(padding: const EdgeInsets.all(16),child: child));
  }
}

String _stamp(DateTime value) => '${value.toIso8601String().replaceFirst('T',' ').split('.').first} UTC';

class StorageOverviewView extends StatefulWidget {
  const StorageOverviewView({super.key, required this.data});
  final StorageOverview data;
  @override
  State<StorageOverviewView> createState() => _StorageOverviewViewState();
}

class _StorageOverviewViewState extends State<StorageOverviewView> {
  int _index = 0;
  bool _showAll = false;
  @override
  void didUpdateWidget(covariant StorageOverviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data,widget.data)) {
      final old=oldWidget.data.observations;
      final id=_index<old.length?old[_index].id:null;
      final found=widget.data.observations.indexWhere((r)=>r.id==id);
      _index=found<0?0:found;
    }
  }
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.data;
    final rows = data.observations;
    final row = rows.isEmpty ? null : rows[_index];
    return Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: clinicGovernanceStaged ? 1480 : 1120), child: ListView(
      key: const ValueKey('storage-overview'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('Clinic ${data.clinic} · Resource management',style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        const _Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
          Text('Partial coverage · Historical observations',style: TextStyle(fontWeight: FontWeight.bold)),
          SizedBox(height: 6),
          Text('These are recorded measurements, not live disk usage or a complete clinic bill. Commercial enforcement is not ready. No allocation changes or deletion are available here.'),
        ])),
        const SizedBox(height: 16),
        if (row == null) const _Surface(child: Text('No storage measurements recorded. Usage is unknown, not zero.')),
        if (row != null) ...[
          Text('Observation',style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          DropdownButton<int>(
            key: const ValueKey('storage-observation-select'),
            isExpanded: true, value: _index,
            items: [for (var i = 0; i < rows.length; i++) DropdownMenuItem(value: i,child: Text('${i == 0 ? 'Latest · ' : ''}${_stamp(rows[i].observedAt)}',overflow: TextOverflow.ellipsis))],
            onChanged: (value) { if (value != null) setState(() => _index = value); },
          ),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context,constraints) {
            final measured = _Surface(child: _Metric(label: 'Known measured storage', value: storageBytes(row.knownBytes), note: 'Lower bound across measured sources only.'));
            final allocation = _Surface(child: _Metric(label: 'Private-media allocation',value: row.quota.allocated == null ? 'Not allocated' : storageBytes(row.quota.allocated),note: 'B3 pilot quota only; not clinic-wide capacity.'));
            return constraints.maxWidth < 580
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch,children: [measured,const SizedBox(height: 12),allocation])
                : Row(crossAxisAlignment: CrossAxisAlignment.start,children: [Expanded(child: measured),const SizedBox(width: 12),Expanded(child: allocation)]);
          }),
          const SizedBox(height: 12),
          if (clinicGovernanceStaged) StorageUsageCharts(observations: rows, selected: row),
          const SizedBox(height: 12),
          GovernanceColumns(breakpoint: clinicGovernanceStaged ? 850 : double.infinity, primary: [
          _QuotaCard(quota: row.quota),
          ], secondary: [
          _Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Coverage & reconciliation', style: theme.textTheme.titleMedium),
            Text('${row.categories.values.where((c) => c.measuredBytes != null).length} / ${row.categories.length} categories have measured bytes.'),
            Text(storageReviewLabel(row)),
            const Text('This is a recorded snapshot. Review incomplete sources before interpreting growth or available capacity.'),
          ])),
          ]),
          const SizedBox(height: 12),
          if (!clinicGovernanceStaged) _Surface(child: StorageUsageCharts(observations: rows, selected: row)),
          const SizedBox(height: 12),
          GovernanceColumns(breakpoint: clinicGovernanceStaged ? 850 : double.infinity, primary: [
          _Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
            Text('Observation history',style: theme.textTheme.titleMedium),
            const Text('Recorded lower bounds. Changes may reflect measurement coverage, not actual growth.'),
            const SizedBox(height: 12),
            for (final item in rows.take(10).toList().reversed)
              if (clinicGovernanceStaged) ListTile(dense: true, title: Text(_stamp(item.observedAt)), subtitle: Text(storageBytes(item.knownBytes)), selected: item.id == row.id, onTap: () => setState(() => _index = rows.indexOf(item)))
              else _HistoryBar(item: item,maximum: rows.fold<int>(0,(max,r) => r.knownBytes > max ? r.knownBytes : max)),
            if (rows.length > 10) Text(clinicGovernanceStaged ? 'Showing the latest 10 observations; all returned observations can be selected above.' : 'Showing the latest 10 bars; all returned observations can be selected above.'),
          ])),
          ], secondary: [
          _Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
            Text('Storage breakdown & reconciliation',style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            FilterChip(label: const Text('Show all categories'),selected: _showAll,onSelected: (value) => setState(() => _showAll = value)),
            for (final entry in row.categories.entries)
              if (_showAll || entry.value.measuredBytes != null || entry.value.unresolved > 0 || entry.value.unmatched > 0 || entry.value.limited || entry.key == 'organization_branding' || entry.key == 'private_media_review')
                _CategoryRow(name: storageCategories[entry.key]!,category: entry.value),
            const SizedBox(height: 8),
            const Text('Unmeasured sources (including PACS, shared profile images and other clinical documents) are not included in known measured storage.'),
          ])),
          ]),
        ],
      ],
    )));
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label,required this.value,required this.note});
  final String label,value,note;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
    Text(label),const SizedBox(height: 8),Text(value,style: Theme.of(context).textTheme.headlineSmall),const SizedBox(height: 6),Text(note),
  ]);
}

class _QuotaCard extends StatelessWidget {
  const _QuotaCard({required this.quota});
  final StoragePilotQuota quota;
  @override
  Widget build(BuildContext context) {
    final consistent = quota.status == 'counter_consistent';
    final allocation = quota.allocated;
    final accounted = quota.accounted;
    final ratio = consistent && allocation != null && allocation > 0 && accounted != null ? (accounted / allocation).clamp(0.0,1.0).toDouble() : null;
    final theme = Theme.of(context);
    return _Surface(child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
      Text('Private-media quota · Recorded status',style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      if (quota.status == 'not_allocated') const Text('No private-media allocation recorded.'),
      if (quota.status == 'counter_mismatch') const Text('Quota counter mismatch. Remaining capacity is unverified.'),
      if (allocation != null) Text('Allocated: ${storageBytes(allocation)}'),
      if (accounted != null) Text('Accounted: ${storageBytes(accounted)}'),
      Text(storageQuotaLabel(quota)),
      if (consistent) ...[
        Text('Remaining: ${storageBytes(quota.remaining)}'),
        Text('Overage: ${storageBytes(quota.overage)}'),
        if (ratio != null) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: ratio,semanticsLabel: 'Recorded pilot quota consumption',color: (quota.warning ?? 0) >= 90 ? theme.colorScheme.error : theme.colorScheme.primary),
        ],
        if (quota.warning != null) Text('Server warning threshold: ${quota.warning}%'),
      ],
      Text(quota.receiptMismatches == null ? 'Receipt reconciliation unverified' : 'Receipt mismatches: ${quota.receiptMismatches}'),
    ]));
  }
}

class _HistoryBar extends StatelessWidget {
  const _HistoryBar({required this.item,required this.maximum});
  final StorageObservation item;
  final int maximum;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 12),child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
    Text('${_stamp(item.observedAt)} · ${storageBytes(item.knownBytes)}'),
    const SizedBox(height: 4),
    LinearProgressIndicator(value: maximum == 0 ? 0.0 : item.knownBytes / maximum,semanticsLabel: 'Recorded known measured bytes'),
  ]));
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({required this.name,required this.category});
  final String name;
  final StorageCategory category;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 8),child: Column(crossAxisAlignment: CrossAxisAlignment.start,children: [
    Text(name,style: Theme.of(context).textTheme.titleSmall),
    Text(category.measuredBytes == null && category.sharedBytes != null ? '${storageBytes(category.sharedBytes)} · Shared, excluded from clinic total' : storageBytes(category.measuredBytes)),
    Text('${category.objects} verified objects · ${category.unresolved} unresolved references'),
    if (category.missing > 0 || category.conflicts > 0 || category.unmatched > 0) Text('Missing: ${category.missing} · Conflicting: ${category.conflicts} · Unmatched: ${category.unmatched}'),
    if (category.limited) const Text('Scan limited; coverage incomplete.'),
    if (category.rootAvailable == false) const Text('Storage source unavailable.'),
  ]));
}
