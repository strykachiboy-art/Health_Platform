import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import '../data/rad01_f1_source.dart';
import 'rad01_workstation_shell.dart';

/// Separate presentation-only flag; it cannot enable F1, F2 or F3 authority.
const rad01AcquisitionUiStaged = rad01WorkstationUiStaged && rad01F2Staged &&
    bool.fromEnvironment('CSP_RADIOLOGY_ACQUISITION_UI_STAGED', defaultValue: false);

/// Responsive acquisition chrome. All network reads, image ownership, typed
/// authority and operation callbacks remain in the parent F2 workspace.
class Rad01AcquisitionShell extends StatelessWidget {
  const Rad01AcquisitionShell({
    super.key, required this.operation, required this.busy,
    required this.writesHeld, required this.notice, required this.onRefresh,
    required this.operations, required this.reporting,
    required this.image, required this.study, required this.slice,
    required this.onOpen, required this.onPrevious, required this.onNext,
    required this.onClose,
  });

  final Rad01Operation? operation;
  final bool busy, writesHeld;
  final String? notice;
  final VoidCallback? onRefresh, onOpen, onPrevious, onNext, onClose;
  final List<Widget> operations, reporting;
  // Borrowed image; the existing F2 parent exclusively owns/disposes it.
  final ui.Image? image;
  final Rad01CtStudy? study;
  final int slice;

  static const _background = PremiumWorkspaceTokens.radCanvas;
  static const _surface = PremiumWorkspaceTokens.radPanel;
  static const _edge = PremiumWorkspaceTokens.radBorder;
  static const _accent = PremiumWorkspaceTokens.radMint;
  static const _amber = Color(0xffffd69e);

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

  Widget _panel(BuildContext context, String heading, List<Widget> children) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: workspaceTone(context, _surface), border: Border.all(color: workspaceTone(context, _edge)),
      borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 10),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(heading, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      const SizedBox(height: 12), ...children,
    ]),
  );

  Widget _header(BuildContext context) {
    final o = operation;
    return _panel(context, 'Acquisition workspace', [
      Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween, children: [
          if (o == null) const Text('No verified operational state')
          else Text('Clinic #${o.exam.clinicId} · Exam #${o.exam.examId} · ${o.exam.modality.toUpperCase()}'),
          OutlinedButton.icon(
            onPressed: busy ? null : onRefresh, icon: const Icon(Icons.refresh),
            label: const Text('Refresh operational state'),
          ),
        ]),
      const SizedBox(height: 8),
      Text('SYNTHETIC ONLY — NOT FOR DIAGNOSIS, CLINICAL SIGNATURE OR CHART RELEASE',
        key: const ValueKey('rad01-f2-boundary'),
        style: TextStyle(color: workspaceTone(context, _amber), fontWeight: FontWeight.w600)),
      if (busy) ...[const SizedBox(height: 8), const LinearProgressIndicator()],
      if (notice != null) ...[
        const SizedBox(height: 8), Text(notice!, key: const ValueKey('rad01-f2-notice')),
      ],
      if (writesHeld) const Text('Writes held. No automatic replay.'),
    ]);
  }

  Widget _fact(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 9),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 12, color: workspaceTone(context, PremiumWorkspaceTokens.radMutedText))),
      const SizedBox(height: 2), Text(value, style: const TextStyle(fontWeight: FontWeight.w500)),
    ]),
  );

  Widget _evidence(BuildContext context) {
    final o = operation;
    return _panel(context, 'Examination & acquisition', [
      if (o == null) const Text('Refresh the current authorized examination.'),
      if (o != null) ...[
        Text(o.exam.label, key: const ValueKey('rad01-ui02b-exam'),
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        _fact(context, 'Exact reference', 'Patient #${o.exam.patientId} · Order #${o.exam.orderId}'),
        _fact(context, 'Versions', 'Exam v${o.exam.examVersion} · Order v${o.exam.orderVersion}'),
        _fact(context, 'Station / scope', '${o.exam.stationCode ?? "Not assigned"} · ${o.exam.capability.name}'),
        if (o.exam.scheduledAtClinic != null)
          _fact(context, 'Clinic schedule', '${o.exam.scheduledAtClinic} · ${o.exam.clinicTimezone}'),
        const Divider(),
        _fact(context, 'Publication', '${o.publication ?? "Not current"} · ${o.localState}'),
        _fact(context, 'Recorded archive delivery', o.delivery),
        _fact(context, 'Synthetic device receipt', o.deviceCurrent
          ? 'current' : o.deviceRecorded ? 'recorded but not current' : 'not recorded'),
        _fact(context, 'Recorded study', '${o.studyState} · ${o.count} instances'),
        const Text('Recorded evidence is not live archive verification or modality acknowledgement.'),
        if (o.studyState == 'quarantined')
          Text('Quarantined — image retrieval and reporting unavailable.',
            style: TextStyle(color: workspaceTone(context, _amber))),
        const SizedBox(height: 12),
        if (operations.isEmpty) const Text('No permitted acquisition actions for this scope.'),
        ...operations,
      ],
    ]);
  }

  Widget _preview(BuildContext context, double height) {
    final o = operation;
    final ct = o?.exam.modality == 'ct';
    final sc = o?.exam.modality == 'xray';
    final supported = ct || sc;
    // Never display borrowed pixels for an unverified or mismatched operation.
    final validStudy = ct && study != null && identical(study!.operation, o) &&
        slice >= 0 && slice < study!.slices.length;
    final visibleImage = o != null && o.viewable && supported &&
        (validStudy || (sc && study == null)) ? image : null;
    return _panel(context, 'Image preview', [
      if (o != null && supported)
        Text(ct ? 'CT · ordered synthetic slices' : 'SC / X-ray · single synthetic image',
          style: TextStyle(color: workspaceTone(context, _accent), fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Container(
        key: const ValueKey('rad01-ui02b-viewport'),
        height: height,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: Colors.black, border: Border.all(color: workspaceTone(context, _edge)),
          borderRadius: BorderRadius.circular(8)),
        child: visibleImage != null
          ? RawImage(key: const ValueKey('rad01-ui02b-pixels'),
              image: visibleImage, fit: BoxFit.contain, filterQuality: FilterQuality.none)
          : Center(child: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(8), child: Column(
              mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.image_not_supported_outlined, color: PremiumWorkspaceTokens.radMutedText, size: 36),
                const SizedBox(height: 8),
                Text(busy ? 'Reading current staged state…' :
                  o == null ? 'No verified examination' :
                  !supported ? 'No supported preview for this modality' :
                  !o.viewable ? 'Preview held by current authority or study state' :
                  'Open the authorized non-diagnostic preview',
                  style: const TextStyle(color: PremiumWorkspaceTokens.radInk),
                  textAlign: TextAlign.center),
              ],
            )))),
      ),
      const SizedBox(height: 8),
      if (visibleImage != null) ...[
        Text('NON-DIAGNOSTIC SYNTHETIC PREVIEW · illustrative grayscale',
          style: TextStyle(color: workspaceTone(context, _amber))),
        Text('${visibleImage.width} × ${visibleImage.height} pixels · in memory only'),
      ],
      if (o != null && o.viewable && supported) ...[
        if (visibleImage == null && (!validStudy || !busy))
          OutlinedButton.icon(key: const ValueKey('rad01-ui02b-open'),
            onPressed: busy ? null : onOpen, icon: const Icon(Icons.image_outlined),
            label: const Text('Open non-diagnostic image preview')),
        if (validStudy) Wrap(spacing: 8, runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center, children: [
            OutlinedButton(key: const ValueKey('rad01-ui02b-previous'),
              onPressed: busy || slice == 0 ? null : onPrevious,
              child: const Text('Previous slice')),
            Text('${slice+1}/${study!.slices.length}',
              key: const ValueKey('rad01-ui02b-slice')),
            OutlinedButton(key: const ValueKey('rad01-ui02b-next'),
              onPressed: busy || slice+1 >= study!.slices.length ? null : onNext,
              child: const Text('Next slice')),
          ]),
        if (visibleImage != null)
          OutlinedButton(key: const ValueKey('rad01-ui02b-close'),
            onPressed: busy ? null : onClose, child: const Text('Close image preview')),
      ],
    ]);
  }

  Widget _reports(BuildContext context) => _panel(context, 'Report & result workflow', [
    if (operation == null) const Text('No verified examination.'),
    if (operation != null && reporting.isEmpty)
      const Text('No available reporting actions for this scope.'),
    if (operation != null) ...reporting,
    const SizedBox(height: 8),
    const Text('Existing staged reporting and result authority still applies. No diagnostic release.'),
  ]);

  Widget _scroll(Widget child) => SingleChildScrollView(child: child);

  @override
  Widget build(BuildContext context) => Theme(data: workspaceThemeFor(context, _theme()), child: Scaffold(
    key: const ValueKey('rad01-ui02b-workstation'),
    appBar: AppBar(title: const Text('Radiology · acquisition')),
    body: SafeArea(child: LayoutBuilder(builder: (context, c) {
      final split = c.maxWidth >= 800 && c.maxHeight >= 580 &&
          MediaQuery.textScalerOf(context).scale(14) <= 20;
      final wide = split && c.maxWidth >= 1180;
      final h = c.maxWidth < 500 ? 240.0 : (c.maxHeight * 0.42).clamp(260.0, 460.0).toDouble();
      if (!split) {
        return SingleChildScrollView(padding: const EdgeInsets.all(10), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context), const SizedBox(height: 10),
            if (operation?.viewable == true) ...[
              _preview(context, h), const SizedBox(height: 10), _evidence(context),
            ] else ...[
              _evidence(context), const SizedBox(height: 10), _preview(context, h),
            ],
            const SizedBox(height: 10), _reports(context),
          ],
        ));
      }
      return Padding(padding: const EdgeInsets.all(12), child: Column(children: [
        _header(context), const SizedBox(height: 10),
        Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(flex: 3, child: _scroll(_evidence(context))), const SizedBox(width: 10),
          if (wide) ...[
            Expanded(flex: 5, child: _scroll(_preview(context, h))), const SizedBox(width: 10),
            Expanded(flex: 3, child: _scroll(_reports(context))),
          ] else Expanded(flex: 5, child: _scroll(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _preview(context, h), const SizedBox(height: 10), _reports(context),
            ],
          ))),
        ])),
      ]));
    })),
  ));
}
