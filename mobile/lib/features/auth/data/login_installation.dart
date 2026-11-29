import 'package:uuid/uuid.dart';
import '../../../core/security/secure_key_value_storage.dart';

/// Advisory install recognition only; not a credential or authentication factor.
class LoginInstallation {
  LoginInstallation(this.storage);
  final SecureKeyValueStorage storage;
  static const storageKey = 'clinic_system.login_installation_v1';
  Future<String?>? _pending;
  static final _valid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

  Future<String?> get() {
    final current = _pending;
    if (current != null) return current;
    final pending = _load();
    _pending = pending;
    return pending.then((value) {
      if (value == null && identical(_pending, pending)) _pending = null;
      return value;
    });
  }

  Future<String?> _load() async {
    try {
      final existing = await storage.read(key: storageKey);
      if (existing != null) return _valid.hasMatch(existing) ? existing : null;
      final id = const Uuid().v4();
      if (!_valid.hasMatch(id)) return null;
      await storage.write(key: storageKey, value: id);
      return await storage.read(key: storageKey) == id ? id : null;
    } on Object {
      return null; // legacy login remains available; never fake a stable ID
    }
  }
}
