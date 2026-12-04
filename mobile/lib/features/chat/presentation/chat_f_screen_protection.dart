import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native query, not a client-provided server attestation. Unsupported devices
/// are denied sensitive media. OS protection cannot defeat an external camera.
class ChatFScreenProtection {
  static const _channel = MethodChannel('clinic_system_pro/protected_media');
  static bool get supportsNative =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.windows);
  static bool get supportsStill =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static Future<bool> verified() async {
    if (!supportsNative) return false;
    try {
      return await _channel.invokeMethod<bool>('isProtected') == true;
    } on Object {
      return false;
    }
  }
}
