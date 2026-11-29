import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/hie/data/hie_remote_data_source.dart';
import 'package:clinic_system_pro/features/hie/presentation/hie_workspace_screen.dart';

/// Compatibility entry point for the superseded external FHIR workspace.
/// The staged workspace is the only implementation: partner queries and
/// activation remain held. An unscoped legacy patient ID is never trusted or
/// automatically forwarded; chart-scoped preview uses FhirExportPanel instead.
class HieFhirWorkspaceScreen extends StatelessWidget {
  const HieFhirWorkspaceScreen({
    super.key,
    required this.dataSource,
    this.initialPatientId,
  });

  final HieRemoteDataSource dataSource;
  final int? initialPatientId;

  @override
  Widget build(BuildContext context) => HieWorkspaceScreen(source: dataSource);
}
