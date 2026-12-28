import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart' show rad01F3Staged;
import 'dart:async';

import 'package:clinic_system_pro/features/clinical_orders/presentation/clinical_orders_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/features/clinical_orders/data/clinical_orders_remote_data_source.dart';
import 'package:clinic_system_pro/features/clinical_orders/data/models/clinical_order_summary.dart';
import 'package:clinic_system_pro/features/nursing/presentation/clinical_resource_picker.dart';

/// Authenticated patient-scoped unified clinical orders. GET only.
class ClinicalOrdersWorkspaceScreen extends StatefulWidget {
  const ClinicalOrdersWorkspaceScreen({
    super.key,
    required this.dataSource,
    required this.onPatientSelected,
    this.patientId,
    this.onConsultationSelected,
    this.onImagingRequested,
    this.onProcedureRequested,
    this.onDietRequested,
    this.onNursingRequested,
    this.onBloodRequested,
  });

  final ClinicalOrdersRemoteDataSource dataSource;
  final int? patientId;
  final ValueChanged<int> onPatientSelected;
  final void Function(int patientId, int consultationId)?
  onConsultationSelected;
  final Future<void> Function(int)? onImagingRequested;
  final Future<void> Function(int)? onProcedureRequested;
  final Future<void> Function(int)? onDietRequested;
  final Future<void> Function(int)? onNursingRequested;
  final Future<void> Function(int)? onBloodRequested;

  @override
  State<ClinicalOrdersWorkspaceScreen> createState() =>
      _ClinicalOrdersWorkspaceScreenState();
}

class _ClinicalOrdersWorkspaceScreenState
    extends State<ClinicalOrdersWorkspaceScreen> {
  final _patientInput = TextEditingController();
  ClinicalOrderTimeline? _timeline;
  ClinicalOrderSummary? _selectedOrder;
  int _pageAnchor = 0;
  String? _type;
  String? _status;
  String? _message;
  bool _loading = true;
  bool _authorized = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant ClinicalOrdersWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.patientId != widget.patientId ||
        !identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard.removeListener(
        _onSessionChanged,
      );
      widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
      _patientInput.clear();
      _type = null;
      _status = null;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChanged);
    _patientInput.dispose();
    super.dispose();
  }

  bool _orderingDoctor = false;
  void _onSessionChanged() {
    _orderingDoctor = false;
    _generation++;
    _patientInput.clear();
    _timeline = null;
    _selectedOrder = null;
    _pageAnchor = 0;
    _authorized = false;
    _message = null;
    _type = null;
    _status = null;
    _loading = false;
    if (!mounted) {
      return;
    }
    setState(() {});
    if (widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final guard = widget.dataSource.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = ++_generation;
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _timeline = null;
      _selectedOrder = null;
      _pageAnchor = 0;
      _authorized = false;
      _message = null;
    });
    if (!guard.canAccessProtectedRoutes) {
      if (mounted && _generation == generation) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final actor = await widget.dataSource.authorizedSession();
      if (!mounted ||
          generation != _generation ||
          guard.revision != revision ||
          !guard.canAccessProtectedRoutes) {
        return;
      }
      if (widget.patientId == null) {
        setState(() {
          _loading = false;
          _authorized = true;
        });
        return;
      }
      final result = await widget.dataSource.fetchPatientOrders(
        patientId: widget.patientId!,
        type: _type,
        status: _status,
      );
      if (!mounted ||
          generation != _generation ||
          guard.revision != revision ||
          !guard.canAccessProtectedRoutes) {
        return;
      }
      setState(() {
        _timeline = result;
        _orderingDoctor = actor.role == 'doctor';
        _authorized = true;
        _loading = false;
      });
    } on Object {
      if (!mounted ||
          generation != _generation ||
          guard.revision != revision ||
          !guard.canAccessProtectedRoutes) {
        return;
      }
      setState(() {
        _loading = false;
        _authorized = false;
        _timeline = null;
        _selectedOrder = null;
        _message =
            'Clinical orders unavailable. Verify the patient and session.';
      });
    }
  }

  Future<void> _pickPatient() async {
    if (_loading || !_authorized || widget.patientId != null) {
      return;
    }
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = _generation;
    final selected = await ClinicalResourcePicker(
      apiClient: source.apiClient,
      loadSession: source.loadSession,
      guard: guard,
    ).patient(context);
    if (!mounted ||
        !identical(source, widget.dataSource) ||
        generation != _generation ||
        guard.revision != revision ||
        !guard.canAccessProtectedRoutes ||
        !_authorized ||
        selected == null) {
      return;
    }
    _patientInput.text = '$selected';
    _openPatient();
  }

  Future<void> _openWorkflow(Future<void> Function(int) open) async {
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    final revision = guard.revision;
    final generation = _generation;
    final patient = widget.patientId;
    if (_loading || !_authorized || patient == null ||
        !guard.canAccessProtectedRoutes) {
      return;
    }
    await open(patient);
    if (!mounted ||
        !identical(source, widget.dataSource) ||
        widget.patientId != patient ||
        generation != _generation ||
        guard.revision != revision ||
        !guard.canAccessProtectedRoutes) {
      return;
    }
    await _load();
  }

  void _openPatient() {
    if (_loading ||
        !_authorized ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    final raw = _patientInput.text;
    final patient = int.tryParse(raw);
    if (!RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(raw) ||
        patient == null ||
        patient > 2147483647) {
      setState(() => _message = 'Enter a valid positive patient ID.');
      return;
    }
    widget.onPatientSelected(patient);
  }

  void _filter({String? type, String? status}) {
    if (_loading ||
        !_authorized ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    setState(() {
      _type = type;
      _status = status;
    });
    unawaited(_load());
  }

  bool _currentOrder(ClinicalOrderSummary item) =>
      mounted &&
      !_loading &&
      _authorized &&
      widget.patientId == item.patientId &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes &&
      (_timeline?.items.any((row) => identical(row, item)) ?? false);

  void _selectOrder(ClinicalOrderSummary item) {
    if (_currentOrder(item)) {
      setState(() {
        if (identical(_selectedOrder, item)) {
          _selectedOrder = null;
        } else {
          _selectedOrder = item;
          // Anchor to the explicitly selected record. A taller/shorter
          // viewport can change page capacity without losing its identity.
          _pageAnchor = _timeline!.items.indexOf(item);
        }
      });
    }
  }

  static String _typeLabel(String type) => switch (type) {
    'medication' => 'Medication',
    'laboratory' => 'Laboratory',
    'imaging' => 'Imaging',
    'procedure' => 'Procedures',
    'blood_product' => 'Blood products',
    'diet' => 'Diet',
    'nursing' => 'Nursing',
    _ => type,
  };

  static String _statusLabel(String status) => switch (status) {
    'pending' => 'Pending',
    'active' => 'Active',
    'in_progress' => 'In progress',
    'on_hold' => 'On hold',
    'completed' => 'Completed',
    'cancelled' => 'Cancelled',
    _ => status,
  };

  static String _priorityLabel(String priority) => switch (priority) {
    'routine' => 'Routine',
    'urgent' => 'Urgent',
    'stat' => 'STAT',
    _ => priority,
  };

  Widget _premiumEntry() => ListView(
    key: const ValueKey('p23d-orders-entry'),
    padding: const EdgeInsets.all(16),
    children: [
      Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ClinicalOrderPanel(title: 'Find a patient', children: [
            const Text('Select a patient to view server-owned clinical orders.'),
            const SizedBox(height: 8),
            const Text('No clinic-wide list or offline clinical-order cache is used.'),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              key: const ValueKey('win07-orders-pick-patient'),
              onPressed: () => unawaited(_pickPatient()),
              icon: const Icon(Icons.search),
              label: const Text('Find patient'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('p23d-orders-patient-id'),
              controller: _patientInput,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Patient ID'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('p23d-orders-open-patient'),
              onPressed: _openPatient,
              child: const Text('View patient orders'),
            ),
            if (_message != null)
              Text(_message!, key: const ValueKey('p23d-orders-message')),
          ]),
        ),
      ),
    ],
  );

  List<Widget> _workflowLinks(BuildContext context) => [
    if (widget.onImagingRequested != null)
      OutlinedButton(
        key: const ValueKey('p23d-b-open-imaging'),
        onPressed: () => unawaited(_openWorkflow(widget.onImagingRequested!)),
        child: const Text('Manage imaging orders'),
      ),
    if (widget.onProcedureRequested != null)
      OutlinedButton(
        key: const ValueKey('p23d-b-open-procedures'),
        onPressed: () => unawaited(_openWorkflow(widget.onProcedureRequested!)),
        child: const Text('Manage procedure orders'),
      ),
    if (widget.onDietRequested != null)
      OutlinedButton(
        key: const ValueKey('p23d-c-open-diets'),
        onPressed: () => unawaited(_openWorkflow(widget.onDietRequested!)),
        child: const Text('Manage diet orders'),
      ),
    if (widget.onNursingRequested != null)
      OutlinedButton(
        key: const ValueKey('p23d-c-open-nursing'),
        onPressed: () => unawaited(_openWorkflow(widget.onNursingRequested!)),
        child: const Text('Manage nursing orders'),
      ),
    if (widget.onBloodRequested != null)
      OutlinedButton(
        key: const ValueKey('p23d-d-open-blood-products'),
        onPressed: () => unawaited(_openWorkflow(widget.onBloodRequested!)),
        child: const Text('Manage blood-product orders'),
      ),
    if (_orderingDoctor && GoRouter.maybeOf(context) != null)
      OutlinedButton.icon(
        key: const ValueKey('clinical-orders-prescriptions'),
        onPressed: () => unawaited(_openWorkflow((_) async {
          if (mounted && widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes) {
            await this.context.push<void>('/patients/prescription-entry');
          }
        })),
        icon: const Icon(Icons.medication_outlined),
        label: const Text('Prescriptions'),
      ),
  ];

  Widget _filters() => LayoutBuilder(builder: (context, constraints) {
    final width = constraints.maxWidth;
    final controlWidth = width >= 600 ? 185.0 : width;
    return Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(width: controlWidth, child: DropdownButton<String>(
        key: const ValueKey('p23d-orders-type'),
        isExpanded: true,
        value: _type ?? 'all',
        items: [
          const DropdownMenuItem(value: 'all', child: Text('All order types')),
          for (final type in ClinicalOrderSummary.allowedTypes)
            DropdownMenuItem(value: type, child: Text(_typeLabel(type))),
        ],
        onChanged: (value) => _filter(type: value == 'all' ? null : value, status: _status),
      )),
      SizedBox(width: controlWidth, child: DropdownButton<String>(
        key: const ValueKey('p23d-orders-status'),
        isExpanded: true,
        value: _status ?? 'all',
        items: [
          const DropdownMenuItem(value: 'all', child: Text('All statuses')),
          for (final status in ClinicalOrderSummary.allowedStatuses)
            DropdownMenuItem(value: status, child: Text(_statusLabel(status))),
        ],
        onChanged: (value) => _filter(type: _type, status: value == 'all' ? null : value),
      )),
      OutlinedButton.icon(
        key: const ValueKey('p23d-orders-refresh'),
        onPressed: () => unawaited(_load()),
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh from server'),
      ),
    ]);
  });

  List<Widget> _rowLinks(BuildContext context, ClinicalOrderSummary item) => [
    if (rad01F3Staged && _orderingDoctor && GoRouter.maybeOf(context) != null && item.orderType == 'imaging' &&
        item.sourceEntityType == 'ImagingOrder')
      TextButton(
        onPressed: () {
          if (_currentOrder(item)) {
            context.push<void>('/rad01-f3/patient/${item.patientId}/order/${item.sourceEntityId}');
          }
        },
        child: const Text('Review staged imaging'),
      ),
    if (item.consultationId != null && widget.onConsultationSelected != null)
      TextButton(
        key: ValueKey('p23d-linked-consultation-${item.sourceEntityId}'),
        onPressed: () {
          if (_currentOrder(item)) {
            widget.onConsultationSelected!(item.patientId, item.consultationId!);
          }
        },
        child: const Text('View linked consultation'),
      ),
  ];

  Widget _identity(ClinicalOrderSummary item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(item.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text(_typeLabel(item.orderType), style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
    ],
  );

  Widget _orderRow(BuildContext context, ClinicalOrderSummary item, bool table) {
    final selected = identical(_selectedOrder, item);
    final links = _rowLinks(context, item);
    return Material(
      color: selected ? workspaceTone(context, PremiumWorkspacePalette.selection) : workspaceTone(context, PremiumWorkspacePalette.panel),
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        key: ValueKey('p23d-order-${item.orderType}-${item.sourceEntityId}'),
        borderRadius: BorderRadius.circular(6),
        onTap: () => _selectOrder(item),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: selected ? workspaceTone(context, PremiumWorkspacePalette.mint) : workspaceTone(context, PremiumWorkspacePalette.border)),
            borderRadius: BorderRadius.circular(6),
          ),
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (table)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(flex: 3, child: _identity(item)),
                Expanded(flex: 2, child: Text('#${item.sourceEntityId}')),
                Expanded(flex: 2, child: ClinicalOrderTag(_priorityLabel(item.priority))),
                Expanded(flex: 2, child: ClinicalOrderTag(_statusLabel(item.status))),
                Expanded(flex: 3, child: Text(item.orderedAt, style: const TextStyle(fontSize: 12))),
              ])
            else ...[
              _identity(item),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('Source #${item.sourceEntityId}'),
                ClinicalOrderTag(_priorityLabel(item.priority)),
                ClinicalOrderTag(_statusLabel(item.status)),
              ]),
              const SizedBox(height: 8),
              Text('Ordered: ${item.orderedAt}'),
            ],
            if (item.admissionId != null || links.isNotEmpty)
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (item.admissionId != null) Text('Admission #${item.admissionId}'),
                ...links,
              ]),
          ]),
        ),
      ),
    );
  }

  List<Widget> _detailFields(ClinicalOrderSummary? item) =>
    item == null ? const [
      Text('Choose an order to inspect the current patient-scoped server summary.'),
    ] : [
      Text(item.displayName, key: const ValueKey('clinical-orders-selected-name'),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        ClinicalOrderTag(_priorityLabel(item.priority)),
        ClinicalOrderTag(_statusLabel(item.status)),
      ]),
      const SizedBox(height: 12),
      const Divider(),
      ClinicalOrderField('Patient ID', '#${item.patientId}'),
      ClinicalOrderField('Source record', '${item.sourceEntityType} #${item.sourceEntityId}'),
      ClinicalOrderField('Source status', item.sourceStatus),
      ClinicalOrderField('Ordered by staff', '#${item.orderedByStaffId}'),
      ClinicalOrderField('Ordered', item.orderedAt),
      ClinicalOrderField('Admission', item.admissionId?.toString()),
      ClinicalOrderField('Consultation', item.consultationId?.toString()),
      const Divider(),
      ClinicalOrderField('Instructions', item.instructions),
      ClinicalOrderField('Scheduled', item.scheduledAt),
      ClinicalOrderField('Due', item.dueAt),
      ClinicalOrderField('Completed', item.completedAt),
      ClinicalOrderField('Cancelled', item.cancelledAt),
      const SizedBox(height: 8),
      const Text('Read-only summary. Clinical actions require the separate authorized workflow.'),
    ];

  Widget _detail(ClinicalOrderSummary? item) => ClinicalOrderPanel(
    key: const ValueKey('clinical-orders-inspector'),
    title: item == null ? 'No order selected' : 'Selected order',
    children: _detailFields(item),
  );

  Widget _ledger(BuildContext context, List<ClinicalOrderSummary> rows, bool wide) =>
      ClinicalOrderPanel(
        title: 'Orders',
        children: [
          Text('Orders: ${_timeline?.total ?? 0} · server results'),
          const SizedBox(height: 8),
          _filters(),
          const SizedBox(height: 16),
          LayoutBuilder(builder: (context, constraints) {
            final table = constraints.maxWidth >= 720;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (rows.isEmpty) const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Text('No clinical orders found for this patient.'),
              ),
              if (table && rows.isNotEmpty)
                _tableHeader(),
              for (final item in rows) ...[
                _orderRow(context, item, table),
                const SizedBox(height: 8),
                if (!wide && identical(_selectedOrder, item)) ...[
                  _detail(item),
                  const SizedBox(height: 12),
                ],
              ],
            ]);
          }),
        ],
      );

  Widget _tableHeader() => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Row(children: [
      Expanded(flex: 3, child: Text('Order / Type')),
      Expanded(flex: 2, child: Text('Source ID')),
      Expanded(flex: 2, child: Text('Priority')),
      Expanded(flex: 2, child: Text('Status')),
      Expanded(flex: 3, child: Text('Ordered')),
    ]),
  );

  void _goToOrderPage(int start) {
    if (!mounted || _loading || !_authorized ||
        !widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes ||
        start < 0 || start >= (_timeline?.items.length ?? 0)) {
      return;
    }
    setState(() {
      _pageAnchor = start;
      _selectedOrder = null;
    });
  }

  Widget _pageFooter({
    required int start, required int end, required int total,
    required int capacity,
  }) => SizedBox(
    height: 48,
    child: Row(children: [
      Expanded(child: Text(
        total == 0 ? '0 orders' : '${start + 1}–$end of $total orders',
        key: const ValueKey('clinical-orders-page-range'),
        style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.secondaryInk)),
      )),
      IconButton(
        key: const ValueKey('clinical-orders-prev-page'),
        tooltip: 'Previous page',
        onPressed: start > 0 ? () => _goToOrderPage(start - capacity) : null,
        icon: const Icon(Icons.chevron_left),
      ),
      Text('${total == 0 ? 0 : start ~/ capacity + 1} / ${(total + capacity - 1) ~/ capacity}'),
      IconButton(
        key: const ValueKey('clinical-orders-next-page'),
        tooltip: 'Next page',
        onPressed: end < total ? () => _goToOrderPage(end) : null,
        icon: const Icon(Icons.chevron_right),
      ),
    ]),
  );

  /// Pagination is over this verified server result only, never a new
  /// transport or a reordering of the underlying clinical timeline.
  Widget _desktopLedger(List<ClinicalOrderSummary> rows) =>
    ClinicalOrderPanel(
      key: const ValueKey('clinical-orders-ledger-panel'),
      expand: !finalWorkspacePolishStaged,
      title: 'Orders',
      children: [
        Text('Orders: ${_timeline?.total ?? 0} · server results'),
        const SizedBox(height: 8),
        _filters(),
        const SizedBox(height: 12),
        Flexible(fit: workspacePanelFit, child: LayoutBuilder(builder: (context, constraints) {
          final table = constraints.maxWidth >= 720;
          final hasLinks = widget.onConsultationSelected != null ||
              (rad01F3Staged && _orderingDoctor && GoRouter.maybeOf(context) != null);
          // A readable row budget adapts to the actual available list
          // viewport. Long source names or linked actions may wrap; the
          // page remains independently scrollable rather than clipped.
          final hasAdmission = rows.any((item) => item.admissionId != null);
          final scale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 2.0);
          final rowBudget = ((table ? 78.0 : 128.0) +
              (hasAdmission ? 20.0 : 0.0) + (hasLinks ? 36.0 : 0.0)) * scale;
          final headerBudget = table && rows.isNotEmpty ? 38.0 : 0.0;
          final capacity = ((constraints.maxHeight - 49 - headerBudget) / rowBudget)
              .floor().clamp(1, 50).toInt();
          final anchor = rows.isEmpty ? 0 : _pageAnchor.clamp(0, rows.length - 1).toInt();
          final start = anchor ~/ capacity * capacity;
          final end = (start + capacity).clamp(0, rows.length).toInt();
          return Column(
            mainAxisSize: workspacePanelAxis(true),
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (table && rows.isNotEmpty) _tableHeader(),
            Flexible(fit: workspacePanelFit, child: ListView(
              shrinkWrap: finalWorkspacePolishStaged,
              key: ValueKey('clinical-orders-page-$start-$capacity'),
              primary: false,
              padding: EdgeInsets.zero,
              children: [
                if (rows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text('No clinical orders found for this patient.'),
                  ),
                for (final item in rows.sublist(start, end)) ...[
                  _orderRow(context, item, table),
                  const SizedBox(height: 8),
                ],
              ],
            )),
            const Divider(height: 1),
            _pageFooter(start: start, end: end, total: rows.length, capacity: capacity),
          ]);
        })),
      ],
    );

  Widget _desktopInspector(ClinicalOrderSummary? selected, List<Widget> links) =>
    ClinicalOrderPanel(
      key: const ValueKey('clinical-orders-inspector'),
      expand: !finalWorkspacePolishStaged,
      title: selected == null ? 'No order selected' : 'Selected order',
      children: [
        Flexible(fit: workspacePanelFit, child: ListView(
          shrinkWrap: finalWorkspacePolishStaged,
          key: ValueKey('clinical-orders-detail-${selected?.orderType}-${selected?.sourceEntityId}'),
          primary: false,
          padding: EdgeInsets.zero,
          children: [
            ..._detailFields(selected),
            if (links.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 8),
              const Text('Linked workflows', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              for (final link in links) Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: link,
              ),
            ],
          ],
        )),
      ],
    );

  Widget _premiumOrders(BuildContext context, BoxConstraints constraints) {
    final rows = _timeline?.items ?? const <ClinicalOrderSummary>[];
    final selected = _selectedOrder;
    final width = constraints.maxWidth;
    final wide = width >= 1100 && constraints.hasBoundedHeight &&
        constraints.maxHeight >= 620 && MediaQuery.textScalerOf(context).scale(14) <= 20;
    final links = _workflowLinks(context);
    final patient = ClinicalOrderPanel(children: [
      Text('Patient #${widget.patientId} — unified clinical orders',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      const Text('Read-only online orders. No clinical action is submitted here.'),
    ]);
    if (wide) {
      return Padding(
        key: const ValueKey('p23d-orders-loaded'),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          patient,
          const SizedBox(height: 16),
          Expanded(child: Row(
            key: const ValueKey('clinical-orders-wide-ledger'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: workspaceContentPanel(_desktopLedger(rows))),
              const SizedBox(width: 16),
              SizedBox(width: width >= 1440 ? 380 : 325,
                  child: workspaceContentPanel(_desktopInspector(selected, links))),
            ],
          )),
        ]),
      );
    }
    return ListView(
      key: const ValueKey('p23d-orders-loaded'),
      padding: const EdgeInsets.all(16),
      children: [
        patient,
        if (links.isNotEmpty) ...[
          const SizedBox(height: 12),
          ClinicalOrderPanel(title: 'Linked workflows', children: [
            Wrap(spacing: 8, runSpacing: 8, children: links),
          ]),
        ],
        const SizedBox(height: 16),
        _ledger(context, rows, false),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return clinicalOrdersTheme(Scaffold(
      appBar: AppBar(title: const Text('Clinical orders')),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(
                key: ValueKey('p23d-orders-loading'),
              ),
            )
          : !_authorized
          ? Center(
              child: Text(
                _message ?? 'Clinical orders access unavailable.',
                key: const ValueKey('p23d-orders-unavailable'),
              ),
            )
          : clinicalOrdersWorkspaceStaged
          ? LayoutBuilder(builder: (context, constraints) =>
              widget.patientId == null
                  ? _premiumEntry()
                  : _premiumOrders(context, constraints))
          : widget.patientId == null
          ? ListView(
              key: const ValueKey('p23d-orders-entry'),
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Select a patient to view server-owned clinical orders.',
                ),
                const Text(
                  'No clinic-wide list or offline clinical-order cache is used.',
                ),
                OutlinedButton.icon(
                  key: const ValueKey('win07-orders-pick-patient'),
                  onPressed: () => unawaited(_pickPatient()),
                  icon: const Icon(Icons.search),
                  label: const Text('Find patient'),
                ),
                TextField(
                  key: const ValueKey('p23d-orders-patient-id'),
                  controller: _patientInput,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Patient ID'),
                ),
                FilledButton(
                  key: const ValueKey('p23d-orders-open-patient'),
                  onPressed: _openPatient,
                  child: const Text('View patient orders'),
                ),
                if (_message != null)
                  Text(_message!, key: const ValueKey('p23d-orders-message')),
              ],
            )
          : ListView(
              key: const ValueKey('p23d-orders-loaded'),
              padding: const EdgeInsets.all(16),
              children: [
                Text('Patient #${widget.patientId} — unified clinical orders'),
                const Text(
                  'Read-only online orders. No clinical action is submitted here.',
                ),
                if (widget.onBloodRequested != null)
                  OutlinedButton(
                    key: const ValueKey('p23d-d-open-blood-products'),
                    onPressed: () =>
                        unawaited(_openWorkflow(widget.onBloodRequested!)),
                    child: const Text('Manage blood-product orders'),
                  ),
                if (widget.onDietRequested != null)
                  OutlinedButton(
                    key: const ValueKey('p23d-c-open-diets'),
                    onPressed: () =>
                        unawaited(_openWorkflow(widget.onDietRequested!)),
                    child: const Text('Manage diet orders'),
                  ),
                if (widget.onNursingRequested != null)
                  OutlinedButton(
                    key: const ValueKey('p23d-c-open-nursing'),
                    onPressed: () =>
                        unawaited(_openWorkflow(widget.onNursingRequested!)),
                    child: const Text('Manage nursing orders'),
                  ),
                if (widget.onImagingRequested != null)
                  OutlinedButton(
                    key: const ValueKey('p23d-b-open-imaging'),
                    onPressed: () =>
                        unawaited(_openWorkflow(widget.onImagingRequested!)),
                    child: const Text('Manage imaging orders'),
                  ),
                if (widget.onProcedureRequested != null)
                  OutlinedButton(
                    key: const ValueKey('p23d-b-open-procedures'),
                    onPressed: () =>
                        unawaited(_openWorkflow(widget.onProcedureRequested!)),
                    child: const Text('Manage procedure orders'),
                  ),
                DropdownButton<String>(
                  key: const ValueKey('p23d-orders-type'),
                  value: _type ?? 'all',
                  items: const [
                    DropdownMenuItem(
                      value: 'all',
                      child: Text('All order types'),
                    ),
                    DropdownMenuItem(
                      value: 'medication',
                      child: Text('Medication'),
                    ),
                    DropdownMenuItem(
                      value: 'laboratory',
                      child: Text('Laboratory'),
                    ),
                    DropdownMenuItem(value: 'imaging', child: Text('Imaging')),
                    DropdownMenuItem(
                      value: 'procedure',
                      child: Text('Procedures'),
                    ),
                    DropdownMenuItem(
                      value: 'blood_product',
                      child: Text('Blood products'),
                    ),
                    DropdownMenuItem(value: 'diet', child: Text('Diet')),
                    DropdownMenuItem(value: 'nursing', child: Text('Nursing')),
                  ],
                  onChanged: (value) => _filter(
                    type: value == 'all' ? null : value,
                    status: _status,
                  ),
                ),
                DropdownButton<String>(
                  key: const ValueKey('p23d-orders-status'),
                  value: _status ?? 'all',
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All statuses')),
                    DropdownMenuItem(value: 'pending', child: Text('Pending')),
                    DropdownMenuItem(value: 'active', child: Text('Active')),
                    DropdownMenuItem(
                      value: 'in_progress',
                      child: Text('In progress'),
                    ),
                    DropdownMenuItem(value: 'on_hold', child: Text('On hold')),
                    DropdownMenuItem(
                      value: 'completed',
                      child: Text('Completed'),
                    ),
                    DropdownMenuItem(
                      value: 'cancelled',
                      child: Text('Cancelled'),
                    ),
                  ],
                  onChanged: (value) => _filter(
                    type: _type,
                    status: value == 'all' ? null : value,
                  ),
                ),
                OutlinedButton(
                  key: const ValueKey('p23d-orders-refresh'),
                  onPressed: () => unawaited(_load()),
                  child: const Text('Refresh from server'),
                ),
                Text('Orders: ${_timeline?.total ?? 0}'),
                if (_timeline?.items.isEmpty ?? true)
                  const Text('No clinical orders found for this patient.'),
                for (final item
                    in _timeline?.items ?? const <ClinicalOrderSummary>[])
                  Card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          key: ValueKey(
                            'p23d-order-${item.orderType}-${item.sourceEntityId}',
                          ),
                          title: Text(item.displayName),
                          subtitle: Text(
                            '${item.orderType} · ${item.status} · ${item.priority}',
                          ),
                        ),
                        if (rad01F3Staged && _orderingDoctor && item.orderType == 'imaging' &&
                            item.sourceEntityType == 'ImagingOrder')
                          TextButton(onPressed:() => context.push<void>(
                            '/rad01-f3/patient/${item.patientId}/order/${item.sourceEntityId}'),
                            child:const Text('Review staged imaging')),
                        if (item.admissionId != null)
                          Text('Admission #${item.admissionId}'),
                        if (item.consultationId != null &&
                            widget.onConsultationSelected != null)
                          TextButton(
                            key: ValueKey(
                              'p23d-linked-consultation-${item.sourceEntityId}',
                            ),
                            onPressed: () {
                              if (widget
                                  .dataSource
                                  .sessionNavigationGuard
                                  .canAccessProtectedRoutes) {
                                widget.onConsultationSelected!(
                                  item.patientId,
                                  item.consultationId!,
                                );
                              }
                            },
                            child: const Text('View linked consultation'),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    ));
  }
}
