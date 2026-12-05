import 'dart:typed_data';
import 'win09_docx_preview_stub.dart'
    if (dart.library.io) 'win09_docx_preview_io.dart' as platform;

/// Text-only preview of the main document part, never an Office interpreter.
String previewWin09Docx(Uint8List bytes) => platform.previewWin09Docx(bytes);
