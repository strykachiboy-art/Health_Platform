part of 'pharmacy_dispensing_desk.dart';

const _canvas = PremiumWorkspaceTokens.legacyCanvas;
const _panel = PremiumWorkspaceTokens.legacyPanel;
const _shelf = PremiumWorkspaceTokens.legacyElevated;
const _selected = PremiumWorkspaceTokens.legacySelection;
const _rule = PremiumWorkspaceTokens.legacyBorder;
const _ink = PremiumWorkspaceTokens.legacyInk;
const _slate = PremiumWorkspaceTokens.legacySecondaryInk;
const _mint = PremiumWorkspaceTokens.legacyMint;
const _amber = Color(0xFFF3C080);
const _hint = TextStyle(color: _slate, fontSize: 13, height: 1.4);
const _heading = TextStyle(color: _ink, fontSize: 15, fontWeight: FontWeight.w600);
const _gap = SizedBox(height: 12);

ThemeData _theme() {
  final colors = ColorScheme.fromSeed(
    seedColor: _mint, brightness: Brightness.dark,
  ).copyWith(primary: _mint, onPrimary: PremiumWorkspaceTokens.legacyOnMint, surface: _panel,
    onSurface: _ink, onSurfaceVariant: _slate, outline: _rule);
  final border = OutlineInputBorder(borderRadius: BorderRadius.circular(7),
      borderSide: const BorderSide(color: _rule));
  return applyPremiumWorkspaceTheme(ThemeData(
    useMaterial3: true, colorScheme: colors, scaffoldBackgroundColor: _canvas,
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: _canvas, hintStyle: _hint,
      isDense: true, contentPadding: const EdgeInsets.all(14),
      enabledBorder: border, border: border,
      focusedBorder: border.copyWith(borderSide: const BorderSide(color: _mint)),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      minimumSize: const Size(80, 46), foregroundColor: PremiumWorkspaceTokens.legacyOnMint,
      backgroundColor: _mint, textStyle: const TextStyle(fontWeight: FontWeight.w600),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
      minimumSize: const Size(72, 42), foregroundColor: _ink,
      side: const BorderSide(color: PremiumWorkspaceTokens.legacyStrongBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    )),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: _ink)),
    dividerColor: _rule,
  ));
}

Widget _stack(List<Widget> children) => Column(
  mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
  children: children,
);

Widget _option(BuildContext context, {required String id, required Widget child,
    required VoidCallback onTap, bool active = false}) => Semantics(
  selected: active, button: true,
  child: Material(
    color: active ? workspaceTone(context, _selected) : Colors.transparent,
    child: InkWell(
      key: ValueKey(id), onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(border: Border(
          left: BorderSide(width: 3, color: active ? workspaceTone(context, _mint) : Colors.transparent),
        )),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
        child: child,
      ),
    ),
  ),
);

extension _DeskLayout on _DeskState {
  Widget _layout(BuildContext context) {
    if (_closed || !_current) {
      return Scaffold(appBar: AppBar(title: const Text('Pharmacy')),
        body: const Center(child: Text('Pharmacy session unavailable.')));
    }
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final wide = MediaQuery.sizeOf(context).width >= 1040 && scale <= 1.35;
    final canExit = Navigator.of(context).canPop();
    final back = IconButton(tooltip: 'Back', onPressed: _sending ? null :
        () => Navigator.of(context).maybePop(), icon: const Icon(Icons.arrow_back));
    return Theme(data: workspaceThemeFor(context, _theme()), child: PopScope<Object?>(
      canPop: !_sending && !_confirming,
      onPopInvokedWithResult: (popped, result) {
        if (!popped && _confirming) {
          _cancel();
        }
      },
      child: Scaffold(
        key: const ValueKey('ui04-desk'),
        body: SafeArea(child: _confirming ? _confirmation() : Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide) Container(
              width: 64, decoration: BoxDecoration(
                color: premiumWorkspaceThemeStaged ? workspaceTone(context, PremiumWorkspacePalette.rail) : null,
                border: Border(right: BorderSide(color: workspaceTone(context, _rule)))),
              child: SingleChildScrollView(primary: false, child: Column(children: [
                const SizedBox(height: 16),
                Container(padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: workspaceTone(context, _panel), border: Border.all(color: workspaceTone(context, _rule)),
                    borderRadius: BorderRadius.circular(8)),
                  child: Text('CSP', style: TextStyle(fontSize: 11,
                      fontWeight: FontWeight.bold, color: workspaceTone(context, _mint)))),
                const SizedBox(height: 24),
                Tooltip(message: 'Pharmacy',
                  child: Icon(Icons.local_pharmacy_outlined, color: workspaceTone(context, _mint))),
                if (canExit) ...[_gap, back],
              ])),
            ),
            Expanded(child: SingleChildScrollView(
              key: const ValueKey('ui04-scroll'),
              child: _stack([
                Padding(padding: EdgeInsets.symmetric(horizontal: wide ? 24 : 14, vertical: 12),
                  child: Wrap(spacing: 16, runSpacing: 6, alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center, children: [
                      if (!wide && canExit) back,
                      Text('Clinic #${_directory.clinic}', style: _heading.copyWith(color: workspaceTone(context, _ink))),
                      Text('Pharmacist  ·  #${_directory.user}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
                    ])),
                Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
                _navigation(wide),
                Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
                _identityBar(wide),
                Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
                Padding(padding: EdgeInsets.all(wide ? 24 : 14), child: _attempted
                  ? _outcome()
                  : wide ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 316, child: _worklist()),
                      const SizedBox(width: 20),
                      Expanded(child: _medication(wide)),
                    ])
                  : _stack([_worklist(), const SizedBox(height: 18), _medication(wide)])),
              ]),
            )),
          ],
        )),
      ),
    ));
  }

  Widget _navigation(bool wide) => Padding(
    padding: EdgeInsets.symmetric(horizontal: wide ? 24 : 14),
    child: Wrap(spacing: 18, crossAxisAlignment: WrapCrossAlignment.center, children: [
      const Text('Pharmacy', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      Semantics(selected: true, child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: workspaceTone(context, _mint), width: 2))),
        child: const Text('Dispensing'))),
      if (!_bound && !_attempted) ...[
        TextButton(onPressed: _editable ? () => _openSection(widget.inventoryBuilder!) : null,
          child: const Text('Stock & inventory')),
        TextButton(onPressed: _editable ? () => _openSection(
          (_) => PharmacyRegistryScreen(inventory: widget.source.inventory)) : null,
          child: const Text('Drug catalogue')),
      ],
    ]),
  );

  Widget _identityBar(bool wide) => ColoredBox(
    color: workspaceTone(context, _panel), child: Padding(
      padding: EdgeInsets.symmetric(horizontal: wide ? 24 : 14, vertical: 12),
      child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 12, runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center, children: [
          Wrap(spacing: 16, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(_patient?.name ?? 'Select a patient',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: workspaceTone(context, _ink))),
              if (_patient != null && !_bound)
                Text('Patient #${_patient!.id}  ·  ${_patient!.detail}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
            ]),
          if (_patient != null && !_bound && !_attempted)
            OutlinedButton(onPressed: _editable ? _changePatient : null,
              child: const Text('Change patient')),
        ]),
    ),
  );

  Widget _directoryList(DeskList kind, Widget Function(DeskChoice) row) {
    final result = _pages[kind];
    if (_failed == kind) {
      return _stack([
        Text('Records unavailable. Check the selection and connection.',
            style: TextStyle(color: workspaceTone(context, _amber))),
        Align(alignment: Alignment.centerLeft, child: TextButton(
          onPressed: () => _read(kind), child: const Text('Refresh'))),
      ]);
    }
    if (_loading == kind) {
      return const LinearProgressIndicator(semanticsLabel: 'Checking available records');
    }
    if (result == null) {
      return const SizedBox.shrink();
    }
    if (result.rows.isEmpty && result.page == 1) {
      return Text(switch (kind) {
        DeskList.patients => 'No matching active patients.',
        DeskList.orders => 'No pending prescription found.',
        DeskList.items => 'No pending items on this order.',
        DeskList.batches => 'No eligible batch for this quantity.',
      }, style: _hint.copyWith(color: workspaceTone(context, _slate)));
    }
    final body = _stack([for (final entry in result.rows) row(entry)]);
    return _stack([
      if (result.rows.length > 5)
        ConstrainedBox(constraints: const BoxConstraints(maxHeight: 410),
          child: SingleChildScrollView(primary: false, child: body))
      else body,
      if (result.more || result.page > 1)
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton(onPressed: result.page > 1 ? () => _read(kind, result.page - 1) : null,
            child: const Text('Previous')),
          Text('Page ${result.page}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
          TextButton(onPressed: result.more && result.page < 1000
            ? () => _read(kind, result.page + 1) : null, child: const Text('Next')),
        ]),
    ]);
  }

  Widget _worklist() {
    final patients = _patient == null;
    final kind = patients ? DeskList.patients : DeskList.orders;
    return _stack([
      Text(patients ? 'Find patient' : 'Patient prescriptions', style: _heading.copyWith(color: workspaceTone(context, _ink))),
      _gap,
      if (!_bound) ...[
        TextField(key: ValueKey(patients ? 'ui04-patient' : 'ui04-rx'),
          controller: _term, enabled: _editable, textInputAction: TextInputAction.search,
          inputFormatters: [LengthLimitingTextInputFormatter(150)],
          onChanged: _search, onSubmitted: (_) => _read(kind),
          decoration: InputDecoration(fillColor: workspaceTone(context, _panel),
            hintText: patients ? 'Name or #ID' : 'Find prescription by #ID',
            suffixIcon: IconButton(tooltip: 'Search', onPressed: () => _read(kind),
              icon: const Icon(Icons.search, size: 20)))),
        _gap,
      ],
      Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
      if (patients)
        _directoryList(kind, (p) => _option(context, id: 'patient-${p.id}',
          onTap: () => _choosePatient(p),
          child: _stack([Text(p.name, style: _heading.copyWith(color: workspaceTone(context, _ink))),
            Text('Patient #${p.id}  ·  ${p.detail}', style: _hint.copyWith(color: workspaceTone(context, _slate)))])))
      else
        _directoryList(kind, (rx) {
          final expanded = _order?.id == rx.id;
          final page = _pages[DeskList.items];
          return _stack([
            _option(context, id: 'rx-${rx.id}', onTap: () => _openOrder(rx), child: Row(children: [
              Expanded(child: Wrap(spacing: 10, runSpacing: 4, children: [
                Text('Rx #${rx.id}', style: _heading.copyWith(color: workspaceTone(context, _ink))), Text('Active', style: _hint.copyWith(color: workspaceTone(context, _slate))),
                if (expanded && page != null && page.page == 1 && !page.more)
                  Text('${page.rows.length} pending', style: _hint.copyWith(color: workspaceTone(context, _slate))),
              ])),
              Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18, color: workspaceTone(context, _slate)),
            ])),
            if (expanded) _directoryList(DeskList.items, (item) {
              final selected = _item?.id == item.id;
              return _option(context, id: 'item-${item.id}', active: selected,
                onTap: () => _chooseItem(item), child: Row(children: [
                  Icon(selected ? Icons.check : Icons.medication_outlined,
                    color: selected ? workspaceTone(context, _mint) : workspaceTone(context, _slate), size: 16),
                  const SizedBox(width: 10),
                  Expanded(child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 10,
                    children: [Text(item.name), Text('#${item.id}', style: _hint.copyWith(color: workspaceTone(context, _slate)))])),
                ]));
            }),
            Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
          ]);
        }),
    ]);
  }

  Widget _medication(bool wide) {
    final item = _item;
    final product = _product;
    if (item != null && product == null) {
      return _productFailed
          ? _stack([
              Text('Medication details unavailable. Check the selected item.',
                  style: TextStyle(color: workspaceTone(context, _amber))),
              TextButton(onPressed: () => _chooseItem(item), child: const Text('Check medication')),
            ])
          : const LinearProgressIndicator(semanticsLabel: 'Checking medication');
    }
    final amount = _quantity.text;
    final pad = EdgeInsets.all(wide ? 26.0 : 16.0);
    return Container(
      decoration: BoxDecoration(color: workspaceTone(context, _panel), border: Border.all(color: workspaceTone(context, _rule)),
        borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 10)),
      clipBehavior: Clip.antiAlias,
      child: item == null ? Padding(padding: pad, child: _stack([
        Align(alignment: Alignment.centerLeft,
          child: Icon(Icons.receipt_long_outlined, color: workspaceTone(context, _slate), size: 28)),
        _gap,
        Text(_patient == null ? 'Start a dispense' : 'Select a prescription item',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        _gap,
        Text(_patient == null
          ? 'Search for the patient and confirm their record to view pending prescriptions.'
          : 'Choose the medication to check the remaining quantity and eligible batches.',
          style: _hint.copyWith(color: workspaceTone(context, _slate))),
      ])) : _stack([
        Padding(padding: pad, child: _stack([
          Text(_product!.title, key: const ValueKey('ui04-medication'),
            style: TextStyle(color: workspaceTone(context, _ink), fontSize: wide ? 24 : 20,
              height: 1.22, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('Rx #${_order!.id}  ·  Item #${item.id}  ·  Drug #${item.drug}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
          const SizedBox(height: 24),
          Wrap(spacing: 36, runSpacing: 16, children: [
            SizedBox(width: 194, child: _stack([
              Text('Quantity to dispense', style: _hint.copyWith(color: workspaceTone(context, _slate))),
              const SizedBox(height: 6),
              TextField(key: const ValueKey('ui04-quantity'), controller: _quantity,
                enabled: _editable, keyboardType: TextInputType.number,
                inputFormatters: [TextInputFormatter.withFunction((old, next) =>
                  RegExp(r'^[0-9]{0,10}$').hasMatch(next.text) ? next : old)],
                decoration: const InputDecoration(hintText: '0', suffixText: 'units'),
                onChanged: _changeQuantity,
                onSubmitted: (_) => _read(DeskList.batches)),
            ])),
            for (final field in [
              ('Prescribed', item.prescribed),
              ('Remaining', _batch?.remaining ?? item.remaining),
            ]) Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(field.$1, style: _hint.copyWith(color: workspaceTone(context, _slate))), _gap,
              Text('${field.$2} units', style: _heading.copyWith(color: workspaceTone(context, _ink))),
            ]),
          ]),
          if (amount.isNotEmpty && !_validCount) ...[
            _gap, Text('Enter 1 to ${item.remaining} units.', style: TextStyle(color: workspaceTone(context, _amber))),
          ],
          const SizedBox(height: 22), Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)), const SizedBox(height: 20),
          Text('Eligible batches', style: _heading.copyWith(color: workspaceTone(context, _ink))), _gap,
          if (!_validCount)
            Text('Enter a quantity to check stock.', style: _hint.copyWith(color: workspaceTone(context, _slate)))
          else
            LayoutBuilder(builder: (context, space) {
              final table = space.maxWidth >= 590 &&
                  MediaQuery.textScalerOf(context).scale(14) < 18;
              return _stack([
                if (table) ...[
                  Padding(padding: const EdgeInsets.fromLTRB(45, 0, 10, 8),
                    child: Row(children: [
                      Expanded(flex: 2, child: Text('Batch ID', style: _hint.copyWith(color: workspaceTone(context, _slate)))),
                      Expanded(flex: 4, child: Text('Batch number', style: _hint.copyWith(color: workspaceTone(context, _slate)))),
                      Expanded(flex: 2, child: Text('On hand', style: _hint.copyWith(color: workspaceTone(context, _slate)))),
                      Expanded(flex: 3, child: Text('Expiry', textAlign: TextAlign.end, style: _hint.copyWith(color: workspaceTone(context, _slate)))),
                    ])),
                  Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
                ],
                _directoryList(DeskList.batches, (b) {
                  final active = b.id == _batch?.id;
                  return _stack([
                    _option(context, id: 'batch-${b.id}', active: active, onTap: () => _verifyBatch(b),
                      child: Row(children: [
                        Icon(active ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            size: 20, color: active ? workspaceTone(context, _mint) : workspaceTone(context, _slate)),
                        const SizedBox(width: 12),
                        if (table) ...[
                          Expanded(flex: 2, child: Text('#${b.id}')),
                          Expanded(flex: 4, child: Text(b.name, style: _heading.copyWith(color: workspaceTone(context, _ink)))),
                          Expanded(flex: 2, child: Text('${b.onHand} units')),
                          Expanded(flex: 3, child: Text(b.expiry!, textAlign: TextAlign.end)),
                        ] else Expanded(child: _stack([
                          Text(b.name, style: _heading.copyWith(color: workspaceTone(context, _ink))), Text('Batch #${b.id}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
                          Text('${b.onHand} units on hand', style: _hint.copyWith(color: workspaceTone(context, _slate))),
                          Text('Expiry ${b.expiry}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
                        ])),
                      ])),
                    Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
                  ]);
                }),
              ]);
            }),
          if (_notice != null) ...[_gap, Text(_notice!, style: TextStyle(color: workspaceTone(context, _amber)))],
          if (_review?.isControlled == true) _controlled(),
          const SizedBox(height: 20),
          Text('Dispensing note (optional)', style: _hint.copyWith(color: workspaceTone(context, _slate))),
          const SizedBox(height: 7),
          TextField(key: const ValueKey('ui04-notes'), controller: _notes,
            enabled: _editable, minLines: 2, maxLines: 4,
            inputFormatters: [LengthLimitingTextInputFormatter(2000)],
            decoration: const InputDecoration(hintText: 'Add a note for this dispense')),
        ])),
        Divider(height: 1, thickness: 1, color: workspaceTone(context, _rule)),
        ColoredBox(color: workspaceTone(context, _shelf), child: Padding(
          padding: EdgeInsets.symmetric(horizontal: wide ? 26 : 16, vertical: 18),
          child: _reviewBar(),
        )),
      ]),
    );
  }

  Widget _controlled() {
    if (!roleGapControlledStaged) {
      return Padding(padding: const EdgeInsets.only(top: 16),
        child: Text('Controlled dispensing held in this build.', style: TextStyle(color: workspaceTone(context, _amber))));
    }
    final match = _physical.text == _review!.batchNumber;
    return _stack([
      _gap, Text('Controlled medication', style: _heading.copyWith(color: workspaceTone(context, _ink))),
      if (_review!.prescriptionExpiry != null)
        Text('Order expiry  ·  ${_review!.prescriptionExpiry}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
      _gap, Text('Enter the batch number from the physical pack', style: _hint.copyWith(color: workspaceTone(context, _slate))),
      _gap, TextField(key: const ValueKey('ui04-physical'), controller: _physical,
        autocorrect: false, enableSuggestions: false, onChanged: _setPhysical),
      if (!match && _physical.text.isNotEmpty)
        Text('Batch mismatch. Check the pack and the selected batch.',
            style: TextStyle(color: workspaceTone(context, _amber))),
      Material(
        type: MaterialType.transparency,
        child: CheckboxListTile(key: const ValueKey('ui04-identity'), contentPadding: EdgeInsets.zero,
          value: _identity, onChanged: _setIdentity,
          title: const Text('I independently verified the patient identity')),
      ),
      Material(
        type: MaterialType.transparency,
        child: CheckboxListTile(key: const ValueKey('ui04-attest'), contentPadding: EdgeInsets.zero,
          value: _attested, onChanged: match && _identity ? _setAttested : null,
          title: const Text('I attest to this controlled dispense'),
          subtitle: const Text('The server must verify the credential and sealed order.')),
      ),
    ]);
  }

  String get _patientText => _bound ? _patient!.name : '${_patient!.name} · #${_patient!.id}';

  Widget _reviewBar() {
    final verified = _review != null;
    final summary = _stack([
      Text('$_patientText  ·  ${_product!.title}'),
      if (_batch != null) Text('$_count units  ·  ${_batch!.name}', style: _hint.copyWith(color: workspaceTone(context, _slate))),
    ]);
    final actions = Wrap(spacing: 14, runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(_checking ? 'Checking…' : verified ? 'Verified online' : 'Awaiting verification',
            key: const ValueKey('ui04-status'), style: _hint.copyWith(color: workspaceTone(context, _slate))),
        OutlinedButton(key: const ValueKey('ui04-recheck'),
          onPressed: _editable && !_checking && _batch != null
              ? () => _verifyBatch(_batch!) : null, child: const Text('Recheck')),
        FilledButton(key: const ValueKey('ui04-review'),
          onPressed: _canReview ? _showConfirmation : null,
          child: const Text('Review dispense')),
      ]);
    return LayoutBuilder(builder: (context, space) =>
      space.maxWidth >= 760 && MediaQuery.textScalerOf(context).scale(14) <= 16
        ? Row(children: [Expanded(child: summary), const SizedBox(width: 14),
            Flexible(flex: 2, child: actions)])
        : _stack([summary, _gap, actions]));
  }

  Widget _confirmation() {
    final r = _review!;
    return Center(child: AlertDialog(
      key: const ValueKey('ui04-confirmation'), scrollable: true,
      insetPadding: const EdgeInsets.all(12),
      title: const Text('Confirm one dispense?'),
      content: _stack([
        Text(_patientText, style: _heading.copyWith(color: workspaceTone(context, _ink))),
        Text('Rx #${r.prescriptionId}  ·  Item #${r.prescriptionItemId}'),
        _gap, Text(_product!.title, style: _heading.copyWith(color: workspaceTone(context, _ink))),
        Text('${r.quantity} units  ·  Batch ${r.batchNumber} (#${r.batchId})'),
        Text('Expires ${r.batchExpiry}  ·  ${r.batchQuantity} on hand'),
        if (r.isControlled) const Text('Controlled verification completed locally.'),
        if (_notes.text.trim().isNotEmpty) ...[_gap, Text(_notes.text.trim())],
        _gap, Text('The server will recheck this allocation. If the outcome is '
            'unclear, check the pharmacy record before taking any further action.',
            style: _hint.copyWith(color: workspaceTone(context, _slate))),
      ]),
      actions: [
        TextButton(onPressed: _cancel, child: const Text('Back to review')),
        FilledButton(key: const ValueKey('ui04-confirm'), onPressed: _send,
            child: const Text('Confirm dispense once')),
      ],
    ));
  }

  Widget _outcome() {
    final record = _receipt;
    return Semantics(liveRegion: true, child: _stack([
      if (_sending) ...[
        const LinearProgressIndicator(), _gap,
        const Text('Checking the allocation and reading back the result…'),
      ] else if (record != null) ...[
        Text('Dispense #${record.id} confirmed', style: _heading.copyWith(color: workspaceTone(context, _ink))),
        Text('Rx #${record.prescriptionId}  ·  ${_product!.title}  ·  ${_batch!.name}'),
        Text('${record.lines.single.quantityDispensed} units  ·  ${record.status}'),
        _gap, const Text('Confirmed by server readback. Close this desk before the next dispense.'),
      ] else Text(_notice ?? 'Review the pharmacy record before continuing.',
          style: TextStyle(color: workspaceTone(context, _amber))),
    ]));
  }
}
