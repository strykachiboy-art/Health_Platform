import 'dart:async';
import 'package:clinic_system_pro/features/inventory/presentation/inventory_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_stock.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_registry_editor.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_inventory_remote_data_source.dart';

class PharmacyRegistryScreen extends StatefulWidget {
  const PharmacyRegistryScreen({super.key, required this.inventory});
  final PharmacyInventoryRemoteDataSource inventory;
  @override
  State<PharmacyRegistryScreen> createState() => _PharmacyRegistryScreenState();
}

class _PharmacyRegistryScreenState extends State<PharmacyRegistryScreen> {
  late PharmacyRegistryEditor _editor;
  AuthTokenResponse? _actor;
  PharmacyPage<PharmacyDrug>? _page;
  bool _busy = false, _unconfirmed = false;
  String? _message;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _editor = PharmacyRegistryEditor(widget.inventory);
    widget.inventory.sessionNavigationGuard.addListener(_invalidate);
    unawaited(_load(1));
  }

  @override
  void didUpdateWidget(covariant PharmacyRegistryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.inventory, widget.inventory)) {
      oldWidget.inventory.sessionNavigationGuard.removeListener(_invalidate);
      widget.inventory.sessionNavigationGuard.addListener(_invalidate);
      _editor = PharmacyRegistryEditor(widget.inventory);
      _invalidate();
    }
  }

  void _invalidate() {
    if (!mounted) {
      return;
    }
    setState(() {
      _generation++;
      _actor = null;
      _page = null;
      _busy = false;
      _unconfirmed = true;
      _message = 'Registry session changed. Reopen the workspace.';
    });
  }

  bool _current(int g, int r) =>
      mounted &&
      g == _generation &&
      widget.inventory.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.inventory.sessionNavigationGuard.revision == r;
  Future<void> _load(int number) async {
    if (_busy || number < 1) {
      return;
    }
    final g = ++_generation,
        r = widget.inventory.sessionNavigationGuard.revision;
    final editor = _editor;
    setState(() {
      _busy = true;
      _page = null;
    });
    try {
      final actor = await editor.actor(r, const {'admin', 'pharmacist'});
      final result = await widget.inventory.listDrugs(
        page: number,
        includeInactive: true,
      );
      await editor.verify(actor, r, const {'admin', 'pharmacist'});
      if (_current(g, r)) {
        setState(() {
          _actor = actor;
          _page = result;
        });
      }
    } on Object {
      if (_current(g, r)) {
        setState(() {
          _actor = null;
          _message = 'Registry unavailable.';
        });
      }
    } finally {
      if (_current(g, r)) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _manage(PharmacyDrug drug) async {
    final actor = _actor;
    if (_busy ||
        _unconfirmed ||
        actor == null ||
        drug.clinicId != actor.clinicContextId) {
      return;
    }
    final g = ++_generation,
        r = widget.inventory.sessionNavigationGuard.revision;
    final editor = PharmacyRegistryEditor(widget.inventory);
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final review = await editor.read(drug.id, actor, r);
      if (!mounted || !_current(g, r)) {
        return;
      }
      final role = actor.role.trim().toLowerCase();
      RegistryReview? result;
      if (role == 'pharmacist') {
        final changes = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (_) => _RegistryEditDialog(review: review),
        );
        if (!_current(g, r) || changes == null) {
          return;
        }
        result = await editor.change(review, actor, r, fields: changes);
      } else if (role == 'admin') {
        final desired = !review.drug.isActive;
        final yes = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(
              '${desired ? "Activate" : "Deactivate"} ${review.drug.name}?',
            ),
            content: const Text(
              'Clinic-specific catalogue status only. Existing clinical records and stock are not deleted.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Confirm once'),
              ),
            ],
          ),
        );
        if (!_current(g, r) || yes != true) {
          return;
        }
        result = await editor.change(review, actor, r, active: desired);
      }
      final confirmed = result;
      if (_current(g, r) && confirmed != null) {
        setState(() {
          _message =
              'Server confirmed ${confirmed.drug.name} (#${confirmed.drug.id}).';
          _busy = false;
        });
        await _load(1);
      }
    } on Object {
      if (_current(g, r)) {
        setState(() {
          _unconfirmed = editor.writeAttempted;
          _message = _unconfirmed
              ? 'Write outcome unconfirmed. Reconcile server records before reopening.'
              : 'Registry input or review unavailable. No write sent.';
        });
      }
    } finally {
      if (_current(g, r)) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.inventory.sessionNavigationGuard.removeListener(_invalidate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = _page, actor = _actor;
    final enabled = !_busy && !_unconfirmed;
    if (inventoryWorkspaceStaged) {
      final theme = applyPremiumWorkspaceTheme(Theme.of(context));
      return Theme(data: theme, child: Scaffold(
        appBar: AppBar(title: const Text('Drug catalogue management'), actions: [
          IconButton(tooltip: 'Refresh registry', onPressed: _busy ? null : () => _load(1), icon: const Icon(Icons.refresh)),
        ]),
        body: SafeArea(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Active and inactive records · Global drugs are read-only.'),
            const SizedBox(height: 8),
            if (_busy) const LinearProgressIndicator(),
            if (_message != null) Text(_message!),
            Expanded(child: Material(
              color: theme.colorScheme.surface,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: theme.colorScheme.outlineVariant)),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                Expanded(child: page == null || actor == null || page.items.isEmpty
                  ? InventoryEmpty(_busy ? 'Loading current registry…' : 'No current registry records.')
                  : ListView.separated(itemCount: page.items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final drug = page.items[i];
                        final local = drug.clinicId == actor.clinicContextId;
                        return ListTile(
                          title: Text(drug.name),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('Drug #${drug.id} · ${inventoryLabel(drug.category)} · ${drug.clinicId == null ? "Global" : "Clinic-local"}'),
                            Wrap(spacing: 6, runSpacing: 4, children: [
                              InventoryStatus(drug.isActive ? 'active' : 'inactive'),
                              if (drug.isControlled) const InventoryStatus('controlled'),
                            ]),
                            if (local) TextButton(
                              onPressed: enabled ? () => _manage(drug) : null,
                              child: Text(actor.role.trim().toLowerCase() == 'admin'
                                ? (drug.isActive ? 'Deactivate' : 'Activate') : 'Edit')),
                          ]),
                        );
                      })),
                if (page != null && actor != null) ...[
                  const Divider(height: 1),
                  InventoryPager(page: page.page, caption: '${page.total} server records',
                    previous: !_busy && page.page > 1 ? () => _load(page.page-1) : null,
                    next: !_busy && page.hasNext ? () => _load(page.page+1) : null),
                ],
              ]),
            )),
          ],
        ))),
      ));
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Drug catalogue management')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Includes active and inactive drugs. Pharmacists edit clinic-specific details; administrators change activation. Global drugs are read-only.',
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_message != null) Text(_message!),
          OutlinedButton(
            onPressed: _busy ? null : () => _load(1),
            child: const Text('Refresh registry'),
          ),
          if (page != null && actor != null) ...[
            Text('Page ${page.page} · ${page.total} records'),
            for (final drug in page.items)
              ListTile(
                title: Text(drug.name),
                subtitle: Text(
                  'Drug #${drug.id} · ${drug.category} · ${drug.isActive ? "Active" : "Inactive"} · ${drug.clinicId == null ? "Global" : "Clinic"}',
                ),
                trailing: drug.clinicId == actor.clinicContextId
                    ? TextButton(
                        onPressed: enabled ? () => _manage(drug) : null,
                        child: Text(
                          actor.role.trim().toLowerCase() == 'admin'
                              ? (drug.isActive ? 'Deactivate' : 'Activate')
                              : 'Edit',
                        ),
                      )
                    : null,
              ),
            Wrap(
              children: [
                TextButton(
                  onPressed: !_busy && page.page > 1
                      ? () => _load(page.page - 1)
                      : null,
                  child: const Text('Previous'),
                ),
                TextButton(
                  onPressed: !_busy && page.hasNext
                      ? () => _load(page.page + 1)
                      : null,
                  child: const Text('Next'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _RegistryEditDialog extends StatefulWidget {
  const _RegistryEditDialog({required this.review});
  final RegistryReview review;
  @override
  State<_RegistryEditDialog> createState() => _RegistryEditDialogState();
}

class _RegistryEditDialogState extends State<_RegistryEditDialog> {
  final _controllers = <String, TextEditingController>{};
  late String _category;
  late bool _controlled;
  String? _error;
  @override
  void initState() {
    super.initState();
    for (final k in [...pharmacyRegistryTextLimits.keys, 'unit_price']) {
      _controllers[k] = TextEditingController(
        text: widget.review.fields[k]?.toString() ?? '',
      );
    }
    _category = widget.review.drug.category;
    _controlled = widget.review.drug.isControlled;
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _review() {
    try {
      final changes = PharmacyRegistryEditor.validateChanges(widget.review, {
        for (final e in _controllers.entries)
          e.key: e.value.text.trim().isEmpty ? null : e.value.text.trim(),
        'category': _category,
        'is_controlled': _controlled,
      });
      Navigator.pop(context, changes);
    } on Object {
      setState(
        () => _error = 'Check required fields, controlled classification and decimal price. At least one change is required.',
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Edit ${widget.review.drug.name}'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in _controllers.entries)
              TextField(
                controller: e.value,
                maxLength: pharmacyRegistryTextLimits[e.key],
                decoration: InputDecoration(
                  labelText: e.key.replaceAll('_', ' '),
                ),
                keyboardType: e.key == 'unit_price'
                    ? const TextInputType.numberWithOptions(decimal: true)
                    : TextInputType.text,
              ),
            const Text(
              'Unit price uses the existing backend price field; this record has no independent currency field.',
            ),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [
                for (final c in pharmacyRegistryCategories)
                  DropdownMenuItem(value: c, child: Text(c)),
              ],
              onChanged: (v) {
                if (v != null) {
                  setState(() {
                    _category = v;
                    if (v == 'controlled_substance') {
                      _controlled = true;
                    }
                  });
                }
              },
            ),
            CheckboxListTile(
              value: _controlled,
              title: const Text('Controlled medication'),
              onChanged: _category == 'controlled_substance'
                  ? null
                  : (v) => setState(() => _controlled = v ?? false),
            ),
            if (_error != null) Text(_error!),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _review, child: const Text('Confirm edit once')),
    ],
  );
}
