import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import '../data/dashboard_remote_data_source.dart';
import '../data/models/dashboard_history.dart';
import 'dashboard_workspace_layout.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';

/// Explicit opt-in historical workspace. No extra network request on Home.
class DashboardHistoryScreen extends StatefulWidget {
  const DashboardHistoryScreen({super.key, required this.source, required this.role,
    required this.clinicId, required this.guard, this.refreshHints});
  final DashboardRemoteDataSource source;
  final String role;
  final int? clinicId;
  final SessionNavigationGuard guard;
  final Listenable? refreshHints;
  @override
  State<DashboardHistoryScreen> createState() => _DashboardHistoryScreenState();
}

class _DashboardHistoryScreenState extends State<DashboardHistoryScreen> with WidgetsBindingObserver {
  DashboardHistory? _data;
  String _preset = 'today';
  bool _expanded = false;
  DateTimeRange? _custom;
  DateTime? _clinicToday;
  String? _metricKey;
  bool _loading = false, _blocked = false, _failed = false, _queued = false;
  int _generation = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_sessionChanged);
    widget.refreshHints?.addListener(_hint);
    WidgetsBinding.instance.addObserver(this);
    _blocked = !widget.guard.canAccessProtectedRoutes ||
        !identical(widget.guard,widget.source.sessionNavigationGuard) ||
        !historyAvailableFor(widget.role,widget.clinicId);
    if (!_blocked) unawaited(_load());
  }
  @override
  void dispose() {
    widget.guard.removeListener(_sessionChanged);
    widget.refreshHints?.removeListener(_hint);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel(); _generation++;
    _data = null;
    super.dispose();
  }
  void _sessionChanged() {
    _timer?.cancel(); _generation++;
    if (!mounted) return;
    setState(() { _data=null; _clinicToday=null; _custom=null; _metricKey=null;
      _blocked=true; _loading=false; _queued=false; });
  }
  bool get _visible => mounted && !_blocked && widget.guard.canAccessProtectedRoutes &&
      ModalRoute.of(context)?.isCurrent != false &&
      (WidgetsBinding.instance.lifecycleState == null || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  void _hint() {
    if (!_visible) return;
    if (_loading) { _queued=true; return; }
    _timer?.cancel();
    _timer=Timer(const Duration(milliseconds:450),() { if (_visible && !_loading) unawaited(_load()); });
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state==AppLifecycleState.resumed) _hint();
  }
  Future<void> _load() async {
    if (!mounted || _blocked || _loading || !widget.guard.canAccessProtectedRoutes) return;
    _timer?.cancel();
    final generation=++_generation;
    final revision=widget.guard.revision;
    final preset=_preset;
    final range=_custom;
    final expanded=_expanded;
    setState(() { _loading=true; _failed=false; _queued=false; });
    try {
      final data=await widget.source.fetchHistory(expectedRole:widget.role,
        expectedClinicId:widget.clinicId,preset:preset,expanded:expanded,
        dateFrom:preset=='custom'?range?.start:null,dateTo:preset=='custom'?range?.end:null);
      if (!mounted || _blocked || generation!=_generation || revision!=widget.guard.revision) return;
      setState(() {
        if (data.refreshRevision == null || _data?.refreshRevision != data.refreshRevision) _data=data;
        _loading=false;
        if (preset=='today') _clinicToday=data.current.to;
        if (!data.metrics.any((m)=>m.key==_metricKey)) _metricKey=data.metrics.isEmpty?null:data.metrics.first.key;
      });
    } on Object {
      if (!mounted || _blocked || generation!=_generation || revision!=widget.guard.revision) return;
      setState(() { _data=null; _loading=false; _failed=true; });
    }
    if (_queued && _visible) { _queued=false; _hint(); }
  }
  Future<void> _choose(String? value) async {
    if (value==null || _loading || _blocked) return;
    if (value=='custom') {
      final today=_clinicToday;
      if (today==null) return;
      final revision=widget.guard.revision;
      final range=await showDateRangePicker(context:context,
        firstDate:DateTime(2000),lastDate:DateTime(today.year,today.month,today.day),initialDateRange:_custom);
      if (!mounted || _blocked || _loading || revision!=widget.guard.revision || range==null) return;
      if (DateTime.utc(range.end.year,range.end.month,range.end.day).difference(DateTime.utc(range.start.year,range.start.month,range.start.day)).inDays>=366) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Choose a range of at most 366 days.')));
        return;
      }
      _custom=range;
    }
    setState(() { _preset=value; _data=null; });
    await _load();
  }
  @override
  Widget build(BuildContext context) {
    final data=_data;
    if (_blocked) {
      return Scaffold(appBar:AppBar(title:const Text('Historical analytics')),
        body:const Center(child:Text('Session changed. Close and reopen analytics.',key:ValueKey('dash-hist-session-cleared'))));
    }
    final periodPicker = InputDecorator(decoration:const InputDecoration(labelText:'Reporting period',border:OutlineInputBorder()),
      child:DropdownButtonHideUnderline(child:DropdownButton<String>(key:const ValueKey('dash-hist-preset'),value:_preset,
        isExpanded:true,items:[for(final e in historyPresets.entries) DropdownMenuItem(value:e.key,enabled:e.key!='custom'||_clinicToday!=null,child:Text(e.value))],
        onChanged:_loading?null:(value)=>unawaited(_choose(value)))));
    final rangeButton = _preset=='custom' && _custom!=null
        ? OutlinedButton(onPressed:_loading?null:()=>unawaited(_choose('custom')),
            child:Text('${historyDate(_custom!.start)} – ${historyDate(_custom!.end)} · Change dates'))
        : null;
    final expandedToggle = SwitchListTile(
      contentPadding: historicalDashboardUiStaged ? EdgeInsets.zero : null,
      title: const Text('Expanded recorded activity'),
      subtitle: const Text('Additional authorized metrics from retained events.'),
      value: _expanded,
      onChanged: _loading ? null : (value) {
        setState(() { _expanded=value; _data=null; });
        unawaited(_load());
      },
    );
    return Scaffold(appBar:AppBar(title:const Text('Historical analytics'),actions:[
      IconButton(tooltip:'Refresh analytics',onPressed:_loading?null:()=>unawaited(_load()),icon:const Icon(Icons.refresh)),
    ]),body:SafeArea(child:ListView(padding: historicalDashboardUiStaged
      ? EdgeInsets.all(MediaQuery.sizeOf(context).width < 600 ? 12 : 24)
      : const EdgeInsets.all(20),children:[
      if (historicalDashboardUiStaged)
        const PlatformHeading(title: 'Compare recorded activity',
          subtitle: 'Live queues, balances and occupancy remain on the live dashboard. Historical values use retained event records, not reconstructed snapshots.')
      else ...[
        Text('Compare recorded activity',style:Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height:8),
        const Text('Live queues, balances and occupancy remain on the live dashboard. Historical values use retained event records, not reconstructed snapshots.'),
      ],
      const SizedBox(height:16),
      if (historicalDashboardUiStaged)
        PlatformPanel(title: 'Reporting controls', children: [
          LayoutBuilder(builder: (context, box) {
            final dateControls = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              periodPicker,
              if (rangeButton != null) ...[const SizedBox(height: 8), rangeButton],
            ]);
            return box.maxWidth >= 720
                ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Expanded(child: dateControls),
                    const SizedBox(width: 24),
                    Expanded(child: expandedToggle),
                  ])
                : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    dateControls, const SizedBox(height: 8), expandedToggle,
                  ]);
          }),
        ])
      else ...[
        periodPicker,
        if (rangeButton != null) ...[const SizedBox(height: 8), rangeButton],
        const SizedBox(height: 16),
        expandedToggle,
      ],
      if (_loading) const LinearProgressIndicator(key:ValueKey('dash-hist-loading')),
      if (_failed) const Text('Historical analytics could not be verified. No historical values are shown. Use Refresh to try again.',key:ValueKey('dash-hist-error')),
      if (historicalDashboardUiStaged && data != null && !_loading)
        PremiumHistoryContent(data: data, selectedKey: _metricKey,
          onSelect: (key) => setState(() => _metricKey = key))
      else if (!historicalDashboardUiStaged && data!=null) ...[
        Text('Clinic reporting timezone: ${data.timezone}',key:const ValueKey('dash-hist-zone')),
        Text('Current: ${data.current.label}'),Text('Previous: ${data.previous.label}'),
        Text('Compared with the immediately preceding ${data.current.days} calendar day(s).'),
        if(data.partialDay) const Text('Today is partial; the previous period contains full calendar days.'),
        const SizedBox(height:12),
        LayoutBuilder(builder:(context,box)=>Wrap(spacing:12,runSpacing:12,children:[
          for(final m in data.metrics) SizedBox(width:box.maxWidth>=700?(box.maxWidth-24)/3:box.maxWidth>=440?(box.maxWidth-12)/2:box.maxWidth,
            child:_MetricCard(metric:m,selected:_metricKey==m.key,onTap:()=>setState(()=>_metricKey=m.key))),
        ])),
        const SizedBox(height:20),
        for(final m in data.metrics) if(m.key==_metricKey) _Trend(metric:m),
        if(data.unavailable.isNotEmpty) ...[
          const SizedBox(height:20),Text('History not available',style:Theme.of(context).textTheme.titleMedium),
          for(final code in data.unavailable) Padding(padding:const EdgeInsets.only(top:4),child:Text('• ${code.replaceAll('_',' ')}')),
        ],
      ],
    ])));
  }
}

String _display(HistoryValue value,String? currency) => currency==null?value.text:'$currency ${value.text}';
class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.metric,required this.selected,required this.onTap});
  final HistoryMetric metric;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final theme=Theme.of(context);
    final m=metric;
    return Card(key:ValueKey('dash-hist-metric-${m.key}'),elevation:0,
      shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(12),side:BorderSide(color:selected?theme.colorScheme.primary:theme.colorScheme.outlineVariant)),
      child:InkWell(borderRadius:BorderRadius.circular(12),onTap:onTap,child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(m.label,style:theme.textTheme.titleSmall),const SizedBox(height:8),
        Text(_display(m.current,m.currency),style:theme.textTheme.headlineSmall),
        Text('Previous: ${_display(m.previous,m.currency)}'),
        Text('Change: ${_display(m.difference,m.currency)}'),
        Text(m.changePercent==null?'Percentage unavailable (previous value zero)':'${m.changePercent}% vs previous period'),
      ]))));
  }
}

class _Trend extends StatelessWidget {
  const _Trend({required this.metric});
  final HistoryMetric metric;
  @override
  Widget build(BuildContext context) {
    final a=metric.currentSeries,b=metric.previousSeries;
    final colors=Theme.of(context).colorScheme;
    final max=[...a,...b].fold<double>(0,(n,p){final v=p.value.exact.toDouble();return v>n?v:n;});
    return Card(key:const ValueKey('dash-hist-chart'),elevation:0,child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(metric.label,style:Theme.of(context).textTheme.titleMedium),
      Text('Recorded source: ${metric.source}'),
      const SizedBox(height:12),
      Wrap(spacing:16,children:[_legend(colors.primary,'Current'),_legend(colors.secondary,'Previous')]),
      const SizedBox(height:12),
      Semantics(label:'Paired historical trend. Exact values available below.',child:SizedBox(height:140,child:Row(crossAxisAlignment:CrossAxisAlignment.end,children:[
        for(var i=0;i<a.length;i++) Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:1),child:Row(crossAxisAlignment:CrossAxisAlignment.end,children:[
          Expanded(child:Tooltip(message:'${a[i].period.label}: ${_display(a[i].value,metric.currency)}',child:Container(height:max==0?0:140*a[i].value.exact.toDouble()/max,color:colors.primary))),
          Expanded(child:Tooltip(message:'${b[i].period.label}: ${_display(b[i].value,metric.currency)}',child:Container(height:max==0?0:140*b[i].value.exact.toDouble()/max,color:colors.secondary))),
        ]))),
      ]))),
      Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text(historyDate(a.first.period.from)),Text(historyDate(a.last.period.to))]),
      ExpansionTile(title:const Text('Exact trend values'),children:[for(var i=0;i<a.length;i++) ListTile(dense:true,
        title:Text('${a[i].period.label}: ${_display(a[i].value,metric.currency)}'),
        subtitle:Text('${b[i].period.label}: ${_display(b[i].value,metric.currency)}'))]),
    ])));
  }
  Widget _legend(Color c,String label)=>Row(mainAxisSize:MainAxisSize.min,children:[Container(width:12,height:12,color:c),const SizedBox(width:6),Text(label)]);
}
