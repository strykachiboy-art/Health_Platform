import 'package:clinic_system_pro/core/currency/clinic_currency.dart';

/// Exact pinned backend catalogue; do not infer a denomination from locale.
const clinicPayrollCurrencies = clinicCurrencyCodes;

void validatePayrollDenomination(Object? code, Iterable<Object?> amounts) {
  if (!isClinicCurrency(code)) {
    throw const FormatException('Choose an explicit payroll currency.');
  }
  for (final amount in amounts) {
    if (amount == null) continue;
    currencyUnits(code, amount, integerDigits: 10);
  }
}

String payrollCurrencyLabel(Object? code) => isClinicCurrency(code)
    ? code as String
    : 'Currency not recorded';
