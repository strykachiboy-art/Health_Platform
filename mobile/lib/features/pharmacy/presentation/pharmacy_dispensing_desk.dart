import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'package:clinic_system_pro/core/networking/role_gap_controlled_policy.dart';
import 'package:clinic_system_pro/features/pharmacy/data/models/pharmacy_dispense.dart';
import 'package:clinic_system_pro/features/pharmacy/data/pharmacy_dispense_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_desk_directory.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/pharmacy_registry_screen.dart';

part 'pharmacy_desk_layout.dart';

const pharmacyDeskStaged = !kIsWeb &&
    bool.fromEnvironment('CLINIC_INTEGRATION_PROFILE') &&
    bool.fromEnvironment('CSP_PHARMACY_DISPENSING_UI_STAGED');

/// The stock entry can browse. A clinical deep link stays bound to its
/// original patient and exact Rx for the lifetime of this route.
class PharmacyDispensingDesk extends StatefulWidget {
  const PharmacyDispensingDesk({
    super.key, required this.source, this.patientId, this.prescriptionId,
    this.inventoryBuilder,
  });

  final PharmacyDispenseRemoteDataSource source;
  final int? patientId, prescriptionId;
  final WidgetBuilder? inventoryBuilder;

  @override
  State<PharmacyDispensingDesk> createState() => _DeskState();
}

class _DeskState extends State<PharmacyDispensingDesk> {
  final _term = TextEditingController();
  final _quantity = TextEditingController();
  final _notes = TextEditingController();
  final _physical = TextEditingController();
  final _pages = <DeskList, DeskPage>{};
  late final PharmacyDeskDirectory _directory;
  DeskChoice? _patient, _order, _item, _batch;
  DeskProduct? _product;
  bool _productFailed = false;
  DeskList? _loading, _failed;
  Timer? _timer;
  int _epoch = 0;
  bool _ready = false, _closed = false, _checking = false, _leaving = false;
  bool _identity = false, _attested = false, _confirming = false;
  bool _attempted = false, _sending = false;
  String? _notice;
  PharmacyDispenseReview? _review;
  PharmacyDispenseRecord? _receipt;

  bool get _bound => widget.patientId != null;
  bool get _current => mounted && !_closed && _directory.current;
  bool get _locked => _attempted || _sending || widget.source.writeAttempted;
  bool get _editable => _current && _ready && !_locked && !_confirming && !_leaving;
  int? get _count => int.tryParse(_quantity.text);
  bool get _validCount => _item != null && (_count ?? 0) > 0 &&
      _count! <= _item!.remaining!;
  bool get _canReview => _editable && !_checking && _review != null &&
      (!_review!.isControlled || (roleGapControlledStaged && _identity &&
       _attested && _physical.text == _review!.batchNumber));

  @override
  void initState() {
    super.initState();
    _directory = PharmacyDeskDirectory(widget.source.inventory);
    widget.source.inventory.sessionNavigationGuard.addListener(_revoke);
    unawaited(_start());
  }

  @override
  void didUpdateWidget(covariant PharmacyDispensingDesk oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source) ||
        oldWidget.patientId != widget.patientId ||
        oldWidget.prescriptionId != widget.prescriptionId) {
      oldWidget.source.inventory.sessionNavigationGuard.removeListener(_revoke);
      _close();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _epoch++;
    widget.source.inventory.sessionNavigationGuard.removeListener(_revoke);
    for (final c in [_term, _quantity, _notes, _physical]) {
      c.dispose();
    }
    super.dispose();
  }

  void _close() {
    _closed = true;
    _confirming = false;
    _sending = false;
    _term.clear();
    _clearFrom(DeskList.patients);
    _receipt = null;
  }

  void _revoke() {
    if (mounted && !_closed) {
      setState(_close);
    }
  }

  void _forgetReview() {
    _checking = false;
    _review = null;
    _identity = false;
    _attested = false;
    _physical.clear();
    _notice = null;
  }

  void _clearFrom(DeskList level) {
    _epoch++;
    _timer?.cancel();
    _loading = null;
    _failed = null;
    _pages.removeWhere((key, _) => key.index >= level.index);
    if (level == DeskList.patients) {
      _patient = null;
    }
    if (level.index <= DeskList.orders.index) {
      _order = null;
    }
    if (level.index <= DeskList.items.index) {
      _item = null;
      _product = null;
      _productFailed = false;
      _quantity.clear();
      _notes.clear();
    }
    _batch = null;
    _forgetReview();
  }

  Future<void> _start() async {
    if (!pharmacyDeskStaged || !_current || _locked ||
        (_bound != (widget.prescriptionId != null)) ||
        (!_bound && widget.inventoryBuilder == null) ||
        (_bound && (widget.patientId! <= 0 || widget.prescriptionId! <= 0))) {
      _closed = true;
      return;
    }
    try {
      await _directory.verify();
      if (!_current) {
        return;
      }
      setState(() {
        _ready = true;
        if (_bound) {
          _patient = DeskChoice(widget.patientId!, 'Patient #${widget.patientId}');
        }
      });
      if (_bound) {
        await _read(DeskList.orders);
      }
    } on Object {
      _revoke();
    }
  }

  Future<void> _read(DeskList kind, [int page = 1]) async {
    if (!_editable || (kind == DeskList.batches && !_validCount)) {
      return;
    }
    setState(() => _clearFrom(kind));
    var search = '';
    if (kind == DeskList.patients) {
      search = _term.text;
    } else if (kind == DeskList.orders) {
      final id = _bound ? '${widget.prescriptionId}' : _term.text.trim();
      if (id.isNotEmpty) {
        search = id.startsWith('#') ? id : '#$id';
      }
    }
    final version = _epoch;
    setState(() => _loading = kind);
    try {
      final result = await _directory.read(kind, page, term: search,
          patient: _patient?.id, order: _order?.id, item: _item, quantity: _count);
      if (!_current || version != _epoch) {
        return;
      }
      setState(() {
        _pages[kind] = result;
        _loading = null;
      });
      if (_bound && kind == DeskList.orders && result.rows.isNotEmpty) {
        _openOrder(result.rows.single);
      }
    } on DeskAccessLost {
      _revoke();
    } on Object {
      if (_current && version == _epoch) {
        setState(() {
          _loading = null;
          _failed = kind;
        });
      }
    }
  }

  void _search(String text) {
    if (!_editable || _bound) {
      return;
    }
    final kind = _patient == null ? DeskList.patients : DeskList.orders;
    setState(() => _clearFrom(kind));
    if (kind == DeskList.orders || text.trim().isNotEmpty) {
      _timer = Timer(const Duration(milliseconds: 350), () => _read(kind));
    }
  }

  void _changePatient() {
    if (_editable && !_bound) {
      setState(() {
        _term.clear();
        _clearFrom(DeskList.patients);
      });
    }
  }

  void _choosePatient(DeskChoice patient) {
    if (_bound || !_editable) {
      return;
    }
    _term.clear();
    _pages.remove(DeskList.patients);
    _patient = patient;
    unawaited(_read(DeskList.orders));
  }

  void _openOrder(DeskChoice row) {
    if (!_editable || (_bound && row.id != widget.prescriptionId)) {
      return;
    }
    final collapse = _order?.id == row.id;
    setState(() {
      _clearFrom(DeskList.items);
      _order = collapse ? null : row;
    });
    if (!collapse) {
      unawaited(_read(DeskList.items));
    }
  }

  Future<void> _chooseItem(DeskChoice row) async {
    if (!_editable || (_item?.id == row.id && !_productFailed)) {
      return;
    }
    setState(() {
      _clearFrom(DeskList.batches);
      _quantity.clear();
      _notes.clear();
      _item = row;
      _product = null;
      _productFailed = false;
    });
    final version = _epoch;
    try {
      final product = await _directory.product(row);
      if (_current && version == _epoch) {
        setState(() => _product = product);
      }
    } on DeskAccessLost {
      _revoke();
    } on Object {
      if (_current && version == _epoch) {
        setState(() => _productFailed = true);
      }
    }
  }

  void _changeQuantity(String _) {
    setState(() => _clearFrom(DeskList.batches));
    if (_validCount) {
      _timer = Timer(const Duration(milliseconds: 350), () => _read(DeskList.batches));
    }
  }

  Future<void> _verifyBatch(DeskChoice choice) async {
    if (!_editable || !_validCount || _product == null ||
        _pages[DeskList.batches]?.rows.contains(choice) != true) {
      return;
    }
    final version = ++_epoch;
    final item = _item!;
    final count = _count!;
    setState(() {
      _forgetReview();
      _batch = choice;
      _checking = true;
    });
    try {
      await _directory.verify();
      if (!_current || version != _epoch) {
        return;
      }
      final result = await widget.source.review(
        patientId: _patient!.id, prescriptionId: _order!.id,
        prescriptionItemId: item.id, batchId: choice.id, quantity: count,
      );
      await _directory.verify();
      if (!_current || version != _epoch) {
        return;
      }
      if (result.patientId != _patient!.id || result.prescriptionId != _order!.id ||
          result.prescriptionItemId != item.id || result.drugId != item.drug ||
          result.drugName != item.name || result.isControlled != _product!.controlled ||
          result.prescribedQuantity != item.prescribed ||
          result.batchId != choice.id || result.batchNumber != choice.name ||
          result.quantity != count || result.batchQuantity != choice.onHand ||
          result.batchExpiry != choice.expiry) {
        throw const PharmacyDispenseEvidenceChanged();
      }
      setState(() {
        _checking = false;
        _review = result;
      });
    } on DeskAccessLost {
      _revoke();
    } on Object {
      if (_current && version == _epoch) {
        setState(() {
          _clearFrom(DeskList.batches);
          _failed = DeskList.batches;
          _notice = 'Batch or order could not be verified. Refresh before review.';
        });
      }
    }
  }

  void _setPhysical(String _) => setState(() => _attested = false);
  void _setIdentity(bool? value) => setState(() {
    _identity = value == true;
    _attested = false;
  });
  void _setAttested(bool? value) => setState(() => _attested = value == true);

  void _showConfirmation() {
    if (_canReview) {
      FocusScope.of(context).unfocus();
      setState(() => _confirming = true);
    }
  }

  void _cancel() => setState(() => _confirming = false);

  Future<void> _send() async {
    final reviewed = _review;
    if (!_current || !_confirming || reviewed == null || _locked) {
      return;
    }
    final notes = _notes.text.trim();
    final physical = reviewed.isControlled ? _physical.text : null;
    final identity = _identity;
    final attested = _attested;
    final version = ++_epoch;
    setState(() {
      _confirming = false;
      _sending = true;
      _attempted = true;
      _forgetReview();
    });
    var handedToAdapter = false;
    try {
      final latest = await _directory.product(_item!);
      if (!_current || version != _epoch) {
        return;
      }
      if (latest != _product) {
        throw const PharmacyDispenseEvidenceChanged();
      }
      handedToAdapter = true;
      final receipt = await widget.source.dispenseOnce(
        reviewed: reviewed, idempotencyKey: const Uuid().v4(),
        notes: notes.isEmpty ? null : notes, physicalBatchNumber: physical,
        patientIdentityVerified: identity, controlledAttested: attested,
      );
      await _directory.verify();
      if (_current && version == _epoch) {
        setState(() => _receipt = receipt);
      }
    } on DeskAccessLost {
      _revoke();
    } on PharmacyDispenseEvidenceChanged {
      if (_current && version == _epoch) {
        setState(() => _notice = 'The order or stock changed. Nothing was sent. '
            'Reopen the desk for a fresh review.');
      }
    } on Object {
      if (_current && version == _epoch) {
        setState(() => _notice = handedToAdapter
            ? 'Outcome unconfirmed. Check the pharmacy record before taking '
                'further action. Do not repeat this dispense.'
            : 'Could not recheck the medication. Nothing was sent. Reopen for a fresh review.');
      }
    } finally {
      if (_current && version == _epoch) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _openSection(WidgetBuilder builder) async {
    if (_bound || !_editable) {
      return;
    }
    // A stock or catalogue edit can invalidate any open allocation.
    _changePatient();
    setState(() => _leaving = true);
    try {
      await _directory.verify();
      if (!mounted || !_current) {
        return;
      }
      await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: builder));
      await _directory.verify();
      if (_current) {
        setState(() => _leaving = false);
      }
    } on Object {
      _revoke();
    }
  }

  @override
  Widget build(BuildContext context) => _DeskLayout(this)._layout(context);
}
