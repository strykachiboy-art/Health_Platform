import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';

import '../data/patient_waiting_state.dart';
import '../data/consultation_sync.dart';

/// Shared communication surfaces use the active theme, without requiring
/// additional dependencies or global theme changes.
class CommunicationPanel extends StatelessWidget {
  const CommunicationPanel({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(communicationWorkspaceStaged ? 8 : 16),
          side: BorderSide(color: colors.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class CommunicationHeading extends StatelessWidget {
  const CommunicationHeading({super.key, required this.icon, required this.title, required this.subtitle});
  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(color: communicationWorkspaceStaged ? colors.surfaceContainerHighest : colors.primaryContainer, borderRadius: BorderRadius.circular(communicationWorkspaceStaged ? 8 : 12)),
          child: Padding(padding: const EdgeInsets.all(12), child: Icon(icon, color: colors.onPrimaryContainer)),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: communicationWorkspaceStaged ? theme.textTheme.titleMedium : theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(subtitle, style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
          ],
        )),
      ],
    );
  }
}

class PatientWaitingPanel extends StatelessWidget {
  const PatientWaitingPanel({super.key, required this.row, required this.onRefresh});
  final Map<String, dynamic> row;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final state = PatientWaitingState.fromWire(row);
    final theme = Theme.of(context);
    final appointment = row['appointment_id'];
    final start = row['scheduled_start'];
    final end = row['scheduled_end'];
    final icon = state == PatientWaitingState.admissionEligible
        ? Icons.verified_outlined
        : state == PatientWaitingState.closed || state == PatientWaitingState.unverified
            ? Icons.info_outline : Icons.schedule_outlined;
    String formatTime(int seconds) {
      final local = DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
      final material = MaterialLocalizations.of(context);
      return '${material.formatMediumDate(local)} · ${material.formatTimeOfDay(TimeOfDay.fromDateTime(local))} UTC';
    }
    return CommunicationPanel(child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const CommunicationHeading(icon: Icons.video_call_outlined, title: 'Virtual consultation', subtitle: 'Protected appointment-linked communication'),
        const SizedBox(height: 16),
        if (appointment is int && appointment > 0 && state != PatientWaitingState.unverified)
          Text('Appointment #$appointment', style: theme.textTheme.titleMedium),
        if (state != PatientWaitingState.unverified && start is int && end is int) ...[
          const SizedBox(height: 4),
          if (row['clinic_timezone'] is String) Text('Clinic reporting timezone: ${row['clinic_timezone']}'),
          Text('From ${formatTime(start)}'),
          Text('Until ${formatTime(end)}'),
          if (consultationServerInstant(row['server_now']) case final DateTime serverTime)
            Text('Server time at displayed snapshot: ${formatTime(serverTime.millisecondsSinceEpoch ~/ 1000)}'),
        ],
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(state.label, key: const ValueKey('patient-waiting-state'), style: theme.textTheme.titleMedium)),
        ]),
        const SizedBox(height: 8),
        Text(state.description),
        if (communicationWorkspaceStaged) ...[
          const Divider(height: 24),
          CommunicationContextField('Admission', state.canRequestAdmission ? 'Request permitted by server' : 'Not verified as eligible'),
          const CommunicationContextField('Media', 'Not connected'),
        ],
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(communicationWorkspaceStaged ? 8 : 12)),
          child: const Column(children: [
            Icon(Icons.videocam_off_outlined, size: 32),
            SizedBox(height: 8),
            Text('Camera and microphone not connected', textAlign: TextAlign.center),
            Text('No automatic recording', textAlign: TextAlign.center),
          ]),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(key: const ValueKey('patient-waiting-refresh'), onPressed: onRefresh, icon: const Icon(Icons.refresh), label: const Text('Refresh consultation')),
      ],
    ));
  }
}

class MediaConnectionPanel extends StatelessWidget {
  const MediaConnectionPanel({super.key, required this.video, required this.started, required this.stopped, required this.busy, required this.connected, required this.notice});
  final bool video, started, stopped, busy, connected;
  final String notice;

  @override
  Widget build(BuildContext context) {
    final confirmed = connected && !stopped && started;
    final title = stopped ? 'Media stopped' : confirmed ? 'Server-confirmed media' : started ? 'Connection unconfirmed' : 'Not connected';
    return CommunicationPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CommunicationHeading(icon: video ? Icons.videocam_outlined : Icons.call_outlined, title: title, subtitle: video ? 'Protected video session' : 'Protected audio session'),
      const SizedBox(height: 12),
      Text(notice, key: const ValueKey('chat-f-live-status')),
      if (busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
      const SizedBox(height: 12),
      const Text('Staged transport only. Remote TURN and physical device certification are pending.'),
    ]));
  }
}
