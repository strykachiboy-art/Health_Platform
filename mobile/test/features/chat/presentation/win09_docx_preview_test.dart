import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/features/chat/presentation/win09_docx_preview.dart';
void main(){
  const sample='UEsDBBQAAAAIANuKhV1Yx6a7jQAAANYAAAARAAAAd29yZC9kb2N1bWVudC54bWxtj8EKwjAQRH8l9ODRLR48xNqP0C9YkzUtNNllE43+vY0ggnh5wzAMwwzVena3SKmYR1xStvXYTaWIBchuooh5y0Jpza6sEctqNUBl9aLsKOc5hbjAru/3EHFO3ThUe2H/bCoN2lDGEwlrMRuMcjBK95nqAC1o1Dflt3Mmx8kbQcWgKNOfAnzW4PtkfAFQSwECFAMUAAAACADbioVdWMemu40AAADWAAAAEQAAAAAAAAAAAAAAgAEAAAAAd29yZC9kb2N1bWVudC54bWxQSwUGAAAAAAEAAQA/AAAAvAAAAAAA';
  test('bounded DOCX text preview reads main XML only',(){
    expect(previewWin09Docx(base64Decode(sample)),'Report & review\nSecond paragraph');
  });
  test('invalid DOCX and corrupted compressed member fail closed',(){
    expect(()=>previewWin09Docx(Uint8List(32)),throwsFormatException);
    final bytes=base64Decode(sample);bytes[55]^=255;
    expect(()=>previewWin09Docx(bytes),throwsA(isA<Exception>()));
  });
}
