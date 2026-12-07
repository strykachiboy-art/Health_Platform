import 'package:flutter/material.dart';

import 'specialized_picker.dart';

class StockIntakeDialog extends StatefulWidget {
  const StockIntakeDialog({super.key, this.drugId, required this.picker});
  final int? drugId;
  final SpecializedPicker picker;
  @override
  State<StockIntakeDialog> createState() => _StockIntakeDialogState();
}

class _StockIntakeDialogState extends State<StockIntakeDialog> {
  final _form = GlobalKey<FormState>();
  final _fields = <String, TextEditingController>{};
  String _category = 'other';
  bool _controlled = false;
  SpecializedOption? _supplier;
  DateTime? _expiry;
  bool get _batch => widget.drugId != null;
  TextEditingController _c(String name) =>
      _fields.putIfAbsent(name, () => TextEditingController());
  String _text(String name) => _c(name).text.trim();
  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _field(
    String name, {
    bool required = false,
    bool integer = false,
    bool price = false,
  }) => TextFormField(
    controller: _c(name),
    decoration: InputDecoration(labelText: name),
    keyboardType: integer || price
        ? const TextInputType.numberWithOptions(decimal: true)
        : TextInputType.text,
    validator: (raw) {
      final value = (raw ?? '').trim();
      if (value.isEmpty) return required ? 'Required' : null;
      if (integer &&
          (!RegExp(r'^[0-9]+$').hasMatch(value) ||
              (int.tryParse(value) ?? -1) < 0 ||
              (int.tryParse(value) ?? 2147483648) > 2147483647)) {
        return 'Enter a valid whole number';
      }
      if (price &&
          (double.tryParse(value) == null ||
              !double.parse(value).isFinite ||
              double.parse(value) < 0)) {
        return 'Enter a valid amount';
      }
      return null;
    },
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      _batch
          ? 'Receive stock for drug #${widget.drugId}'
          : 'Register new drug in catalog',
    ),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!_batch) ...[
                _field('Drug Name', required: true),
                _field('Generic name'),
                _field('Manufacturer'),
                DropdownButtonFormField<String>(
                  initialValue: _category,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: [
                    for (final c in [
                      'antibiotic',
                      'analgesic',
                      'antiviral',
                      'antihistamine',
                      'vitamin',
                      'controlled_substance',
                      'other',
                    ])
                      DropdownMenuItem(
                        value: c,
                        child: Text(c.replaceAll('_', ' ')),
                      ),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _category = v;
                        if (v == 'controlled_substance') _controlled = true;
                      });
                    }
                  },
                ),
                _field('Dosage form'),
                _field('Strength'),
                _field('Barcode'),
                _field('RxNorm code'),
                _field('Unit price', price: true),
                CheckboxListTile(
                  title: const Text('Controlled medication'),
                  value: _controlled,
                  onChanged: _category == 'controlled_substance'
                      ? null
                      : (v) => setState(() => _controlled = v ?? false),
                ),
              ] else ...[
                _field('Batch Number', required: true),
                _field('Quantity', required: true, integer: true),
                _field('Reorder level (default 20)', integer: true),
                OutlinedButton(
                  onPressed: () async {
                    final now = DateTime.now();
                    final tomorrow = DateTime(now.year, now.month, now.day + 1);
                    final selected = await showDatePicker(
                      context: context,
                      initialDate: _expiry ?? tomorrow,
                      firstDate: tomorrow,
                      lastDate: DateTime(now.year + 30),
                    );
                    if (mounted && selected != null) {
                      setState(() => _expiry = selected);
                    }
                  },
                  child: Text(
                    _expiry == null
                        ? 'Select expiry date'
                        : 'Expiry: ${_expiry!.toIso8601String().substring(0, 10)}',
                  ),
                ),
                OutlinedButton(
                  onPressed: () async {
                    final selected = await widget.picker.choose(
                      context,
                      title: 'Select supplier',
                      path: 'api/v1/pharmacy/selection/suppliers',
                      roles: const {'pharmacist'},
                      shared: true,
                    );
                    if (mounted && selected != null) {
                      setState(() => _supplier = selected);
                    }
                  },
                  child: Text(
                    _supplier == null
                        ? 'Find supplier (optional)'
                        : '${_supplier!.label} #${_supplier!.id}',
                  ),
                ),
                if (_supplier != null)
                  TextButton(
                    onPressed: () => setState(() => _supplier = null),
                    child: const Text('Clear supplier'),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate() || (_batch && _expiry == null)) {
            return;
          }
          Navigator.pop(context, <String, dynamic>{
            if (!_batch) ...{
              'name': _text('Drug Name'),
              'category': _category,
              'generic_name': _text('Generic name'),
              'manufacturer': _text('Manufacturer'),
              'dosage_form': _text('Dosage form'),
              'strength': _text('Strength'),
              'barcode': _text('Barcode'),
              'rxnorm_code': _text('RxNorm code'),
              'unit_price': double.tryParse(_text('Unit price')),
              'is_controlled': _controlled,
            } else ...{
              'batch_number': _text('Batch Number'),
              'quantity': int.parse(_text('Quantity')),
              'expiry_date': _expiry!.toIso8601String().substring(0, 10),
              'reorder_level':
                  int.tryParse(_text('Reorder level (default 20)')) ?? 20,
              'supplier_id': _supplier?.id,
            },
          });
        },
        child: Text(_batch ? 'Add Batch' : 'Register'),
      ),
    ],
  );
}
