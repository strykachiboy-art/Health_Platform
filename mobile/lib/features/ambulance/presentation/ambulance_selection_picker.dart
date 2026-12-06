import 'dart:async';
import 'package:flutter/material.dart';
import '../data/ambulance_selection.dart';

Future<AmbulanceSelectionOption?> pickAmbulanceOption(
  BuildContext context, {
  required AmbulanceSelectionSource source,
  required String kind,
  required String title,
  int? patientId,
}) => showDialog<AmbulanceSelectionOption>(
  context: context,
  builder: (_) => _AmbulancePicker(source: source, kind: kind, title: title, patientId: patientId),
);

class _AmbulancePicker extends StatefulWidget {
  const _AmbulancePicker({required this.source, required this.kind, required this.title, this.patientId});
  final AmbulanceSelectionSource source;
  final String kind;
  final String title;
  final int? patientId;
  @override
  State<_AmbulancePicker> createState() => _AmbulancePickerState();
}

class _AmbulancePickerState extends State<_AmbulancePicker> {
  final _query = TextEditingController();
  List<AmbulanceSelectionOption> _items = const [];
  int _page = 1, _generation = 0;
  String _lastQuery = '';
  bool _hasNext = false, _busy = false, _locked = false;
  String? _error;
  late final int _revision;

  bool get _current => !_locked && widget.source.reader.sessionNavigationGuard.canAccessProtectedRoutes &&
      widget.source.reader.sessionNavigationGuard.revision == _revision;

  @override
  void initState() {
    super.initState();
    _revision = widget.source.reader.sessionNavigationGuard.revision;
    widget.source.reader.sessionNavigationGuard.addListener(_invalidate);
    unawaited(_load(1, ''));
  }

  @override
  void dispose() {
    _generation++;
    widget.source.reader.sessionNavigationGuard.removeListener(_invalidate);
    _query.dispose();
    super.dispose();
  }

  void _invalidate() {
    if (!mounted) return;
    _generation++;
    _query.clear();
    setState(() {
      _locked = true;
      _busy = false;
      _items = const [];
      _hasNext = false;
      _error = 'Session or clinic changed. Close this selector.';
    });
  }

  Future<void> _load(int page, String q) async {
    if (!_current) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _items = const [];
      _hasNext = false;
      _error = null;
      _page = page;
      _lastQuery = q;
    });
    try {
      final result = await widget.source.search(widget.kind, q: q, page: page, patientId: widget.patientId);
      if (!mounted || !_current || generation != _generation) return;
      setState(() { _busy = false; _items = result.items; _hasNext = result.hasNext; });
    } on Object {
      if (!mounted || !_current || generation != _generation) return;
      setState(() { _busy = false; _error = 'Server options unavailable. Retry or close; no manual ID entry.'; });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 480,
      height: 360,
      child: Column(
        children: [
          Row(children: [
            Expanded(child: TextField(
              key: const ValueKey('win10-amb-search'),
              controller: _query,
              maxLength: 120,
              enabled: _current && !_busy,
              onSubmitted: (text) => unawaited(_load(1, text.trim())),
              decoration: const InputDecoration(labelText: 'Search records (or #ID)', counterText: ''),
            )),
            IconButton(tooltip: 'Search server', onPressed: _current && !_busy ? () => unawaited(_load(1, _query.text.trim())) : null, icon: const Icon(Icons.search)),
          ]),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) Text(_error!),
          if (!_busy && _error == null && _items.isEmpty) const Text('No eligible records found.'),
          Expanded(child: ListView(
            children: [for (final item in _items) ListTile(
              key: ValueKey('win10-amb-option-${item.id}'),
              title: Text(item.label),
              enabled: _current && !_busy,
              onTap: _current && !_busy ? () => Navigator.pop(context, item) : null,
            )],
          )),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            TextButton(onPressed: _current && !_busy && _page > 1 ? () => unawaited(_load(_page - 1, _lastQuery)) : null, child: const Text('Previous')),
            Text('Page $_page'),
            TextButton(onPressed: _current && !_busy && _hasNext ? () => unawaited(_load(_page + 1, _lastQuery)) : null, child: const Text('Next')),
          ]),
        ],
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
  );
}

/// A selection-only control: no editable ID or arbitrary enum field.
Widget ambulanceSelectionField({required String key, required String label, required String? selectedLabel,
    required VoidCallback? onChoose, VoidCallback? onClear}) => Padding(
  padding: const EdgeInsets.only(bottom: 10),
  child: Row(children: [
    Expanded(child: OutlinedButton(
      key: ValueKey(key),
      onPressed: onChoose,
      child: Row(children: [
        Expanded(child: Text(selectedLabel == null ? label : '$label: $selectedLabel', overflow: TextOverflow.ellipsis, maxLines: 2)),
        const Icon(Icons.arrow_drop_down),
      ]),
    )),
    if (onClear != null) IconButton(tooltip: 'Clear $label', onPressed: onClear, icon: const Icon(Icons.clear)),
  ]),
);
