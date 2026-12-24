import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/billing/data/billing_patient_selection.dart';
import 'package:clinic_system_pro/features/billing/presentation/finance_workspace_layout.dart';

Future<BillingPatientSelection?> showBillingPatientPicker(
  BuildContext context,
  BillingPatientSelector selector,
) => showDialog<BillingPatientSelection>(
  context: context,
  builder: (_) => financeTheme(_BillingPatientPicker(selector: selector)),
);

class _BillingPatientPicker extends StatefulWidget {
  const _BillingPatientPicker({required this.selector});
  final BillingPatientSelector selector;

  @override
  State<_BillingPatientPicker> createState() => _BillingPatientPickerState();
}

class _BillingPatientPickerState extends State<_BillingPatientPicker> {
  final _search = TextEditingController();
  BillingPatientPage? _results;
  int _page = 1;
  int _generation = 0;
  bool _busy = false;
  bool _error = false;

  bool get _active => widget.selector.current;

  @override
  void initState() {
    super.initState();
    widget.selector.guard.addListener(_invalidate);
  }

  @override
  void dispose() {
    widget.selector.guard.removeListener(_invalidate);
    _generation++;
    _search.dispose();
    super.dispose();
  }

  void _invalidate() {
    if (!mounted) return;
    setState(() {
      _generation++;
      _search.clear();
      _results = null;
      _page = 1;
      _busy = false;
      _error = true;
    });
  }

  void _edited() {
    setState(() {
      _generation++;
      _results = null;
      _page = 1;
      _busy = false;
      _error = false;
    });
  }

  Future<void> _fetch(int page) async {
    if (!_active || _busy) return;
    final generation = ++_generation;
    final term = _search.text;
    setState(() {
      _results = null;
      _busy = true;
      _error = false;
      _page = page;
    });
    try {
      final result = await widget.selector.search(term, page: page);
      if (!mounted || !_active || generation != _generation) return;
      setState(() {
        _results = result;
        _busy = false;
      });
    } on Object {
      if (!mounted || !_active || generation != _generation) return;
      setState(() {
        _error = true;
        _busy = false;
      });
    }
  }

  Future<void> _choose(BillingPatientCandidate candidate) async {
    if (!_active || _busy) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _results = null;
      _error = false;
    });
    try {
      final selected = await widget.selector.confirm(candidate);
      if (!mounted || !_active || generation != _generation) return;
      Navigator.of(context).pop(selected);
    } on Object {
      if (!mounted || !_active || generation != _generation) return;
      setState(() {
        _busy = false;
        _error = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Choose patient for invoice'),
    content: SizedBox(
      width: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Billing identification only. Search by name, patient number or #ID.'),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('fin01-patient-search'),
            controller: _search,
            enabled: _active,
            maxLength: 150,
            decoration: const InputDecoration(
              labelText: 'Name, patient number or #ID',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (_) => _edited(),
            onSubmitted: (_) {
              FocusScope.of(context).unfocus();
              unawaited(_fetch(1));
            },
          ),
          FilledButton(
            key: const ValueKey('fin01-patient-search-submit'),
            onPressed: _active && !_busy ? () {
              FocusScope.of(context).unfocus();
              unawaited(_fetch(1));
            } : null,
            child: const Text('Search patients'),
          ),
          const SizedBox(height: 12),
          if (_busy) const LinearProgressIndicator(),
          if (!_active || _error)
            const Text('Patient selection unavailable. No invoice started.')
          else if (_results == null && !_busy)
            const Text('Enter at least three characters or an exact #ID.')
          else if (_results?.items.isEmpty == true)
            Text(_search.text.trim().length < 3 &&
                    !_search.text.trim().startsWith('#')
                ? 'Enter at least three characters or an exact #ID.'
                : 'No matching patients.'),
          if (_results != null) ...[
            SizedBox(
              height: 196,
              child: ListView(
                primary: false,
                children: [
                  for (final row in _results!.items)
                    ListTile(
                      key: ValueKey('fin01-patient-${row.id}'),
                      leading: const Icon(Icons.person_outline),
                      title: Text(row.label),
                      subtitle: Text('Patient ID: ${row.id}'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _active && !_busy ? () => unawaited(_choose(row)) : null,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                ],
              ),
            ),
            const Divider(),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IconButton(
                  key: const ValueKey('fin01-patient-previous'),
                  tooltip: 'Previous patient page',
                  onPressed: _active && !_busy && _page > 1
                      ? () => unawaited(_fetch(_page - 1)) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('Page $_page'),
                IconButton(
                  key: const ValueKey('fin01-patient-next'),
                  tooltip: 'Next patient page',
                  onPressed: _active && !_busy && _results!.hasNext &&
                      _page < BillingPatientSelector.maxPage
                      ? () => unawaited(_fetch(_page + 1)) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
    ],
  );
}
