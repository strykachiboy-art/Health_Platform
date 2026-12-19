import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispensing_desk.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_registry_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/stock_intake_dialog.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_dispense_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_dispense_remote_data_source.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';

/// Explicitly mounted by a trusted caller; supports pharmacy stock viewing, drug registration, and batch intake.
class PharmacyStockScreen extends StatefulWidget {
  const PharmacyStockScreen({super.key, required this.dataSource})
      : _inventoryOnly = false;

  const PharmacyStockScreen._inventory({super.key, required this.dataSource})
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

  Future<void> _loadCatalog({bool more = false}) async {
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
      final page = await source.listDrugs(page: more ? old!.page + 1 : 1);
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

  Future<void> _loadStock(int drugId, {bool verifiedSelection = false}) async {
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
      final stock = await source.loadStock(drugId: drugId);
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

  @override
  Widget build(BuildContext context) {
    final desk = _desk;
    if (pharmacyDeskStaged && desk != null) {
      return PharmacyDispensingDesk(
        source: desk,
        inventoryBuilder: (_) => PharmacyStockScreen._inventory(
          key: const ValueKey('ui04-stock'),
          dataSource: desk.inventory,
        ),
      );
    }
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
              style: const TextStyle(color: Colors.red),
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
                      const Icon(
                        Icons.check_circle,
                        color: Colors.green,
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
