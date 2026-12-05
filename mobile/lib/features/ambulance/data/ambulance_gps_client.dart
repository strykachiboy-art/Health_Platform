import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:clinic_system_pro/core/config/integration_profile.dart';

import '../../chat/data/chat_f_scoped_client.dart';

const ambulanceGpsStaged = !kIsWeb &&
    (isIntegrationFeatureEnabled ||
        bool.fromEnvironment('CSP_AMB_GPS_STAGED', defaultValue: true));

class GpsCoordinate {
  GpsCoordinate(this.latitude, this.longitude) {
    if (!latitude.isFinite || latitude.abs() > 90 ||
        !longitude.isFinite || longitude.abs() > 180) {
      throw const FormatException('Invalid coordinate');
    }
  }
  final double latitude;
  final double longitude;
  factory GpsCoordinate.parse(Object? value) {
    if (value is! Map || value['latitude'] is! num || value['longitude'] is! num) {
      throw const FormatException('Invalid coordinate');
    }
    return GpsCoordinate((value['latitude'] as num).toDouble(),
        (value['longitude'] as num).toDouble());
  }
}

class GpsSample {
  GpsSample(this.coordinate, this.accuracy, this.capturedMs) {
    if (!accuracy.isFinite || accuracy < 0 || accuracy > 10000 || capturedMs <= 0) {
      throw const FormatException('Invalid sample');
    }
  }
  final GpsCoordinate coordinate;
  final double accuracy;
  final int capturedMs;
  factory GpsSample.parse(Object? value) {
    if (value is! Map || value['accuracy_m'] is! num || value['captured_ms'] is! int) {
      throw const FormatException('Invalid sample');
    }
    return GpsSample(GpsCoordinate.parse(value),
        (value['accuracy_m'] as num).toDouble(), value['captured_ms'] as int);
  }
  Map<String, dynamic> body(String lease, int now) {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(lease) ||
        capturedMs < now - 30000 || capturedMs > now + 5000) {
      throw const FormatException('Invalid or stale GPS sample');
    }
    return {'lease': lease, 'latitude': coordinate.latitude,
      'longitude': coordinate.longitude, 'accuracy_m': accuracy,
      'captured_ms': capturedMs};
  }
}

class GpsSnapshot {
  GpsSnapshot._(this.tracking, this.pickup, this.destination, this.point,
      this.stale, this.ageMs);
  final bool tracking;
  final GpsCoordinate? pickup, destination;
  final GpsSample? point;
  final bool stale;
  final int ageMs;
  factory GpsSnapshot.parse(Map<String, dynamic> data, int trip) {
    final server = data['server_ms'];
    final tracking = data['tracking'];
    if (data['trip_id'] != trip || server is! int || server <= 0 || tracking is! bool) {
      throw const FormatException('Unverified tracking response');
    }
    final raw = data['point'];
    GpsSample? sample;
    var stale = false;
    var age = 0;
    if (raw != null) {
      if (!tracking || raw is! Map || raw['received_ms'] is! int || raw['stale'] is! bool) {
        throw const FormatException('Unverified point');
      }
      sample = GpsSample.parse(raw);
      final received = raw['received_ms'] as int;
      if (received <= 0 || received > server || sample.capturedMs > received + 5000 ||
          server - received > 120000 || server - sample.capturedMs > 120000) {
        throw const FormatException('Expired point');
      }
      age = (server - sample.capturedMs).clamp(0, 120000).toInt();
      stale = raw['stale'] as bool || age > 30000 || server - received > 30000;
    }
    return GpsSnapshot._(tracking,
        data['pickup'] == null ? null : GpsCoordinate.parse(data['pickup']),
        data['destination'] == null ? null : GpsCoordinate.parse(data['destination']),
        sample, stale, age);
  }
}

class AmbulanceGpsClient {
  AmbulanceGpsClient(this.scoped, this.tripId) {
    if (tripId < 1 || tripId > 2147483647) {
      throw const FormatException('Invalid trip');
    }
  }
  final ChatFScopedClient scoped;
  final int tripId;
  String? _lease;
  bool _attempted = false;
  String get _path => 'api/v1/ambulance/trips/$tripId/tracking';
  Future<String> role() async {
    if (!ambulanceGpsStaged) { throw const FormatException('GPS held'); }
    final a = await scoped.check();
    if (!const {'admin','ambulance_coordinator','ambulance_dispatcher','driver','paramedic','emt','doctor'}.contains(a.role)) {
      throw const FormatException('GPS unauthorized');
    }
    return a.role;
  }
  Future<GpsSnapshot> read() async {
    await role();
    return GpsSnapshot.parse(await scoped.request(_path), tripId);
  }
  Future<void> start() async {
    if (await role() != 'driver' || _attempted) { throw const FormatException('Start denied'); }
    _attempted = true;
    final data = await scoped.request('$_path/start', body: {});
    final lease = data['lease'];
    if (data['trip_id'] != tripId || lease is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(lease)) {
      throw const ChatFUnconfirmed();
    }
    _lease = lease;
  }
  Future<void> send(GpsSample sample, int now) async {
    if (await role() != 'driver' || _lease == null) { throw const FormatException('Point denied'); }
    final data = await scoped.request('$_path/point', body: sample.body(_lease!, now));
    if (data['trip_id'] != tripId || data['captured_ms'] != sample.capturedMs || data['received_ms'] is! int) {
      throw const ChatFUnconfirmed();
    }
  }
  Future<void> stop() async {
    final lease = _lease;
    _lease = null;
    if (lease == null || await role() != 'driver') { throw const FormatException('Stop denied'); }
    final data = await scoped.request('$_path/stop', body: {'lease':lease});
    if (data['trip_id'] != tripId || data['tracking'] != false) { throw const ChatFUnconfirmed(); }
  }
  void dispose() { _lease = null; scoped.dispose(); }
}

class NativeAmbulanceGps {
  static const _channel = MethodChannel('clinic_system_pro/ambulance_gps');
  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  Future<bool> permission() async => supported &&
      await _channel.invokeMethod<bool>('permission') == true;
  Future<void> requestPermission() async {
    if (supported) { await _channel.invokeMethod<void>('requestPermission'); }
  }
  Future<GpsSample> fix() async {
    if (!supported) { throw const FormatException('Native GPS unavailable'); }
    return GpsSample.parse(await _channel.invokeMethod<Object?>('fix'));
  }
  Future<void> cancel() async {
    if (supported) {
      try { await _channel.invokeMethod<void>('cancel'); } on Object { /* no replay */ }
    }
  }
}
