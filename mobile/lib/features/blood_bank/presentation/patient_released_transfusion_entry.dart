import 'dart:async';

import 'package:flutter/material.dart';

import '../data/blood_bank_source.dart';

/// Only a verified nonempty released history reveals a navigation action.
class PatientReleasedTransfusionEntry extends StatefulWidget {
  const PatientReleasedTransfusionEntry({super.key, required this.source, required this.onOpen});
  final BloodBankSource source;
  final Future<void> Function() onOpen;

  @override
  State<PatientReleasedTransfusionEntry> createState() => _PatientReleasedTransfusionEntryState();
}

class _PatientReleasedTransfusionEntryState extends State<PatientReleasedTransfusionEntry> {
  int _generation = 0;
  bool? _hasHistory;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_read());
  }

  @override
  void didUpdateWidget(covariant PatientReleasedTransfusionEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      oldWidget.source.guard.removeListener(_invalidate);
      widget.source.guard.addListener(_invalidate);
      _invalidate();
      unawaited(_read());
    }
  }

  void _invalidate() {
    _generation++;
    if (mounted) {
      setState(() { _hasHistory = null; _checking = false; });
    }
  }

  Future<void> _read() async {
    final source = widget.source;
    final revision = source.guard.revision;
    final generation = ++_generation;
    if (!mounted || !source.guard.canAccessProtectedRoutes) return;
    setState(() { _checking = true; _hasHistory = null; });
    bool active() => mounted && generation == _generation &&
        identical(source, widget.source) && source.guard.canAccessProtectedRoutes &&
        source.guard.revision == revision;
    try {
      final available = await source.hasReleasedPatientHistory();
      if (active()) setState(() => _hasHistory = available);
    } on Object {
      if (active()) setState(() => _hasHistory = null);
    } finally {
      if (active()) setState(() => _checking = false);
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.source.guard.removeListener(_invalidate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.source.guard.canAccessProtectedRoutes) return const SizedBox.shrink();
    if (_checking) return const Text('Checking released transfusion history…');
    if (_hasHistory == true) {
      return OutlinedButton.icon(key: const ValueKey('my-released-transfusions'),
        onPressed: () => unawaited(widget.onOpen()),
        icon: const Icon(Icons.bloodtype_outlined), label: const Text('My transfusions'));
    }
    if (_hasHistory == false) return const Text('No released transfusion records returned.');
    return TextButton(key: const ValueKey('my-transfusion-recheck'),
      onPressed: () => unawaited(_read()), child: const Text('Transfusion history unavailable · Recheck'));
  }
}
