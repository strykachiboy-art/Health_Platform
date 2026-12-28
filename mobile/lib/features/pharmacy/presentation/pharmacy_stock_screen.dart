import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispensing_desk.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_registry_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/stock_intake_dialog.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispense_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_dispense_remote_data_source.dart';
import 'dart:async';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/theme/workspace_status_colors.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';

/// Explicitly mounted by a trusted caller; supports pharmacy stock viewing, drug registration, and batch intake.
class PharmacyStockScreen extends StatefulWidget {
  const PharmacyStockScreen({super.key, required this.dataSource})
      : _inventoryOnly = false;

  const PharmacyStockScreen.inventory({super.key, required this.dataSource})
      : _inventoryOnly = true;

  final bool _inventoryOnly;
  final PharmacyInventoryRemoteDataSource dataSource;

  @override
  State<PharmacyStockScreen> createState() => _PharmacyStockScreenState();
}

class _PharmacyStockScreenState extends State<PharmacyStockScreen> {
  PharmacyPage<PharmacyDrug>? _catalog;
  PharmacyStockSnapshot? _stock;
  int? _selectedId;
  String? _error;
  String? _message;
  bool _catalogLoading = false;
  bool _stockLoading = false;
  bool _busy = false;
  PharmacyDispenseRemoteDataSource? _desk;
  bool _writer = false;
  bool _uncertain = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    unawaited(_loadCatalog());
  }

  @override
  void didUpdateWidget(covariant PharmacyStockScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.dataSource, widget.dataSource)) {
      return;
    }
    oldWidget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    widget.dataSource.sessionNavigationGuard.addListener(_sessionChanged);
    _generation++;
    _desk = null;
    _catalog = null;
    _stock = null;
    _selectedId = null;
    _error = null;
    _message = null;
    _catalogLoading = false;
    _stockLoading = false;
    _busy = false;
    _writer = false;
    _uncertain = false;
    unawaited(_loadCatalog());
  }

  @override
  void dispose() {
    _generation++;
    widget.dataSource.sessionNavigationGuard.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    if (!mounted) {
      return;
    }
    _generation++;
    setState(() {
      _desk = null;
      _catalog = null;
      _stock = null;
      _selectedId = null;
      _catalogLoading = false;
      _stockLoading = false;
      _busy = false;
      _writer = false;
      _uncertain = true;
      _message = null;
      _error = 'Pharmacy records cleared after session change.';
    });
  }

  String _safeError(Object failure) {
    if (failure is PharmacyInventorySessionUnavailable) {
      return 'Pharmacy access unavailable. Sign in with an authorized role.';
    }
    if (failure is ApiException &&
        const <int>{401, 403, 404}.contains(failure.statusCode)) {
      return 'Pharmacy access denied or stock record unavailable.';
    }
    return 'Pharmacy stock operation failed. Review input or permissions.';
  }

  bool _current(
    PharmacyInventoryRemoteDataSource source,
    int generation,
    int revision,
  ) =>
      mounted &&
      identical(source, widget.dataSource) &&
      generation == _generation &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  Future<void> _loadCatalog({bool more = false, int? pageNumber}) async {
    if (_catalogLoading || _stockLoading) {
      return;
    }
    final old = _catalog;
    if (more && (old == null || !old.hasNext)) {
      return;
    }
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() {
      _catalogLoading = true;
      _error = null;
      if (!more) {
        _catalog = null;
        _stock = null;
        _selectedId = null;
      }
    });
    try {
      final writer = await source.mayWrite();
      if (!_current(source, generation, revision)) {
        return;
      }
      if (pharmacyDeskStaged && writer && !widget._inventoryOnly) {
        setState(() {
          _catalogLoading = false;
          _desk = PharmacyDispenseRemoteDataSource(inventory: source);
        });
        return;
      }
      final page = await source.listDrugs(page: pageNumber ?? (more ? old!.page + 1 : 1));
      if (!_current(source, generation, revision)) {
        return;
      }
      final combined = more
          ? <PharmacyDrug>[...old!.items, ...page.items]
          : <PharmacyDrug>[...page.items];
      if (combined.length > page.total ||
          combined.map((drug) => drug.id).toSet().length != combined.length ||
          (more && old!.total != page.total)) {
        throw const FormatException('Conflicting pharmacy catalog pages.');
      }
      setState(() {
        _writer = writer;
        _catalog = PharmacyPage<PharmacyDrug>(
          items: List<PharmacyDrug>.unmodifiable(combined),
          total: page.total,
          page: page.page,
          perPage: page.perPage,
        );
        _catalogLoading = false;
      });
    } catch (failure) {
      if (!_current(source, generation, revision)) {
        return;
      }
      setState(() {
        _catalog = null;
        _stock = null;
        _selectedId = null;
        _catalogLoading = false;
        _writer = false;
        _error = _safeError(failure);
      });
    }
  }

  Future<void> _loadStock(int drugId, {bool verifiedSelection = false, int batchPage = 1}) async {
    if (_stockLoading || _catalogLoading || _catalog == null) {
      return;
    }
    if (!verifiedSelection && !_catalog!.items.any((drug) => drug.id == drugId)) {
      return;
    }
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() {
      _selectedId = drugId;
      _stock = null;
      _stockLoading = true;
      _error = null;
    });
    try {
      final stock = await source.loadStock(drugId: drugId, page: batchPage);
      if (!_current(source, generation, revision) || _selectedId != drugId) {
        return;
      }
      setState(() {
        _stock = stock;
        _stockLoading = false;
      });
    } catch (failure) {
      if (!_current(source, generation, revision)) {
        return;
      }
      setState(() {
        _stock = null;
        _stockLoading = false;
        _error = _safeError(failure);
      });
    }
  }

  Future<void> _findDrug() async {
    final source = widget.dataSource;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    final choice = await SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard).choose(context, title: 'Search drug registry', path: 'api/v1/pharmacy/selection/drugs', roles: const {'admin','pharmacist'}, shared: true);
    if (!_current(source,generation,revision) || choice == null || _busy) {
      return;
    }
    await _loadStock(choice.id, verifiedSelection: true);
  }

  Future<void> _findPrescription() async {
    final source = widget.dataSource; final generation = _generation; final revision = source.sessionNavigationGuard.revision;
    final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard);
    final patient = await picker.choose(context, title: 'Find patient for dispensing', path: 'api/v1/patients', roles: const {'pharmacist'}, patients: true);
    if (!_current(source,generation,revision) || patient == null || _busy || !mounted) {
      return;
    }
    final rx = await picker.choose(context, title: 'Find pending prescription', path: 'api/v1/pharmacy/selection/patients/${patient.id}/prescriptions', roles: const {'pharmacist'}, parents: {'patient_id': patient.id});
    if (!_current(source,generation,revision) || rx == null || _busy || !mounted) {
      return;
    }
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PharmacyDispenseScreen(source: PharmacyDispenseRemoteDataSource(inventory: source),patientId: patient.id,prescriptionId: rx.id)));
    if (_current(source,generation,revision)) {
      await _loadCatalog();
    }
  }

  Future<void> _manageRegistry() async {
    if (_busy || _catalogLoading || _stockLoading || _catalog == null || _uncertain) {
      return;
    }
    final source = widget.dataSource;
    final generation = _generation;
    final revision = source.sessionNavigationGuard.revision;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PharmacyRegistryScreen(inventory: source)));
    if (_current(source,generation,revision)) {
      await _loadCatalog();
    }
  }

  Future<void> _promptRegisterDrug() => _intake();
  Future<void> _promptAddBatch() async {
    if (_stock == null || _selectedId == null) {
      return;
    }
    await _intake(drugId: _selectedId);
  }

  Future<void> _intake({int? drugId}) async {
    if (_busy || !_writer || _uncertain || _catalogLoading || _stockLoading) {
      return;
    }
    final source = widget.dataSource;
    final revision = source.sessionNavigationGuard.revision;
    final generation = ++_generation;
    final picker = SpecializedPicker(api: source.apiClient, load: source.loadSession, guard: source.sessionNavigationGuard);
    setState(() { _busy = true; _error = null; _message = null; });
    var sent = false;
    try {
      final before = await picker.session(revision, const {'pharmacist'});
      if (!mounted || !_current(source,generation,revision)) {
        return;
      }
      final values = await showDialog<Map<String,dynamic>>(context: context, builder: (_) => StockIntakeDialog(drugId: drugId, picker: picker));
      if (!_current(source,generation,revision) || values == null) {
        return;
      }
      if (!SpecializedPicker.same(before, await picker.session(revision, const {'pharmacist'})) || !_current(source,generation,revision)) {
        return;
      }
      sent = true;
      if (drugId == null) {
        final drug = await source.createDrug(name: values['name'] as String, category: values['category'] as String,
          genericName: values['generic_name'] as String, manufacturer: values['manufacturer'] as String,
          form: values['dosage_form'] as String, strength: values['strength'] as String, barcode: values['barcode'] as String,
          rxnormCode: values['rxnorm_code'] as String, unitPrice: values['unit_price'] as double?, isControlled: values['is_controlled'] as bool);
        if (!_current(source,generation,revision)) {
          return;
        }
        setState(() { _message = 'Successfully registered drug: ${drug.name} (#${drug.id})'; _busy = false; });
        await _loadCatalog();
      } else {
        final batch = await source.createBatch(drugId: drugId, batchNumber: values['batch_number'] as String,
          quantity: values['quantity'] as int, expiryDate: values['expiry_date'] as String, reorderLevel: values['reorder_level'] as int, supplierId: values['supplier_id'] as int?);
        if (!_current(source,generation,revision)) {
          return;
        }
        setState(() { _message = 'Successfully added batch ${batch.batchNumber} (Qty: ${batch.quantityOnHand})'; _busy = false; });
        await _loadStock(drugId, verifiedSelection: true);
      }
    } on Object catch (failure) {
      if (!_current(source,generation,revision)) {
        return;
      }
      setState(() { _uncertain = sent; _error = sent ? 'Stock operation not confirmed. Review server records before reopening this workflow.' : _safeError(failure); });
    } finally {
      if (_current(source,generation,revision)) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _stagedStock(BuildContext context) {
    final catalog = _catalog;
    final stock = _stock;
    final allowed = widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;
    final idle = allowed && !_busy && !_catalogLoading && !_stockLoading;
    final theme = applyPremiumWorkspaceTheme(Theme.of(context));
    return Theme(data: theme, child: Scaffold(
      appBar: AppBar(title: const Text('Pharmacy stock & inventory'), actions: [
        if (_writer) IconButton(tooltip: 'Register new drug',
          onPressed: idle && !_uncertain && catalog != null ? _promptRegisterDrug : null,
          icon: const Icon(Icons.add_box_outlined)),
        IconButton(tooltip: 'Refresh catalog', onPressed: idle ? () => unawaited(_loadCatalog()) : null,
          icon: const Icon(Icons.refresh)),
      ]),
      body: SafeArea(child: Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(onPressed: idle && catalog != null ? _findDrug : null,
              icon: const Icon(Icons.search), label: const Text('Find drug')),
            OutlinedButton.icon(onPressed: idle && !_uncertain && catalog != null ? _manageRegistry : null,
              icon: const Icon(Icons.edit_note), label: const Text('Manage drug catalogue')),
            if (_writer && !widget._inventoryOnly)
              OutlinedButton.icon(onPressed: idle ? _findPrescription : null,
                icon: const Icon(Icons.receipt_long), label: const Text('Find pending patient prescription')),
          ]),
          if (_busy || _catalogLoading || _stockLoading) const LinearProgressIndicator(),
          if (_message != null) Text(_message!),
          if (_error != null) Text(_error!, key: const ValueKey('p23h-s03a-error'),
              style: TextStyle(color: theme.colorScheme.error)),
          if (_uncertain) const Text('Stock writes are locked. Verify server records before reopening.'),
          const SizedBox(height: 10),
          Expanded(child: InventorySplit(
            hasDetail: _selectedId != null,
            onBack: idle ? () => setState(() { _selectedId = null; _stock = null; }) : null,
            toolbar: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
              Expanded(child: Text('Drug registry', style: theme.textTheme.titleMedium)),
              if (catalog != null) Text('Page ${catalog.page} · ${catalog.total} records', style: theme.textTheme.bodySmall),
            ])),
            worklist: catalog == null || catalog.items.isEmpty
              ? InventoryEmpty(_catalogLoading ? 'Loading catalog…' : 'No current drug records.')
              : ListView.separated(shrinkWrap: finalWorkspacePolishStaged,
                  primary: finalWorkspacePolishStaged ? false : null,
                  itemCount: catalog.items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final drug = catalog.items[i];
                    return ListTile(key: ValueKey('p23h-s03a-drug-${drug.id}'),
                      selected: _selectedId == drug.id, title: Text(drug.name),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Drug #${drug.id} · ${inventoryLabel(drug.category)} · ${drug.strength ?? "Unavailable"}'),
                        Text(drug.clinicId == null ? 'Global catalogue' : 'Clinic-local catalogue'),
                        Wrap(spacing: 6, runSpacing: 4, children: [
                          InventoryStatus(drug.isActive ? 'active' : 'inactive'),
                          if (drug.isControlled) const InventoryStatus('controlled'),
                        ]),
                      ]), trailing: const Icon(Icons.chevron_right),
                      onTap: idle ? () => unawaited(_loadStock(drug.id)) : null);
                  }),
            footer: catalog == null ? null : InventoryPager(page: catalog.page,
              caption: '${catalog.items.length} on page · ${catalog.total} server records',
              previous: idle && catalog.page > 1 ? () => unawaited(_loadCatalog(pageNumber: catalog.page-1)) : null,
              next: idle && catalog.hasNext ? () => unawaited(_loadCatalog(pageNumber: catalog.page+1)) : null),
            detail: stock == null
              ? InventoryEmpty(_stockLoading ? 'Checking selected drug…' : 'Select a drug to review its verified stock and batches.')
              : ListView(shrinkWrap: finalWorkspacePolishStaged,
                  primary: finalWorkspacePolishStaged ? false : null,
                  padding: const EdgeInsets.all(14), children: [
                InventoryPanel(title: stock.drug.name, children: [
                  Text('Verified stock: ${stock.drug.name}', key: const ValueKey('p23h-s03a-stock-title')),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    InventoryFact('Drug ID', '#${stock.drug.id}'),
                    InventoryFact('Strength', stock.drug.strength ?? 'Unavailable'),
                    InventoryFact('Category', inventoryLabel(stock.drug.category)),
                    InventoryFact('Catalogue', stock.drug.clinicId == null ? 'Global' : 'Clinic-local'),
                    InventoryFact('Controlled', stock.drug.isControlled ? 'Yes' : 'No'),
                    InventoryFact('Status', stock.drug.isActive ? 'Active' : 'Inactive'),
                  ]),
                ]),
                const SizedBox(height: 12),
                InventoryPanel(title: 'Stock summary', children: [
                  Text('On hand (server summary): ${stock.summary.quantityOnHand}', style: theme.textTheme.titleMedium),
                  Text('Batch count (server summary): ${stock.summary.batchCount}'),
                  if (_writer) ...[
                    const SizedBox(height: 8),
                    FilledButton.icon(onPressed: idle && !_uncertain ? _promptAddBatch : null,
                      icon: const Icon(Icons.add_chart), label: const Text('Add batch')),
                  ],
                ]),
                const SizedBox(height: 12),
                InventoryPanel(title: 'Batches', children: [
                  if (stock.batches.items.isEmpty) const Text('No batches returned.'),
                  for (final batch in stock.batches.items) ...[
                    ListTile(key: ValueKey('p23h-s03a-batch-${batch.id}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text('Batch ${batch.batchNumber}'),
                      subtitle: Text('ID #${batch.id} · Qty: ${batch.quantityOnHand} · Reorder: ${batch.reorderLevel}\nExpires: ${batch.expiryDate}')),
                    const Divider(height: 1),
                  ],
                  InventoryPager(page: stock.batches.page,
                    caption: '${stock.batches.items.length} of ${stock.batches.total} server batches',
                    previous: idle && stock.batches.page > 1 ? () => unawaited(_loadStock(stock.drug.id, verifiedSelection:true, batchPage:stock.batches.page-1)) : null,
                    next: idle && stock.batches.hasNext ? () => unawaited(_loadStock(stock.drug.id, verifiedSelection:true, batchPage:stock.batches.page+1)) : null),
                ]),
              ]),
          )),
        ],
      ))),
    ));
  }
  @override
  Widget build(BuildContext context) {
    final desk = _desk;
    if (pharmacyDeskStaged && desk != null) {
      return PharmacyDispensingDesk(
        source: desk,
        inventoryBuilder: (_) => PharmacyStockScreen.inventory(
          key: const ValueKey('ui04-stock'),
          dataSource: desk.inventory,
        ),
      );
    }
    if (inventoryWorkspaceStaged) return _stagedStock(context);
    final catalog = _catalog;
    final stock = _stock;
    final allowed =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Pharmacy stock & inventory'),
        actions: [
          if (allowed && _writer && !_busy && !_uncertain && !_catalogLoading && !_stockLoading) ...[
            IconButton(
              tooltip: 'Register new drug',
              onPressed: _promptRegisterDrug,
              icon: const Icon(Icons.add_box_outlined),
            ),
            if (_selectedId != null && _stock != null)
              IconButton(
                tooltip: 'Add stock batch',
                onPressed: _promptAddBatch,
                icon: const Icon(Icons.playlist_add_outlined),
              ),
          ],
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Server inventory catalog, batch tracking, and intake management.',
          ),
          OutlinedButton.icon(onPressed: allowed && !_busy && !_catalogLoading && !_stockLoading && _catalog != null ? _findDrug : null, icon: const Icon(Icons.search), label: const Text('Find drug')),
          if (_catalog != null) OutlinedButton.icon(onPressed: allowed && !_busy && !_catalogLoading && !_stockLoading && !_uncertain ? _manageRegistry : null, icon: const Icon(Icons.edit_note), label: const Text('Manage drug catalogue')),
          if (_writer && !widget._inventoryOnly) OutlinedButton.icon(onPressed: allowed && !_busy && !_catalogLoading && !_stockLoading ? _findPrescription : null, icon: const Icon(Icons.receipt_long), label: const Text('Find pending patient prescription')),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _message!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          if (_error != null)
            Text(
              _error!,
              key: const ValueKey('p23h-s03a-error'),
              style: TextStyle(color: finalWorkspacePolishStaged
                  ? workspaceStatusColors(context, WorkspaceStatusTone.error).foreground
                  : Colors.red),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_catalogLoading && catalog == null)
            const Center(child: CircularProgressIndicator()),
          if (catalog != null) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Catalog: ${catalog.items.length} of ${catalog.total}'),
                OutlinedButton.icon(
                  onPressed: allowed && _writer && !_busy && !_uncertain ? _promptRegisterDrug : null,
                  icon: const Icon(Icons.add),
                  label: const Text('Register drug'),
                ),
              ],
            ),
            if (catalog.items.isEmpty)
              const Text('No drugs returned by the backend.'),
            for (final drug in catalog.items)
              ListTile(
                key: ValueKey('p23h-s03a-drug-${drug.id}'),
                title: Text(drug.name),
                subtitle: Text(
                  'Category: ${drug.category} • Strength: ${drug.strength ?? '—'} • Controlled: ${drug.isControlled ? 'Yes' : 'No'}',
                ),
                selected: _selectedId == drug.id,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_selectedId == drug.id)
                      Icon(
                        Icons.check_circle,
                        color: finalWorkspacePolishStaged
                            ? Theme.of(context).colorScheme.primary : Colors.green,
                        size: 20,
                      ),
                    const Icon(Icons.chevron_right),
                  ],
                ),
                onTap: _stockLoading || _catalogLoading || _busy
                    ? null
                    : () => unawaited(_loadStock(drug.id)),
              ),
            if (_catalogLoading)
              const Center(child: CircularProgressIndicator()),
            if (catalog.hasNext && !_catalogLoading)
              OutlinedButton(
                key: const ValueKey('p23h-s03a-load-more'),
                onPressed: _stockLoading || _busy
                    ? null
                    : () => unawaited(_loadCatalog(more: true)),
                child: const Text('Load more drugs'),
              ),
          ],
          if (_stockLoading) const Center(child: CircularProgressIndicator()),
          if (stock != null) ...[
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Verified stock: ${stock.drug.name}',
                  key: const ValueKey('p23h-s03a-stock-title'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                FilledButton.icon(
                  onPressed: allowed && _writer && !_busy && !_uncertain ? _promptAddBatch : null,
                  icon: const Icon(Icons.add_chart),
                  label: const Text('Add batch'),
                ),
              ],
            ),
            Text('On hand (server summary): ${stock.summary.quantityOnHand}'),
            Text('Batch count (server summary): ${stock.summary.batchCount}'),
            Text(
              'Batches shown: ${stock.batches.items.length} of ${stock.batches.total}',
            ),
            for (final batch in stock.batches.items)
              ListTile(
                key: ValueKey('p23h-s03a-batch-${batch.id}'),
                title: Text('Batch ${batch.batchNumber}'),
                subtitle: Text(
                  'Qty: ${batch.quantityOnHand} • Expires: ${batch.expiryDate}',
                ),
              ),
            if (stock.batches.hasNext)
              const Text(
                'Additional batches exist on the server. Showing the first page.',
              ),
          ],
          const SizedBox(height: 24),
          if (!_catalogLoading &&
              !_stockLoading &&
              !_busy &&
              widget.dataSource.sessionNavigationGuard
                  .canAccessProtectedRoutes)
            OutlinedButton(
              key: const ValueKey('p23h-s03a-refresh'),
              onPressed: () => unawaited(_loadCatalog()),
              child: const Text('Refresh catalog'),
            ),
        ],
      ),
    );
  }
}
