import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:clinic_system_pro/features/administration/data/sa_workspace_remote.dart';

import 'storage_observation.dart';

/// The selected admin session is bound when opening the screen. No arbitrary
/// clinic input, redirects, offline cache, mutation or automatic retry.
class StorageObservationRemote {
  const StorageObservationRemote(this.source, this.session);
  final SaWorkspaceRemote source;
  final SaSession session;

  bool get current => source.adminMode && !source.doctorMode &&
      source.current(session) && session.actor.role.trim().toLowerCase() == 'admin' &&
      (session.clinic ?? 0) > 0;

  Future<void> _check() async {
    if (!current) throw const SaUnavailable();
    final fresh = await source.session();
    final a = session.actor;
    final b = fresh.actor;
    if (!current || fresh.revision != session.revision || a.userId != b.userId ||
        a.role != b.role || a.tenantId != b.tenantId || a.clinicContextId != b.clinicContextId ||
        a.accessToken != b.accessToken || a.refreshToken != b.refreshToken) {
      throw const SaUnavailable();
    }
  }

  Future<StorageOverview> read() async {
    final raw=await _read();
    if (!current) throw const SaUnavailable();
    final result=StorageOverview.parse(raw,session.clinic!);
    if (!current) throw const SaUnavailable();
    return result;
  }

  Future<StoragePeriodOverview> readPeriod(String preset,{String? from,String? to}) async {
    if (!storagePresets.containsKey(preset) || (preset=='custom' ? from==null || to==null : from!=null || to!=null)) throw const SaUnavailable();
    if (from!=null && to!=null) {
      final a=StoragePeriod.date(from),b=StoragePeriod.date(to);
      if (a.year<2000 || b.isBefore(a) || b.difference(a).inDays>=366) throw const SaUnavailable();
    }
    final value=await _read(query:{'preset':preset,'date_from':?from,'date_to':?to});
    if (!current) throw const SaUnavailable();
    final result=StoragePeriodOverview.parse(value,session.clinic!,preset,from:from,to:to);
    if (!current) throw const SaUnavailable();
    return result;
  }

  Future<Object?> _read({Map<String,String>? query}) async {
    await _check();
    final api = source.apiClient;
    final base = api.config.endpoint('api/v1/clinics/${session.clinic}/storage/overview');
    if (base.hasQuery || base.hasFragment) throw const SaUnavailable();
    final uri = query == null ? base : base.replace(queryParameters:query);
    final secure = uri.scheme == 'https' || (uri.scheme == 'http' && const ['127.0.0.1','localhost','::1'].contains(uri.host));
    if (!secure || uri.origin != api.config.baseUri.origin || uri.userInfo.isNotEmpty || uri.hasFragment ||
        !RegExp(r'^/api/v1/clinics/[1-9][0-9]{0,9}/storage/overview$').hasMatch(uri.path)) {
      throw const SaUnavailable();
    }
    final req = http.Request('GET',uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${session.actor.accessToken}'
      ..headers['Cache-Control'] = 'no-store'
      ..headers['Accept'] = 'application/json';
    final watch = Stopwatch()..start();
    final response = await api.client.send(req).timeout(api.requestTimeout);
    if (response.statusCode != 200 || !current) {
      await response.stream.listen((_) {}).cancel();
      if (response.statusCode == 401 && current) {
        await _check();
        source.guard.invalidate();
        api.onAuthenticationRejected?.call();
      }
      throw const SaUnavailable();
    }
    final buffer = BytesBuilder(copy: true);
    await for (final chunk in response.stream.timeout(api.requestTimeout)) {
      if (!current || buffer.length + chunk.length > 512 * 1024 || watch.elapsed > api.requestTimeout) throw const SaUnavailable();
      buffer.add(chunk);
    }
    if (watch.elapsed > api.requestTimeout) throw const SaUnavailable();
    await _check();
    final result = jsonDecode(utf8.decode(buffer.takeBytes()));
    if (!current) throw const SaUnavailable();
    return result;
  }
}
