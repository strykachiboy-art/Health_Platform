import 'package:clinic_system_pro/features/billing/data/billing_payment_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/presentation/billing_payment_screen.dart';
import 'package:clinic_system_pro/features/administration/presentation/operational_picker.dart';
import 'package:clinic_system_pro/features/administration/data/operational_selection.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/models/outstanding_invoice.dart';

/// P23I.S02 standalone read-only admin workspace; routing is a later gate.
class BillingOutstandingScreen extends StatefulWidget {
  const BillingOutstandingScreen({super.key, required this.dataSource, this.paymentSource});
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
    super.dispose();
  }

  void _clear() {
    _snapshot = null;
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

  Future<void> _load({bool more = false}) async {
    if (_loading || _paymentOpen) return;
    final previous = _snapshot;
    if (more && (previous == null || !previous.hasNext)) return;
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
        page: more ? previous!.page + 1 : 1,
      );
      if (!_current(source, generation, revision)) return;
      final combined = more
          ? <OutstandingInvoice>[..._items, ...next.items]
          : <OutstandingInvoice>[...next.items];
      if ((more && previous!.total != next.total) ||
          combined.length > next.total ||
          combined.map((item) => item.id).toSet().length != combined.length) {
        throw const FormatException('Inconsistent invoice pages.');
      }
      setState(() {
        _items = List<OutstandingInvoice>.unmodifiable(combined);
        _snapshot = next;
        for (final invoice in next.items) { _invoicePages[invoice.id] = next.page; }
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

  Future<void> _payInvoice(OutstandingInvoice invoice, int sourcePage, int perPage) async {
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
      final fresh = await source.fetchOutstanding(page: sourcePage, perPage: perPage);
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
        sourcePage: fresh.page, sourcePerPage: fresh.perPage)));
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
      const OperationalSelection('api/v1/billing/selection/invoices', {'admin'}, extra: {'operation': 'payment'}),
      title: 'Search eligible invoices by patient name, number or invoice reference');
    if (!mounted || option == null || !_current(source, generation, revision) || _loading || _paymentOpen) {
      return;
    }
    setState(() => _paymentOpen = true);
    try {
      // B3 selector pages are not the original outstanding list pages.
      // Locate the selected invoice using its existing authoritative reader.
      for (var page = 1; page <= 100; page++) {
        final fresh = await source.fetchOutstanding(page: page, perPage: 20);
        if (!mounted || !_current(source, generation, revision)) {
          return;
        }
        final matching = fresh.items.where((row) => row.id == option.id).toList();
        if (matching.length == 1) {
          setState(() => _paymentOpen = false);
          await _payInvoice(matching.single, page, 20);
          return;
        }
        if (!fresh.hasNext) {
          break;
        }
      }
      throw const FormatException('Invoice not found in bounded outstanding list.');
    } on Object {
      if (mounted && _current(source, generation, revision)) {
        setState(() => _error = 'Selected invoice not verified in the first 100 outstanding pages. Browse the outstanding directory or refresh.');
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

  @override
  Widget build(BuildContext context) {
    final page = _snapshot;
    final allowed =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    return Scaffold(
      appBar: AppBar(title: const Text('Outstanding invoices')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            widget.paymentSource == null ? 'Admin-only, server-confirmed outstanding invoices. Read-only; no payment action.' : 'Admin-only, server-confirmed outstanding invoices. Select a record for the controlled payment workflow when available.',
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
