import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';

Future<String?> chooseReportSavePath(String filename, String format) async {
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) return null;
  if (!RegExp(r'^report-[1-9][0-9]{0,9}\.(csv|pdf|xlsx)$').hasMatch(filename) || !filename.endsWith('.$format')) {
    throw const FormatException('Report file extension mismatch.');
  }
  final directory = await FilePicker.getDirectoryPath(dialogTitle: 'Choose a folder for $filename');
  if (directory == null) return null;
  return '${Directory(directory).absolute.path}${Platform.pathSeparator}$filename';
}

Future<void> saveReportBytes(String path, Uint8List bytes, bool Function() current) async {
  if (!current()) throw StateError('Session changed.');
  final file = File(path);
  var owned = false;
  try {
    await file.create(exclusive: true);
    owned = true;
    if (!current()) throw StateError('Session changed.');
    await file.writeAsBytes(bytes, flush: true);
    if (!current()) throw StateError('Session changed.');
  } on Object {
    if (owned) {
      try { await file.delete(); } on Object { /* No success claim on cleanup failure. */ }
    }
    rethrow;
  }
}
