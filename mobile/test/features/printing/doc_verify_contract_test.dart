import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';
import 'package:clinic_system_pro/features/printing/data/print_tools_remote.dart';
import 'package:clinic_system_pro/features/printing/presentation/document_history_screen.dart';
import 'package:clinic_system_pro/features/printing/data/doc_verify_contract.dart';
import 'package:clinic_system_pro/features/printing/data/clinic_print_service.dart';

Map<String,dynamic> pair(int paper) => (jsonDecode(File('test/fixtures/doc_verify_thermal_proof.json').readAsStringSync()) as Map<String,dynamic>)['$paper'] as Map<String,dynamic>;

class _HistorySource extends PrintToolsRemote {
  _HistorySource(ApiClient api, SessionNavigationGuard guard, AuthTokenResponse value)
    : actor = value, super(api: api, guard: guard,
        loadSession: () async => AuthSessionState.ready(value), staging: true);
  final AuthTokenResponse actor;
  int revocations = 0, voids = 0;
  @override
  Future<AuthTokenResponse> documentActor(BrandingActive active) async => actor;
  @override
  Future<DocumentHistoryPage> history(String kind, int id, int page,
      BrandingActive active, {required bool patient, AuthTokenResponse? expectedActor}) async {
    expect(active(),isTrue);
    expect(expectedActor,actor);
    expect(kind,'invoice');
    expect(id,7);
    return DocumentHistoryPage(page,false,[DocumentHistoryItem(0,'revoked',DateTime.utc(2026,12,12,10,49,2),null,null)]);
  }
  @override
  Future<int> revokeCopies(String kind,int id,BrandingActive active,{AuthTokenResponse? expectedActor}) async {
    expect(active(),isTrue);
    expect(expectedActor,actor);
    revocations++;
    return 1;
  }
  @override
  Future<int> voidUnpaidInvoice(int id,BrandingActive active,{AuthTokenResponse? expectedActor}) async {
    voids++;
    return 1;
  }
}

void main() {
  test('new PDF paths and role boundaries', () {
    final rx = ClinicPrintSource.prescriptionRecord;
    final payment = ClinicPrintSource.paymentRecord;
    expect(rx.path(7),'api/v1/printing/prescription_record/7.pdf');
    expect(payment.path(7),'api/v1/printing/payment_record/7.pdf');
    expect(rx.allowsRole('doctor'),isTrue);
    expect(rx.allowsRole('pharmacist'),isFalse);
    expect(rx.allowsRole('patient'),isFalse);
    expect(payment.allowsRole('accountant'),isTrue);
    expect(payment.allowsRole('admin'),isTrue);
    expect(payment.allowsRole('doctor'),isFalse);
    expect(payment.validDisposition('attachment; filename=payment_record-7.pdf',7),isTrue);
    expect(payment.validDisposition('attachment; filename=invoice-7.pdf',7),isFalse);
  });
  test('history authorization is explicit, no diagnostic or new financial authority', () {
    expect(canReadDocumentHistory('patient','released_lab_result'),isTrue);
    expect(canReadDocumentHistory('patient','payment_record'),isFalse);
    expect(canReadDocumentHistory('doctor','prescription_record'),isTrue);
    expect(canReadDocumentHistory('doctor','radiology_draft'),isFalse);
    expect(canRevokeDocumentCopies('admin','invoice'),isTrue);
    expect(canRevokeDocumentCopies('accountant','payment_record'),isTrue);
    expect(canRevokeDocumentCopies('doctor','prescription_record'),isFalse);
    expect(canRevokeDocumentCopies('super_admin','invoice'),isFalse);
  });
  test('unknown status does not render current', () {
    expect(documentStatusLabel('arbitrary'),'Verification unavailable');
    expect(documentStatusLabel('revoked'),'Revoked / voided');
  });
  test('patient history rejects extra PHI, foreign identity and malformed UTC', () {
    Map<String,dynamic> row(String time) => {'source_version':1,'issued_at':time,'status':'current_copy','expires_at':null,'terminal_at':null};
    Map<String,dynamic> body(Map<String,dynamic> item) => {'kind':'invoice','record_id':1,'page':1,'has_next':false,'items':[item]};
    for (final time in ['2026-02-30T10:00:00+00:00','2026-12-12T10:00:00','2026-12-12T10:00:00+01:00']) {
      expect(() => DocumentHistoryPage.parse(body(row(time)),'invoice',1,1,patient:true),throwsFormatException);
    }
    expect(() => DocumentHistoryPage.parse(body({...row('2026-12-12T10:00:00+00:00'),'pdf_sha256':'private'}),'invoice',1,1,patient:true),throwsFormatException);
    expect(() => DocumentHistoryPage.parse(body(row('2026-12-12T10:00:00Z')),'invoice',2,1,patient:true),throwsFormatException);
  });
  test('receipt tenant identity is variable, legacy hardcoded header fails', () {
    final actual = base64Decode(pair(58)['stream_base64'] as String);
    final cut = actual.indexOf(29);
    const marker = 'Verify payment record:\n';
    final prefix = actual.sublist(0,cut-marker.length);
    validateThermalText(prefix,1,1,58);
    final text = ascii.decode(prefix.sublist(2));
    final another = [27,64,...ascii.encode(text.replaceFirst('Synthetic Meridian Health','Another Tenant'))];
    validateThermalText(another,1,1,58);
    expect(() => validateThermalText([27,64,...ascii.encode(text.replaceFirst('Synthetic Meridian Health\nClinic: Synthetic Main Clinic','STRYKA-MAX'))],1,1,58),throwsFormatException);
    expect(() => validateThermalText(prefix,2,1,58),throwsFormatException);
  });
  test('paired proof tampered PDF hash rejected', () async {
    final data = pair(80)..['pdf_sha256']=List<String>.filled(64,'0').join();
    await expectLater(validateThermalPair(data,1,1,80),throwsFormatException);
  });
  test('raster command injection denied even with recalculated hash', () async {
    final data = pair(58);
    final original = base64Decode(data['stream_base64'] as String);
    final changed = Uint8List.fromList([...original,27,112,0,0,0]);
    data['stream_base64']=base64Encode(changed);
    data['stream_sha256']=await documentByteHash(changed);
    await expectLater(validateThermalPair(data,1,1,58),throwsFormatException);
  });
  test('raster identity wrong clinic denied', () async {
    await expectLater(validateThermalPair(pair(58),1,2,58),throwsFormatException);
  });
  for (final patient in [true,false]) {
    testWidgets(patient ? 'patient history displays revoked UTC and no financial actions' : 'staff history requires confirmation and locks repeat write', (tester) async {
      final guard = SessionNavigationGuard()..markSessionAvailable();
      final api = ApiClient(config: const BackendConfig(baseUrl:'http://127.0.0.1:5000',allowInsecureHttp:true),client:MockClient((_) async => throw StateError('Unexpected network')));
      final actor = AuthTokenResponse(accessToken:'token',refreshToken:'refresh',userId:3,role:patient?'patient':'admin',clinicContextId:1,tenantId:'12345678-1234-1234-1234-123456789abc');
      final source = _HistorySource(api,guard,actor);
      addTearDown(() { api.close(); guard.dispose(); });
      await tester.pumpWidget(MaterialApp(home:DocumentHistoryScreen(source:source,kind:'invoice',recordId:7,patient:patient)));
      await tester.pumpAndSettle();
      expect(find.text('Revoked / voided'),findsOneWidget);
      expect(find.textContaining('12 Dec 2026, 10:49:02 AM UTC'),findsOneWidget);
      final revoke = find.text('Revoke existing document copies');
      final voidAction = find.text('Void eligible unpaid invoice');
      if (patient) {
        expect(revoke,findsNothing);
        expect(voidAction,findsNothing);
        guard.invalidate();
        await tester.pumpAndSettle();
        expect(find.text('Revoked / voided'),findsNothing);
      } else {
        expect(revoke,findsOneWidget);
        expect(voidAction,findsOneWidget);
        await tester.ensureVisible(revoke);
        await tester.tap(revoke);
        // The background progress indicator animates until the dialog is answered.
        // Advance the dialog route without waiting for that indefinite animation.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(find.text('Revoke previously issued copies?'),findsOneWidget);
        expect(source.revocations,0);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(source.revocations,0);
        await tester.ensureVisible(revoke);
        await tester.tap(revoke);
        // The background progress indicator animates until the dialog is answered.
        // Advance the dialog route without waiting for that indefinite animation.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(find.text('Revoke previously issued copies?'),findsOneWidget);
        await tester.tap(find.text('Confirm once'));
        await tester.pumpAndSettle();
        expect(source.revocations,1);
        expect(source.voids,0);
        expect(revoke,findsNothing);
        expect(find.textContaining('Source record unchanged'),findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

}
