import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/administration/data/payroll_currency.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';

void main() {
  final single = {
    'staff_id': '3',
    'pay_period_start': '2026-11-01',
    'pay_period_end': '2026-11-30',
    'base_salary': '123.45',
  };
  final bulk = {
    'pay_period_start': '2026-11-01',
    'pay_period_end': '2026-11-30',
    'salary_lookup': '{"3":"123.45"}',
  };
  test(
    'single payroll requires explicit denomination and preserves exact decimal',
    () {
      expect(
        () => Wd09cfAction.payrollCreate.parseBody(single),
        throwsFormatException,
      );
      for (final code in ['NGN', 'USD', 'GBP', 'EUR', 'GHS']) {
        final body = Wd09cfAction.payrollCreate.parseBody({
          ...single,
          'currency': code,
        });
        expect(body['currency'], code);
        expect(body['base_salary'], '123.45');
      }
      expect(
        () => Wd09cfAction.payrollCreate.parseBody({
          ...single,
          'currency': 'XYZ',
        }),
        throwsFormatException,
      );
      expect(
        () => Wd09cfAction.payrollCreate.parseBody({
          ...single,
          'currency': 'XOF',
        }),
        throwsFormatException,
      );
      expect(
        Wd09cfAction.payrollCreate.parseBody({
          ...single,
          'currency': 'XOF',
          'base_salary': '123.00',
        })['currency'],
        'XOF',
      );
    },
  );
  test('batch denomination is required, not derived from clinic locale', () {
    expect(
      () => SaOperation.payrollGenerate.prepare(bulk),
      throwsFormatException,
    );
    final request = SaOperation.payrollGenerate.prepare({
      ...bulk,
      'currency': 'USD',
    });
    expect(request.body['currency'], 'USD');
    expect(request.body['salary_lookup'], {'3': '123.45'});
    expect(
      () => SaOperation.payrollGenerate.prepare({...bulk, 'currency': 'XOF'}),
      throwsFormatException,
    );
  });
  test('legacy unknown amount is not silently named NGN', () {
    expect(payrollCurrencyLabel(null), 'Currency not recorded');
    expect(payrollCurrencyLabel('USD'), 'USD');
    expect(
      () => validatePayrollDenomination('NGN', ['10000000000']),
      throwsFormatException,
    );
  });
  test(
    'payroll print uses authoritative server PDF, only allowed staff roles',
    () {
      const source = ClinicPrintSource.payroll;
      expect(source.path(8), 'api/v1/printing/payroll/8.pdf');
      expect(source.allowsRole('admin'), isTrue);
      expect(source.allowsRole('accountant'), isTrue);
      for (final role in [
        'doctor',
        'nurse',
        'patient',
        'super_admin',
        'receptionist',
      ]) {
        expect(source.allowsRole(role), isFalse);
      }
      expect(
        source.validDisposition('attachment; filename=payroll-8.pdf', 8),
        isTrue,
      );
      expect(
        source.validDisposition('attachment; filename=payroll-9.pdf', 8),
        isFalse,
      );
    },
  );
}
