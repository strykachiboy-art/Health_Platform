import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import '../data/rad01_f1_source.dart';
import '../data/rad01_integration_contract.dart';
import 'rad01_acquisition_shell.dart';

/// A presentation flag only, subordinate to the existing staged RAD01 gates.
const rad01ReportingUiStaged = rad01AcquisitionUiStaged && rad01F3Staged &&
    bool.fromEnvironment('CSP_RADIOLOGY_REPORTING_UI_STAGED', defaultValue: false);

const _background = PremiumWorkspaceTokens.radCanvas;
const _surface = PremiumWorkspaceTokens.radPanel;
const _edge = PremiumWorkspaceTokens.radBorder;
const _accent = PremiumWorkspaceTokens.radMint;
const _amber = Color(0xffffd69e);

String _modality(String value) => value == 'xray' ? 'SC / X-ray' : value.toUpperCase();

/// The F2 state owns the report, controllers and all transport. This panel
/// renders the current exact report and passes existing actions back to F2.
class Rad01SpecialistReportPanel extends StatelessWidget {
  const Rad01SpecialistReportPanel({
    super.key, required this.report, required this.preview,
    required this.text, required this.reason, required this.writable,
    required this.onSave, required this.onReview, required this.onFreeze,
    required this.onDiscard, required this.onAmend,
  });
  final Rad01SpecialistReport report;
  final Rad01FreezePreview? preview;
  final TextEditingController text, reason;
  final bool writable;
  final VoidCallback? onSave, onReview, onFreeze, onDiscard, onAmend;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final p = preview;
    final frozen = r.state == 'frozen';
    final matchedPreview = p != null && identical(p.report, r);
    return Column(
      key: const ValueKey('rad01-ui02c-specialist'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Text('${_modality(r.operation.exam.modality)} · ${frozen ? "Frozen (unsigned)" : r.state == "private_draft" ? "Private draft" : "No draft"}',
          style: TextStyle(fontWeight: FontWeight.w600, color: workspaceTone(context, _accent))),
        Text('Draft revision ${r.draftRevision}${r.recordVersion == null ? "" : " · Record v${r.recordVersion}"}'),
        const SizedBox(height: 12),
        if (r.copyReleased) ...[
          Text('A staged patient copy is active. The ordering doctor must withdraw it before amendment.',
            style: TextStyle(color: workspaceTone(context, _amber))),
          if (r.text != null) Text(r.text!),
        ] else if (p != null) ...[
          // A preview is the exact saved server revision, not editable local text.
          if (matchedPreview) ...[
            Text('Review exact frozen preview (unsigned)',
              style: TextStyle(color: workspaceTone(context, _amber), fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(p.text, key: const ValueKey('rad01-ui02c-draft-preview')),
            const SizedBox(height: 8),
            FilledButton(onPressed: writable ? onFreeze : null,
              child: const Text('Freeze reviewed version once')),
          ] else const Text('Preview no longer matches this report. Discard and read current state.'),
          TextButton(onPressed: writable ? onDiscard : null,
            child: const Text('Discard draft preview')),
        ] else ...[
          if (frozen && r.text != null) ...[
            const Text('Current frozen version'),
            Text(r.text!, key: const ValueKey('rad01-ui02c-frozen-specialist')),
            const SizedBox(height: 12),
          ],
          TextField(key: const ValueKey('rad01-ui02c-draft-editor'),
            controller: text, enabled: writable, maxLength: 12000, minLines: 4, maxLines: 10,
            decoration: InputDecoration(labelText: frozen ? 'SYNTHETIC amendment text' : 'SYNTHETIC report text',
              alignLabelWithHint: true)),
          if (frozen) ...[
            TextField(controller: reason, enabled: writable, maxLength: 1000,
              decoration: const InputDecoration(labelText: 'Amendment reason')),
            OutlinedButton(onPressed: writable ? onAmend : null,
              child: const Text('Append amendment')),
          ] else ValueListenableBuilder<TextEditingValue>(
            valueListenable: text,
            builder: (context, value, _) {
              final saved = r.state == 'private_draft' && value.text == r.text;
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                FilledButton(onPressed: writable && !saved && value.text.isNotEmpty ? onSave : null,
                  child: const Text('Save private draft')),
                if (r.state == 'private_draft') ...[
                  if (!saved) Text('Save current edits before reviewing the exact draft.',
                    style: TextStyle(color: workspaceTone(context, _amber))),
                  OutlinedButton(onPressed: writable && saved ? onReview : null,
                    child: const Text('Review exact draft preview')),
                ],
              ]);
            }),
        ],
      ],
    );
  }
}

/// Staff result/history presentation. No source, route, write or image
/// authority lives in this component; actions are supplied by F3.
class Rad01ResultWorkspaceShell extends StatelessWidget {
  const Rad01ResultWorkspaceShell({
    super.key, required this.title, required this.available,
    required this.busy, required this.writesHeld, required this.notice,
    required this.result, required this.records, required this.previewActive,
    required this.actions, required this.confirmation, required this.scroll,
    required this.onRefresh, required this.onReview, required this.onSafety,
    required this.onPrevious, required this.onNext,
  });
  final String title;
  final bool available, busy, writesHeld, previewActive;
  final String? notice;
  final Rad01Result? result;
  final Rad01SelectionPage? records;
  final List<Widget> actions, confirmation;
  final ScrollController scroll;
  final VoidCallback? onRefresh, onPrevious, onNext;
  final ValueChanged<Rad01ExamRow>? onReview, onSafety;

  ThemeData _theme() => applyPremiumWorkspaceTheme(ThemeData(
    useMaterial3: true,
    colorScheme: const ColorScheme.dark(
      primary: _accent, onPrimary: PremiumWorkspaceTokens.radOnMint,
      secondary: PremiumWorkspaceTokens.radSecondaryInk, surface: _surface,
      onSurface: PremiumWorkspaceTokens.radInk, onSurfaceVariant: PremiumWorkspaceTokens.radMutedText,
      outline: PremiumWorkspaceTokens.radMuted, outlineVariant: _edge,
      primaryContainer: PremiumWorkspaceTokens.radSelection, onPrimaryContainer: PremiumWorkspaceTokens.radMintInk,
      error: Color(0xffffb4ab),
    ),
    scaffoldBackgroundColor: _background,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(), isDense: true,
    ),
  ));

  Widget _panel(BuildContext context, String title, List<Widget> children, {bool attention = false}) =>
    Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: workspaceTone(context, _surface),
        border: Border.all(color: attention ? workspaceTone(context, _amber) : workspaceTone(context, _edge)),
        borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16,
          color: attention ? workspaceTone(context, _amber) : null)),
        const SizedBox(height: 12), ...children,
      ]),
    );

  Widget _fact(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 12, color: workspaceTone(context, PremiumWorkspaceTokens.radMutedText))),
      const SizedBox(height: 3), Text(value, style: const TextStyle(fontWeight: FontWeight.w500)),
    ]),
  );

  Widget _header(BuildContext context) => _panel(context, 'Result workspace', [
    Text('SYNTHETIC ONLY', key: const ValueKey('rad01-ui02c-boundary'),
      style: TextStyle(fontWeight: FontWeight.w700, color: workspaceTone(context, _amber))),
    const Text('For testing only. No diagnostic signature, clinical release or delivery confirmation.'),
    if (busy) ...[
      const SizedBox(height: 12), const LinearProgressIndicator(),
      const SizedBox(height: 8), const Text('Checking current access and status…'),
    ],
    if (notice != null) ...[
      const SizedBox(height: 8), Semantics(liveRegion: true, child: Text(notice!)),
    ],
    if (writesHeld) Text('Writes held. Do not replay a request.', style: TextStyle(color: workspaceTone(context, _amber))),
  ]);

  Widget _exam(BuildContext context, Rad01Result r) => _panel(context, 'Verified examination', [
    Text(r.exam.label, key: const ValueKey('rad01-ui02c-exam'),
      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
    const SizedBox(height: 12),
    _fact(context, 'Modality / scope', '${_modality(r.exam.modality)} · ${r.capability}'),
    _fact(context, 'Exact reference', 'Clinic #${r.exam.clinicId} · Exam #${r.exam.examId}'),
    _fact(context, 'Patient / order', 'Patient #${r.exam.patientId} · Order #${r.exam.orderId}'),
    _fact(context, 'Encounter', r.exam.admissionId == null
      ? 'Outpatient · Consultation #${r.exam.consultationId}'
      : 'Inpatient · Admission #${r.exam.admissionId}'),
    _fact(context, 'Exam / order versions', 'Exam v${r.exam.examVersion} · Order v${r.exam.orderVersion}'),
    _fact(context, 'Exact frozen record', 'Report #${r.report} · Record v${r.version}'),
    _fact(context, 'Publication', '#${r.publication}'),
    if (!r.safety && r.finalized != null)
      _fact(context, 'Staged freeze time (UTC)', r.finalized!.toUtc().toIso8601String()),
  ]);

  Widget _report(BuildContext context, Rad01Result r) => _panel(context,
    r.safety ? 'Report withheld' : previewActive ? 'Patient copy preview' : 'Frozen synthetic report (unsigned)',
    [
      if (r.safety) const Text('Withdrawal controls only. Report content is hidden.')
      else if (r.text != null) Text(r.text!, key: const ValueKey('rad01-ui02c-report'),
        style: const TextStyle(fontSize: 16, height: 1.5)),
      const SizedBox(height: 12),
      if (!r.safety) const Text('Synthetic content · not a signed diagnostic report.'),
    ],
  );

  Widget _decisions(BuildContext context, Rad01Result r) => _panel(context, 'Version-specific decisions', [
    if (!r.safety) _fact(context, 'Classification', r.critical == null ? 'Awaiting classification' :
      r.critical! ? r.acknowledged ? 'Critical · acknowledged' : 'Critical' : 'Non-critical'),
    _fact(context, 'Staged chart decision', r.chart),
    _fact(context, 'Staged patient copy', r.copy),
    if (r.critical == true && !r.acknowledged && !r.safety)
      Text(r.escalated ? 'Escalation recorded. Delivery unconfirmed.' : 'No escalation recorded.',
        style: TextStyle(color: workspaceTone(context, _amber))),
    const SizedBox(height: 8),
    if (actions.isEmpty && confirmation.isEmpty) const Text('No action available for this version and role.'),
    if (confirmation.isNotEmpty) const Text('Complete or cancel the confirmation above.'),
    ...actions,
  ], attention: !r.safety && r.critical == true && !r.acknowledged);

  Widget _history(BuildContext context, Rad01SelectionPage page) => _panel(context, 'Imaging history', [
    if (page.items.isEmpty) const Text('No matching exams for this ordering doctor.'),
    for (final e in page.items) ...[
      Container(
        decoration: BoxDecoration(border: Border.all(color: workspaceTone(context, _edge)), borderRadius: BorderRadius.circular(8)),
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${e.label} · ${_modality(e.modality)}',
            style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('Exam #${e.examId} · ${e.status} · Order #${e.orderId}'),
          if (e.scheduledAtClinic != null) Text('${e.scheduledAtClinic} · ${e.clinicTimezone}'),
          Text(e.chartRecorded == true ? 'Staged chart decision recorded · v${e.recordVersion}' :
            'No current staged chart decision'),
          if ({'ct','xray'}.contains(e.modality)) Wrap(spacing: 10, runSpacing: 8, children: [
            FilledButton(onPressed: onReview == null ? null : () => onReview!(e),
              child: const Text('Review result')),
            TextButton(onPressed: onSafety == null ? null : () => onSafety!(e),
              child: const Text('Safety withdrawal')),
          ]),
        ]),
      ),
      const SizedBox(height: 8),
    ],
    Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      if (page.page > 1) TextButton(onPressed: onPrevious, child: const Text('Previous')),
      Text('Page ${page.page}'),
      if (page.hasNext) TextButton(onPressed: onNext, child: const Text('Next')),
    ]),
  ]);

  Widget _layout(BuildContext context, Rad01Result r, double width, bool allowSplit) {
    if (allowSplit && width >= 1120) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 3, child: _exam(context, r)), const SizedBox(width: 12),
        Expanded(flex: 5, child: _report(context, r)), const SizedBox(width: 12),
        Expanded(flex: 3, child: _decisions(context, r)),
      ]);
    }
    if (allowSplit && width >= 720) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 5, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _report(context, r), const SizedBox(height: 12), _exam(context, r),
        ])),
        const SizedBox(width: 12), Expanded(flex: 4, child: _decisions(context, r)),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _exam(context, r), const SizedBox(height: 12), _report(context, r), const SizedBox(height: 12), _decisions(context, r),
    ]);
  }

  @override
  Widget build(BuildContext context) => Theme(data: workspaceThemeFor(context, _theme()), child: Scaffold(
    key: const ValueKey('rad01-ui02c-result'),
    appBar: AppBar(title: Text(title), actions: [
      IconButton(tooltip: 'Refresh access and status', onPressed: onRefresh,
        icon: const Icon(Icons.refresh_rounded)),
    ]),
    body: SafeArea(child: !available ? const Center(child: Text('Imaging access unavailable.')) :
      LayoutBuilder(builder: (context, c) {
        final split = MediaQuery.textScalerOf(context).scale(14) <= 20;
        final r = result;
        final page = records;
        return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1720),
          child: ListView(controller: scroll, padding: const EdgeInsets.all(12), children: [
            _header(context), const SizedBox(height: 12),
            if (!busy) ...[
              if (confirmation.isNotEmpty) ...[
                _panel(context, 'Confirm this action', confirmation, attention: true),
                const SizedBox(height: 12),
              ],
              if (r != null) _layout(context, r, c.maxWidth - 24, split),
              if (page != null) _history(context, page),
              if (r == null && page == null && notice == null) const Text('No current record loaded.'),
            ],
          ]),
        ));
      })),
  ));
}
