// P23G.S02 — admission-scoped medication reconciliation review (GET only).
// Displays backend decisions and states. It does not make clinical decisions,
// persist patient data, or assert that reported home medicines were verified.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'medication_reconciliation_workspace_layout.dart';
import 'package:clinic_system_pro/features/problems/data/problem_source.dart';
import 'package:clinic_system_pro/features/problems/presentation/problem_context_card.dart';

import 'package:clinic_system_pro/features/medication_reconciliation/data/medication_reconciliation_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/medication_reconciliation/data/models/medication_reconciliation.dart';

enum MedicationReconciliationReviewFilter {
  all,
  admission,
  transfer,
  discharge,
}

extension on MedicationReconciliationReviewFilter {
  MedicationReconciliationEvent? get serverEvent => switch (this) {
    MedicationReconciliationReviewFilter.all => null,
    MedicationReconciliationReviewFilter.admission =>
      MedicationReconciliationEvent.admission,
    MedicationReconciliationReviewFilter.transfer =>
      MedicationReconciliationEvent.transfer,
    MedicationReconciliationReviewFilter.discharge =>
      MedicationReconciliationEvent.discharge,
  };

  String get label => switch (this) {
    MedicationReconciliationReviewFilter.all => 'All reconciliation events',
    MedicationReconciliationReviewFilter.admission => 'Admission review',
    MedicationReconciliationReviewFilter.transfer => 'Transfer review',
    MedicationReconciliationReviewFilter.discharge => 'Discharge review',
  };
}

/// Must be opened with patient and admission IDs selected in an authenticated
/// parent. Do not put bearer tokens or clinical documents in navigation URLs.
class MedicationReconciliationReviewScreen extends StatefulWidget {
  const MedicationReconciliationReviewScreen({
    super.key,
    required this.dataSource,
    required this.patientId,
    required this.admissionId,
    this.onEditDraftRequested,
    this.problemSource,
    this.onFinalizationRequested,
  }) : assert(patientId > 0),
       assert(admissionId > 0);

  final MedicationReconciliationReadRemoteDataSource dataSource;
  final int patientId;
  final int admissionId;
  final ProblemSource? problemSource;
  final void Function(MedicationReconciliationRecord)? onEditDraftRequested;
  final void Function(MedicationReconciliationRecord)? onFinalizationRequested;

  @override
  State<MedicationReconciliationReviewScreen> createState() =>
      _MedicationReconciliationReviewScreenState();
}

class _MedicationReconciliationReviewScreenState
    extends State<MedicationReconciliationReviewScreen> {
  static const int _perPage = 20;
  final _stagedDetailAnchor = GlobalKey();

  MedicationReconciliationReviewFilter _filter =
      MedicationReconciliationReviewFilter.all;
  MedicationReconciliationPage? _page;
  MedicationReconciliationRecord? _detail;
  String? _listError;
  String? _detailError;
  bool _loading = true;
  bool _detailLoading = false;
  bool _requiresReopen = false;
  int _generation = 0;

  bool get _available =>
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      !_requiresReopen;

  bool _current(int generation, int sessionRevision) =>
      mounted &&
      _generation == generation &&
      widget.dataSource.sessionNavigationGuard.revision == sessionRevision &&
      _available;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    unawaited(_readPage(1));
  }

  @override
  void didUpdateWidget(
    covariant MedicationReconciliationReviewScreen oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource) ||
        oldWidget.patientId != widget.patientId ||
        oldWidget.admissionId != widget.admissionId) {
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _sessionChanged,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
      _generation++;
      _page = null;
      _detail = null;
      _listError = null;
      _detailError = null;
      _loading = false;
      _detailLoading = false;
      _requiresReopen = false;
      _filter = MedicationReconciliationReviewFilter.all;
      unawaited(_readPage(1));
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    // Never keep a clinical snapshot after a logout, context change or token
    // lifecycle transition. Reopening must originate in a fresh parent context.
    _generation++;
    _page = null;
    _detail = null;
    _listError = null;
    _detailError = null;
    _loading = false;
    _detailLoading = false;
    _requiresReopen = true;
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _readPage(int page) async {
    if (!_available || page < 1) {
      return;
    }
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _page = null;
      _detail = null;
      _listError = null;
      _detailError = null;
      _detailLoading = false;
    });
    try {
      final result = await widget.dataSource.listForAdmission(
        admissionId: widget.admissionId,
        expectedPatientId: widget.patientId,
        event: _filter.serverEvent,
        page: page,
        perPage: _perPage,
      );
      if (!_current(generation, revision)) {
        return;
      }
      setState(() {
        _page = result;
        _loading = false;
      });
    } on Object {
      if (!_current(generation, revision)) {
        return;
      }
      setState(() {
        _loading = false;
        _listError =
            'Reconciliation records unavailable or access not confirmed. '
            'Check your connection and refresh the server read.';
      });
    }
  }

  Future<void> _readDetail(MedicationReconciliationRecord selected) async {
    if (!_available || _loading || _detailLoading) {
      return;
    }
    final revision = widget.dataSource.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() {
      _detail = null;
      _detailError = null;
      _detailLoading = true;
    });
    try {
      final result = await widget.dataSource.getById(
        reconciliationId: selected.id,
        expectedPatientId: widget.patientId,
        expectedAdmissionId: widget.admissionId,
      );
      if (!_current(generation, revision)) {
        return;
      }
      if (result.event != selected.event ||
          result.wardTransferId != selected.wardTransferId ||
          result.eventIdentity != selected.eventIdentity) {
        throw const FormatException('Reconciliation event identity changed.');
      }
      setState(() {
        _detail = result;
        _detailLoading = false;
      });
    } on Object {
      if (!_current(generation, revision)) {
        return;
      }
      setState(() {
        _detailLoading = false;
        _detailError =
            'Reconciliation detail unavailable, changed or not authorized. '
            'Refresh the admission review.';
      });
    }
  }

  void _changeFilter(MedicationReconciliationReviewFilter filter) {
    if (!_available || _loading || _detailLoading || filter == _filter) {
      return;
    }
    setState(() => _filter = filter);
    unawaited(_readPage(1));
  }

  static String _eventLabel(MedicationReconciliationEvent event) =>
      switch (event) {
        MedicationReconciliationEvent.admission => 'Admission',
        MedicationReconciliationEvent.transfer => 'Transfer',
        MedicationReconciliationEvent.discharge => 'Discharge',
      };

  static String _recordStatus(MedicationReconciliationRecordStatus status) =>
      switch (status) {
        MedicationReconciliationRecordStatus.draft => 'Draft — not finalized',
        MedicationReconciliationRecordStatus.finalised => 'Finalized by server',
        MedicationReconciliationRecordStatus.amended => 'Amended server record',
      };

  static String _decisionLabel(MedicationReconciliationDecision decision) =>
      switch (decision) {
        MedicationReconciliationDecision.continueMedication => 'Continue',
        MedicationReconciliationDecision.hold => 'Hold',
        MedicationReconciliationDecision.stop => 'Stop',
        MedicationReconciliationDecision.replace => 'Replace',
        MedicationReconciliationDecision.newMedication => 'New',
        MedicationReconciliationDecision.verify => 'Verify — unresolved',
        MedicationReconciliationDecision.unknown => 'Unknown — unresolved',
      };

  static String _timestamp(DateTime? value) =>
      value == null ? 'Not recorded' : '${value.toIso8601String()} UTC';

  static Widget _optionalField(String label, String? value) {
    if (value == null || value.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Text('$label: $value'),
    );
  }

  Widget _detailPanel(MedicationReconciliationRecord record) {
    return Card(
      key: const ValueKey('p23g-s02-detail'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Server detail — reconciliation #${record.id}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text('Event: ${_eventLabel(record.event)}'),
            if (record.wardTransferId != null)
              Text('Ward transfer #${record.wardTransferId}'),
            Text('Record status: ${_recordStatus(record.status)}'),
            Text('Server version: ${record.version}'),
            if (widget.problemSource != null)
              ProblemContextCard(key: ValueKey('problem-medrec-${record.id}'),
                source: widget.problemSource!, patientId: widget.patientId,
                resourceId: record.id, medication: true),
            Text('Last updated: ${_timestamp(record.updatedAt)}'),
            Text('Finalized at: ${_timestamp(record.finalizedAt)}'),
            if (widget.onEditDraftRequested != null &&
                record.status == MedicationReconciliationRecordStatus.draft)
              TextButton(
                key: ValueKey('p23g-review-edit-${record.id}'),
                onPressed: () => widget.onEditDraftRequested!(record),
                child: const Text('Edit reviewed draft'),
              ),
            if (widget.onFinalizationRequested != null)
              TextButton(
                key: ValueKey('p23g-review-finalize-${record.id}'),
                onPressed: () => widget.onFinalizationRequested!(record),
                child: const Text('Finalize or amend reviewed record'),
              ),
            if (!record.isClinicallyFinal)
              const Text(
                'DRAFT — review is not clinically completed.',
                key: ValueKey('p23g-s02-draft-warning'),
              ),
            if (record.hasUnresolvedDecisions)
              const Text(
                'Unresolved VERIFY or UNKNOWN medication decisions.',
                key: ValueKey('p23g-s02-unresolved-warning'),
              ),
            if (record.noMedicationsReported)
              const Text(
                'No medications reported in this reconciliation.',
                key: ValueKey('p23g-s02-no-medications'),
              ),
            if (!record.noMedicationsReported && record.items.isEmpty)
              const Text('No medication decisions documented in this draft.'),
            _optionalField('Clinical notes', record.notes),
            for (var i = 0; i < record.items.length; i++)
              Padding(
                key: ValueKey('p23g-s02-medication-$i'),
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Medication: ${record.items[i].medicationName}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      'Server decision: ${_decisionLabel(record.items[i].decision)}',
                    ),
                    _optionalField(
                      'Replacement',
                      record.items[i].replacementMedicationName,
                    ),
                    _optionalField(
                      'Dose (documented)',
                      record.items[i].doseText,
                    ),
                    _optionalField(
                      'Route (documented)',
                      record.items[i].routeText,
                    ),
                    _optionalField(
                      'Frequency (documented)',
                      record.items[i].frequencyText,
                    ),
                    _optionalField(
                      'Instructions',
                      record.items[i].instructions,
                    ),
                    _optionalField('Rationale', record.items[i].rationale),
                    if (record.items[i].sourcePrescriptionItemId != null)
                      Text(
                        'Source prescription item #${record.items[i].sourcePrescriptionItemId}',
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openStagedRecord(MedicationReconciliationRecord record) async {
    await _readDetail(record);
    if (!mounted || _detail?.id != record.id ||
        MediaQuery.sizeOf(context).width >= 820) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _stagedDetailAnchor.currentContext;
      if (mounted && _detail?.id == record.id && anchor != null) {
        unawaited(Scrollable.ensureVisible(anchor, alignment: 0.05));
      }
    });
  }

  Widget _stagedRecords(MedicationReconciliationPage? page) {
    return ReconciliationPanel(
      title: 'Records',
      children: [
        DropdownButton<MedicationReconciliationReviewFilter>(
          key: const ValueKey('p23g-s02-filter'),
          value: _filter,
          isExpanded: true,
          onChanged: _loading || _detailLoading ? null : (value) {
            if (value != null) {
              _changeFilter(value);
            }
          },
          items: [
            for (final item in MedicationReconciliationReviewFilter.values)
              DropdownMenuItem(value: item, child: Text(item.label)),
          ],
        ),
        const SizedBox(height: 8),
        if (_loading)
          const LinearProgressIndicator(key: ValueKey('p23g-s02-loading')),
        if (_listError != null) ...[
          Text(_listError!, key: const ValueKey('p23g-s02-error')),
          TextButton(
            key: const ValueKey('p23g-s02-retry'),
            onPressed: () => unawaited(_readPage(1)),
            child: const Text('Retry server read'),
          ),
        ],
        if (!_loading && page != null) ...[
          if (page.items.isEmpty)
            const Text(
              'No reconciliation records returned for this admission and filter.',
              key: ValueKey('p23g-s02-empty'),
            ),
          for (final record in page.items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                margin: EdgeInsets.zero,
                color: _detail?.id == record.id
                    ? workspaceTone(context, PremiumWorkspacePalette.selection)
                    : workspaceTone(context, PremiumWorkspacePalette.rail),
                child: ListTile(
                  key: ValueKey('p23g-s02-record-${record.id}'),
                  selected: _detail?.id == record.id,
                  title: Text('${_eventLabel(record.event)} reconciliation #${record.id}'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ReconciliationBadge(_recordStatus(record.status)),
                      Text('Version ${record.version}'),
                      Text(_timestamp(record.updatedAt)),
                    ],
                  ),
                  onTap: !_detailLoading
                      ? () => unawaited(_openStagedRecord(record))
                      : null,
                ),
              ),
            ),
          Row(
            children: [
              IconButton(
                key: const ValueKey('p23g-s02-previous'),
                tooltip: 'Previous page',
                onPressed: !_detailLoading && page.page > 1
                    ? () => unawaited(_readPage(page.page - 1)) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  'Page ${page.page} · ${page.total} server records',
                  key: const ValueKey('p23g-s02-page-label'),
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                key: const ValueKey('p23g-s02-next'),
                tooltip: 'Next page',
                onPressed: !_detailLoading && page.hasNext
                    ? () => unawaited(_readPage(page.page + 1)) : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ],
      ],
    );
  }

  static String _documented(String? value) =>
      value == null || value.trim().isEmpty ? 'Not recorded' : value;

  Widget _stagedMedication(MedicationReconciliationItem item, int index) {
    final unresolved = item.decision == MedicationReconciliationDecision.verify ||
        item.decision == MedicationReconciliationDecision.unknown;
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Medication: ${item.medicationName}', style: const TextStyle(fontWeight: FontWeight.w600)),
        if (item.sourcePrescriptionItemId != null)
          Text('Source prescription item #${item.sourcePrescriptionItemId}')
        else
          const Text('Source prescription item: Not recorded'),
      ],
    );
    final dose = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Dose (documented): ${_documented(item.doseText)}'),
        Text('Route: ${_documented(item.routeText)}'),
        Text('Frequency: ${_documented(item.frequencyText)}'),
        if (item.replacementMedicationName != null)
          Text('Replacement: ${item.replacementMedicationName}'),
      ],
    );
    final decision = ReconciliationBadge(
      'Server decision: ${_decisionLabel(item.decision)}',
      unresolved: unresolved,
      accent: item.decision == MedicationReconciliationDecision.continueMedication,
    );
    final reasoning = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Rationale: ${_documented(item.rationale)}'),
        if (item.instructions != null)
          Text('Instructions: ${item.instructions}'),
      ],
    );
    return Container(
      key: ValueKey('p23g-s02-medication-$index'),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: workspaceTone(context, PremiumWorkspacePalette.rail),
        border: Border(
          bottom: BorderSide(color: workspaceTone(context, PremiumWorkspacePalette.divider)),
          left: BorderSide(
            color: unresolved ? workspaceTone(context, const Color(0xFFE5C17C)) : workspaceTone(context, PremiumWorkspacePalette.border),
            width: 2,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 610) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: identity),
                const SizedBox(width: 10),
                Expanded(flex: 4, child: dose),
                const SizedBox(width: 10),
                Expanded(flex: 3, child: decision),
                const SizedBox(width: 10),
                Expanded(flex: 4, child: reasoning),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              identity,
              const SizedBox(height: 8),
              decision,
              const SizedBox(height: 8),
              dose,
              const SizedBox(height: 8),
              reasoning,
            ],
          );
        },
      ),
    );
  }

  Widget _stagedDecisions(MedicationReconciliationRecord? record) {
    return ReconciliationPanel(
      key: record == null ? null : const ValueKey('p23g-s02-detail'),
      title: 'Reviewed medication decisions',
      children: [
        if (_detailLoading)
          const LinearProgressIndicator(key: ValueKey('p23g-s02-detail-loading')),
        if (_detailError != null)
          Text(_detailError!, key: const ValueKey('p23g-s02-detail-error')),
        if (record == null && !_detailLoading && _detailError == null)
          const Text('Select a reconciliation record to read its exact server detail.'),
        if (record != null) ...[
          Text('Server detail — reconciliation #${record.id}'),
          const SizedBox(height: 8),
          if (!record.isClinicallyFinal)
            const ReconciliationBadge(
              'DRAFT — review is not clinically completed.',
              key: ValueKey('p23g-s02-draft-warning'),
            ),
          if (record.hasUnresolvedDecisions)
            const Padding(
              padding: EdgeInsets.only(top: 8, bottom: 8),
              child: ReconciliationBadge(
                'Unresolved VERIFY or UNKNOWN medication decisions.',
                key: ValueKey('p23g-s02-unresolved-warning'),
                unresolved: true,
              ),
            ),
          const Text('Not recorded means the server has no documented value.'),
          const SizedBox(height: 12),
          if (record.noMedicationsReported)
            const Text(
              'No medications reported in this reconciliation.',
              key: ValueKey('p23g-s02-no-medications'),
            ),
          if (!record.noMedicationsReported && record.items.isEmpty)
            const Text('No medication decisions documented in this draft.'),
          for (var i = 0; i < record.items.length; i++)
            _stagedMedication(record.items[i], i),
          const SizedBox(height: 16),
          const Text('Clinical notes', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(_documented(record.notes)),
        ],
      ],
    );
  }

  Widget _stagedDetails(MedicationReconciliationRecord record) {
    return ReconciliationPanel(
      title: 'Record #${record.id}',
      children: [
        Text('Event: ${_eventLabel(record.event)}'),
        if (record.wardTransferId != null)
          Text('Ward transfer #${record.wardTransferId}'),
        Text('Record status: ${_recordStatus(record.status)}'),
        Text('Server version: ${record.version}'),
        Text('Last updated: ${_timestamp(record.updatedAt)}'),
        Text('Finalized at: ${_timestamp(record.finalizedAt)}'),
        if (record.finalizedByStaffId != null)
          Text('Finalized by staff #${record.finalizedByStaffId}'),
        if (record.latestAmendmentId != null)
          Text('Latest amendment #${record.latestAmendmentId}'),
        if (widget.problemSource != null)
          ProblemContextCard(
            key: ValueKey('problem-medrec-${record.id}'),
            source: widget.problemSource!, patientId: widget.patientId,
            resourceId: record.id, medication: true,
          ),
        const Divider(height: 28),
        const Text('Permitted actions', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        if (widget.onEditDraftRequested != null &&
            record.status == MedicationReconciliationRecordStatus.draft)
          FilledButton(
            key: ValueKey('p23g-review-edit-${record.id}'),
            onPressed: () => widget.onEditDraftRequested!(record),
            child: const Text('Edit reviewed draft'),
          ),
        if (widget.onFinalizationRequested != null) ...[
          OutlinedButton(
            key: ValueKey('p23g-review-finalize-${record.id}'),
            onPressed: () => widget.onFinalizationRequested!(record),
            child: Text(record.status == MedicationReconciliationRecordStatus.draft
                ? 'Review finalization' : 'Review amendment'),
          ),
          const Text('Opens a separate server review. It does not finalize or amend here.'),
        ],
        if (widget.onEditDraftRequested == null && widget.onFinalizationRequested == null)
          const Text('Read only'),
        const Divider(height: 28),
        const Text('Reconciliation documents clinician decisions. It does not change medication orders, dispense, administer, or verify drug history.'),
      ],
    );
  }

  Widget _stagedBody(MedicationReconciliationPage? page) =>
      RefreshIndicator(
        onRefresh: () => _readPage(page?.page ?? 1),
        child: ReconciliationReviewLayout(
          scope: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Patient #${widget.patientId} · Admission #${widget.admissionId}',
                key: const ValueKey('p23g-s02-context'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              const Text(
                'Current admission records only. Home-medication history is not independently verified by this view.',
              ),
            ],
          ),
          records: _stagedRecords(page),
          decisions: KeyedSubtree(
            key: _stagedDetailAnchor,
            child: _stagedDecisions(_detail),
          ),
          details: _detail == null ? null : _stagedDetails(_detail!),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return reconciliationTheme(Scaffold(
      appBar: AppBar(
        title: const Text('Medication reconciliation review'),
        actions: [
          IconButton(
            key: const ValueKey('p23g-s02-refresh'),
            tooltip: 'Refresh server reconciliation',
            onPressed: _available && !_loading && !_detailLoading
                ? () => unawaited(_readPage(page?.page ?? 1))
                : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: !_available
          ? const Center(
              key: ValueKey('p23g-s02-session-unavailable'),
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Reconciliation session changed or unavailable. '
                  'Reopen from the current authenticated patient and admission.',
                ),
              ),
            )
          : medicationReconciliationWorkspaceStaged
          ? _stagedBody(page)
          : RefreshIndicator(
              onRefresh: () => _readPage(page?.page ?? 1),
              child: ListView(
                key: const ValueKey('p23g-s02-workspace'),
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    'Patient #${widget.patientId} · Admission #${widget.admissionId}',
                    key: const ValueKey('p23g-s02-context'),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Read-only server records. Medication decisions and '
                    'finalization are made only by authorized clinical staff. '
                    'Home-medication history is not independently verified by this view.',
                  ),
                  const SizedBox(height: 12),
                  DropdownButton<MedicationReconciliationReviewFilter>(
                    key: const ValueKey('p23g-s02-filter'),
                    value: _filter,
                    isExpanded: true,
                    onChanged: _loading || _detailLoading
                        ? null
                        : (value) {
                            if (value != null) {
                              _changeFilter(value);
                            }
                          },
                    items: [
                      for (final item
                          in MedicationReconciliationReviewFilter.values)
                        DropdownMenuItem<MedicationReconciliationReviewFilter>(
                          value: item,
                          child: Text(item.label),
                        ),
                    ],
                  ),
                  if (_loading)
                    const LinearProgressIndicator(
                      key: ValueKey('p23g-s02-loading'),
                    ),
                  if (_listError != null) ...[
                    Text(_listError!, key: const ValueKey('p23g-s02-error')),
                    TextButton(
                      key: const ValueKey('p23g-s02-retry'),
                      onPressed: () => unawaited(_readPage(1)),
                      child: const Text('Retry server read'),
                    ),
                  ],
                  if (!_loading && page != null && page.items.isEmpty)
                    const Text(
                      'No reconciliation records returned for this admission and filter.',
                      key: ValueKey('p23g-s02-empty'),
                    ),
                  if (!_loading && page != null) ...[
                    for (final record in page.items)
                      Card(
                        child: ListTile(
                          key: ValueKey('p23g-s02-record-${record.id}'),
                          title: Text(
                            '${_eventLabel(record.event)} reconciliation #${record.id}',
                          ),
                          subtitle: Text(
                            'Server status: ${_recordStatus(record.status)} · '
                            'Version ${record.version} · '
                            '${record.items.length} medication entries',
                          ),
                          onTap: !_detailLoading
                              ? () => unawaited(_readDetail(record))
                              : null,
                        ),
                      ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Page ${page.page} · ${page.total} server records',
                            key: const ValueKey('p23g-s02-page-label'),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('p23g-s02-previous'),
                          tooltip: 'Previous page',
                          onPressed: !_detailLoading && page.page > 1
                              ? () => unawaited(_readPage(page.page - 1))
                              : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        IconButton(
                          key: const ValueKey('p23g-s02-next'),
                          tooltip: 'Next page',
                          onPressed: !_detailLoading && page.hasNext
                              ? () => unawaited(_readPage(page.page + 1))
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ],
                  if (_detailLoading)
                    const LinearProgressIndicator(
                      key: ValueKey('p23g-s02-detail-loading'),
                    ),
                  if (_detailError != null)
                    Text(
                      _detailError!,
                      key: const ValueKey('p23g-s02-detail-error'),
                    ),
                  if (_detail != null) _detailPanel(_detail!),
                ],
              ),
            ),
    ));
  }
}
