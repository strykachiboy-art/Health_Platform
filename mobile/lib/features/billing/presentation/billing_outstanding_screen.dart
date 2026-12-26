import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_payment_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'dart:async';
import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/specialty_workspace_layout.dart';
import 'finance_workspace_layout.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/models/outstanding_invoice.dart';

/// P23I.S02 standalone scoped accountant workspace; routing is a later gate.
class BillingOutstandingScreen extends StatefulWidget {
  const BillingOutstandingScreen({super.key, required this.dataSource, this.paymentSource, this.onCreate, this.onReconcile});
  final VoidCallback? onCreate;
  final VoidCallback? onReconcile;
  final BillingPaymentRemoteDataSource Function(int invoiceId)? paymentSource;

  final BillingOutstandingRemoteDataSource dataSource;

  @override
  State<BillingOutstandingScreen> createState() =>
      _BillingOutstandingScreenState();
}

class _BillingOutstandingScreenState extends State<BillingOutstandingScreen> {
  OutstandingInvoicePage? _snapshot;
  List<OutstandingInvoice> _items = const [];
  bool _loading = false;
  bool _paymentOpen = false;
  final _invoicePages = <int, int>{};
  String? _error;
  int _generation = 0;
  int? _selectedId;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant BillingOutstandingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.dataSource, widget.dataSource)) return;
    oldWidget.dataSource.sessionNavigationGuard.removeListener(
      _onSessionChanged,
    );
    widget.dataSource.sessionNavigationGuard.addListener(_onSessionChanged);
    _generation++;
    _clear();
    _loading = false;
    _error = null;
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_onSessionChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _clear() {
    _snapshot = null;
    _selectedId = null;
    _items = const [];
    _invoicePages.clear();
    _paymentOpen = false;
  }

  void _onSessionChanged() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _clear();
      _loading = false;
      _error = 'Billing records cleared after session change.';
    });
    // Explicit refresh after switching clinics or signing in; no silent reuse.
  }

  bool _current(
    BillingOutstandingRemoteDataSource source,
    int generation,
    int revision,
  ) =>
      mounted &&
      identical(widget.dataSource, source) &&
      generation == _generation &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  String _safeError(Object failure) {
    if (failure is BillingReadSessionUnavailable) {
      return 'Billing access unavailable for this session or role.';
    }
    if (failure is ApiException &&
        const <int>{401, 403, 404}.contains(failure.statusCode)) {
      return 'Billing access denied or invoices unavailable.';
    }
    return 'Outstanding invoices could not be verified from the server.';
  }

  Future<void> _load({bool more = false, int? targetPage}) async {
    if (_loading || _paymentOpen) return;
    final previous = _snapshot;
    if (more && (previous == null || !previous.hasNext)) return;
    if (targetPage != null && (previous == null || targetPage < 1 || targetPage > previous.pages)) return;
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) _clear();
    });
    try {
      final next = await source.fetchOutstanding(
        page: targetPage ?? (more ? previous!.page + 1 : 1),
        perPage: financeWorkspaceStaged ? 8 : 20,
      );
      if (!_current(source, generation, revision)) return;
      final combined = more
          ? <OutstandingInvoice>[..._items, ...next.items]
          : <OutstandingInvoice>[...next.items];
      if ((targetPage != null && next.page > next.pages && next.total != 0) ||
          (more && previous!.total != next.total) ||
          combined.length > next.total ||
          combined.map((item) => item.id).toSet().length != combined.length) {
        throw const FormatException('Inconsistent invoice pages.');
      }
      setState(() {
        _items = List<OutstandingInvoice>.unmodifiable(combined);
        _snapshot = next;
        for (final invoice in next.items) {
          _invoicePages[invoice.id] = next.page;
        }
        _loading = false;
      });
    } catch (failure) {
      if (!_current(source, generation, revision)) return;
      setState(() {
        _clear();
        _loading = false;
        _error = _safeError(failure);
      });
    }
  }

  Future<void> _payInvoice(OutstandingInvoice invoice, int sourcePage, int perPage, {bool exactLookup = false}) async {
    final factory = widget.paymentSource;
    final source = widget.dataSource;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    if (factory == null || _loading || _paymentOpen || !_current(source, generation, revision)) {
      return;
    }
    setState(() => _paymentOpen = true);
    var opened = false;
    try {
      final fresh = await source.fetchOutstanding(page: sourcePage, perPage: perPage, exactId: exactLookup ? invoice.id : null);
      if (!mounted || !_current(source, generation, revision)) {
        return;
      }
      final matching = fresh.items.where((row) => row.id == invoice.id && row.patientId == invoice.patientId && row.clinicId == invoice.clinicId).toList();
      if (matching.length != 1) {
        throw const FormatException('Invoice changed or no longer outstanding.');
      }
      opened = true;
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => BillingPaymentScreen(
        source: factory(invoice.id), invoice: matching.single,
        sourcePage: fresh.page, sourcePerPage: fresh.perPage, exactLookup: exactLookup)));
    } on Object {
      if (mounted && _current(source, generation, revision)) {
        setState(() => _error = 'Payment evidence unavailable. No payment started.');
      }
    } finally {
      if (mounted && _current(source, generation, revision)) {
        setState(() => _paymentOpen = false);
        if (opened) {
          await _load();
        }
      }
    }
  }

  Future<void> _searchPayment() async {
    final source = widget.dataSource;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    if (_loading || _paymentOpen || !_current(source, generation, revision)) {
      return;
    }
    final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard);
    final option = await pickOperational(context, picker,
      const OperationalSelection('api/v1/billing/selection/invoices', {'accountant'}, extra: {'operation': 'payment'}),
      title: 'Search eligible invoices by patient name, number or invoice reference');
    if (!mounted || option == null || !_current(source, generation, revision) || _loading || _paymentOpen) {
      return;
    }
    setState(() => _paymentOpen = true);
    try {
      final fresh = await source.fetchOutstanding(page: 1, perPage: 20, exactId: option.id);
      if (!mounted || !_current(source, generation, revision)) {
        return;
      }
      if (fresh.items.length != 1 || fresh.items.single.id != option.id) {
        throw const FormatException('Selected invoice is no longer outstanding.');
      }
      setState(() => _paymentOpen = false);
      await _payInvoice(fresh.items.single, 1, 20, exactLookup: true);
    } on Object {
      if (mounted && _current(source, generation, revision)) {
        setState(() => _error = 'Selected invoice is no longer verified as outstanding. Refresh before any payment.');
      }
    } finally {
      if (mounted && _current(source, generation, revision)) {
        setState(() => _paymentOpen = false);
      }
    }
  }

  Future<void> _browseBilling() async {
    final source = widget.dataSource;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard);
    final invoice = await pickOperational(context, picker, OperationalSelection.invoice, title: 'Find invoice (choose to browse payment records)');
    if (invoice == null || !mounted || !_current(source, generation, revision) || _loading) { return; }
    await pickOperational(context, picker, OperationalSelection.payments(invoice.id), title: 'Recorded payments for ${invoice.label} — read only');
  }

  String _status(OutstandingInvoiceStatus status) => switch (status) {
    OutstandingInvoiceStatus.issued => 'Issued',
    OutstandingInvoiceStatus.partiallyPaid => 'Partially paid',
    OutstandingInvoiceStatus.overdue => 'Overdue',
  };

  Widget _staged() {
    final page = _snapshot;
    final allowed = widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    final idle = allowed && !_loading && !_paymentOpen;
    OutstandingInvoice? selected;
    for (final row in _items) {
      if (row.id == _selectedId) {
        selected = row;
      }
    }
    final invoice = selected;
    final canPay = widget.paymentSource != null && idle;
    final detail = SpecialtyPanel(child: invoice == null
        ? const SpecialtyEmpty('Select an invoice', 'Review an exact server-returned record before opening payment.',
            key: ValueKey('finance-empty-selection'), icon: Icons.receipt_long_outlined)
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SpecialtyHeading('Selected invoice', icon: Icons.receipt_long_outlined,
                subtitle: 'Invoice #${invoice.id} · Clinic #${invoice.clinicId}'),
            const SizedBox(height: 16),
            Text('Invoice ${invoice.invoiceNumber}', key: const ValueKey('finance-selected-invoice'),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 20)),
            const SizedBox(height: 8),
            FinanceStatus(_status(invoice.status)),
            const Divider(height: 28),
            SpecialtyGrid(breakpoint: 280, children: [
              SpecialtyField('Patient ID', '#${invoice.patientId}'),
              SpecialtyField('Appointment', invoice.appointmentId?.toString() ?? 'Not recorded'),
              SpecialtyField('Total', '${invoice.currency ?? 'Currency unspecified'} ${invoice.totalAmount}'),
              SpecialtyField('Recorded paid', '${invoice.currency ?? 'Currency unspecified'} ${invoice.amountPaid}'),
              SpecialtyField('Due date', invoice.dueDate ?? 'Not set'),
              SpecialtyField('Insurance', invoice.isInsuranceClaim ? invoice.insuranceProvider ?? 'Unavailable' : 'Not recorded as claim'),
            ]),
            const Divider(height: 28),
            SpecialtyField('Last updated', invoice.updatedAt),
            if (!isClinicCurrency(invoice.currency))
              const Text('Currency unavailable or unsupported. Payment blocked.'),
            if (widget.paymentSource != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(key: const ValueKey('finance-open-payment'),
                onPressed: canPay && page != null && isClinicCurrency(invoice.currency)
                    ? () => unawaited(_payInvoice(invoice, page.page, page.perPage)) : null,
                icon: const Icon(Icons.payments_outlined), label: const Text('Open payment')),
            ],
          ]));
    final list = SpecialtyPanel(padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SpecialtyHeading('Outstanding invoices', icon: Icons.receipt_long_outlined,
            subtitle: 'Verified clinic records · server pagination'),
        const SizedBox(height: 14),
        if (page != null) ...[
          Text('Invoices shown: ${_items.length} of ${page.total} · Page ${page.page}${page.pages > 0 ? ' of ${page.pages}' : ''}',
              key: const ValueKey('p23i-s02-count'), style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
          const SizedBox(height: 10),
          if (_items.isNotEmpty)
            LayoutBuilder(builder: (context, bounds) => bounds.maxWidth < 464
              ? const SizedBox.shrink()
              : Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: DefaultTextStyle(style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted), fontSize: 12), child: const Row(children: [
                  Expanded(flex: 3, child: Text('Invoice / patient')),
                  Expanded(flex: 2, child: Text('Status')),
                  Expanded(flex: 2, child: Text('Total')),
                  Expanded(flex: 2, child: Text('Due date')),
                ])))),
          if (_items.isEmpty)
            const Text('The server returned no outstanding invoices for this clinic.', key: ValueKey('p23i-s02-empty')),
          for (final row in _items)
            Padding(padding: const EdgeInsets.only(bottom: 4), child: Material(
              key: ValueKey('p23i-s02-invoice-${row.id}'),
              color: _selectedId == row.id ? workspaceTone(context, PremiumWorkspacePalette.selection) : workspaceTone(context, PremiumWorkspacePalette.panel),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6),
                side: BorderSide(color: _selectedId == row.id ? workspaceTone(context, PremiumWorkspacePalette.selectionBorder) : workspaceTone(context, PremiumWorkspacePalette.divider))),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: idle ? () {
                  setState(() => _selectedId = row.id);
                  if (_scroll.hasClients && MediaQuery.sizeOf(context).width < 1000) {
                    _scroll.jumpTo(0);
                  }
                } : null,
                child: Padding(padding: const EdgeInsets.all(12),
                  child: LayoutBuilder(builder: (context, bounds) {
                    final identity = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Invoice ${row.invoiceNumber}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4), Text('Patient #${row.patientId}', style: TextStyle(color: workspaceTone(context, PremiumWorkspacePalette.muted))),
                    ]);
                    final state = FinanceStatus(_status(row.status));
                    final amount = Text('${row.currency ?? 'Currency unspecified'} ${row.totalAmount}');
                    if (bounds.maxWidth < 440) {
                      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        identity, const SizedBox(height: 8),
                        Wrap(spacing: 12, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [state, amount]),
                      ]);
                    }
                    return Row(children: [
                      Expanded(flex: 3, child: identity),
                      Expanded(flex: 2, child: state),
                      Expanded(flex: 2, child: amount),
                      Expanded(flex: 2, child: Text(row.dueDate ?? 'Not set')),
                    ]);
                  })),
              ),
            )),
          const SizedBox(height: 12),
          FinancePagination(page: page.page, pages: page.pages, enabled: idle, onPage: (value) => unawaited(_load(targetPage: value))),
        ] else if (_loading)
          const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
        else
          const Text('No verified page is available. Refresh to review server records.'),
      ]));
    return Scaffold(
      appBar: AppBar(title: const Text('Accounting & billing')),
      body: LayoutBuilder(builder: (context, bounds) {
        final desktop = bounds.maxWidth >= 1000;
        return ListView(controller: _scroll, padding: const EdgeInsets.all(16), children: [
          SpecialtyPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SpecialtyHeading('Accounting workspace', subtitle: 'Invoice management and controlled payment workflows', icon: Icons.account_balance_wallet_outlined),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (widget.onCreate != null) FilledButton.icon(key: const ValueKey('p23i-billing-create'),
                onPressed: idle ? widget.onCreate : null, icon: const Icon(Icons.add), label: const Text('Create invoice')),
              if (widget.onReconcile != null) OutlinedButton.icon(key: const ValueKey('finance-reconciliation-open'),
                onPressed: idle ? widget.onReconcile : null, icon: const Icon(Icons.fact_check_outlined), label: const Text('Reconciliation')),
              OutlinedButton.icon(key: const ValueKey('p23i-s02-refresh'),
                onPressed: idle ? () => unawaited(_load()) : null, icon: const Icon(Icons.refresh), label: const Text('Refresh outstanding invoices')),
              OutlinedButton.icon(onPressed: idle && page != null ? _browseBilling : null,
                icon: const Icon(Icons.search), label: const Text('Search invoice and payment references')),
              if (widget.paymentSource != null)
                OutlinedButton.icon(onPressed: idle ? _searchPayment : null,
                  icon: const Icon(Icons.search), label: const Text('Search outstanding invoice to pay')),
            ]),
          ])),
          if (_error != null) Padding(padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(_error!, key: const ValueKey('p23i-s02-error'))),
          const SizedBox(height: 12),
          if (desktop) Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 6, child: list), const SizedBox(width: 12), Expanded(flex: 4, child: detail),
          ]) else ...[if (invoice != null) ...[detail, const SizedBox(height: 12)], list,
            if (invoice == null) ...[const SizedBox(height: 12), detail]],
        ]);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (financeWorkspaceStaged) return financeTheme(_staged());
    final page = _snapshot;
    final allowed =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    return Scaffold(
      appBar: AppBar(title: const Text('Outstanding invoices')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            widget.paymentSource == null ? 'Accountant-only, server-confirmed outstanding invoices. Read-only; no payment action.' : 'Accountant-only, server-confirmed outstanding invoices. Select a record for the controlled payment workflow when available.',
          ),
          OutlinedButton.icon(onPressed: allowed && !_loading && page != null ? _browseBilling : null, icon: const Icon(Icons.search), label: const Text('Search invoice and payment references')),
          if (widget.paymentSource != null)
            OutlinedButton.icon(onPressed: allowed && !_loading && !_paymentOpen ? _searchPayment : null, icon: const Icon(Icons.search), label: const Text('Search outstanding invoice to pay')),
          if (_error != null)
            Text(_error!, key: const ValueKey('p23i-s02-error')),
          if (_loading && page == null)
            const Center(child: CircularProgressIndicator()),
          if (page != null) ...[
            Text(
              'Invoices shown: ${_items.length} of ${page.total}',
              key: const ValueKey('p23i-s02-count'),
            ),
            if (_items.isEmpty)
              const Text(
                'The server returned no outstanding invoices for this clinic.',
                key: ValueKey('p23i-s02-empty'),
              ),
            for (final invoice in _items)
              Card(
                key: ValueKey('p23i-s02-invoice-${invoice.id}'),
                child: ListTile(
                  title: Text('Invoice ${invoice.invoiceNumber}'),
                  subtitle: Text(
                    'Patient ${invoice.patientId} • ${_status(invoice.status)}\n'
                    'Total: ${invoice.currency ?? 'Currency unspecified'} ${invoice.totalAmount}\n'
                    'Paid: ${invoice.amountPaid}\n'
                    'Due: ${invoice.dueDate ?? 'Not set'}',
                  ),
                  isThreeLine: true,
                  trailing: widget.paymentSource != null ? TextButton(
                    onPressed: allowed && !_loading && !_paymentOpen ? () => _payInvoice(invoice, _invoicePages[invoice.id]!, page.perPage) : null,
                    child: const Text('Open payment')) : null,
                ),
              ),
            if (page.hasNext && !_loading)
              OutlinedButton(
                key: const ValueKey('p23i-s02-more'),
                onPressed: allowed ? () => unawaited(_load(more: true)) : null,
                child: const Text('Load more invoices'),
              ),
          ],
          if (_loading && page != null)
            const Center(child: CircularProgressIndicator()),
          if (!_loading && allowed)
            OutlinedButton(
              key: const ValueKey('p23i-s02-refresh'),
              onPressed: () => unawaited(_load()),
              child: const Text('Refresh outstanding invoices'),
            ),
        ],
      ),
    );
  }
}
