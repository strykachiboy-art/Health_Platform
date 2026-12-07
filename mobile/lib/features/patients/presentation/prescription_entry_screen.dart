import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/nursing/presentation/clinical_resource_picker.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/data/patient_prescription_mutation_remote_data_source.dart';
import 'package:clinic_system_pro/features/patients/presentation/patient_prescription_mutation_screen.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';

/// Direct doctor entry; no mutation occurs until the existing confirmed action screen.
class PrescriptionEntryScreen extends StatefulWidget {
  const PrescriptionEntryScreen({super.key, required this.reader});
  final PatientPrescriptionRemoteDataSource reader;
  @override
  State<PrescriptionEntryScreen> createState() =>
      _PrescriptionEntryScreenState();
}

class _PrescriptionEntryScreenState extends State<PrescriptionEntryScreen> {
  bool _allowed = false, _busy = true;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    widget.reader.sessionNavigationGuard.addListener(_invalidate);
    _authorize();
  }

  void _invalidate() {
    if (mounted) {
      setState(() {
        _generation++;
        _allowed = false;
        _busy = false;
      });
    }
  }

  @override
  void dispose() {
    widget.reader.sessionNavigationGuard.removeListener(_invalidate);
    _generation++;
    super.dispose();
  }

  SpecializedPicker get _picker => SpecializedPicker(
    api: widget.reader.apiClient,
    load: widget.reader.loadSession,
    guard: widget.reader.sessionNavigationGuard,
  );
  Future<void> _authorize() async {
    final generation = _generation;
    try {
      await _picker.session(
        widget.reader.sessionNavigationGuard.revision,
        const {'doctor'},
      );
      if (mounted && generation == _generation) {
        setState(() {
          _allowed = true;
          _busy = false;
        });
      }
    } on Object {
      _invalidate();
    }
  }

  Future<void> _start() async {
    if (!_allowed || _busy) return;
    final generation = _generation;
    final reader = widget.reader;
    final revision = reader.sessionNavigationGuard.revision;
    setState(() => _busy = true);
    try {
      final actor = await _picker.session(revision, const {'doctor'});
      if (!mounted || generation != _generation) return;
      final id = await ClinicalResourcePicker(
        apiClient: reader.apiClient,
        loadSession: reader.loadSession,
        guard: reader.sessionNavigationGuard,
      ).patient(context);
      if (id == null ||
          !SpecializedPicker.same(
            actor,
            await _picker.session(revision, const {'doctor'}),
          ) ||
          !mounted ||
          generation != _generation) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => PatientPrescriptionMutationScreen(
            source: PatientPrescriptionMutationRemoteDataSource(reader: reader),
            patientId: id,
            action: PrescriptionMutationAction.create,
          ),
        ),
      );
    } on Object {
      _invalidate();
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Prescriptions')),
    body: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Start a prescription for a verified patient. Existing clinical safety checks and explicit confirmation remain mandatory.',
          ),
          if (_busy) const LinearProgressIndicator(),
          if (!_allowed && !_busy)
            const Text('Doctor prescription access unavailable.'),
          FilledButton.icon(
            key: const ValueKey('select01-rx-new'),
            onPressed: _allowed && !_busy ? _start : null,
            icon: const Icon(Icons.add),
            label: const Text('New prescription'),
          ),
        ],
      ),
    ),
  );
}
