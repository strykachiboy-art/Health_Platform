import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/nursing/presentation/clinical_resource_picker.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';

import '../data/models/surgery_read_models.dart';
import '../data/surgery_read_remote_data_source.dart';

/// Seven existing CE1 dashboard roles, projected without a new API or grant.
/// These are documentation counts, never clinical completion/clearance.
class SurgeryDashboardSummary extends StatelessWidget {
  const SurgeryDashboardSummary({super.key, required this.widgetData});

  final SurgeryDashboardWidget widgetData;

  @override
  Widget build(BuildContext context) {
    final data = widgetData;
    final restricted = data.visibility == 'restricted';
    final patient = data.view == 'patient';
    final value = switch (data.view) {
      'operations' => data.scheduledBookings,
      'finance' => data.linkedBillingInvoices,
      _ => data.totalCases,
    };
    final label = switch (data.view) {
      'super_admin' => 'System-wide surgical documentation cases',
      'management' => 'Clinic surgical documentation cases',
      'doctor' => 'My assigned surgical cases',
      'nurse' => 'My assigned surgical nursing cases',
      'operations' => 'Scheduled theatre bookings',
      'finance' => 'Linked surgery invoice records',
      'patient' => 'My records awaiting release',
      _ => 'Surgery unavailable',
    };
    return Card(
      key: const ValueKey('surgery-dashboard-summary'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Surgery', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (restricted)
              const Text(
                'No Surgery information is available for this role.',
                key: ValueKey('surgery-restricted'),
              )
            else ...[
              Text(
                '$label: $value',
                key: const ValueKey('surgery-summary-count'),
              ),
              if (!patient &&
                  const {
                    'super_admin',
                    'management',
                    'doctor',
                    'nurse',
                  }.contains(data.view)) ...[
                Text('Reports awaiting signatures: ${data.pendingSignatures}'),
                Text('Dual-signed reports: ${data.dualSignedReports}'),
                Text(
                  'Reviewed PACU preparations: '
                  '${data.reviewedPacuPreparations}',
                ),
              ],
              if (patient)
                const Text(
                  'Clinical documents are not available until '
                  'a separate authorized release is confirmed.',
                  key: ValueKey('surgery-patient-release-required'),
                ),
              if (data.view == 'super_admin')
                const Text('System aggregates only; no patient or case IDs.'),
              const SizedBox(height: 8),
              const Text(
                'Read-only documentation status. This does not '
                'authorize surgery, medication, transfer, sign-out, '
                'discharge or billing clearance.',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// GET-only paginated worklist; clinical IDs are never stored across sessions.
class SurgeryWorklistScreen extends StatefulWidget {
  const SurgeryWorklistScreen({
    super.key,
    required this.source,
    required this.guard,
  });
  final SurgeryReadRemoteDataSource source;
  final SessionNavigationGuard guard;

  @override
  State<SurgeryWorklistScreen> createState() => _SurgeryWorklistScreenState();
}

class _SurgeryWorklistScreenState extends State<SurgeryWorklistScreen> {
  SurgeryWorklist? _data;
  String? _error;
  bool _loading = true;
  int _generation = 0;
  int? _selectedCaseId;
  String _pageFilter = 'all';

  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_onSession);
    unawaited(_load(0));
  }

  @override
  void didUpdateWidget(covariant SurgeryWorklistScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.guard, widget.guard)) {
      oldWidget.guard.removeListener(_onSession);
      widget.guard.addListener(_onSession);
    }
    if (!identical(oldWidget.guard, widget.guard) ||
        !identical(oldWidget.source, widget.source)) {
      _onSession();
    }
  }

  void _onSession() {
    ++_generation;
    if (!mounted) return;
    setState(() {
      _data = null;
      _selectedCaseId = null;
      _pageFilter = 'all';
      _loading = false;
      _error = 'Session changed. Surgical records were cleared.';
    });
    if (widget.guard.canAccessProtectedRoutes) unawaited(_load(0));
  }

  Future<void> _findPatientCase() async {
    final revision = widget.guard.revision;
    final generation = _generation;
    final dashboard = widget.source.dashboardSource;
    final patient = await ClinicalResourcePicker(apiClient: dashboard.apiClient, loadSession: dashboard.loadSession, guard: widget.guard).patient(context);
    if (!mounted || patient == null || revision != widget.guard.revision || generation != _generation || _loading) return;
    final choice = await SpecializedPicker(api: dashboard.apiClient, load: dashboard.loadSession, guard: widget.guard).choose(context,
      title: 'Find patient surgical case', path: 'api/v1/surgery/selection/patients/$patient/cases', roles: const {'doctor','admin','nurse'}, parents: {'patient_id': patient});
    if (!mounted || choice == null || revision != widget.guard.revision || generation != _generation || _loading) return;
    context.push<void>('/surgery/cases/${choice.id}');
  }

  Future<void> _load(int offset) async {
    final request = ++_generation;
    final revision = widget.guard.revision;
    if (!mounted) return;
    setState(() {
      _data = null;
      _selectedCaseId = null;
      _pageFilter = 'all';
      _error = null;
      _loading = true;
    });
    try {
      final result = await widget.source.fetchWorklist(offset: offset);
      if (!mounted ||
          request != _generation ||
          revision != widget.guard.revision ||
          !widget.guard.canAccessProtectedRoutes) {
        return;
      }
      setState(() {
        _loading = false;
        _data = result;
      });
    } on Object {
      if (!mounted ||
          request != _generation ||
          revision != widget.guard.revision) {
        return;
      }
      setState(() {
        _loading = false;
        _data = null;
      _selectedCaseId = null;
      _pageFilter = 'all';
        _error = 'Surgery worklist unavailable or not authorized.';
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.guard.removeListener(_onSession);
    _data = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (specialtyWorkspaceStaged) return specialtyTheme(_staged(data));
    return Scaffold(
      key: const ValueKey('surgery-worklist'),
      appBar: AppBar(title: const Text('Surgery worklist')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Text(
                _error!,
                key: const ValueKey('surgery-worklist-denied'),
              ),
            )
          : data == null
          ? const Center(child: Text('Surgery data unavailable.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Documented cases: ${data.total}',
                  key: const ValueKey('surgery-worklist-total'),
                ),
                const Text(
                  'Read-only. A recorded case or signed report '
                  'does not establish operative completion.',
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(onPressed: _findPatientCase, icon: const Icon(Icons.search), label: const Text('Find patient surgical case')),
                if (data.cases.isEmpty)
                  const Text('No cases available in this authorized scope.'),
                for (final caseRecord in data.cases)
                  Card(
                    child: ListTile(
                      key: ValueKey('surgery-case-${caseRecord.caseId}'),
                      title: Text('Case #${caseRecord.caseId}'),
                      subtitle: Text(
                        'Case: ${caseRecord.caseStatus} · '
                        'Report: ${caseRecord.reportStatus}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push<void>(
                        '/surgery/cases/${caseRecord.caseId}',
                      ),
                    ),
                  ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: data.offset == 0
                          ? null
                          : () => unawaited(
                              _load(
                                data.offset >= data.limit
                                    ? data.offset - data.limit
                                    : 0,
                              ),
                            ),
                      child: const Text('Previous'),
                    ),
                    TextButton(
                      onPressed:
                          data.offset + data.cases.length >= data.total ||
                              data.cases.isEmpty
                          ? null
                          : () => unawaited(_load(data.offset + data.limit)),
                      child: const Text('Next'),
                    ),
                  ],
                ),
                TextButton(
                  onPressed: () => unawaited(_load(data.offset)),
                  child: const Text('Refresh'),
                ),
              ],
            ),
    );
  }
  Widget _staged(SurgeryWorklist? data) => Scaffold(
    key: const ValueKey('surgery-worklist'),
    appBar: AppBar(title: const Text('Surgery worklist')),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
        ? SpecialtyEmpty('Surgery unavailable', _error!, key: const ValueKey('surgery-worklist-denied'), icon: Icons.lock_outline)
        : data == null
        ? const SpecialtyEmpty('Surgery data unavailable', 'Refresh using the authorized workspace.')
        : LayoutBuilder(builder: (context, constraints) {
            final wide = constraints.maxWidth >= 1050 && constraints.maxHeight >= 520;
            final cases = data.cases.where((c) => _pageFilter == 'all' || c.caseStatus == _pageFilter).toList();
            final heading = SpecialtyPanel(child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SpecialtyHeading('Assigned surgical cases', icon: Icons.medical_services_outlined,
                  subtitle: 'Documentation only · a signed report does not establish operative completion.'),
                const SizedBox(height: 12),
                Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text('Documented cases: ${data.total}', key: const ValueKey('surgery-worklist-total')),
                  OutlinedButton.icon(onPressed: _findPatientCase, icon: const Icon(Icons.search), label: const Text('Find patient surgical case')),
                  TextButton.icon(onPressed: () => unawaited(_load(data.offset)), icon: const Icon(Icons.refresh), label: const Text('Refresh')),
                ]),
              ],
            ));
            final filter = Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              const Text('Loaded page'),
              for (final status in const ['all', 'planned', 'on_hold', 'cancelled'])
                FilterChip(
                  label: Text(specialtyLabel(status)),
                  selected: _pageFilter == status,
                  onSelected: (_) => setState(() {
                    _pageFilter = status;
                    _selectedCaseId = null;
                  }),
                ),
            ]);
            final footer = Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${data.cases.isEmpty ? 0 : data.offset + 1}–${data.offset + data.cases.length} of ${data.total}'),
              TextButton(onPressed: data.offset == 0 ? null : () => unawaited(_load(data.offset >= data.limit ? data.offset - data.limit : 0)), child: const Text('Previous')),
              TextButton(onPressed: data.cases.isEmpty || data.offset + data.cases.length >= data.total ? null : () => unawaited(_load(data.offset + data.limit)), child: const Text('Next')),
            ]);
            final rows = <Widget>[
              if (cases.isEmpty) const Padding(padding: EdgeInsets.all(14), child: Text('No cases available in this authorized scope.')),
              for (final record in cases)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Material(
                    color: wide && _selectedCaseId == record.caseId
                        ? workspaceTone(context, PremiumWorkspacePalette.selection) : workspaceTone(context, PremiumWorkspacePalette.elevated),
                    borderRadius: BorderRadius.circular(6),
                    child: InkWell(
                      key: ValueKey('surgery-case-${record.caseId}'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: () {
                        if (wide) {
                          setState(() => _selectedCaseId = record.caseId);
                        } else {
                          context.push<void>('/surgery/cases/${record.caseId}');
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Expanded(child: Text('Case #${record.caseId}', style: const TextStyle(fontWeight: FontWeight.w600))),
                            Flexible(child: SpecialtyTag(record.caseStatus)),
                            const SizedBox(width: 8),
                            const Icon(Icons.chevron_right, size: 18),
                          ]),
                          const SizedBox(height: 6),
                          SpecialtyGrid(breakpoint: 410, columns: 3, children: [
                            SpecialtyField('Evidence journal', specialtyLabel(record.journalStatus)),
                            SpecialtyField('PACU preparation', specialtyLabel(record.pacuStatus)),
                            SpecialtyField('Operative report', specialtyLabel(record.reportStatus)),
                          ]),
                        ]),
                      ),
                    ),
                  ),
                ),
            ];
            if (!wide) {
              return ListView(padding: const EdgeInsets.all(12), children: [
                heading, const SizedBox(height: 12),
                SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  filter, const SizedBox(height: 12), ...rows, footer,
                ])),
              ]);
            }
            final selected = cases.any((c) => c.caseId == _selectedCaseId) ? _selectedCaseId : null;
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                heading,
                const SizedBox(height: 12),
                Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(flex: 58, child: workspaceContentPanel(SpecialtyPanel(child: Column(
                    mainAxisSize: workspacePanelAxis(true),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      filter,
                      const SizedBox(height: 8),
                      Flexible(fit: workspacePanelFit, child: ListView(
                        shrinkWrap: finalWorkspacePolishStaged,
                        primary: finalWorkspacePolishStaged ? false : null,
                        children: rows)),
                      const Divider(),
                      footer,
                    ],
                  )))),
                  const SizedBox(width: 12),
                  Expanded(flex: 42, child: finalWorkspacePolishStaged && selected == null
                      ? workspaceContentPanel(const SpecialtyPanel(
                          padding: EdgeInsets.zero,
                          child: SingleChildScrollView(
                            primary: false,
                            child: SpecialtyEmpty('Select a surgical case', 'Open an exact case to read its documentation.', key: ValueKey('surgery-no-selection')),
                          ),
                        ))
                      : SpecialtyPanel(
                    padding: EdgeInsets.zero,
                    child: selected == null
                        ? const SpecialtyEmpty('Select a surgical case', 'Open an exact case to read its documentation.', key: ValueKey('surgery-no-selection'))
                        : SurgeryCaseDetailScreen(
                            key: ValueKey('surgery-selected-$selected'),
                            source: widget.source, guard: widget.guard, caseId: selected, embedded: true,
                          ),
                  )),
                ])),
              ]),
            );
          }),
  );

}

class SurgeryCaseDetailScreen extends StatefulWidget {
  const SurgeryCaseDetailScreen({
    super.key,
    required this.source,
    required this.guard,
    required this.caseId,
    this.embedded = false,
  });

  final SurgeryReadRemoteDataSource source;
  final SessionNavigationGuard guard;
  final int caseId;
  final bool embedded;

  @override
  State<SurgeryCaseDetailScreen> createState() =>
      _SurgeryCaseDetailScreenState();
}

class _SurgeryCaseDetailScreenState extends State<SurgeryCaseDetailScreen> {
  SurgeryCaseDetail? _detail;
  String? _error;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_onSession);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant SurgeryCaseDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.guard, widget.guard)) {
      oldWidget.guard.removeListener(_onSession);
      widget.guard.addListener(_onSession);
    }
    if (oldWidget.caseId != widget.caseId ||
        !identical(oldWidget.source, widget.source) ||
        !identical(oldWidget.guard, widget.guard)) {
      _onSession();
    }
  }

  void _onSession() {
    ++_generation;
    if (!mounted) return;
    setState(() {
      _detail = null;
      _loading = false;
      _error = 'Session changed. Surgical case data was cleared.';
    });
    if (widget.guard.canAccessProtectedRoutes) unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_generation;
    final revision = widget.guard.revision;
    if (!mounted) return;
    setState(() {
      _detail = null;
      _error = null;
      _loading = true;
    });
    try {
      final result = await widget.source.fetchCase(widget.caseId);
      if (!mounted ||
          request != _generation ||
          revision != widget.guard.revision ||
          !widget.guard.canAccessProtectedRoutes) {
        return;
      }
      setState(() {
        _detail = result;
        _loading = false;
      });
    } on Object {
      if (!mounted ||
          request != _generation ||
          revision != widget.guard.revision) {
        return;
      }
      setState(() {
        _detail = null;
        _loading = false;
        _error = 'Surgery case unavailable or not authorized.';
      });
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.guard.removeListener(_onSession);
    _detail = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final caseRecord = detail?.caseRecord;
    if (specialtyWorkspaceStaged) {
      final content = _stagedDetail(caseRecord);
      return widget.embedded ? content : specialtyTheme(Scaffold(
        key: const ValueKey('surgery-case-detail'),
        appBar: AppBar(title: const Text('Surgery case details')),
        body: content,
      ));
    }
    return Scaffold(
      key: const ValueKey('surgery-case-detail'),
      appBar: AppBar(title: const Text('Surgery case details')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Text(_error!, key: const ValueKey('surgery-case-denied')),
            )
          : caseRecord == null
          ? const Center(child: Text('Surgery case unavailable.'))
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'Case #${caseRecord.caseId}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
                Text('Case status: ${caseRecord.caseStatus}'),
                Text('Evidence journal: ${caseRecord.journalStatus}'),
                Text('PACU preparation: ${caseRecord.pacuStatus}'),
                Text('Operative report: ${caseRecord.reportStatus}'),
                Text(
                  'Documented signer roles: '
                  '${caseRecord.signatureRoles.join(', ')}',
                ),
                Text(
                  'Material trace records: '
                  '${caseRecord.materialTraceCount}',
                ),
                Text(
                  'Clinical references: '
                  '${caseRecord.clinicalReferenceCount}',
                ),
                const SizedBox(height: 20),
                const Text(
                  'Documentation only. No operative action, '
                  'patient transfer, medication administration, '
                  'billing clearance, or clinical release is available.',
                ),
                TextButton(
                  key: const ValueKey('surgery-c-open-actions'),
                  onPressed: () => context.push<void>(
                    '/surgery/cases/${widget.caseId}/actions',
                  ),
                  child: const Text('Documentation actions'),
                ),
                TextButton(
                  onPressed: () => unawaited(_load()),
                  child: const Text('Refresh from server'),
                ),
              ],
            ),
    );
  }
  Widget _stagedDetail(SurgeryCaseRead? record) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SpecialtyEmpty('Surgery case unavailable', _error!, key: const ValueKey('surgery-case-denied'), icon: Icons.lock_outline);
    }
    if (record == null) return const SpecialtyEmpty('Surgery case unavailable', 'No confirmed case was returned.');
    return ListView(
      key: const ValueKey('surgery-case-confirmed-detail'),
      padding: widget.embedded ? const EdgeInsets.all(14) : specialtyFormPadding(context),
      children: [
        SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SpecialtyHeading('Case #${record.caseId}', subtitle: 'Selected server record', icon: Icons.assignment_outlined),
          const SizedBox(height: 8),
          SpecialtyTag(record.caseStatus),
          const Divider(),
          SpecialtyGrid(children: [
            SpecialtyField('Evidence journal', record.journalStatus, status: true),
            SpecialtyField('PACU preparation', record.pacuStatus, status: true),
            SpecialtyField('Operative report', record.reportStatus, status: true),
            SpecialtyField('Documented signer roles', record.signatureRoles.isEmpty ? 'None recorded' : record.signatureRoles.join(', ')),
            SpecialtyField('Material trace records', '${record.materialTraceCount}'),
            SpecialtyField('Clinical references', '${record.clinicalReferenceCount}'),
          ]),
        ])),
        const SizedBox(height: 12),
        ...specialtySection('Documentary workflow', [
          const Text('Documentation only. No operative action, patient transfer, medication administration, billing clearance, or clinical release is available.'),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('surgery-c-open-actions'),
            onPressed: () => context.push<void>('/surgery/cases/${widget.caseId}/actions'),
            child: const Text('Documentation actions'),
          ),
          TextButton.icon(onPressed: () => unawaited(_load()), icon: const Icon(Icons.refresh), label: const Text('Refresh from server')),
        ], icon: Icons.description_outlined),
      ],
    );
  }

}
