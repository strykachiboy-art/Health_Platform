import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:xml/xml.dart';

const _limit = 2 * 1024 * 1024;
const _name = 'word/document.xml';
const _ns = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

Never _invalid() => throw const FormatException('Unsupported or oversized DOCX preview.');

class _BoundedSink implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: true);
  @override
  void add(List<int> data) {
    if (bytes.length + data.length > _limit) _invalid();
    bytes.add(data);
  }
  @override
  void close() {}
}

int _crc32(Uint8List bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc >>> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// Read only the main XML member. No extraction, external relationships,
/// macros, DTDs, styles, images, hyperlinks or embedded objects are executed.
String previewWin09Docx(Uint8List zip) {
  if (zip.length < 22 || zip.length > 25 * 1024 * 1024) _invalid();
  final view = ByteData.sublistView(zip);
  int u16(int i) => view.getUint16(i, Endian.little);
  int u32(int i) => view.getUint32(i, Endian.little);
  var eocd = -1;
  final floor = zip.length > 65557 ? zip.length - 65557 : 0;
  for (var i = zip.length - 22; i >= floor; i--) {
    if (u32(i) == 0x06054b50 && i + 22 + u16(i+20) == zip.length) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0 || u16(eocd+4) != 0 || u16(eocd+6) != 0) _invalid();
  final count = u16(eocd+10);
  final size = u32(eocd+12);
  final start = u32(eocd+16);
  if (count < 1 || count > 512 || u16(eocd+8) != count || start + size != eocd) _invalid();
  int? member;
  var offset = start;
  for (var i=0; i<count; i++) {
    if (offset+46 > eocd || u32(offset)!=0x02014b50) _invalid();
    final n=u16(offset+28), extra=u16(offset+30), comment=u16(offset+32);
    final end=offset+46+n+extra+comment;
    if (n==0 || end>eocd || u16(offset+34)!=0) _invalid();
    final name=utf8.decode(Uint8List.sublistView(zip,offset+46,offset+46+n));
    if (name==_name) {
      if (member!=null) _invalid();
      member=offset;
    }
    offset=end;
  }
  if (offset!=eocd || member==null) _invalid();
  final flags=u16(member+8), method=u16(member+10), crc=u32(member+16);
  final compressed=u32(member+20), plain=u32(member+24), local=u32(member+42);
  if ((flags & ~0x080e)!=0 || (method!=0 && method!=8) ||
      compressed<1 || compressed>_limit || plain<1 || plain>_limit ||
      local+30>start || u32(local)!=0x04034b50 ||
      u16(local+6)!=flags || u16(local+8)!=method) {
    _invalid();
  }
  final n=u16(local+26), extra=u16(local+28);
  final data=local+30+n+extra;
  if (data+compressed>start || n!=_name.length ||
      utf8.decode(Uint8List.sublistView(zip,local+30,local+30+n))!=_name) {
    _invalid();
  }
  if ((flags & 8)==0 && (u32(local+14)!=crc || u32(local+18)!=compressed || u32(local+22)!=plain)) _invalid();
  final sink=_BoundedSink();
  Uint8List? raw;
  try {
    if(method==0) {
      if(compressed!=plain) _invalid();
      sink.add(Uint8List.sublistView(zip,data,data+compressed));
    } else {
      final decoder=ZLibDecoder(raw:true).startChunkedConversion(sink);
      for(var i=data;i<data+compressed;i+=4096) {
        final end=i+4096 < data+compressed ? i+4096 : data+compressed;
        decoder.add(Uint8List.sublistView(zip,i,end));
      }
      decoder.close();
    }
    final decoded=sink.bytes.takeBytes();
    raw=decoded;
    if(decoded.length!=plain || _crc32(decoded)!=crc) _invalid();
    final xml=utf8.decode(decoded);
    if(xml.contains('<!') || xml.length>_limit || '<'.allMatches(xml).length>20000) _invalid();
    final document=XmlDocument.parse(xml);
    if(document.rootElement.localName!='document' || document.rootElement.namespaceUri!=_ns) _invalid();
    final lines=<String>[];
    var length=0;
    for(final paragraph in document.findAllElements('p',namespaceUri:_ns)) {
      final line=paragraph.findAllElements('t',namespaceUri:_ns).map((e)=>e.innerText).join();
      length+=line.length+1;
      if(length>100000 || lines.length>=2000) _invalid();
      lines.add(line);
    }
    final result=lines.join('\n').trim();
    if(result.isEmpty) _invalid();
    return result;
  } finally {
    if(raw!=null) raw.fillRange(0,raw.length,0);
    final remainder=sink.bytes.takeBytes();
    remainder.fillRange(0,remainder.length,0);
  }
}
