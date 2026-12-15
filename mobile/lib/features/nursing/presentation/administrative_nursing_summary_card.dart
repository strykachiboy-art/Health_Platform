import 'package:flutter/material.dart';
import '../data/models/administrative_nursing_summary.dart';

class AdministrativeNursingSummaryCard extends StatelessWidget {
  const AdministrativeNursingSummaryCard({super.key, required this.summary});
  final AdministrativeNursingSummary summary;
  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Administrative nursing overview', style: Theme.of(context).textTheme.titleMedium),
      const Text('Status counts only. Clinical nursing records are restricted.'),
      const SizedBox(height: 8),
      for (final group in summary.groups.entries) ...[
        Text(group.key.replaceAll('_by_status', '').replaceAll('_', ' '),
          style: Theme.of(context).textTheme.titleSmall),
        Wrap(spacing: 12, runSpacing: 4, children: [
          for (final entry in group.value.entries) Chip(label: Text('${entry.key.replaceAll('_', ' ')}: ${entry.value}')),
        ]),
      ],
      Text('Overdue open tasks: ${summary.overdue}'),
    ]),
  ));
}
