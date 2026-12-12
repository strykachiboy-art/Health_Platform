import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Exact promoted server vocabulary. A current copy is not clinical validity,
/// access permission, a signature, or settlement evidence.
const documentNotices = <String, String>{
  'current_copy': 'Issuance verified. No recorded revocation or expiry. Not proof of payment, signature, clinical validity, or access permission.',
  'revoked': 'REVOKED / VOIDED — This document copy was voided or re-issued by the clinic. Do not accept as valid.',
  'superseded': 'SUPERSEDED — A newer source version exists. Request the current copy from the clinic.',
  'expired': 'EXPIRED — This temporary document copy has expired.',
  'verification_unavailable': 'VERIFICATION UNAVAILABLE — Current status could not be confirmed. Do not accept as valid.',
  'historical_issuance_only': 'Historical issuance only; does not establish current clinical validity, signature, delivery or payment.',
};

String documentStatusLabel(String status) => switch (status) {
  'current_copy' => 'Current copy',
  'revoked' => 'Revoked / voided',
  'superseded' => 'Superseded',
  'expired' => 'Expired',
  'historical_issuance_only' => 'Historical issuance only',
  _ => 'Verification unavailable',
};

bool exactDocumentKeys(Map<String, dynamic> value, Set<String> keys) =>
    value.length == keys.length && keys.every(value.containsKey);

bool validDocumentHash(Object? value) => value is String &&
    value.length == 64 && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

bool validDocumentId(int id) => id > 0 && id <= 2147483647;

bool canReadDocumentHistory(String role, String kind) => switch (role) {
  'patient' => const {'appointment', 'invoice', 'prescription_record', 'released_lab_result'}.contains(kind),
  'admin' => const {'invoice', 'payroll', 'appointment', 'lab_order', 'payment_record'}.contains(kind),
  'accountant' => const {'invoice', 'payroll', 'payment_record'}.contains(kind),
  'doctor' => const {'appointment', 'prescription_record'}.contains(kind),
  'receptionist' => kind == 'appointment',
  'lab_technician' => kind == 'lab_order',
  _ => false,
};

bool canRevokeDocumentCopies(String role, String kind) =>
    const {'admin', 'accountant'}.contains(role) &&
    const {'invoice', 'payroll', 'payment_record'}.contains(kind);

Map<String, dynamic> documentEnvelope(List<int> bytes, {bool success = false}) {
  final raw = jsonDecode(utf8.decode(bytes));
  if (raw is! Map<String, dynamic> ||
      !exactDocumentKeys(raw, success ? {'success', 'data'} : {'data'}) ||
      (success && raw['success'] != true) || raw['data'] is! Map<String, dynamic>) {
    throw const FormatException('Invalid document response.');
  }
  return raw['data'] as Map<String, dynamic>;
}

DateTime _timestamp(Object? raw) {
  // History wire contract is UTC; never infer the device or clinic timezone.
  if (raw is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|\+00:00)$').hasMatch(raw)) {
    throw const FormatException('Invalid document timestamp.');
  }
  final dt = DateTime.tryParse(raw);
  if (dt == null || !dt.isUtc ||
      dt.year != int.parse(raw.substring(0, 4)) ||
      dt.month != int.parse(raw.substring(5, 7)) ||
      dt.day != int.parse(raw.substring(8, 10)) ||
      dt.hour != int.parse(raw.substring(11, 13)) ||
      dt.minute != int.parse(raw.substring(14, 16)) ||
      dt.second != int.parse(raw.substring(17, 19))) {
    throw const FormatException('Invalid document timestamp.');
  }
  return dt;
}

String readableDocumentUtc(DateTime value) {
  final dt = value.toUtc();
  const months = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
  String two(int n) => n.toString().padLeft(2, '0');
  final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  return '${two(dt.day)} ${months[dt.month - 1]} ${dt.year}, ${two(hour)}:${two(dt.minute)}:${two(dt.second)} ${dt.hour < 12 ? 'AM' : 'PM'} UTC';
}

class DocumentHistoryItem {
  const DocumentHistoryItem(this.sourceVersion, this.status, this.issuedAt,
      this.expiresAt, this.terminalAt);
  final int sourceVersion;
  final String status;
  final DateTime issuedAt;
  final DateTime? expiresAt, terminalAt;
}

class DocumentHistoryPage {
  const DocumentHistoryPage(this.page, this.hasNext, this.items);
  final int page;
  final bool hasNext;
  final List<DocumentHistoryItem> items;

  factory DocumentHistoryPage.parse(Map<String, dynamic> data, String kind,
      int id, int page, {required bool patient}) {
    if (!exactDocumentKeys(data, {'kind','record_id','page','has_next','items'}) ||
        data['kind'] != kind || data['record_id'] is! int || data['record_id'] != id ||
        data['page'] is! int || data['page'] != page ||
        data['has_next'] is! bool || data['items'] is! List ||
        (data['items'] as List).length > 20 ||
        (data['has_next'] == true && (data['items'] as List).length != 20)) {
      throw const FormatException('Invalid document history.');
    }
    final rows = <DocumentHistoryItem>[];
    for (final raw in data['items'] as List) {
      if (raw is! Map<String, dynamic> ||
          !exactDocumentKeys(raw, {'source_version','issued_at','status','expires_at','terminal_at',if (!patient) 'pdf_sha256'}) ||
          raw['source_version'] is! int || (raw['source_version'] as int) < 0 ||
          !documentNotices.containsKey(raw['status']) ||
          (!patient && !validDocumentHash(raw['pdf_sha256']))) {
        throw const FormatException('Invalid document history item.');
      }
      rows.add(DocumentHistoryItem(raw['source_version'] as int, raw['status'] as String,
        _timestamp(raw['issued_at']),
        raw['expires_at'] == null ? null : _timestamp(raw['expires_at']),
        raw['terminal_at'] == null ? null : _timestamp(raw['terminal_at'])));
    }
    return DocumentHistoryPage(page, data['has_next'] as bool, List<DocumentHistoryItem>.unmodifiable(rows));
  }
}

/// Legacy receipt prefix. Names are supplied by the authenticated server, not
/// guessed or compared to a developer brand. All bytes remain bounded ASCII.
void validateThermalText(List<int> bytes, int id, int clinic, int paper) {
  if (!const {58,80}.contains(paper) || bytes.length < 10 || bytes.length > 4096 ||
      bytes[0] != 27 || bytes[1] != 64 ||
      bytes.skip(2).any((b) => b != 10 && (b < 32 || b > 126))) {
    throw const FormatException('Unsafe thermal command stream.');
  }
  final text = ascii.decode(bytes.skip(2).toList());
  final lines = text.split('\n');
  final heading = lines.indexOf('PAYMENT RECORD COPY');
  if (!text.endsWith('\n\n\n') || lines.any((s) => s.length > (paper == 58 ? 32 : 48)) ||
      heading < 2 || !lines.take(heading).any((s) => s.startsWith('Clinic: ')) ||
      lines.take(heading).any((s) => s.trim().isEmpty) ||
      !text.replaceAll('\n',' ').contains('NOT A BANK SETTLEMENT CERTIFICATE') ||
      !lines.contains('Payment reference: $id') ||
      !lines.contains('Clinic reference: $clinic') ||
      !lines.contains('Payment status: successful')) {
    throw const FormatException('Thermal receipt does not match the authorized request.');
  }
}

class ThermalPairValidation {
  const ThermalPairValidation(this.paper, this.pdfLength, this.streamLength,
      this.pdfSha256, this.streamSha256);
  final int paper, pdfLength, streamLength;
  final String pdfSha256, streamSha256;
}

Future<String> documentByteHash(List<int> bytes) async =>
    (await Sha256().hash(bytes)).bytes.map((b) => b.toRadixString(16).padLeft(2,'0')).join();

/// Exactly one appended fixed GS v 0 raster command, no arbitrary controls.
/// Structural + byte-integrity proof only; no QR decoding, printer/spool job,
/// or physical scan claim. The server owns the paired issuance.
void validateThermalRaster(Uint8List stream, int id, int clinic, int paper) {
  if (stream.length > 12000) throw const FormatException('Thermal stream too large.');
  const marker = 'Verify payment record:\n';
  final markerBytes = ascii.encode(marker);
  var pos = -1;
  for (var i = 2; i <= stream.length - markerBytes.length; i++) {
    if (stream[i] == 29) break;
    if (stream[i] != markerBytes.first) continue;
    var same = true;
    for (var j = 0; j < markerBytes.length; j++) {
      if (stream[i+j] != markerBytes[j]) { same = false; break; }
    }
    if (same) { pos = i; break; }
  }
  if (pos < 0) throw const FormatException('Missing verification raster.');
  validateThermalText(stream.sublist(0,pos),id,clinic,paper);
  final h = pos + markerBytes.length;
  if (h+11 > stream.length || stream[h] != 29 || stream[h+1] != 118 || stream[h+2] != 48 || stream[h+3] != 0) {
    throw const FormatException('Invalid verification raster header.');
  }
  final width = stream[h+4] + 256*stream[h+5];
  final height = stream[h+6] + 256*stream[h+7];
  if (height < 87 || height > 195 || height % 3 != 0 ||
      ((height ~/ 3) - 29) % 4 != 0 || width != (height+7) ~/ 8 ||
      width > 25 || stream.length != h+8+width*height+3 ||
      stream.sublist(stream.length-3).any((b) => b != 10)) {
    throw const FormatException('Invalid verification raster dimensions.');
  }
  bool bit(int x,int y) => (stream[h+8+y*width+x~/8] & (128 >> (x%8))) != 0;
  var black = false;
  for (var y=0; y<height; y++) {
    for (var x=0; x<width*8; x++) {
      final pixel = bit(x,y);
      if (pixel && (x<12 || y<12 || x>=height-12 || y>=height-12)) {
        throw const FormatException('Invalid QR quiet zone.');
      }
      if (x<height && pixel != bit((x~/3)*3,(y~/3)*3)) {
        throw const FormatException('Invalid QR raster scale.');
      }
      black = black || pixel;
    }
  }
  if (!black) throw const FormatException('Empty QR raster.');
}

Future<ThermalPairValidation> validateThermalPair(Map<String,dynamic> data,
    int id,int clinic,int paper) async {
  if (!exactDocumentKeys(data, {'paper_mm','pdf_base64','stream_base64','pdf_sha256','stream_sha256'}) ||
      data['paper_mm'] is! int || data['paper_mm'] != paper ||
      !validDocumentHash(data['pdf_sha256']) || !validDocumentHash(data['stream_sha256']) ||
      data['pdf_base64'] is! String || data['stream_base64'] is! String) {
    throw const FormatException('Invalid paired document receipt.');
  }
  final pdfText = data['pdf_base64'] as String;
  final streamText = data['stream_base64'] as String;
  if (pdfText.length > 4*1024*1024 || streamText.length > 16000) {
    throw const FormatException('Paired document too large.');
  }
  Uint8List? pdf, stream;
  try {
    final p = base64Decode(pdfText); pdf = p;
    final s = base64Decode(streamText); stream = s;
    if (p.length < 12 || p.length > 3*1024*1024 || base64Encode(p) != pdfText || base64Encode(s) != streamText ||
        String.fromCharCodes(p.take(5)) != '%PDF-' ||
        !String.fromCharCodes(p.skip(p.length > 32 ? p.length-32 : 0)).trimRight().endsWith('%%EOF')) {
      throw const FormatException('Invalid paired PDF.');
    }
    validateThermalRaster(s,id,clinic,paper);
    final ph = await documentByteHash(p);
    final sh = await documentByteHash(s);
    if (ph != data['pdf_sha256'] || sh != data['stream_sha256']) {
      throw const FormatException('Paired document hash mismatch.');
    }
    return ThermalPairValidation(paper,p.length,s.length,ph,sh);
  } finally {
    if (pdf != null) pdf.fillRange(0,pdf.length,0);
    if (stream != null) stream.fillRange(0,stream.length,0);
  }
}
