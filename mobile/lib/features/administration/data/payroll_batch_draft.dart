import 'dart:convert';

/// Keeps monetary inputs exact; the existing SaOperation contract validates
/// the selected currency's precision and the pay period before any write.
class PayrollBatchDraft {
  final Map<int, String> _amounts = {};
  Map<int, String> get entries => Map.unmodifiable(_amounts);
  void add(int id) {
    if (id <= 0 ||
        id > 2147483647 ||
        _amounts.containsKey(id) ||
        _amounts.length >= 100) {
      throw const FormatException('Select 1–100 distinct staff records.');
    }
    _amounts[id] = '';
  }

  void change(int id, String value) {
    if (!_amounts.containsKey(id)) {
      throw const FormatException('Staff not selected.');
    }
    _amounts[id] = value;
  }

  void remove(int id) => _amounts.remove(id);
  void clear() => _amounts.clear();
  static bool validAmount(String value) =>
      RegExp(r'^\d{1,12}(?:\.\d{1,3})?$').hasMatch(value);
  String get payload =>
      jsonEncode({for (final e in _amounts.entries) '${e.key}': e.value});
  String? get total {
    if (_amounts.isEmpty || _amounts.values.any((v) => !validAmount(v))) {
      return null;
    }
    final milli = _amounts.values.fold<BigInt>(BigInt.zero, (sum, v) {
      final parts = v.split('.');
      return sum +
          BigInt.parse(parts[0]) * BigInt.from(1000) +
          BigInt.parse(parts.length == 2 ? parts[1].padRight(3, '0') : '000');
    });
    return '${milli ~/ BigInt.from(1000)}.${(milli % BigInt.from(1000)).toString().padLeft(3, '0')}';
  }
}
