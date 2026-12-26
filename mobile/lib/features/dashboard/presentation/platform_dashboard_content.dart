import 'package:flutter/material.dart';
import '../../administration/presentation/platform_workspace_layout.dart';
import '../data/models/dashboard_snapshot.dart';
import '../data/models/dashboard_extended_sections.dart';

/// The UI only uses the typed, session-checked dashboard snapshot. AI costs
/// are kept as exact server text; no currency, trends or clinical data invented.
class PlatformDashboardContent extends StatefulWidget {
  const PlatformDashboardContent({super.key, required this.snapshot});
  final DashboardSnapshot snapshot;
  @override
  State<PlatformDashboardContent> createState() => _PlatformDashboardContentState();
}
class _PlatformDashboardContentState extends State<PlatformDashboardContent> {
  bool _aiOnly = false;
  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final theme = Theme.of(context);
    final ai = snapshot.extendedSections?.sections.where(
      (s) => s.title == 'AI usage and safety').toList() ?? const <DashboardExtendedSection>[];
    final other = snapshot.extendedSections?.sections.where(
      (s) => s.title != 'AI usage and safety').toList() ?? const <DashboardExtendedSection>[];
    final values = snapshot.overview.values;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        ChoiceChip(label: const Text('Platform overview'), selected: !_aiOnly,
          onSelected: (_) => setState(() => _aiOnly = false)),
        ChoiceChip(label: const Text('AI intelligence'), selected: _aiOnly,
          onSelected: (_) => setState(() => _aiOnly = true)),
      ]),
      const SizedBox(height: 18),
      if (!_aiOnly) ...[
        _MetricGrid(items: [
          for (final entry in const {
            'total_clinics': 'Clinics', 'active_clinics': 'Active clinics',
            'suspended_clinics': 'Suspended clinics', 'total_users': 'Users',
            'active_users': 'Active users', 'total_staff': 'Staff',
            'total_patients': 'Patients',
          }.entries)
            if (values[entry.key] != null)
              (entry.value, values[entry.key]!.text, 'ui19-kpi-${entry.key}'),
        ]),
        const SizedBox(height: 16),
        LayoutBuilder(builder: (context, box) {
          final counts = PlatformPanel(title: 'Clinic and account footprint', children: [
            for (final key in const ['active_clinics', 'suspended_clinics'])
              if (values[key] != null && values['total_clinics'] != null)
                _CountBar(label: key == 'active_clinics' ? 'Active clinics' : 'Suspended clinics',
                  value: values[key]!.text, total: values['total_clinics']!.text,
                  color: key == 'active_clinics' ? theme.colorScheme.primary : theme.colorScheme.error),
            if (values['active_users'] != null && values['total_users'] != null)
              _CountBar(label: 'Active users', value: values['active_users']!.text,
                total: values['total_users']!.text, color: theme.colorScheme.primary),
            const Text('Current recorded counts · not historical trends'),
          ]);
          final alerts = PlatformPanel(title: 'Platform alerts', children: [
            if (snapshot.alerts.isEmpty) const Text('No alerts returned.'),
            for (final alert in snapshot.alerts)
              ListTile(contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.info_outline,
                  color: alert.severity == 'critical' ? theme.colorScheme.error : theme.colorScheme.primary),
                title: Text(alert.title), subtitle: Text(alert.description ?? alert.severity),
                trailing: Text('${alert.count}', style: theme.textTheme.titleLarge)),
          ]);
          return box.maxWidth >= 760
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: counts), const SizedBox(width: 16), Expanded(child: alerts)])
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  counts, const SizedBox(height: 16), alerts]);
        }),
        const SizedBox(height: 16),
        for (final section in other) ...[
          _Section(section: section), const SizedBox(height: 16),
        ],
        if (snapshot.metrics.isNotEmpty) ...[
          PlatformPanel(title: 'Reported metrics', children: [
            _MetricGrid(items: [for (final m in snapshot.metrics)
              (m.label, m.unit == null ? m.value.text : '${m.value.text} ${m.unit}',
                'p22-dashboard-metric-${m.key}')]),
          ]),
          const SizedBox(height: 16),
        ],
        PlatformPanel(title: 'Recent platform activity', children: [
          PlatformLoadedPage(key: ObjectKey(snapshot), rows: [
            for (final item in snapshot.recentActivity)
              PlatformRecordTile(title: '${item.action} · ${item.entityType}',
                subtitle: '#${item.entityId} · ${item.occurredAt.toUtc().toIso8601String()}'),
          ]),
        ]),
      ] else ...[
        if (ai.isEmpty) const PlatformEmpty('AI metrics were not supplied for this snapshot.'),
        for (final section in ai) _Section(section: section),
      ],
    ]);
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.items});
  final List<(String, String, String)> items;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final columns = box.maxWidth >= 1100 ? 4 : box.maxWidth >= 730 ? 3 : box.maxWidth >= 450 ? 2 : 1;
    final width = (box.maxWidth - (columns - 1) * 12) / columns;
    final theme = Theme.of(context);
    return Wrap(spacing: 12, runSpacing: 12, children: [
      for (final item in items)
        SizedBox(width: width, child: Card(elevation: 0, margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: theme.colorScheme.outlineVariant)),
          child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.$1, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 9),
              Text(item.$2, key: ValueKey(item.$3),
                style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
            ])))),
    ]);
  });
}

class _CountBar extends StatelessWidget {
  const _CountBar({required this.label, required this.value, required this.total, required this.color});
  final String label, value, total;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final v = double.tryParse(value);
    final t = double.tryParse(total);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(alignment: WrapAlignment.spaceBetween, children: [
        Text(label), Text('$value / $total'),
      ]),
      const SizedBox(height: 8),
      if (v != null && t != null && v.isFinite && t.isFinite && v >= 0 && t > 0 && v <= t)
        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
          value: v / t, minHeight: 8, color: color,
          backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest)),
    ]);
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.section});
  final DashboardExtendedSection section;
  @override
  Widget build(BuildContext context) => PlatformPanel(title: section.title, children: [
    if (section.metrics.isNotEmpty)
      _MetricGrid(items: [for (final metric in section.metrics)
        (metric.label, metric.value, 'ui19-section-${section.title}-${metric.label}')]),
    for (final breakdown in section.breakdowns) ...[
      const SizedBox(height: 6),
      Text(breakdown.title, style: Theme.of(context).textTheme.titleSmall),
      PlatformLoadedPage(key: ObjectKey(breakdown), rows: [
        for (final row in breakdown.entries)
          Padding(padding: const EdgeInsets.symmetric(vertical: 5),
            child: SelectableText(row)),
      ]),
    ],
  ]);
}
