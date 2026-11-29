import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/billing/data/billing_outstanding_remote_data_source.dart';
import 'package:clinic_system_pro/features/billing/data/billing_invoice_create_remote_data_source.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/core/currency/clinic_currency.dart';
import 'package:clinic_system_pro/core/currency/currency_search.dart';
import 'package:clinic_system_pro/features/administration/data/wd09cf_operation_contract.dart';
import 'package:clinic_system_pro/features/administration/data/sa_workspace_contract.dart';
import 'package:clinic_system_pro/features/billing/data/models/invoice_creation.dart';
import 'package:clinic_system_pro/features/billing/data/models/billing_payment.dart';
import 'package:clinic_system_pro/features/billing/data/models/outstanding_invoice.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_snapshot.dart';
import 'package:clinic_system_pro/features/dashboard/data/models/dashboard_extended_sections.dart';

void main() {
  test('all 155 backend codes have exact minor-unit validation', () {
    expect(clinicCurrencyCodes.length, 155);
    expect(clinicCurrencyCodes.toSet(), clinicCurrencyCatalogue.keys.toSet());
    for (final e in clinicCurrencyCatalogue.entries) {
      final precision = e.value.minorUnits;
      final valid = precision == 0 ? '1' : '0.${'1'.padLeft(precision, '0')}';
      expect(currencyUnits(e.key, valid, integerDigits: 8), BigInt.one);
      final invalid = '0.${'1'.padLeft(precision + 1, '0')}';
      expect(() => currencyUnits(e.key, invalid, integerDigits: 8), throwsFormatException);
    }
    expect(isClinicCurrency('XXX'), isFalse);
    expect(currencyUnits('JPY', '1.000', integerDigits: 8), BigInt.one);
  });
  test('live catalogue rejects drift, duplicates and missing entries', () {
    final items = clinicCurrencyCatalogue.entries.map((e) => <String, dynamic>{
      'code': e.key, 'name': e.value.name, 'minor_units': e.value.minorUnits,
    }).toList();
    final data = <String,dynamic>{'version': currencyCatalogueVersion, 'scope': 'payroll', 'items': items};
    final envelope = <String,dynamic>{'success': true, 'data': data};
    verifyCurrencyCatalogue(envelope);
    items[0] = items[1];
    expect(() => verifyCurrencyCatalogue(envelope), throwsFormatException);
  });
  test('single and bulk payroll accept three decimals, not fractional yen', () {
    final fields = {'staff_id':'3','pay_period_start':'2026-11-01','pay_period_end':'2026-11-30','base_salary':'123.125','currency':'KWD'};
    expect(Wd09cfAction.payrollCreate.parseBody(fields)['base_salary'], '123.125');
    expect(() => Wd09cfAction.payrollCreate.parseBody({...fields,'currency':'JPY'}), throwsFormatException);
    expect(SaOperation.payrollGenerate.prepare({'pay_period_start':'2026-11-01','pay_period_end':'2026-11-30','currency':'KWD','salary_lookup':'{"3":"123.125"}'}).body['currency'], 'KWD');
  });
  test('default preference is optional and does not imply financial denomination', () {
    final fields = {'expected_version':'3','language':'en','date_format':'YYYY-MM-DD','time_format':'24h'};
    expect(Wd09cfAction.settingsUpdate.parseBody(fields).containsKey('default_currency'), isFalse);
    expect(Wd09cfAction.settingsUpdate.parseBody({...fields,'default_currency':'JPY'})['default_currency'], 'JPY');
    expect(() => Wd09cfAction.settingsUpdate.parseBody({...fields,'default_currency':'XXX'}), throwsFormatException);
  });
  test('invoice request preserves three decimals and rejects unsupported money', () {
    InvoiceDraft draft(String code, String price) => InvoiceDraft(patientId: 1, currency: code, items: [InvoiceDraftItem(description:'Consultation', quantity:1,unitPrice:price)]);
    expect(draft('KWD','1.125').toJson()['currency'], 'KWD');
    expect(() => draft('JPY','1.01').toJson(), throwsFormatException);
    expect(() => draft('NGN','100000000').toJson(), throwsFormatException);
    expect(() => draft('XXX','1').toJson(), throwsFormatException);
  });
  test('manual payments preserve denomination and restrict gateway', () {
    const invoice = OutstandingInvoice(id:1,clinicId:1,patientId:1,appointmentId:null,invoiceNumber:'INV-1',currency:'KWD',totalAmount:'10.125',amountPaid:'0.000',status:OutstandingInvoiceStatus.issued,dueDate:null,isInsuranceClaim:false,insuranceProvider:null,createdAt:'2026-11-01T00:00:00Z',updatedAt:'2026-11-01T00:00:00Z');
    expect(const BillingPaymentDraft(invoice:invoice,flow:BillingPaymentFlow.directRecord,amount:'1.125',method:'cash').toJson()['amount'], '1.125');
    expect(() => const BillingPaymentDraft(invoice:invoice,flow:BillingPaymentFlow.gatewayInitialize,amount:'1.125',method:'card',gateway:'stripe').toJson(), throwsFormatException);
    expect(() => const BillingPaymentDraft(invoice:invoice,flow:BillingPaymentFlow.directRecord,amount:'1.1251',method:'cash').toJson(), throwsFormatException);
  });
  test('patient dashboard accepts null mixed scalar, retains exact currency and unknown count', () {
    final overview = <String,dynamic>{'upcoming_appointments':0,'active_prescriptions':0,'active_admissions':0,'unread_notifications':0,'outstanding_balance':null,'outstanding_balance_by_currency':<String,dynamic>{'NGN':'100000.500','KWD':'1.125'},'outstanding_balance_unknown_count':1};
    final parsed = DashboardOverview.fromJson(overview, DashboardFamily.patient);
    expect(parsed.values.containsKey('outstanding_balance'), isFalse);
    final sections = DashboardExtendedSections.fromPayload({'overview':overview}, 'patient');
    expect(sections.sections.single.breakdowns.single.entries, ['NGN 100000.500','KWD 1.125','1 record(s) with unknown or invalid currency; excluded from totals.']);
    expect(() => DashboardOverview.fromJson({...overview,'outstanding_balance':'100001.625'}, DashboardFamily.patient), throwsFormatException);
  });
  test('accountant breakdown separates currencies and rejects scalar drift', () {
    final overview = <String,dynamic>{
      'outstanding_invoice_count':2,'overdue_invoice_count':1,'successful_payments_today':1,'pending_payment_count':0,
      'outstanding_invoice_amount':null,'outstanding_invoice_amount_by_currency':<String,dynamic>{'NGN':'100.000','USD':'50.00'},'outstanding_invoice_amount_unknown_count':0,
      'overdue_invoice_amount':'25.00','overdue_invoice_amount_by_currency':<String,dynamic>{'USD':'25.000'},'overdue_invoice_amount_unknown_count':0,
      'successful_payments_today_amount':'0.00','successful_payments_today_amount_by_currency':<String,dynamic>{},'successful_payments_today_amount_unknown_count':0,
    };
    expect(DashboardOverview.fromJson(overview, DashboardFamily.finance).values.containsKey('outstanding_invoice_amount'), isFalse);
    final section = DashboardExtendedSections.fromPayload({'overview':overview}, 'accountant').sections.single;
    expect(section.breakdowns.first.entries, ['NGN 100.000','USD 50.00']);
    expect(section.breakdowns[1].entries, ['USD 25.000']);
    expect(() => DashboardOverview.fromJson({...overview,'overdue_invoice_amount':'26.00'}, DashboardFamily.finance), throwsFormatException);
  });
  test('live catalogue GET binds exact bearer and rejects changed clinic session', () async {
    var clinic = 3;
    var change = false;
    var gets = 0;
    final guard = SessionNavigationGuard()..markSessionAvailable();
    addTearDown(guard.dispose);
    final client = MockClient((request) async {
      gets++;
      expect(request.method, 'GET');
      expect(request.url.path, '/api/v1/settings/currencies');
      expect(request.headers['authorization'], 'Bearer currency-token');
      if (change) clinic = 4;
      return http.Response.bytes(utf8.encode(jsonEncode({'success':true,'data':{
        'version':currencyCatalogueVersion,'scope':'payroll','items':[
          for (final e in clinicCurrencyCatalogue.entries) {'code':e.key,'name':e.value.name,'minor_units':e.value.minorUnits},
        ],
      }})), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });
    addTearDown(client.close);
    final source = BillingInvoiceCreateRemoteDataSource(reader: BillingOutstandingRemoteDataSource(
      apiClient:ApiClient(config:const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:client),
      loadSession:() async => AuthSessionState.ready(AuthTokenResponse(accessToken:'currency-token',refreshToken:'currency-refresh',userId:42,role:'admin',clinicContextId:clinic)),
      sessionNavigationGuard:guard,
    ));
    await source.verifyLiveCurrencies();
    change = true;
    await expectLater(source.verifyLiveCurrencies(), throwsA(isA<BillingInvoiceCreateScopeUnavailable>()));
    expect(gets,2);
    expect(source.writeAttempted,isFalse);
  });
  testWidgets('currency search filters by name and returns explicit selection', (tester) async {
    String? selected;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(body: TextButton(onPressed: () async {selected = await showClinicCurrencySearch(context);}, child: const Text('Search'))))));
    await tester.tap(find.text('Search')); await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('cur01-search')), 'Kuwaiti'); await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cur01-KWD'))); await tester.pumpAndSettle();
    expect(selected, 'KWD');
  });
}
