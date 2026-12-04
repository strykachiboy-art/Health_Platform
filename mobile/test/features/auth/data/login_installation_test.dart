import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:clinic_system_pro/core/config/backend_config.dart';
import 'package:clinic_system_pro/core/networking/api_client.dart';
import 'package:clinic_system_pro/features/auth/data/auth_remote_data_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clinic_system_pro/core/security/secure_key_value_storage.dart';
import 'package:clinic_system_pro/features/auth/data/login_installation.dart';

class _Store implements SecureKeyValueStorage {
  final values=<String,String>{};
  int writes=0;
  bool unavailable=false;
  @override Future<String?> read({required String key}) async {if(unavailable) throw StateError('unavailable'); return values[key];}
  @override Future<void> write({required String key,required String value}) async {writes++;values[key]=value;}
  @override Future<void> delete({required String key}) async {values.remove(key);}
}
void main(){
  test('installation ID survives client reconstruction',() async {
    final s=_Store();final a=LoginInstallation(s);final id=await a.get();
    expect(id,isNotNull);expect(await LoginInstallation(s).get(),id);expect(s.writes,1);
  });
  test('concurrent reads share one creation',() async {
    final s=_Store();final a=LoginInstallation(s);final ids=await Future.wait([a.get(),a.get()]);
    expect(ids.first,isNotNull);expect(ids.first,ids.last);expect(s.writes,1);
  });
  test('invalid stored ID not overwritten or sent',() async {
    final s=_Store()..values[LoginInstallation.storageKey]='invalid';
    expect(await LoginInstallation(s).get(),isNull);expect(s.writes,0);
  });
  test('storage failure permits legacy auth without fabricated ID',() async {
    final s=_Store()..unavailable=true;expect(await LoginInstallation(s).get(),isNull);expect(s.writes,0);
  });
  test('password sign-in sends only stable installation header', () async {
    final store = _Store();
    final install = LoginInstallation(store);
    final id = await install.get();
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/auth/login');
      expect(request.headers['x-csp-installation-id'], id);
      expect(request.followRedirects, isFalse);
      return http.Response('{"success":true,"data":{"access_token":"synthetic-a","refresh_token":"synthetic-r","user_id":1,"role":"doctor","clinic_context_id":3}}', 200);
    });
    final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example.test'), client: client);
    addTearDown(api.close);
    final auth = AuthRemoteDataSource(apiClient: api, installation: install);
    await auth.login(email: 'synthetic@example.test', password: 'synthetic-password');
    expect(store.writes, 1);
  });
  test('installation cannot be attached to ordinary POST or insecure remote origin', () async {
    final id = (await LoginInstallation(_Store()).get())!;
    final client = MockClient((_) async => throw StateError('Unexpected request'));
    final api = ApiClient(config: const BackendConfig(baseUrl: 'https://clinic.example.test'), client: client);
    addTearDown(api.close);
    expect(() => api.postJson('api/v1/notifications/read-all', body: {}, loginInstallationId: id), throwsArgumentError);
    final insecure = ApiClient(config: const BackendConfig(baseUrl: 'http://192.0.2.1:5000', allowInsecureHttp: true), client: client);
    expect(() => insecure.postJson('api/v1/auth/login', body: {}, loginInstallationId: id), throwsArgumentError);
  });
  test('storage recovery retries identity creation instead of caching null', () async {
    final s = _Store()..unavailable = true;
    final install = LoginInstallation(s);
    expect(await install.get(), isNull);
    s.unavailable = false;
    expect(await install.get(), isNotNull);
    expect(s.writes, 1);
  });
}
