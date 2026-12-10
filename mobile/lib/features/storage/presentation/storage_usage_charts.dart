import 'package:flutter/material.dart';

import '../data/storage_observation.dart';

/// Charts use only verified historical observations. Missing measurements,
/// shared storage and a pilot quota are never converted into clinic-wide usage.
class StorageUsageCharts extends StatelessWidget {
  const StorageUsageCharts({super.key, required this.observations, required this.selected});

  final List<StorageObservation> observations;
  final StorageObservation selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final chronological = observations.reversed.toList(growable: false);
    final peak = chronological.fold<int>(0, (max, row) => row.knownBytes > max ? row.knownBytes : max);
    final measured = selected.categories.entries.where((entry) => entry.value.measuredBytes != null).toList()
      ..sort((a, b) => b.value.measuredBytes!.compareTo(a.value.measuredBytes!));
    final unmeasured = selected.categories.values.where((row) => row.measuredBytes == null).length;
    final quota = selected.quota;
    final allocated = quota.allocated;
    final accounted = quota.accounted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Recorded storage trend', style: theme.textTheme.titleMedium),
        const Text('Historical measured lower bounds, not live disk usage. Observation sequence; coverage may change.'),
        const SizedBox(height: 8),
        if (chronological.length < 2)
          const Text('More observations are needed to show a trend.'),
        if (chronological.isNotEmpty) ...[
          Text('Scale: 0 to ${storageBytes(peak)}'),
          Semantics(
            label: 'Historical measured storage trend: ${chronological.map((row) => '${row.observedAt.toIso8601String()} ${storageBytes(row.knownBytes)}').join('; ')}',
            child: SizedBox(
              height: 138,
              width: double.infinity,
              child: CustomPaint(
                key: const ValueKey('storage-trend-chart'),
                painter: _TrendPainter(
                  values: chronological.map((row) => row.knownBytes).toList(growable: false),
                  selectedIndex: chronological.indexWhere((row) => row.id == selected.id),
                  maximum: peak,
                  lineColor: colors.primary,
                  gridColor: colors.outlineVariant,
                  selectedColor: colors.tertiary,
                ),
              ),
            ),
          ),
          Row(children: [
            Expanded(child: Text(chronological.first.observedAt.toIso8601String().split('T').first, style: theme.textTheme.bodySmall)),
            Expanded(child: Text(chronological.last.observedAt.toIso8601String().split('T').first, textAlign: TextAlign.end, style: theme.textTheme.bodySmall)),
          ]),
          Text('Selected observation: ${storageBytes(selected.knownBytes)}'),
        ],
        const SizedBox(height: 20),
        Text('Measured category share', style: theme.textTheme.titleMedium),
        const Text('Percentages use only the selected observation’s known measured bytes. Unmeasured and shared storage are excluded.'),
        const SizedBox(height: 8),
        if (selected.knownBytes == 0)
          const Text('No positive measured bytes in this observation. Total clinic usage remains unknown.')
        else
          for (final item in measured)
            if (item.value.measuredBytes! > 0)
              _UsageBar(
                key: ValueKey('storage-share-${item.key}'),
                label: storageCategories[item.key]!,
                value: item.value.measuredBytes! / selected.knownBytes,
                detail: storageBytes(item.value.measuredBytes),
                color: colors.primary,
              ),
        Text('$unmeasured categories without a clinic measurement (not counted as zero).'),
        const SizedBox(height: 20),
        Text('Recorded private-media capacity', style: theme.textTheme.titleMedium),
        const Text('Pilot quota only. This is not the clinic-wide storage capacity.'),
        if (quota.status == 'counter_consistent' && allocated != null && allocated > 0 && accounted != null)
          _UsageBar(
            key: const ValueKey('storage-pilot-capacity-chart'),
            label: 'Recorded allocation consumed',
            value: (accounted / allocated).clamp(0.0, 1.0).toDouble(),
            detail: '${storageBytes(accounted)} / ${storageBytes(allocated)}',
            color: (quota.warning ?? 0) >= 90 ? colors.error : colors.tertiary,
            percent: accounted / allocated * 100,
          )
        else if (quota.status == 'counter_mismatch')
          const Text('Capacity chart unavailable: quota counter mismatch.')
        else if (quota.status == 'not_allocated')
          const Text('Capacity chart unavailable: no pilot allocation recorded.')
        else
          const Text('Capacity chart unavailable: zero or unknown allocation.'),
        if (quota.status == 'counter_consistent' && quota.overage != null)
          Text('Recorded overage: ${storageBytes(quota.overage)}'),
      ],
    );
  }
}

class _UsageBar extends StatelessWidget {
  const _UsageBar({super.key, required this.label, required this.value, required this.detail, required this.color, this.percent});
  final String label, detail;
  final double value;
  final double? percent;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        Text('$detail · ${(percent ?? value * 100).toStringAsFixed(1)}%'),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: value, color: color, semanticsLabel: label),
      ],
    ),
  );
}

class _TrendPainter extends CustomPainter {
  const _TrendPainter({required this.values, required this.selectedIndex, required this.maximum, required this.lineColor, required this.gridColor, required this.selectedColor});
  final List<int> values;
  final int selectedIndex, maximum;
  final Color lineColor, gridColor, selectedColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 16 || size.height <= 16) {
      return;
    }
    const inset = 8.0;
    final width = size.width - 2 * inset;
    final height = size.height - 2 * inset;
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = inset + height * i / 4;
      canvas.drawLine(Offset(inset, y), Offset(inset + width, y), grid);
    }
    final points = <Offset>[
      for (var i = 0; i < values.length; i++)
        Offset(inset + width * (values.length == 1 ? 0.5 : i / (values.length - 1)),
          inset + height * (maximum == 0 ? 1.0 : 1 - values[i] / maximum)),
    ];
    final line = Paint()
      ..color = lineColor
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i < points.length; i++) {
      canvas.drawLine(points[i - 1], points[i], line);
    }
    for (var i = 0; i < points.length; i++) {
      final selected = i == selectedIndex;
      canvas.drawCircle(points[i], selected ? 4.5 : 3, Paint()..color = (selected ? selectedColor : lineColor));
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.maximum != maximum || oldDelegate.lineColor != lineColor ||
      oldDelegate.gridColor != gridColor || oldDelegate.selectedColor != selectedColor;
}
