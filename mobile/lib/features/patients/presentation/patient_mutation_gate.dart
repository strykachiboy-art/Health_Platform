import 'package:flutter/material.dart';

import '../data/patient_remote_data_source.dart';
import '../data/patient_workspace_policy.dart';

/// Directly constructed forms and deep links must not expose mutation controls
/// before a scoped actor has been resolved. Reopening is required after a switch.
class PatientMutationGate extends StatefulWidget {
  const PatientMutationGate({
    super.key,
    required this.source,
    required this.builder,
    this.clinicId,
  });
  final PatientRemoteDataSource source;
  final WidgetBuilder builder;
  final int? clinicId;
  @override
  State<PatientMutationGate> createState() => _PatientMutationGateState();
}

class _PatientMutationGateState extends State<PatientMutationGate> {
  late Future<String?> _role;
  bool _invalidated = false;
  @override
  void initState() {
    super.initState();
    _role = widget.source.workspaceRole(clinicId: widget.clinicId);
    widget.source.sessionNavigationGuard?.addListener(_invalidate);
  }

  void _invalidate() {
    if (mounted) {
      setState(() => _invalidated = true);
    }
  }

  @override
  void didUpdateWidget(covariant PatientMutationGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.clinicId != widget.clinicId) {
      oldWidget.source.sessionNavigationGuard?.removeListener(_invalidate);
      widget.source.sessionNavigationGuard?.addListener(_invalidate);
      _invalidated = true;
    }
  }

  @override
  void dispose() {
    widget.source.sessionNavigationGuard?.removeListener(_invalidate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _role,
    builder: (context, snapshot) {
      if (!_invalidated &&
          snapshot.connectionState == ConnectionState.done &&
          !snapshot.hasError &&
          PatientWorkspacePolicy(snapshot.data).canEdit) {
        return widget.builder(context);
      }
      return Scaffold(
        appBar: AppBar(title: const Text('Patient access')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child:
                !_invalidated &&
                    snapshot.connectionState != ConnectionState.done
                ? const CircularProgressIndicator()
                : const Text(
                    'Patient editing is unavailable for this session. Reopen from your authorized workspace.',
                    textAlign: TextAlign.center,
                  ),
          ),
        ),
      );
    },
  );
}
