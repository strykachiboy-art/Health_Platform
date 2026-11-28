/// Mirror the staged backend denomination contract. Never infer or convert.
const clinicPayrollCurrencies = <String>[
  'NGN',
  'USD',
  'GBP',
  'EUR',
  'GHS',
  'XOF',
];

void validatePayrollDenomination(Object? code, Iterable<Object?> amounts) {
  if (!clinicPayrollCurrencies.contains(code)) {
    throw const FormatException('Choose an explicit payroll currency.');
  }
  for (final amount in amounts) {
    if (amount == null) continue;
    if (amount is! String || !RegExp(r'^\d+(?:\.\d{1,2})?$').hasMatch(amount)) {
      throw const FormatException('Invalid payroll amount.');
    }
    final parts = amount.split('.');
    if (BigInt.parse(parts.first) >= BigInt.from(10000000000) ||
        (code == 'XOF' &&
            parts.length == 2 &&
            BigInt.parse(parts.last) != BigInt.zero)) {
      throw const FormatException(
        'Amount exceeds currency precision or range.',
      );
    }
  }
}

String payrollCurrencyLabel(Object? code) =>
    clinicPayrollCurrencies.contains(code)
    ? code as String
    : 'Currency not recorded';
