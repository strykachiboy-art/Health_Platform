import 'dart:convert';
import 'dart:io';
import 'package:clinic_system_pro/features/printing/data/doc_verify_contract.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/core/session/session_navigation_guard.dart';
import 'package:clinic_system_pro/features/auth/data/auth_session_coordinator.dart';
import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';
import 'package:clinic_system_pro/features/printing/data/print_tools_remote.dart';
import 'package:clinic_system_pro/features/branding/data/branding_remote.dart';

const token = '0123456789abcdef0123456789abcdef';
const digest =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const headers = {
  'content-type': 'application/json',
  'cache-control': 'private, no-store, max-age=0',
  'x-content-type-options': 'nosniff',
};
const org = '12345678-1234-1234-1234-123456789abc';
AuthTokenResponse actor(String role, {int? clinic = 2, String? tenant = org}) =>
    AuthTokenResponse(
      accessToken: 'token',
      refreshToken: 'refresh',
      userId: 3,
      role: role,
      clinicContextId: clinic,
      tenantId: tenant,
    );
http.Response json(Map<String, dynamic> data) =>
    http.Response(jsonEncode({'data': data}), 200, headers: headers);
Map<String, dynamic> caps({
  bool orgAllowed = true,
  bool local = true,
  bool custom = true,
}) => {
  'organization_id': org,
  'organization_name': 'Synthetic Hospital',
  'membership_role': orgAllowed ? 'organization_admin' : 'member',
  'clinic_id': 2,
  'can_manage_organization_branding': orgAllowed,
  'can_manage_clinic_branding': local,
  'can_customize_clinic_branding': custom,
  'can_reset_clinic_branding': local,
};
Map<String, dynamic> item(String id) => {
  'organization_id': id,
  'organization_name': 'Synthetic Hospital',
  'version': 1,
  'clinic_override_allowed': false,
};
Map<String, dynamic> verified(bool? match) => {
  'issuance_record_found': true,
  'file_hash_match': match,
  'status': 'historical_issuance_only',
  'notice': HistoricalVerification.notice,
};
void main() {
  late ApiClient api;
  late SessionNavigationGuard guard;
  late AuthTokenResponse current;
  late PrintToolsRemote tools;
  late BrandingRemote branding;
  late List<http.Request> calls;
  late Future<http.Response> Function(http.Request) reply;
  setUp(() {
    current = actor('admin');
    guard = SessionNavigationGuard()..markSessionAvailable();
    calls = [];
    reply = (_) async => json(verified(null));
    api = ApiClient(
      config: const BackendConfig(
        baseUrl: 'http://127.0.0.1:5000',
        allowInsecureHttp: true,
      ),
      client: MockClient((req) async {
        calls.add(req);
        expect(req.followRedirects, isFalse);
        return reply(req);
      }),
    );
    tools = PrintToolsRemote(
      api: api,
      guard: guard,
      loadSession: () async => AuthSessionState.ready(current),
      staging: true,
    );
    branding = BrandingRemote(
      api: api,
      guard: guard,
      loadSession: () async => AuthSessionState.ready(current),
      staging: true,
    );
  });
  tearDown(() {
    api.close();
    guard.dispose();
  });
  bool active() => true;
  test(
    'historical lookup sends no bearer and does not claim clinical validity',
    () async {
      expect((await tools.verify(token, null, active)).hashMatch, isNull);
      expect(calls.single.url.path, '/api/v1/printing/verify/$token');
      expect(calls.single.headers.containsKey('Authorization'), isFalse);
    },
  );
  test(
    'PDF hash comparison sends only digest and preserves mismatch',
    () async {
      reply = (req) async {
        expect(req.method, 'POST');
        expect(jsonDecode(req.body), {'pdf_sha256': digest});
        return json(verified(false));
      };
      expect((await tools.verify(token, digest, active)).hashMatch, isFalse);
    },
  );
  test('wrong verification status and malformed token fail closed', () async {
    await expectLater(
      tools.verify('https://foreign.invalid', null, active),
      throwsFormatException,
    );
    expect(calls, isEmpty);
    reply = (_) async => json({...verified(null), 'status': 'current'});
    await expectLater(tools.verify(token, null, active), throwsFormatException);
  });
  test(
    'public verification rejection does not invalidate auth session',
    () async {
      var rejections = 0;
      api.onAuthenticationRejected = () => rejections++;
      reply = (_) async => http.Response('denied', 401);
      await expectLater(tools.verify(token, null, active), throwsA(anything));
      expect(rejections, 0);
    },
  );
  for (final paper in [58, 80]) {
    test('validated $paper mm stream has correct reference and no dispatch', () async {
      final text =
          'Synthetic Tenant\nClinic: Main Clinic\nPAYMENT RECORD COPY\nNOT A BANK SETTLEMENT\nCERTIFICATE\nClinic reference: 2\nInvoice: SYNTH\nPayment reference: 7\nPayment status: successful\nPaid amount: NGN 40.00\nRecorded paid at: 12 Dec 2026\n\n\n';
      reply = (req) async {
        expect(
          req.url.path,
          '/api/v1/printing/thermal/$paper/payment/7.escpos',
        );
        return http.Response.bytes(
          [27, 64, ...ascii.encode(text)],
          200,
          headers: {
            ...headers,
            'content-type': 'application/octet-stream',
            'content-disposition': 'attachment; filename=payment-7.escpos',
          },
        );
      };
      final result = await tools.thermal(7, paper, active);
      expect(result.paper, paper);
      expect(result.length, 2 + text.length);
      expect(result.sha256.length, 64);
      expect(calls.length, 1);
    });
  }
  for (final state in documentNotices.keys) {
    test('DOC VERIFY exact status $state independent of hash', () async {
      reply = (_) async => json({...verified(false), 'status': state, 'notice': documentNotices[state]});
      final result = await tools.verify(token,digest,active);
      expect(result.status,state);
      expect(result.statusNotice,documentNotices[state]);
      expect(result.hashMatch,isFalse);
      expect(calls.single.headers.containsKey('Authorization'),isFalse);
    });
  }
  test('DOC VERIFY current status with altered notice denied', () async {
    reply = (_) async => json({...verified(null),'status':'current_copy','notice':'Clinically valid'});
    await expectLater(tools.verify(token,null,active),throwsFormatException);
  });
  Map<String,dynamic> historyData({bool patient=false}) => {
    'kind':'invoice','record_id':7,'page':1,'has_next':false,
    'items':[{'source_version':0,'issued_at':'2026-12-12T10:49:02.073454+00:00',
      'status':'revoked','expires_at':null,'terminal_at':'2026-12-12T11:00:00+00:00',
      if (!patient) 'pdf_sha256':digest}],
  };
  test('DOC VERIFY staff issuance history exact scope and UTC', () async {
    reply = (req) async {
      expect(req.url.path,'/api/v1/printing/documents/invoice/7/history');
      expect(req.url.queryParameters,{'page':'1'});
      expect(req.headers['Authorization'],'Bearer token');
      return json(historyData());
    };
    final page = await tools.history('invoice',7,1,active,patient:false);
    expect(page.items.single.status,'revoked');
    expect(readableDocumentUtc(page.items.single.issuedAt),'12 Dec 2026, 10:49:02 AM UTC');
    expect(calls.length,1);
  });
  test('DOC VERIFY patient-owned path and no staff digest', () async {
    current = actor('patient');
    reply = (req) async {
      expect(req.url.path,'/api/v1/patient-portal/documents/invoice/7/history');
      expect(req.url.queryParameters,{'page':'1'});
      return http.Response(jsonEncode({'success':true,'data':historyData(patient:true)}),200,headers:headers);
    };
    expect((await tools.history('invoice',7,1,active,patient:true)).items.length,1);
    await expectLater(tools.history('payroll',7,1,active,patient:true),throwsA(isA<BrandingUnavailable>()));
    await expectLater(tools.history('invoice',7,1,active,patient:false),throwsA(isA<BrandingUnavailable>()));
    expect(calls.length,1);
  });
  test('DOC VERIFY forged history record and stale session rejected', () async {
    reply = (_) async => json({...historyData(),'record_id':9});
    await expectLater(tools.history('invoice',7,1,active,patient:false),throwsFormatException);
    final initial = current;
    current = actor('admin',clinic:3);
    await expectLater(tools.history('invoice',7,1,active,patient:false,expectedActor:initial),throwsA(isA<BrandingUnavailable>()));
    expect(calls.length,1);
  });
  test('DOC VERIFY copy revocation does not change source record', () async {
    reply = (req) async {
      expect(req.method,'POST');
      expect(req.url.path,'/api/v1/printing/documents/invoice/7/revoke-copies');
      expect(jsonDecode(req.body),{'reason_code':'financial_copy_void'});
      expect(req.headers.containsKey('Idempotency-Key'),isFalse);
      return json({'revoked_count':2,'source_record_changed':false});
    };
    expect(await tools.revokeCopies('invoice',7,active),2);
    expect(calls.length,1);
  });
  test('DOC VERIFY unpaid void separate admin only and exact receipt', () async {
    current = actor('accountant');
    await expectLater(tools.voidUnpaidInvoice(7,active),throwsA(isA<BrandingUnavailable>()));
    expect(calls,isEmpty);
    current = actor('admin');
    reply = (req) async {
      expect(req.url.path,'/api/v1/billing/invoices/7/void-unpaid');
      expect(jsonDecode(req.body),{'reason_code':'unpaid_invoice_void'});
      return http.Response(jsonEncode({'success':true,'data':{'status':'cancelled','revoked_count':1,'payment_reversed':false}}),200,headers:headers);
    };
    expect(await tools.voidUnpaidInvoice(7,active),1);
    expect(calls.length,1);
  });
  test('DOC VERIFY mutation failure sends once and never retries', () async {
    reply = (_) async => http.Response('unavailable',500);
    await expectLater(tools.revokeCopies('invoice',7,active),throwsA(anything));
    expect(calls.length,1);
  });
  for (final paper in [58,80]) {
    test('DOC VERIFY actual backend paired proof $paper mm', () async {
      current = actor('accountant',clinic:1);
      final fixtures = jsonDecode(File('test/fixtures/doc_verify_thermal_proof.json').readAsStringSync()) as Map<String,dynamic>;
      final pair = fixtures['$paper'] as Map<String,dynamic>;
      reply = (req) async {
        expect(req.url.path,'/api/v1/printing/thermal/$paper/payment/1/verified-pair');
        expect(req.method,'GET');
        return json(pair);
      };
      final result = await tools.thermalPair(1,paper,active);
      expect(result.pdfSha256,pair['pdf_sha256']);
      expect(result.streamSha256,pair['stream_sha256']);
      expect(result.paper,paper);
      expect(calls.length,1);
    });
  }
  test('DOC VERIFY private transport denies forged document path or method', () async {
    for (final entry in [
      ('GET','api/v1/printing/documents/payroll/7/revoke-copies'),
      ('POST','api/v1/printing/documents/invoice/7/history'),
      ('GET','api/v1/patient-portal/documents/payroll/7/history'),
      ('POST','api/v1/billing/invoices/7/refund'),
      ('GET','api/v1/printing/thermal/40/payment/7/verified-pair'),
    ]) {
      final req = http.Request(entry.$1,api.config.endpoint(entry.$2))
        ..followRedirects=false..headers['Authorization']='Bearer token';
      await expectLater(api.sendPrivateBranding(req,image:false,active:active),throwsA(anything));
    }
    expect(calls,isEmpty);
  });
  test('thermal role and invalid paper deny before HTTP', () async {
    current = actor('doctor');
    await expectLater(
      tools.thermal(7, 80, active),
      throwsA(isA<BrandingUnavailable>()),
    );
    current = actor('admin');
    await expectLater(tools.thermal(7, 40, active), throwsFormatException);
    expect(calls, isEmpty);
  });
  test('thermal command injection rejected', () async {
    reply = (_) async => http.Response.bytes(
      [27, 64, 27, 112, 0, 0, 0, 65, 10, 10],
      200,
      headers: {
        ...headers,
        'content-type': 'application/octet-stream',
        'content-disposition': 'attachment; filename=payment-7.escpos',
      },
    );
    await expectLater(tools.thermal(7, 80, active), throwsFormatException);
  });
  test('capabilities distinguish organization and clinic grants', () async {
    reply = (req) async {
      expect(req.url.path, '/api/v1/clinics/branding/capabilities');
      return json(caps(orgAllowed: false, custom: false));
    };
    final result = await branding.capabilities(active: active);
    expect(result.organization, isFalse);
    expect(result.clinic, isTrue);
    expect(result.customize, isFalse);
    expect(result.reset, isTrue);
  });
  test('forged scope and inconsistent capability denied', () async {
    reply = (_) async => json({...caps(), 'clinic_id': 9});
    await expectLater(
      branding.capabilities(active: active),
      throwsFormatException,
    );
    reply = (_) async => json(caps(local: false, custom: true));
    await expectLater(
      branding.capabilities(active: active),
      throwsFormatException,
    );
  });
  test(
    'directory requires unscoped platform actor and permits only cursor',
    () async {
      await expectLater(
        branding.directory(active: active),
        throwsA(isA<BrandingUnavailable>()),
      );
      expect(calls, isEmpty);
      current = actor('super_admin', clinic: null, tenant: null);
      reply = (req) async {
        expect(req.url.queryParameters, {'after': org});
        return json({'items': [], 'next_cursor': null});
      };
      expect(
        (await branding.directory(after: org, active: active)).items,
        isEmpty,
      );
    },
  );
  test('directory duplicate and foreign detail rejected', () async {
    current = actor('super_admin', clinic: null, tenant: null);
    reply = (_) async => json({
      'items': [item(org), item(org)],
      'next_cursor': null,
    });
    await expectLater(
      branding.directory(active: active),
      throwsFormatException,
    );
    reply = (_) async => json(item('12345678-1234-1234-1234-123456789abd'));
    await expectLater(
      branding.organizationDetail(org, active: active),
      throwsA(isA<BrandingUnavailable>()),
    );
  });
  test('session switch discards verification result', () async {
    reply = (_) async {
      current = actor('admin', clinic: 3);
      return json(verified(null));
    };
    await expectLater(
      tools.verify(token, null, active),
      throwsA(isA<BrandingUnavailable>()),
    );
  });
}
