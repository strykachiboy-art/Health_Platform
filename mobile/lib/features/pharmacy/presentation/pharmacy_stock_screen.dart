import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';

/// Explicitly mounted by a trusted caller; supports pharmacy stock viewing, drug registration, and batch intake.
class PharmacyStockScreen extends StatefulWidget {
  const PharmacyStockScreen({super.key, required this.dataSource});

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
    _catalog = null;
    _stock = null;
    _selectedId = null;
    _error = null;
    _message = null;
    _catalogLoading = false;
    _stockLoading = false;
    _busy = false;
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
      _catalog = null;
      _stock = null;
      _selectedId = null;
      _catalogLoading = false;
      _stockLoading = false;
      _busy = false;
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
        _error = _safeError(failure);
      });
    }
  }

  Future<void> _loadStock(int drugId) async {
    if (_stockLoading || _catalogLoading || _catalog == null) {
      return;
    }
    if (!_catalog!.items.any((drug) => drug.id == drugId)) {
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

  Future<void> _promptRegisterDrug() async {
    final nameController = TextEditingController();
    final categoryController = TextEditingController(text: 'antibiotic');
    final strengthController = TextEditingController(text: '500mg');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Register new drug in catalog'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                decoration: const InputDecoration(labelText: 'Drug Name'),
              ),
              TextField(
                controller: categoryController,
                decoration: const InputDecoration(
                  labelText: 'Category (e.g. antibiotic, analgesic)',
                ),
              ),
              TextField(
                controller: strengthController,
                decoration: const InputDecoration(
                  labelText: 'Strength (optional, e.g. 500mg)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Register'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });

    try {
      final drug = await widget.dataSource.createDrug(
        name: nameController.text,
        category: categoryController.text,
        strength: strengthController.text,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = 'Successfully registered drug: ${drug.name} (#${drug.id})';
      });
      unawaited(_loadCatalog());
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _safeError(failure);
      });
    }
  }

  Future<void> _promptAddBatch() async {
    final drugId = _selectedId;
    if (drugId == null) {
      setState(
        () => _error = 'Select a drug from the catalog first to add a batch.',
      );
      return;
    }
    final batchController = TextEditingController();
    final qtyController = TextEditingController(text: '100');
    final expiryController = TextEditingController(text: '2027-12-31');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Add stock batch for drug #$drugId'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: batchController,
              decoration: const InputDecoration(
                labelText: 'Batch Number (e.g. BATCH-2026-01)',
              ),
            ),
            TextField(
              controller: qtyController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Quantity'),
            ),
            TextField(
              controller: expiryController,
              decoration: const InputDecoration(
                labelText: 'Expiry Date (YYYY-MM-DD)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Add Batch'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });

    try {
      final batch = await widget.dataSource.createBatch(
        drugId: drugId,
        batchNumber: batchController.text,
        quantity: int.tryParse(qtyController.text.trim()) ?? 100,
        expiryDate: expiryController.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message =
            'Successfully added batch ${batch.batchNumber} (Qty: ${batch.quantityOnHand})';
      });
      unawaited(_loadStock(drugId));
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _safeError(failure);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    final stock = _stock;
    final allowed =
        widget.dataSource.sessionNavigationGuard.canAccessProtectedRoutes;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Pharmacy stock & inventory'),
        actions: [
          if (allowed && !_busy) ...[
            IconButton(
              tooltip: 'Register new drug',
              onPressed: _promptRegisterDrug,
              icon: const Icon(Icons.add_box_outlined),
            ),
            if (_selectedId != null)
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
                  onPressed: allowed && !_busy ? _promptRegisterDrug : null,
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
                  onPressed: allowed && !_busy ? _promptAddBatch : null,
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
