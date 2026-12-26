import 'package:clinic_system_pro/features/billing/data/billing_patient_selection.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_patient_picker.dart';
import 'package:clinic_system_pro/features/billing/presentation/finance_workspace_layout.dart';
import 'package:clinic_system_pro/features/billing/presentation/role_gap_finance_workspace.dart';
import 'package:clinic_system_pro/core/networking/role_gap_finance_policy.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
// P23I.S09: guarded navigation entry only. Backend owns all write authority.
// Mutation pages have no public GoRouter paths; entry requires this workspace.
import 'dart:async';

import 'package:flutter/material.dart';

import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/models/outstanding_invoice.dart';
import 'package:clinic_system_pro/features/billing/data/billing_invoice_create_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_outstanding_screen.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_invoice_create_screen.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_payment_screen.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_dispatch_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_lifecycle_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/data/ambulance_invoice_link_remote_data_source.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_read_screen.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_workspace_layout.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/operational_ambulance_workspace.dart';
import 'package:clinic_system_pro/features/ambulance/data/operational_ambulance_client.dart';
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_read.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_dispatch_screen.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_lifecycle_screen.dart';
import 'package:clinic_system_pro/features/ambulance/presentation/ambulance_invoice_link_screen.dart';

enum P23IWorkspaceMode { billing, ambulance }

/// A navigation suggestion and verified-session gate, never an RBAC grant.
/// The server and each P23I adapter recheck authority immediately before IO.
class P23IWorkspaceScreen extends StatefulWidget {
  const P23IWorkspaceScreen({
    super.key,
    required this.mode,
    required this.guard,
    required this.loadSession,
    required this.billingReader,
    required this.ambulanceReader,
    required this.invoiceCreationSource,
    required this.paymentSource,
    required this.dispatchSource,
    required this.lifecycleSource,
    required this.invoiceLinkSource,
  });

  final P23IWorkspaceMode mode;
  final SessionNavigationGuard guard;
  final Future<AuthSessionState> Function() loadSession;
  final BillingOutstandingRemoteDataSource billingReader;
  final AmbulanceReadRemoteDataSource ambulanceReader;
  final BillingInvoiceCreateRemoteDataSource Function(int patientId)
  invoiceCreationSource;
  final BillingPaymentRemoteDataSource Function(int invoiceId) paymentSource;
  final AmbulanceDispatchRemoteDataSource Function() dispatchSource;
  final AmbulanceLifecycleRemoteDataSource Function() lifecycleSource;
  final AmbulanceInvoiceLinkRemoteDataSource Function() invoiceLinkSource;

  @override
  State<P23IWorkspaceScreen> createState() => _P23IWorkspaceScreenState();
}

class _P23IWorkspaceScreenState extends State<P23IWorkspaceScreen> {
  static const _ambulanceViewRoles = <String>{
    'admin',
    'ambulance_coordinator',
    'ambulance_dispatcher',
    'driver',
    'paramedic',
    'emt',
  };
  static const _dispatchRoles = <String>{
    'admin',
    'ambulance_coordinator',
    'ambulance_dispatcher',
  };

  String? _role;
  int? _clinicId;
  int _generation = 0;
  int _revision = -1;
  bool _loading = true;
  bool _busy = false;
  String? _message;

  bool get _active =>
      widget.guard.canAccessProtectedRoutes &&
      widget.guard.revision == _revision &&
      _role != null &&
      _clinicId != null &&
      _clinicId! > 0;

  bool get _authorized =>
      _active &&
      (widget.mode == P23IWorkspaceMode.billing
          ? _role == 'accountant'
          : _ambulanceViewRoles.contains(_role));

  @override
  void initState() {
    super.initState();
    widget.guard.addListener(_guardChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant P23IWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.guard, widget.guard)) {
      oldWidget.guard.removeListener(_guardChanged);
      widget.guard.addListener(_guardChanged);
    }
    if (oldWidget.mode != widget.mode ||
        !identical(oldWidget.guard, widget.guard) ||
        !identical(oldWidget.loadSession, widget.loadSession) ||
        (billingPatientSelectorStaged &&
            !identical(oldWidget.billingReader, widget.billingReader))) {
      _busy = false;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.guard.removeListener(_guardChanged);
    super.dispose();
  }

  void _guardChanged() {
    if (!mounted) {
      return;
    }
    _generation++;
    setState(() {
      _role = null;
      _clinicId = null;
      _message = null;
      _busy = false;
      _revision = -1;
      _loading = true;
    });
    if (widget.guard.canAccessProtectedRoutes) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final revision = widget.guard.revision;
    if (!mounted) {
      return;
    }
    setState(() {
      _role = null;
      _clinicId = null;
      _revision = -1;
      _loading = true;
      _message = null;
    });
    if (!widget.guard.canAccessProtectedRoutes) {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
      return;
    }
    try {
      final state = await widget.loadSession();
      if (!mounted ||
          generation != _generation ||
          widget.guard.revision != revision ||
          !widget.guard.canAccessProtectedRoutes) {
        return;
      }
      final session = state.session;
      if (state.disposition != AuthSessionDisposition.ready ||
          session == null ||
          session.userId <= 0 ||
          session.clinicContextId == null ||
          session.clinicContextId! <= 0 ||
          session.accessToken.isEmpty ||
          session.accessToken.trim() != session.accessToken) {
        setState(() => _loading = false);
        return;
      }
      setState(() {
        _role = session.role.trim().toLowerCase();
        _clinicId = session.clinicContextId;
        _revision = revision;
        _loading = false;
      });
    } on Object {
      if (mounted &&
          generation == _generation &&
          widget.guard.revision == revision) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _open(Widget page) async {
    if (_busy) {
      return;
    }
    if (!_active) {
      await _load();
    }
    if (!mounted || !_authorized) {
      if (!mounted) return;
      setState(() => _message = widget.mode == P23IWorkspaceMode.billing
          ? 'Billing workspace authorization required. Verify clinic session.'
          : 'Ambulance workspace authorization required. Verify clinic session.');
      return;
    }
    unawaited(
      Navigator.of(context)
          .push<void>(MaterialPageRoute<void>(builder: (context) => page))
          .then<void>((_) {}),
    );
  }

  Future<void> _createInvoice() async {
    if (!_authorized || _role != 'accountant' || _busy) {
      return;
    }
    if (billingPatientSelectorStaged) {
      await _createInvoiceForPatient();
      return;
    }
    final revision = widget.guard.revision;
    final start = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: const Text('Choose patient for invoice'),
      content: const Text('Select a patient through an existing verified billing record. First-invoice patient selection is not supported by this backend contract.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Search billing records')),
      ],
    ));
    if (!mounted || start != true || !_authorized || _busy || widget.guard.revision != revision) {
      return;
    }
    final source = widget.billingReader;
    final selected = await SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard).choose(
      context, title: 'Find existing billing record by patient or invoice reference',
      path: 'api/v1/billing/selection/invoices', roles: const {'accountant'}, relatedIdField: 'patient_id');
    if (!mounted || selected == null || selected.relatedId == null || !_authorized || _busy || widget.guard.revision != revision || !identical(source, widget.billingReader)) {
      return;
    }
    await _open(BillingInvoiceCreateScreen(source: widget.invoiceCreationSource(selected.relatedId!), patientId: selected.relatedId!));
  }

  Future<void> _createInvoiceForPatient() async {
    final revision = widget.guard.revision;
    final generation = _generation;
    final reader = widget.billingReader;
    bool current() => mounted && _authorized &&
        widget.guard.revision == revision && _generation == generation &&
        identical(widget.billingReader, reader);
    setState(() => _busy = true);
    try {
      final selector = await BillingPatientSelector.begin(reader);
      if (!current() || !mounted) return;
      final selected = await showBillingPatientPicker(context, selector);
      if (!current() || selected == null) return;
      final patient = selected.patient;
      if (patient.clinicId != _clinicId) return;
      final source = widget.invoiceCreationSource(patient.id);
      if (!identical(source.reader, reader)) return;
      setState(() => _busy = false);
      await _open(BillingInvoiceCreateScreen(
        source: source, patientId: patient.id, patientSelection: selected,
      ));
    } on Object {
      if (mounted && current()) {
        // No fallback to the clinical patient directory or guessed identity.
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Billing patient selection unavailable. No invoice started.'),
        ));
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _choosePayment() async {
    if (!_authorized || _role != 'accountant' || _busy) {
      return;
    }
    final revision = widget.guard.revision;
    setState(() => _busy = true);
    try {
      var page = 1;
      const perPage = 20;
      while (mounted && _authorized && widget.guard.revision == revision) {
        final items = await widget.billingReader.fetchOutstanding(
          page: page,
          perPage: perPage,
        );
        if (!mounted || !_authorized || widget.guard.revision != revision) {
          return;
        }
        final selected = await showDialog<Object>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: Text('Outstanding invoices — page $page'),
            children: [
              if (items.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No outstanding invoices on this page.'),
                ),
              ...items.items.map(
                (invoice) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, invoice),
                  child: Text(
                    '${invoice.invoiceNumber} · patient #${invoice.patientId} '
                    '· ${invoice.currency ?? 'currency unavailable'}',
                  ),
                ),
              ),
              if (page > 1)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, -1),
                  child: const Text('Previous page'),
                ),
              if (items.hasNext)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, 1),
                  child: const Text('Next page'),
                ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
        if (!mounted || !_authorized || widget.guard.revision != revision) {
          return;
        }
        if (selected == 1) {
          page++;
          continue;
        }
        if (selected == -1) {
          page--;
          continue;
        }
        if (selected is OutstandingInvoice) {
          // The payment adapter re-reads the same page and compares the row
          // immediately before POST. This picker cannot create write authority.
          final invoice = selected;
          setState(() => _busy = false);
          _open(
            BillingPaymentScreen(
              source: widget.paymentSource(invoice.id),
              invoice: invoice,
              sourcePage: page,
              sourcePerPage: perPage,
            ),
          );
        }
        return;
      }
    } on Object {
      if (mounted && _authorized && widget.guard.revision == revision) {
        setState(
          () => _message =
              'Outstanding invoice evidence unavailable. No payment started.',
        );
      }
    } finally {
      if (mounted && widget.guard.revision == revision) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.mode == P23IWorkspaceMode.billing
        ? 'Billing workspace'
        : 'Ambulance workspace';
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (!_authorized) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: Text(
            widget.mode == P23IWorkspaceMode.billing
                ? 'Billing access unavailable.'
                : 'Ambulance access unavailable.',
          ),
        ),
      );
    }
    final billing = widget.mode == P23IWorkspaceMode.billing;
    if (billing && financeWorkspaceStaged) {
      return BillingOutstandingScreen(
        key: const ValueKey('p23i-workspace-billing'),
        dataSource: widget.billingReader,
        paymentSource: widget.paymentSource,
        onCreate: () => unawaited(_createInvoice()),
        onReconcile: roleGapFinanceStaged ? () {
          final source = widget.billingReader;
          unawaited(_open(RoleGapFinanceWorkspace(read: ClinicChatReadRemoteDataSource(
            apiClient: source.apiClient, loadSession: source.loadSession,
            sessionNavigationGuard: source.sessionNavigationGuard))));
        } : null,
      );
    }
    if (!billing && ambulanceWorkspaceStaged) {
      return Scaffold(
        key: const ValueKey('p23i-workspace-ambulance'),
        appBar: AppBar(title: const Text('Ambulance & fleet')),
        body: AmbulanceDesk(
          title: 'Ambulance operations',
          subtitle: 'Clinic-scoped dispatch, trip records and fleet workflows',
          primary: AmbulancePanel(title: 'Clinical transport and fleet', children: [
            if (_dispatchRoles.contains(_role))
              ListTile(key: const ValueKey('p23i-ambulance-dispatch'),
                leading: const Icon(Icons.local_hospital_outlined),
                title: const Text('Request or dispatch trip'),
                subtitle: const Text('Request, assign and confirm through the server'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(AmbulanceDispatchScreen(source: widget.dispatchSource()))),
            ListTile(key: const ValueKey('p23i-ambulance-read'),
              leading: const Icon(Icons.history),
              title: Text(_role == 'driver' ? 'My assigned trips' : 'Trip history'),
              subtitle: const Text('Navigate and inspect verified trip records'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(AmbulanceReadScreen(dataSource: widget.ambulanceReader,
                initialKind: AmbulanceReadKind.trips))),
            if (_role != 'driver')
              ListTile(key: const ValueKey('ui20-hub-fleet'),
                leading: const Icon(Icons.local_shipping_outlined),
                title: const Text('Fleet register'),
                subtitle: const Text('Vehicle status, service and authorized fleet records'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(AmbulanceReadScreen(dataSource: widget.ambulanceReader))),
            ListTile(key: const ValueKey('p23i-ambulance-lifecycle'),
              leading: const Icon(Icons.assignment_outlined),
              title: const Text('Crew and trip lifecycle'),
              subtitle: const Text('Server-authorized trip and fleet actions'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(AmbulanceLifecycleScreen(source: widget.lifecycleSource(),
                driverOnly: _role == 'driver'))),
            if (ambulanceOperationalUiStaged && operationalRoles.contains(_role))
              ListTile(
                key: const ValueKey('ui20b-hub-operational'),
                leading: const Icon(Icons.groups_outlined),
                title: const Text('Receiving team & duty roster'),
                subtitle: const Text('Assigned trip teams, coverage and arrival handover'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  final source = widget.ambulanceReader;
                  unawaited(_open(OperationalAmbulanceWorkspace(read: ClinicChatReadRemoteDataSource(
                    apiClient: source.apiClient, loadSession: source.loadSession,
                    sessionNavigationGuard: source.sessionNavigationGuard))));
                },
              ),
          ]),
          secondary: AmbulancePanel(title: 'Related workflow', children: [
            if (_role == 'admin')
              ListTile(key: const ValueKey('p23i-ambulance-invoice-link'),
                leading: const Icon(Icons.receipt_long_outlined),
                title: const Text('Link completed trip to invoice'),
                subtitle: const Text('Admin-only matching clinic and patient'),
                onTap: () => _open(AmbulanceInvoiceLinkScreen(source: widget.invoiceLinkSource()))),
            if (_role != 'admin') const Text('Trip-specific tools are available after selecting an authorized record.'),
            if (_busy) const LinearProgressIndicator(),
            if (_message != null) Text(_message!),
          ]),
        ),
      );
    }
    return Scaffold(
      key: ValueKey('p23i-workspace-${widget.mode.name}'),
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (billing) ...[
            ListTile(
              key: const ValueKey('p23i-billing-outstanding'),
              title: const Text('Outstanding invoices'),
              subtitle: const Text('Server-owned outstanding balances only'),
              onTap: () => _open(
                BillingOutstandingScreen(dataSource: widget.billingReader, paymentSource: widget.paymentSource),
              ),
            ),
            ListTile(
              key: const ValueKey('p23i-billing-create'),
              title: const Text('Create invoice'),
              subtitle: const Text(
                'Confirm a specific patient and billable items',
              ),
              onTap: _createInvoice,
            ),
            ListTile(
              key: const ValueKey('p23i-billing-payment'),
              title: const Text('Record or initialize payment'),
              subtitle: const Text(
                'Choose a server-listed outstanding invoice',
              ),
              onTap: _choosePayment,
            ),
          ] else ...[
            ListTile(
              key: const ValueKey('p23i-ambulance-read'),
              title: const Text('Fleet and trips'),
              subtitle: const Text('Server-confirmed ambulance status'),
              onTap: () => _open(
                AmbulanceReadScreen(dataSource: widget.ambulanceReader),
              ),
            ),
            if (_dispatchRoles.contains(_role))
              ListTile(
                key: const ValueKey('p23i-ambulance-dispatch'),
                title: const Text('Request or dispatch trip'),
                subtitle: const Text(
                  'One-shot confirmation and fresh evidence',
                ),
                onTap: () => _open(
                  AmbulanceDispatchScreen(source: widget.dispatchSource()),
                ),
              ),
            ListTile(
              key: const ValueKey('p23i-ambulance-lifecycle'),
              title: const Text('Crew and trip lifecycle'),
              subtitle: const Text('Server-authorized trip and fleet actions'),
              onTap: () => _open(
                AmbulanceLifecycleScreen(source: widget.lifecycleSource()),
              ),
            ),
            if (_role == 'admin')
              ListTile(
                key: const ValueKey('p23i-ambulance-invoice-link'),
                title: const Text('Link completed trip to invoice'),
                subtitle: const Text('Admin-only matching clinic and patient'),
                onTap: () => _open(
                  AmbulanceInvoiceLinkScreen(
                    source: widget.invoiceLinkSource(),
                  ),
                ),
              ),
          ],
          if (_busy) const Center(child: CircularProgressIndicator()),
          if (_message != null)
            Padding(padding: const EdgeInsets.all(8), child: Text(_message!)),
        ],
      ),
    );
  }
}
