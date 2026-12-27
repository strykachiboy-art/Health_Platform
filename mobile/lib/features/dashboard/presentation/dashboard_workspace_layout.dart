import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/administration/presentation/platform_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import '../data/models/dashboard_snapshot.dart';
import '../data/models/dashboard_extended_sections.dart';
import '../data/models/dashboard_history.dart';
import 'dashboard_role_presentation.dart';

const currentDashboardUiStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_CURRENT_DASHBOARD_UI_STAGED');
const historicalDashboardUiStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_HISTORICAL_DASHBOARD_UI_STAGED');

/// Content-sized, theme-driven cards. All values are exact display strings.
class DashboardFact extends StatelessWidget {
  const DashboardFact({super.key, required this.label, required this.value,
    this.valueKey, this.details = const [], this.selected = false, this.onTap});
  final String label, value;
  final Key? valueKey;
  final List<Widget> details;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: selected ? colors.primaryContainer : colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: selected ? colors.primary : colors.outlineVariant),
      ),
      child: Semantics(
        selected: onTap == null ? null : selected,
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
                if (onTap != null)
                  Icon(selected ? Icons.check_circle_outline : Icons.bar_chart_outlined,
                    size: 18, color: selected ? colors.primary : colors.onSurfaceVariant),
              ]),
              const SizedBox(height: 10),
              Text(value, key: valueKey, softWrap: true, style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              )),
              for (final item in details)
                Padding(padding: const EdgeInsets.only(top: 6), child: item),
            ]),
          ),
        ),
      ),
    );
  }
}

class DashboardFactGrid extends StatelessWidget {
  const DashboardFactGrid({super.key, required this.cards, this.wideCards = false});
  final List<Widget> cards;
  final bool wideCards;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final width = box.maxWidth;
    if (cards.isEmpty) return const SizedBox.shrink();
    final capacity = width >= (wideCards ? 1150 : 1050) ? 4
        : width >= (wideCards ? 800 : 735) ? 3
        : width >= (wideCards ? 540 : 480) ? 2 : 1;
    final columns = cards.length < capacity ? cards.length
        : cards.length == 4 && capacity == 3 ? 2 : capacity;
    final tileWidth = (width - (columns - 1) * 12) / columns;
    return Wrap(spacing: 12, runSpacing: 12, children: [
      for (final card in cards) SizedBox(width: tileWidth, child: card),
    ]);
  });
}

class DashboardScopeLine extends StatelessWidget {
  const DashboardScopeLine({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: theme.colorScheme.onSurfaceVariant, size: 17),
      const SizedBox(width: 8),
      Expanded(child: Text(text, style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant))),
    ]);
  }
}

/// Receives only the existing role projection, never clinic-wide raw overview.
class CurrentDashboardFacts extends StatelessWidget {
  const CurrentDashboardFacts({super.key, required this.role, required this.metrics});
  final String role;
  final List<DashboardMetric> metrics;

  @override
  Widget build(BuildContext context) {
    final visible = visibleDashboardMetricsForRole(role, metrics);
    final normalized = role.trim().toLowerCase();
    final focusKeys = switch (normalized) {
      'doctor' => const {'pending_consultations', 'pending_labs', 'draft_discharge_reconciliations'},
      'nurse' => const {'pending_nursing_tasks', 'emar_due'},
      'receptionist' => const {'appointments', 'missed_appointments'},
      'driver' || 'ambulance_dispatcher' || 'ambulance_coordinator' =>
        const {'available_ambulances', 'maintenance_ambulances'},
      'accountant' => const {'outstanding_invoice_count', 'overdue_invoice_count', 'pending_payment_count'},
      _ => const <String>{},
    };
    final counts = <(DashboardMetric, BigInt)>[];
    for (final metric in visible) {
      if (!focusKeys.contains(metric.key)) continue;
      final count = BigInt.tryParse(metric.value.text);
      if (count != null && !count.isNegative) counts.add((metric, count));
    }
    final theme = Theme.of(context);
    final max = counts.fold<BigInt>(BigInt.zero, (n, row) => row.$2 > n ? row.$2 : n);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DashboardFactGrid(cards: [
        for (final metric in visible)
          DashboardFact(label: metric.label,
            value: metric.unit == null ? metric.value.text : '${metric.value.text} ${metric.unit}',
            valueKey: ValueKey('p22-dashboard-metric-${metric.key}')),
      ]),
      if (counts.length >= 2) ...[
        const SizedBox(height: 16),
        PlatformPanel(key: const ValueKey('ui27-current-counts'),
          title: switch (normalized) {
            'doctor' => 'Clinical work queues',
            'nurse' => 'Care workload',
            'receptionist' => 'Appointment counts',
            'accountant' => 'Finance work queues',
            _ => 'Fleet counts',
          }, children: [
            const Text('Independent recorded counts; bars use the largest displayed count as their scale.'),
            for (final row in counts) ...[
              Text('${row.$1.label} · ${row.$1.value.text}${row.$1.unit == null ? '' : ' ${row.$1.unit}'}'),
              ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
                minHeight: 8, color: theme.colorScheme.primary,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                value: max == BigInt.zero ? 0 : ((row.$2 * BigInt.from(10000)) ~/ max).toInt() / 10000,
                semanticsLabel: '${row.$1.label}: ${row.$1.value.text}${row.$1.unit == null ? '' : ' ${row.$1.unit}'} (relative to largest displayed count)',
              )),
            ],
          ]),
      ],
    ]);
  }
}

/// Capacity graph is shown only when the existing validated section supplied
/// all three exact bed counts and the occupancy numerator is within capacity.
/// Available and occupied are separate returned values, not invented complements.
class DashboardBedCapacity extends StatelessWidget {
  const DashboardBedCapacity({super.key, required this.section});
  final DashboardExtendedSection section;

  @override
  Widget build(BuildContext context) {
    final values = <String, BigInt?>{
      for (final metric in section.metrics) metric.label: BigInt.tryParse(metric.value),
    };
    final total = values['Total beds'];
    final occupied = values['Occupied beds'];
    final available = values['Available beds'];
    if (total == null || occupied == null || available == null ||
        total <= BigInt.zero || occupied.isNegative || available.isNegative ||
        occupied > total || available > total) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    double ratio(BigInt n) => ((n * BigInt.from(10000)) ~/ total).toInt() / 10000;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 16),
      Text('Recorded counts against $total total beds'),
      for (final record in [(label: 'Occupied', value: occupied, color: colors.primary),
        (label: 'Available', value: available, color: colors.secondary)]) ...[
        const SizedBox(height: 12),
        Text('${record.label}: ${record.value} / $total'),
        const SizedBox(height: 5),
        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
          minHeight: 8, value: ratio(record.value), color: record.color,
          backgroundColor: colors.surfaceContainerHighest,
          semanticsLabel: '${record.label} beds: ${record.value} of $total',
        )),
      ],
    ]);
  }
}

String dashboardHistoryValue(HistoryValue value, String? currency) =>
    currency == null ? value.text : '$currency ${value.text}';

class PremiumHistoryContent extends StatelessWidget {
  const PremiumHistoryContent({super.key, required this.data,
    required this.selectedKey, required this.onSelect});
  final DashboardHistory data;
  final String? selectedKey;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    HistoryMetric? selected;
    for (final metric in data.metrics) {
      if (metric.key == selectedKey) {
        selected = metric;
        break;
      }
    }
    final m = selected;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 16),
      PlatformPanel(title: 'Reporting scope', children: [
        Text('Clinic reporting timezone: ${data.timezone}', key: const ValueKey('dash-hist-zone')),
        DashboardScopeLine(icon: Icons.calendar_today_outlined, text: 'Current: ${data.current.label}'),
        DashboardScopeLine(icon: Icons.history, text: 'Previous: ${data.previous.label}'),
        Text('Compared with the immediately preceding ${data.current.days} calendar day(s).'),
        if (data.partialDay)
          const Text('Today is partial; the previous period contains full calendar days.'),
        DashboardScopeLine(icon: Icons.schedule, text: 'Recorded as of ${data.asOf.toIso8601String()} UTC'),
      ]),
      const SizedBox(height: 20),
      Text('Recorded metrics', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 10),
      if (data.metrics.isEmpty)
        const PlatformEmpty('No recorded metrics were returned for this period.')
      else
        DashboardFactGrid(wideCards: true, cards: [
          for (final metric in data.metrics)
            DashboardFact(
              key: ValueKey('dash-hist-metric-${metric.key}'), label: metric.label,
              value: dashboardHistoryValue(metric.current, metric.currency),
              selected: selectedKey == metric.key, onTap: () => onSelect(metric.key),
              details: [
                Text('Previous: ${dashboardHistoryValue(metric.previous, metric.currency)}'),
                Text('Change: ${dashboardHistoryValue(metric.difference, metric.currency)}'),
                Text(metric.changePercent == null
                  ? 'Percentage unavailable (previous value zero)'
                  : '${metric.changePercent}% vs previous period'),
              ],
            ),
        ]),
      if (m != null) ...[
        const SizedBox(height: 20),
        DashboardHistoryTrend(key: ObjectKey(m), metric: m),
      ],
      if (data.unavailable.isNotEmpty) ...[
        const SizedBox(height: 16),
        PlatformPanel(title: 'History not available', children: [
          for (final code in data.unavailable) Text(code.replaceAll('_', ' ')),
        ]),
      ],
    ]);
  }
}

/// Paired buckets share a scale; all labels and table values remain exact.
/// Width of the chart is bounded by the viewport; only its plot may scroll.
class DashboardHistoryTrend extends StatelessWidget {
  const DashboardHistoryTrend({super.key, required this.metric});
  final HistoryMetric metric;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final a = metric.currentSeries;
    final b = metric.previousSeries;
    final values = [...a, ...b];
    final highest = values.reduce((x, y) => x.value.exact >= y.value.exact ? x : y).value;
    final max = highest.exact;
    double height(HistoryValue value) => max == BigInt.zero ? 0
        : ((value.exact * BigInt.from(10000)) ~/ max).toInt() * 0.018;
    Widget bar(HistoryBucket bucket, Color color, String period) => Expanded(
      child: Tooltip(
        message: '$period · ${bucket.period.label}: ${dashboardHistoryValue(bucket.value, metric.currency)}',
        child: Align(alignment: Alignment.bottomCenter, child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 1),
          height: height(bucket.value), decoration: BoxDecoration(color: color,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
        )),
      ),
    );
    Widget legend(Color color, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 10, height: 10, decoration: BoxDecoration(color: color,
        borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 6), Text(label),
    ]);
    final chart = PlatformPanel(key: const ValueKey('dash-hist-chart'), title: metric.label, children: [
      Text('Recorded source: ${metric.source}', style: theme.textTheme.bodySmall),
      Wrap(spacing: 16, runSpacing: 6, children: [
        legend(colors.primary, 'Current'), legend(colors.secondary, 'Previous'),
      ]),
      Text('Scale maximum: ${dashboardHistoryValue(highest, metric.currency)}',
        style: theme.textTheme.bodySmall),
      if (max == BigInt.zero)
        const Text('All returned bucket values are zero.')
      else
        LayoutBuilder(builder: (context, box) {
          final minWidth = a.length * 32.0;
          return SingleChildScrollView(scrollDirection: Axis.horizontal,
            child: SizedBox(width: box.maxWidth < minWidth ? minWidth : box.maxWidth,
              child: Semantics(label: 'Paired historical trend. Exact values available below.',
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Container(
                    decoration: BoxDecoration(border: Border(
                      bottom: BorderSide(color: colors.outlineVariant))),
                    child: SizedBox(height: 184, child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      for (var i = 0; i < a.length; i++)
                        Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            bar(a[i], colors.primary, 'Current'),
                            bar(b[i], colors.secondary, 'Previous'),
                          ]))),
                    ])),
                  ),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Text(historyDate(a.first.period.from), style: theme.textTheme.bodySmall),
                    if (a.length > 1) Text(historyDate(a.last.period.to), style: theme.textTheme.bodySmall),
                  ]),
                ]),
              ),
            ),
          );
        }),
      const Text('Buckets are aligned by position in each reporting period, not by matching dates.'),
    ]);
    final exact = PlatformPanel(title: 'Exact trend values', children: [
      PlatformLoadedPage(key: ObjectKey(metric), rows: [
        for (var i = 0; i < a.length; i++)
          Material(
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6),
              side: BorderSide(color: colors.outlineVariant)),
            child: Padding(padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Current · ${a[i].period.label}', style: theme.textTheme.bodySmall),
                Text(dashboardHistoryValue(a[i].value, metric.currency), style: theme.textTheme.titleMedium),
                const SizedBox(height: 5),
                Text('Previous · ${b[i].period.label}', style: theme.textTheme.bodySmall),
                Text(dashboardHistoryValue(b[i].value, metric.currency), style: theme.textTheme.titleSmall),
              ])),
          ),
      ]),
    ]);
    return LayoutBuilder(builder: (context, box) => box.maxWidth >= 1050
      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 3, child: chart), const SizedBox(width: 16),
          Expanded(flex: 2, child: exact),
        ])
      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          chart, const SizedBox(height: 16), exact,
        ]));
  }
}
