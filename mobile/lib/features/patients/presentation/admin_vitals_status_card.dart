import 'package:flutter/material.dart';
import '../data/patient_vitals_remote_data_source.dart';

class AdminVitalsStatusCard extends StatefulWidget {
  const AdminVitalsStatusCard({super.key, required this.source, required this.patientId});
  final PatientVitalsRemoteDataSource source;
  final int patientId;
  @override
  State<AdminVitalsStatusCard> createState() => _AdminVitalsStatusCardState();
}
class _AdminVitalsStatusCardState extends State<AdminVitalsStatusCard> {
  Future<({int count, DateTime? latest})>? _read;
  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_clear);
    if (widget.source.sessionNavigationGuard.canAccessProtectedRoutes) {
      _read = widget.source.fetchRecordingStatus(patientId: widget.patientId);
    }
  }
  @override
  void didUpdateWidget(covariant AdminVitalsStatusCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.patientId != widget.patientId || !identical(oldWidget.source, widget.source)) {
      oldWidget.source.sessionNavigationGuard.removeListener(_clear);
      widget.source.sessionNavigationGuard.addListener(_clear);
      _read = null;
    }
  }
  void _clear() {
    if (mounted) { setState(() => _read = null); }
  }
  @override
  void dispose() {
    widget.source.sessionNavigationGuard.removeListener(_clear);
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => Card(child: Padding(
    padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Vitals recording status', style: Theme.of(context).textTheme.titleMedium),
      const Text('Administrative oversight only. Clinical readings are restricted.'),
      FutureBuilder<({int count, DateTime? latest})>(future: _read,
        builder: (context, snapshot) {
          if (_read == null || !widget.source.sessionNavigationGuard.canAccessProtectedRoutes) {
            return const Text('Recording status unavailable.');
          }
          if (snapshot.connectionState != ConnectionState.done) { return const LinearProgressIndicator(); }
          final status = snapshot.data;
          if (status == null) { return const Text('Recording status could not be verified.'); }
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Recorded entries: ${status.count}'),
            Text(status.latest == null ? 'No recording time returned' : 'Latest recorded (UTC): ${status.latest!.toIso8601String()}'),
          ]);
        }),
      OutlinedButton(onPressed: widget.source.sessionNavigationGuard.canAccessProtectedRoutes ? () {
        setState(() => _read = widget.source.fetchRecordingStatus(patientId: widget.patientId));
      } : null, child: const Text('Refresh recording status')),
    ]),
  ));
}
