import 'package:clinic_system_pro/presentation/widgets/workspace_loaded_pager.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'dart:async';
import 'package:clinic_system_pro/core/networking/role_gap_lab_policy.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'role_gap_lab_workspace.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/lab/data/lab_order_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/lab/data/models/lab_order_read.dart';

import '../data/lab_result_finalization_remote_data_source.dart';
import '../../p23h_navigation/p23h_clinical_action_hub.dart';

import 'lab_workspace_theme.dart';
export 'lab_workspace_theme.dart' show laboratoryWorkspaceUiStaged;

part 'lab_workspace_layout.dart';

// P23H.S04A: standalone read-only laboratory workspace; no router mutation.
class LabPatientOrdersScreen extends StatefulWidget {
  const LabPatientOrdersScreen({
    super.key,
    required this.patientId,
    required this.dataSource,
    this.pageSize = 20,
    this.onOpenRelease,
    this.onClinicalAction,
  }) : assert(patientId > 0),
       assert(pageSize > 0 && pageSize <= 100);

  final int patientId;
  final LabOrderReadRemoteDataSource dataSource;
  final int pageSize;
  final Future<void> Function(int)? onOpenRelease;
  final Future<void> Function(P23HClinicalActionIntent)? onClinicalAction;

  @override
  State<LabPatientOrdersScreen> createState() => _LabPatientOrdersScreenState();
}

class _LabPatientOrdersScreenState extends State<LabPatientOrdersScreen> {
  List<LabPatientOrder> _orders = const [];
  int? _total;
  int _page = 0;
  static const _displaySize = 6;
  int _displayPage = 0;
  bool get _pagedLab => finalWorkspacePolishStaged && laboratoryWorkspaceUiStaged;

  void _clearPageSelection() {
    _detail = null;
    _detailError = null;
    _canRelease = false;
    _canSpecimen = false;
    _workspaceEvidence = null;
    _technician = false;
    _selectedItem = null;
  }

  void _moveLabPage(int next) {
    if (!_pagedLab || !_idle || _error != null) {
      return;
    }
    setState(() {
      _clearPageSelection();
      _displayPage = LoadedWorkspacePage(
        _labVisibleOrders(), next, _displaySize).index;
    });
  }

  Future<void> _fetchLabPage() async {
    if (!_idle || _error != null || _total == null ||
        _orders.length >= _total!) {
      return;
    }
    final before = _labVisibleOrders().length;
    final generation = _generation + 1;
    setState(_clearPageSelection);
    await _load(more: true);
    if (mounted && _generation == generation && _idle && _error == null &&
        _labVisibleOrders().length > before) {
      _moveLabPage(before ~/ _displaySize);
    }
  }
  int _generation = 0;
  bool _loading = false;
  bool _detailLoading = false;
  String? _error;
  String? _detailError;
  LabPatientOrder? _detail;
  bool _canRelease = false;
  bool _canSpecimen = false;
  LabResultOrderEvidence? _workspaceEvidence;
  bool _technician = false;
  bool _actionBusy = false;
  int? _selectedItem;
  String _query = '';
  LabOrderStatus? _filter;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  @override
  void didUpdateWidget(covariant LabPatientOrdersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.patientId == widget.patientId &&
        identical(oldWidget.dataSource, widget.dataSource) &&
        oldWidget.pageSize == widget.pageSize) {
      return;
    }
    oldWidget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    _generation++;
    _clear();
    _loading = false;
    _error = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_load());
      }
    });
  }

  @override
  void dispose() {
    _generation++;
    _search.dispose();
    widget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    super.dispose();
  }

  void _clear() {
    _orders = const [];
    _total = null;
    _page = 0;
    _displayPage = 0;
    _detail = null;
    _detailLoading = false;
    _detailError = null;
    _canRelease = false;
    _canSpecimen = false;
    _workspaceEvidence = null;
    _technician = false;
    _actionBusy = false;
    _selectedItem = null;
    _query = '';
    _filter = null;
    _search.clear();
  }

  void _sessionChanged() {
    if (!mounted) {
      return;
    }
    _generation++;
    final available =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    setState(() {
      _clear();
      _loading = false;
      _error = available ? null : 'Session unavailable. Lab records cleared.';
    });
    if (available) {
      unawaited(_load());
    }
  }

  bool _current(
    int generation,
    int revision,
    int patientId,
    LabOrderReadRemoteDataSource source,
  ) =>
      mounted &&
      _generation == generation &&
      widget.patientId == patientId &&
      identical(widget.dataSource, source) &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  Future<void> _load({bool more = false}) async {
    if (_loading || (laboratoryWorkspaceUiStaged && (_detailLoading || _actionBusy)) || (more && (_total == null || _orders.length >= _total!))) {
      return;
    }
    final source = widget.dataSource;
    final guard = source.sessionNavigationGuard;
    if (!guard.canAccessProtectedRoutes) {
      setState(() {
        _generation++;
        _clear();
        _error = 'Session unavailable. Lab records cleared.';
      });
      return;
    }
    final revision = guard.revision;
    final patientId = widget.patientId;
    final generation = ++_generation;
    final page = more ? _page + 1 : 1;
    setState(() {
      if (!more) {
        _clear();
      }
      _loading = true;
      _error = null;
    });
    try {
      final result = await source.fetchPatientOrders(
        patientId: patientId,
        page: page,
        perPage: widget.pageSize,
      );
      if (!_current(generation, revision, patientId, source)) {
        return;
      }
      final merged = more
          ? <LabPatientOrder>[..._orders, ...result.items]
          : <LabPatientOrder>[...result.items];
      if ((more && _total != result.total) ||
          merged.length > result.total ||
          merged.map((item) => item.id).toSet().length != merged.length) {
        throw const FormatException('Inconsistent laboratory order pages.');
      }
      setState(() {
        _orders = List<LabPatientOrder>.unmodifiable(merged);
        _page = result.page;
        _total = result.total;
        _loading = false;
      });
    } catch (error) {
      if (!_current(generation, revision, patientId, source)) {
        return;
      }
      setState(() {
        _clear();
        _loading = false;
        _error = _message(error);
      });
    }
  }

  Future<void> _loadDetail(int orderId) async {
    if (_loading || _detailLoading || _actionBusy || _total == null) {
      return;
    }
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final patientId = widget.patientId;
    final generation = ++_generation;
    setState(() {
      _detail = null;
      _detailError = null;
      _detailLoading = true;
      _canRelease = false;
      _canSpecimen = false;
      _technician = false;
      _workspaceEvidence = null;
      _selectedItem = null;
    });
    try {
      var value = await source.fetchOrder(
        patientId: patientId,
        orderId: orderId,
      );
      if (!_current(generation, revision, patientId, source)) {
        return;
      }
      if (!_orders.any((order) => order.id == value.id)) {
        throw const FormatException('Lab detail is not on the loaded page.');
      }
      var canRelease = false;
      if (!value.administrativeOnly && widget.onOpenRelease != null && value.status == LabOrderStatus.completed) {
        final state = await source.loadSession();
        final actor = state.session;
        canRelease = state.disposition == AuthSessionDisposition.ready &&
            actor != null && actor.clinicContextId == value.clinicId &&
            const {'doctor', 'lab_technician'}.contains(actor.role);
      }
      var canSpecimen = false;
      if (roleGapLabStaged && !value.administrativeOnly) {
        final state = await source.loadSession();
        final actor = state.session;
        canSpecimen = state.disposition == AuthSessionDisposition.ready && actor != null && actor.clinicContextId == value.clinicId && actor.role.trim().toLowerCase() == 'lab_technician';
      }
      LabResultOrderEvidence? evidence;
      var technician = false;
      if (laboratoryWorkspaceUiStaged && !value.administrativeOnly) {
        final state = await source.loadSession();
        final actor = state.session;
        technician = state.disposition == AuthSessionDisposition.ready &&
            actor != null && actor.clinicContextId == value.clinicId &&
            actor.role.trim().toLowerCase() == 'lab_technician';
        if (!_current(generation, revision, patientId, source)) {
          return;
        }
        if (technician && widget.onClinicalAction != null) {
          evidence = await LabResultFinalizationRemoteDataSource(reader: source)
              .readWorkspaceEvidence(patientId: patientId, orderId: orderId);
          value = evidence.order;
          canRelease = value.status == LabOrderStatus.completed &&
              widget.onOpenRelease != null;
        }
      }
      if (!_current(generation, revision, patientId, source)) {
        return;
      }
      setState(() {
        _workspaceEvidence = evidence;
        _technician = technician;
        _detailLoading = false;
        _detail = value;
        _canRelease = canRelease;
        _canSpecimen = canSpecimen;
      });
    } catch (error) {
      if (!_current(generation, revision, patientId, source)) {
        return;
      }
      setState(() {
        _detail = null;
        _detailLoading = false;
        _detailError = _message(error);
      });
    }
  }

  String _message(Object error) {
    if (error is LabReadSessionUnavailable) {
      return 'Session unavailable. Lab records cleared.';
    }
    if (error is ApiException &&
        const <int>{401, 403, 404, 422}.contains(error.statusCode)) {
      return 'Laboratory records are unavailable or access was denied.';
    }
    return 'Laboratory data could not be verified. Retry online.';
  }

  String _status(LabOrderStatus status) => switch (status) {
    LabOrderStatus.ordered => 'Ordered',
    LabOrderStatus.sampleCollected => 'Sample collected',
    LabOrderStatus.inProgress => 'In progress',
    LabOrderStatus.completed => 'Completed',
    LabOrderStatus.cancelled => 'Cancelled',
  };

  Widget _order(LabPatientOrder order, {bool detail = false}) {
    return Padding(
      key: ValueKey(
        detail ? 'lab-detail-${order.id}' : 'lab-order-${order.id}',
      ),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Lab order #${order.id}'),
          Text('Status: ${_status(order.status)}'),
          Text('Recorded: ${order.createdAt}'),
          if (order.administrativeOnly) ...[
            const Text('Administrative status only. Results and clinical notes are restricted.'),
            Text('Ordered by staff #${order.orderedById}'),
            for (final entry in order.administrativeStaff.entries)
              Text('${entry.key.replaceAll("_id", "").replaceAll("_", " ")}: staff #${entry.value}'),
            for (final entry in order.administrativeMilestones.entries)
              Text('${entry.key.replaceAll("_", " ")}: ${entry.value}'),
          ],
          for (final item in order.items) ...[
            Text('Test: ${item.test?.name ?? 'Test #${item.testId}'}'),
            if (item.resultValue != null)
              Text('Recorded result: ${item.resultValue}'),
            if (item.flag == LabResultFlag.normal)
              const Text('Result flag: Normal'),
            if (item.flag == LabResultFlag.abnormal)
              const Text('Result flag: Abnormal'),
            if (item.flag == LabResultFlag.critical)
              const Text(
                'CRITICAL RESULT — clinical review required; no acknowledgement recorded here.',
                key: ValueKey('lab-critical-result'),
              ),
            if (item.resultNotes != null)
              Text('Lab notes: ${item.resultNotes}'),
          ],
          if (!detail)
            TextButton(
              key: ValueKey('lab-view-detail-${order.id}'),
              onPressed: () => unawaited(_loadDetail(order.id)),
              child: const Text('Recheck order from server'),
            ),
          const Divider(),
        ],
      ),
    );
  }

  bool get _idle => !_loading && !_detailLoading && !_actionBusy &&
      widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;

  void _chooseItem(int? item) {
    if (!_idle || (item != null &&
        !(_detail?.items.any((row) => row.id == item) ?? false))) {
      return;
    }
    setState(() => _selectedItem = item);
  }

  void _changeQuery(String value) => setState(() {
    _query = value;
    if (_pagedLab) {
      _displayPage = 0;
      _clearPageSelection();
    }
  });
  void _changeFilter(LabOrderStatus? value) => setState(() {
    _filter = value;
    if (_pagedLab) {
      _displayPage = 0;
      _clearPageSelection();
    }
  });

  // The existing clinical action route owns scoped, one-shot adapters. This
  // screen only proposes a reviewed order/item, and never sends a POST.
  bool _eligible(P23HClinicalActionKind kind) {
    final e = _workspaceEvidence;
    final d = _detail;
    if (!_idle || !_technician || widget.onClinicalAction == null ||
        e == null || d == null || d.administrativeOnly ||
        e.order.id != d.id || e.order.patientId != widget.patientId) {
      return false;
    }
    final collected = e.collectedById != null && e.collectedAt != null;
    final processed = e.processedById != null && e.processedAt != null;
    final verified = e.verifiedById != null && e.verifiedAt != null;
    final inProgress = d.status == LabOrderStatus.inProgress;
    final sampleCollected = d.status == LabOrderStatus.sampleCollected;
    return switch (kind) {
      P23HClinicalActionKind.collectSample =>
        !roleGapLabStaged && d.status == LabOrderStatus.ordered && !collected,
      P23HClinicalActionKind.linkEquipment =>
        sampleCollected && collected && !processed,
      P23HClinicalActionKind.processSample =>
        (sampleCollected || inProgress) && collected && !processed,
      P23HClinicalActionKind.enterResult =>
        inProgress && collected && processed && !verified &&
            _selectedItem != null && e.items.containsKey(_selectedItem),
      P23HClinicalActionKind.verifyResults =>
        inProgress && collected && processed && !verified && e.allResulted,
      P23HClinicalActionKind.completeLabOrder =>
        inProgress && collected && processed && verified && e.allResulted,
      _ => false,
    };
  }

  Future<void> _visit(Future<void> Function() open) async {
    if (!_idle || _detail == null) {
      return;
    }
    final source = widget.dataSource;
    final patient = widget.patientId;
    final order = _detail!.id;
    final revision = source.sessionNavigationGuard.revision;
    final generation = _generation;
    setState(() => _actionBusy = true);
    try {
      await open();
    } on Object {
      // On return, re-read the exact order. Never retry a clinical action.
    } finally {
      if (_current(generation, revision, patient, source)) {
        setState(() => _actionBusy = false);
        await _loadDetail(order);
      }
    }
  }

  void _openClinical(P23HClinicalActionKind kind) {
    if (!_eligible(kind)) {
      return;
    }
    final intent = P23HClinicalActionIntent(
      kind: kind,
      patientId: widget.patientId,
      orderId: _detail!.id,
      orderItemId: kind == P23HClinicalActionKind.enterResult
          ? _selectedItem : null,
    );
    if (intent.isValid) {
      unawaited(_visit(() => widget.onClinicalAction!(intent)));
    }
  }

  void _openSpecimen() {
    if (!_canSpecimen || !roleGapLabStaged || !_idle || _detail == null) {
      return;
    }
    final order = _detail!;
    final source = widget.dataSource;
    unawaited(_visit(() async {
      await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => RoleGapLabWorkspace(
        read: ClinicChatReadRemoteDataSource(apiClient: source.apiClient,
          loadSession: source.loadSession,
          sessionNavigationGuard: source.sessionNavigationGuard),
        order: order),
      ));
    }));
  }

  void _openRelease() {
    if (_canRelease && _idle && widget.onOpenRelease != null && _detail != null) {
      final order = _detail!.id;
      unawaited(_visit(() => widget.onOpenRelease!(order)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final available =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    if (laboratoryWorkspaceUiStaged) {
      return _buildLabWorkspace(context, available);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Patient laboratory orders')),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Backend-recorded lab results only. No clinical action or critical-result acknowledgement is performed here.',
              ),
              if (_error != null)
                Text(_error!, key: const ValueKey('lab-read-error')),
              if (_loading) const CircularProgressIndicator(),
              if (available && !_loading && _total != null)
                Text('Orders: ${_orders.length} of $_total'),
              if (available && _total == 0)
                const Text(
                  'No orders returned. This is not proof of absent lab history.',
                  key: ValueKey('lab-orders-empty'),
                ),
              for (final order in _orders) _order(order),
              if (_detailLoading)
                const CircularProgressIndicator(
                  key: ValueKey('lab-detail-loading'),
                ),
              if (_detailError != null)
                Text(_detailError!, key: const ValueKey('lab-detail-error')),
              if (_detail != null) ...[
                const Text('Refreshed server order detail'),
                _order(_detail!, detail: true),
                if (_canSpecimen && roleGapLabStaged)
                  OutlinedButton(key: const ValueKey('lab-open-specimen-workspace'),onPressed: () {
                    final order = _detail!;
                    final source = widget.dataSource;
                    final revision = source.sessionNavigationGuard.revision;
                    unawaited(Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => RoleGapLabWorkspace(read: ClinicChatReadRemoteDataSource(apiClient: source.apiClient,loadSession: source.loadSession,sessionNavigationGuard: source.sessionNavigationGuard),order: order))).then((_) { if (mounted && identical(widget.dataSource, source) && widget.patientId == order.patientId && source.sessionNavigationGuard.revision == revision && source.sessionNavigationGuard.canAccessProtectedRoutes) { unawaited(_loadDetail(order.id)); } }));
                  },child: const Text('Specimen identity and collection')),
                if (_canRelease && widget.onOpenRelease != null)
                  OutlinedButton(
                    key: const ValueKey('lab-open-patient-release'),
                    onPressed: () => unawaited(widget.onOpenRelease!(_detail!.id)),
                    child: const Text('Review patient release'),
                  ),
              ],
              if (available &&
                  !_loading &&
                  _total != null &&
                  _orders.length < _total!)
                OutlinedButton(
                  key: const ValueKey('lab-orders-load-more'),
                  onPressed: () => unawaited(_load(more: true)),
                  child: const Text('Load more lab orders'),
                ),
              if (available && !_loading)
                OutlinedButton(
                  key: const ValueKey('lab-orders-refresh'),
                  onPressed: () => unawaited(_load()),
                  child: const Text('Refresh lab orders'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
