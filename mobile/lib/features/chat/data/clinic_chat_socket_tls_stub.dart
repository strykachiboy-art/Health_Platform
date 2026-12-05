import 'package:socket_io_client/socket_io_client.dart' as io;

void configureClinicChatSocketTls(io.OptionBuilder options, Uri origin) {
  const enabled = bool.fromEnvironment('CLINIC_WINDOWS_WD07B_TLS');
  if (enabled) {
    throw StateError('Windows integration TLS requires a native platform.');
  }
}
