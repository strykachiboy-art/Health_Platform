import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_consultation.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation only: the premium theme must also be staged. No authority
/// follows from this flag and no transport is owned by this layout.
const consultationWorkspaceUiStaged =
    premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_CONSULTATION_WORKSPACE_UI_STAGED');

String consultationStatusLabel(PatientConsultationStatus status) => switch (status) {
  PatientConsultationStatus.inProgress => 'In progress',
  PatientConsultationStatus.completed => 'Completed',
  PatientConsultationStatus.cancelled => 'Cancelled',
};

String _consultationTypeLabel(PatientConsultationType type) => switch (type) {
  PatientConsultationType.general => 'General',
  PatientConsultationType.followUp => 'Follow-up',
  PatientConsultationType.specialist => 'Specialist',
  PatientConsultationType.emergency => 'Emergency',
};

Widget consultationScaffold(Scaffold scaffold) => consultationWorkspaceUiStaged
    ? workspaceThemeBoundary(applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true)), scaffold)
    : scaffold;

class ConsultationWorkspacePanel extends StatelessWidget {
  const ConsultationWorkspacePanel({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: workspaceTone(context, PremiumWorkspacePalette.panel),
    shape: RoundedRectangleBorder(
      borderRadius: const BorderRadius.all(Radius.circular(10)),
      side: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class ConsultationWorkspaceHeading extends StatelessWidget {
  const ConsultationWorkspaceHeading(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleLarge),
      if (subtitle != null) ...[
        const SizedBox(height: 4),
        Text(subtitle!, style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
      ],
    ],
  );
}

/// Two columns only when both editors fit their complete controls.
class ConsultationFieldGrid extends StatelessWidget {
  const ConsultationFieldGrid({super.key, required this.fields});
  final List<Widget> fields;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = box.maxWidth >= 560 ? 2 : 1;
      final width = (box.maxWidth - (columns - 1) * 16) / columns;
      return Wrap(
        spacing: 16, runSpacing: 10,
        children: [
          for (final field in fields)
            SizedBox(width: width, child: field),
        ],
      );
    },
  );
}

class ConsultationWorkspaceFrame extends StatelessWidget {
  const ConsultationWorkspaceFrame({
    super.key,
    required this.record,
    required this.content,
    required this.navigation,
    this.workflows = const [],
    required this.mode,
  });
  final PatientConsultation record;
  final Widget content;
  final List<Widget> navigation;
  final List<Widget> workflows;
  final String mode;

  Widget _fact(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(
          color: workspaceTone(context, PremiumWorkspacePalette.muted), fontSize: 12)),
        const SizedBox(height: 4),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    ),
  );

  Widget _heading(BuildContext context, String status) => Wrap(
    spacing: 12, runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text('Consultation', style: Theme.of(context).textTheme.headlineMedium),
      Chip(label: Text(status),
        backgroundColor: workspaceTone(context, PremiumWorkspacePalette.elevated),
        side: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border))),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final status = consultationStatusLabel(record.status);
    final banner = ConsultationWorkspacePanel(children: [
      Wrap(
        spacing: 14, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          CircleAvatar(
            backgroundColor: workspaceTone(context, PremiumWorkspacePalette.selectedAvatar),
            foregroundColor: workspaceTone(context, PremiumWorkspacePalette.mintInk),
            child: const Icon(Icons.person_outline),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Patient #${record.patientId}', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('Consultation patient ID',
              style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
          ]),
          Text('Clinician #${record.staffId}'),
          Text(_consultationTypeLabel(record.consultationType)),
          if (record.appointmentId != null) Text('Appointment #${record.appointmentId}'),
        ],
      ),
    ]);
    final nav = ConsultationWorkspacePanel(children: [
      Text('This encounter', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 12),
      Material(
        color: workspaceTone(context, PremiumWorkspacePalette.selection),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          child: Row(children: [
            Icon(Icons.description_outlined, size: 19,
              color: workspaceTone(context, PremiumWorkspacePalette.mintInk)),
            const SizedBox(width: 10),
            Expanded(child: Text(mode, style: TextStyle(
              color: workspaceTone(context, PremiumWorkspacePalette.mintInk)))),
          ]),
        ),
      ),
      if (navigation.isNotEmpty) const SizedBox(height: 8),
      for (final item in navigation) ...[
        Align(alignment: Alignment.centerLeft, child: item),
        const SizedBox(height: 4),
      ],
    ]);
    final contextPanel = ConsultationWorkspacePanel(children: [
      Text('Encounter', style: Theme.of(context).textTheme.titleMedium),
      _fact(context, 'Consultation', '#${record.id}'),
      _fact(context, 'Patient ID', '${record.patientId}'),
      _fact(context, 'Clinician ID', '${record.staffId}'),
      _fact(context, 'Appointment', record.appointmentId?.toString() ?? 'Not linked'),
      _fact(context, 'Status', status),
      _fact(context, 'Record', '${record.recordStatus.name} v${record.recordVersion}'),
      if (workflows.isNotEmpty) ...[
        const SizedBox(height: 12),
        const Divider(),
        const SizedBox(height: 8),
        Text('Linked workflows', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        ...workflows,
      ],
    ]);

    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1200;
      final medium = constraints.maxWidth >= 840;
      return SingleChildScrollView(
        padding: EdgeInsets.all(medium ? 24 : 12),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1800),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Expanded(child: _heading(context, status)),
                    const SizedBox(width: 16),
                    SizedBox(width: 402, child: Material(
                      color: workspaceTone(context, PremiumWorkspacePalette.panel),
                      shape: RoundedRectangleBorder(
                        side: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.border)),
                        borderRadius: const BorderRadius.all(Radius.circular(8)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: _fact(context, 'Consultation', '#${record.id}')),
                          Expanded(child: _fact(context, 'Appointment',
                            record.appointmentId?.toString() ?? 'Not linked')),
                          Expanded(child: _fact(context, 'Clinician', '#${record.staffId}')),
                        ]),
                      ),
                    )),
                  ])
                else _heading(context, status),
                const SizedBox(height: 16),
                banner,
                const SizedBox(height: 16),
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 224, child: nav),
                    const SizedBox(width: 16),
                    Expanded(child: content),
                    const SizedBox(width: 16),
                    SizedBox(width: 274, child: contextPanel),
                  ])
                else ...[
                  nav,
                  const SizedBox(height: 12),
                  if (medium)
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: content),
                      const SizedBox(width: 12),
                      SizedBox(width: 240, child: contextPanel),
                    ])
                  else ...[
                    content,
                    const SizedBox(height: 12),
                    contextPanel,
                  ],
                ],
              ],
            ),
          ),
        ),
      );
    });
  }
}
