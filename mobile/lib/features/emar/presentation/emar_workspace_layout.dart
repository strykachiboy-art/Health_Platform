import 'dart:async';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/features/emar/data/models/medication_administration.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation only. The parent retains the authenticated reader, selection
/// generation, and fresh-action callbacks. This layout never performs I/O.
const bedsideMedicationUiStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_BEDSIDE_MEDICATION_UI_STAGED');

String emarStatusLabel(EmarAdministrationStatus value) =>
    switch (value) {
      EmarAdministrationStatus.scheduled => 'Scheduled',
      EmarAdministrationStatus.due => 'Due',
      EmarAdministrationStatus.administered => 'Administered',
      EmarAdministrationStatus.held => 'Held',
      EmarAdministrationStatus.refused => 'Refused',
      EmarAdministrationStatus.missed => 'Missed',
      EmarAdministrationStatus.cancelled => 'Cancelled',
    };

class EmarWorkspaceLayout extends StatefulWidget {
  const EmarWorkspaceLayout({
    super.key,
    required this.patientId,
    required this.admissionId,
    required this.filters,
    required this.page,
    required this.detail,
    required this.loading,
    required this.detailLoading,
    required this.error,
    required this.detailError,
    required this.onSelect,
    required this.onRetry,
    required this.onRefresh,
    required this.onPrevious,
    required this.onNext,
    required this.onVerify,
    required this.onTerminal,
    required this.readOnly,
  });

  final int patientId, admissionId;
  final List<Widget> filters;
  final EmarAdministrationPage? page;
  final EmarAdministration? detail;
  final bool loading, detailLoading, readOnly;
  final String? error, detailError;
  final ValueChanged<EmarAdministration>? onSelect;
  final VoidCallback onRetry;
  final Future<void> Function() onRefresh;
  final VoidCallback? onPrevious, onNext, onVerify, onTerminal;

  @override
  State<EmarWorkspaceLayout> createState() => _EmarWorkspaceLayoutState();
}

class _EmarWorkspaceLayoutState extends State<EmarWorkspaceLayout> {
  final _detailKey = GlobalKey();
  final _detailScroll = ScrollController();

  @override
  void dispose() {
    _detailScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant EmarWorkspaceLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((widget.detail != null && oldWidget.detail != widget.detail) ||
        (widget.detailError != null && oldWidget.detailError != widget.detailError)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || (widget.detail == null && widget.detailError == null)) {
          return;
        }
        if (_detailScroll.hasClients) {
          _detailScroll.jumpTo(0);
          return;
        }
        final target = _detailKey.currentContext;
        if (target != null) {
          unawaited(Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 150)));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: workspaceThemeFor(context, applyPremiumWorkspaceTheme(ThemeData.dark(useMaterial3: true))),
    child: ColoredBox(
      color: workspaceTone(context, PremiumWorkspacePalette.canvas),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 1100 && constraints.maxHeight >= 520;
          final list = _worklist(wide);
          final detail = KeyedSubtree(key: _detailKey, child: _details());
          final header = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Bedside medication',
                style: Theme.of(context).textTheme.headlineSmall,
                key: const ValueKey('ui10-bedside-workspace')),
              const SizedBox(height: 4),
              Text('Medication administration record · Server status',
                style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
              const SizedBox(height: 16),
              _panel(
                child: Row(
                  children: [
                    Icon(Icons.medication_outlined,
                      color: workspaceTone(context, PremiumWorkspacePalette.mint)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Patient #${widget.patientId} · Admission #${widget.admissionId}',
                        key: const ValueKey('p23f-s02-context'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
            ],
          );
          if (wide) {
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                key: const ValueKey('p23f-s02-workspace'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Expanded(
                    child: Row(
                      key: const ValueKey('ui10-desktop-workspace'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 64,
                          child: RefreshIndicator(
                            onRefresh: widget.onRefresh,
                            child: SingleChildScrollView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              child: list,
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          flex: 36,
                          child: SingleChildScrollView(
                            controller: _detailScroll,
                            child: detail,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: widget.onRefresh,
            child: SingleChildScrollView(
              key: const ValueKey('p23f-s02-workspace'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  list,
                  const SizedBox(height: 12),
                  detail,
                ],
              ),
            ),
          );
        },
      ),
    ),
  );

  Widget _worklist(bool wide) {
    final page = widget.page;
    return _panel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Medication worklist',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(page == null ? 'Server records' :
                  '${page.items.length} shown · ${page.total} server records',
                  style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk))),
                const SizedBox(height: 12),
                Wrap(spacing: 6, runSpacing: 6, children: widget.filters),
              ],
            ),
          ),
          if (widget.loading)
            const LinearProgressIndicator(key: ValueKey('p23f-s02-loading')),
          if (widget.error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.error!, key: const ValueKey('p23f-s02-error')),
                TextButton(key: const ValueKey('p23f-s02-retry'),
                  onPressed: widget.onRetry, child: const Text('Retry server read')),
              ]),
            ),
          if (!widget.loading && page != null) ...[
            if (page.items.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('No administrations returned for this server filter.',
                  key: ValueKey('p23f-s02-empty')),
              )
            else ...[
              if (wide) _tableHeader(),
              for (final row in page.items) _row(row, wide),
            ],
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(child: Text('Page ${page.page} · ${page.total} server records',
                    key: const ValueKey('p23f-s02-page-label'))),
                  IconButton(key: const ValueKey('p23f-s02-prev'),
                    tooltip: 'Previous page', onPressed: widget.onPrevious,
                    icon: const Icon(Icons.chevron_left)),
                  IconButton(key: const ValueKey('p23f-s02-next'),
                    tooltip: 'Next page', onPressed: widget.onNext,
                    icon: const Icon(Icons.chevron_right)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tableHeader() => Container(
    color: workspaceTone(context, PremiumWorkspacePalette.header),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    child: Row(
      children: [
        Expanded(flex: 19, child: Text('Time (UTC)', style: _label)),
        Expanded(flex: 29, child: Text('Prescription item', style: _label)),
        Expanded(flex: 19, child: Text('Dose', style: _label)),
        Expanded(flex: 13, child: Text('Route', style: _label)),
        Expanded(flex: 20, child: Text('Status', style: _label)),
      ],
    ),
  );

  Widget _row(EmarAdministration row, bool wide) {
    final selected = widget.detail?.id == row.id;
    final title = Text('Prescription item #${row.prescriptionItemId}',
      style: const TextStyle(fontWeight: FontWeight.w600));
    final status = _status(row.status);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? workspaceTone(context, PremiumWorkspacePalette.selection) : workspaceTone(context, PremiumWorkspacePalette.panel),
        child: InkWell(
          key: ValueKey('p23f-s02-row-${row.id}'),
          onTap: widget.onSelect == null ? null : () => widget.onSelect?.call(row),
          child: Container(
            decoration: BoxDecoration(border: Border(bottom: BorderSide(
              color: workspaceTone(context, PremiumWorkspacePalette.divider)))),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(flex: 19, child: Text(_date(row.scheduledAt),
                        style: _label)),
                      Expanded(flex: 29, child: title),
                      Expanded(flex: 19, child: Text(_dose(row))),
                      Expanded(flex: 13, child: Text(row.routeCode ?? 'Unavailable')),
                      Expanded(flex: 20, child: Align(alignment: Alignment.centerLeft,
                        child: status)),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      title,
                      const SizedBox(height: 8),
                      Wrap(spacing: 10, runSpacing: 6, children: [
                        status,
                        Text('Dose: ${_dose(row)}'),
                        Text('Route: ${row.routeCode ?? 'Unavailable'}'),
                      ]),
                      const SizedBox(height: 6),
                      Text('Scheduled (UTC): ${_date(row.scheduledAt)}', style: _label),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _details() {
    final detail = widget.detail;
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Administration details',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          if (widget.detailLoading)
            const LinearProgressIndicator(key: ValueKey('p23f-s02-detail-loading'))
          else if (widget.detailError != null)
            Text(widget.detailError!, key: const ValueKey('p23f-s02-detail-error'))
          else if (detail == null)
            Text('Select an administration to review the exact server record.',
              key: const ValueKey('ui10-no-selection'), style: _label)
          else ...[
            Text('Server detail: administration #${detail.id}',
              key: const ValueKey('p23f-s02-detail'),
              style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerLeft, child: _status(detail.status)),
            const SizedBox(height: 8),
            LayoutBuilder(builder: (context, constraints) {
              final width = constraints.maxWidth;
              final cell = width >= 290 ? (width - 12) / 2 : width;
              return Wrap(
                spacing: 12,
                runSpacing: 2,
                children: [
                  for (final field in <(String, String)>[
                    ('Prescription item', '#${detail.prescriptionItemId}'),
                    ('Dose', _dose(detail)),
                    ('Route', detail.routeCode ?? 'Unavailable'),
                    ('Scheduled (UTC)', _date(detail.scheduledAt)),
                    ('Record status', switch (detail.recordStatus) {
                      EmarRecordStatus.draft => 'Draft',
                      EmarRecordStatus.finalised => 'Finalised',
                      EmarRecordStatus.amended => 'Amended',
                    }),
                    ('Barcode verification', switch (detail.verificationResult) {
                      EmarBarcodeResult.barcodeVerified => 'Barcode verified',
                      EmarBarcodeResult.notBarcodeVerified => 'Barcode not verified',
                      null => 'Not recorded',
                    }),
                    ('Record version', 'v${detail.recordVersion}'),
                    ('Source order version', detail.sourceOrderVersion == null
                      ? 'Not recorded' : 'v${detail.sourceOrderVersion}'),
                    ('Administered (UTC)', _date(detail.administeredAt)),
                  ])
                    SizedBox(width: cell, child: _field(field.$1, field.$2)),
                ],
              );
            }),
            if (detail.terminalAt != null) ...[
              Text('Outcome recorded: ${_date(detail.terminalAt)} UTC',
                key: const ValueKey('p23f-s05-history-time')),
              Text('Clinical reason: ${detail.terminalReason ?? 'Unavailable'}',
                key: const ValueKey('p23f-s05-history-reason')),
            ],
            if (widget.onVerify != null || widget.onTerminal != null) ...[
              const SizedBox(height: 14),
              if (widget.onVerify != null)
                FilledButton.icon(
                  key: const ValueKey('p23f-s03c-verify-entry'),
                  onPressed: widget.onVerify,
                  icon: const Icon(Icons.qr_code_scanner, size: 18),
                  label: const Text('Review barcode verification'),
                ),
              if (widget.onTerminal != null)
                OutlinedButton.icon(
                  key: const ValueKey('p23f-s05-terminal-entry'),
                  onPressed: widget.onTerminal,
                  icon: const Icon(Icons.assignment_outlined, size: 18),
                  label: const Text('Document hold/refusal/missed dose'),
                ),
            ] else if (widget.readOnly)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('Barcode verification and administration actions are not available in this read-only workspace.'),
              ),
          ],
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.verified_user_outlined, size: 18,
                color: workspaceTone(context, PremiumWorkspacePalette.mint)),
              const SizedBox(width: 8),
              Expanded(child: Text(
                'Barcode verification does not mean medication was administered. Due and missed statuses come from the server, not the device clock.',
                style: _label)),
            ],
          ),
        ],
      ),
    );
  }

  TextStyle get _label => TextStyle(fontSize: 12, color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk));

  Widget _panel({required Widget child, EdgeInsets padding = const EdgeInsets.all(16)}) =>
      Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: workspaceTone(context, PremiumWorkspacePalette.panel),
          borderRadius: BorderRadius.circular(PremiumWorkspacePalette.cardRadius),
          border: Border.all(color: workspaceTone(context, PremiumWorkspacePalette.border)),
        ),
        padding: padding,
        child: child,
      );

  Widget _field(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: _label),
      const SizedBox(height: 3),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w500)),
      const SizedBox(height: 5),
      const Divider(height: 1),
    ]),
  );

  Widget _status(EmarAdministrationStatus value) {
    final color = switch (value) {
      EmarAdministrationStatus.administered => workspaceTone(context, PremiumWorkspacePalette.mint),
      EmarAdministrationStatus.due => workspaceTone(context, const Color(0xFFE4C28A)),
      EmarAdministrationStatus.held => workspaceTone(context, const Color(0xFFDDBB8B)),
      EmarAdministrationStatus.refused ||
      EmarAdministrationStatus.missed => workspaceTone(context, const Color(0xFFE4AAAA)),
      _ => workspaceTone(context, PremiumWorkspacePalette.secondaryInk),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Text(emarStatusLabel(value),
        style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w500)),
    );
  }

  static String _date(DateTime? time) {
    if (time == null) return 'Not recorded';
    final utc = time.toUtc();
    // Retain full date and time, not only the clock time in the prototype.
    return utc.toIso8601String().replaceFirst('T', ' ')
        .replaceFirst(RegExp(r'\.000Z$'), 'Z').replaceFirst('Z', '');
  }

  static String _dose(EmarAdministration row) =>
      row.doseValue == null || row.doseUnit == null
          ? 'Unavailable; check order'
          : '${row.doseValue} ${row.doseUnit}';
}
