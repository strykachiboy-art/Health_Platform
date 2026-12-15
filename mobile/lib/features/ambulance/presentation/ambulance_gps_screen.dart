import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/role_gap_operations_policy.dart';

import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../data/ambulance_gps_client.dart';
import 'ambulance_street_map.dart';

/// Staged foreground-only GPS. No public map requests, storage or offline replay.
class AmbulanceGpsScreen extends StatefulWidget {
  const AmbulanceGpsScreen({super.key, required this.read, required this.tripId});
  final ClinicChatReadRemoteDataSource read;
  final int tripId;
  @override
  State<AmbulanceGpsScreen> createState() => _AmbulanceGpsScreenState();
}

class _AmbulanceGpsScreenState extends State<AmbulanceGpsScreen> with WidgetsBindingObserver {
  late final AmbulanceGpsClient _api;
  final _native = NativeAmbulanceGps();
  Timer? _timer, _ageTimer;
  Stopwatch? _freshness, _lastSent;
  int? _lastCapture;
  GpsSnapshot? _snapshot;
  bool _closed = false, _busy = false, _sharing = false, _started = false;
  String? _role;
  bool _stationary = false;
  String _message = 'Checking authorized trip…';
  bool get _current => mounted && !_closed && _api.scoped.current &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _api = AmbulanceGpsClient(ChatFScopedClient(widget.read), widget.tripId);
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }
  Future<void> _open() async {
    try {
      final role = await _api.role();
      if (!await ChatFScreenProtection.verified() || !_current) { _invalidate(); return; }
      setState(() => _role = role);
      await _tick();
      if (_current) {
        _timer = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(_tick()));
        _ageTimer = Timer.periodic(const Duration(seconds: 1), (_) { if (_current) { setState(() {}); } });
      }
    } on Object { _invalidate(); }
  }
  void _invalidate() {
    _closed = true;
    _sharing = false;
    _timer?.cancel();
    _ageTimer?.cancel();
    _api.dispose();
    unawaited(_native.cancel());
    if (mounted) {
      setState(() { _snapshot = null; _freshness = null; _message = 'Tracking closed. Reopen and verify trip authority.'; });
    }
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) { _invalidate(); }
  }
  @override
  void dispose() {
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    WidgetsBinding.instance.removeObserver(this);
    _closed = true;
    _timer?.cancel();
    _ageTimer?.cancel();
    _api.dispose();
    unawaited(_native.cancel());
    super.dispose();
  }
  Future<void> _tick() async {
    if (!_current || _busy) { return; }
    setState(() => _busy = true);
    try {
      if (!await ChatFScreenProtection.verified() || !_current) { _invalidate(); return; }
      if (_sharing && (_lastSent?.elapsedMilliseconds ?? 5000) >= 5000) {
        final sample = await _native.fix();
        if (!_current || !_sharing) { return; }
        if (_lastCapture != null && sample.capturedMs <= _lastCapture!) {
          _invalidate(); return;
        }
        await _api.send(sample, DateTime.now().millisecondsSinceEpoch);
        _lastCapture = sample.capturedMs;
        _lastSent = Stopwatch()..start();
      }
      if (!_current) { return; }
      final latency = Stopwatch()..start();
      final snapshot = await _api.read();
      if (!_current) { return; }
      if (_sharing && !snapshot.tracking) { _invalidate(); return; }
      setState(() { _snapshot = snapshot; _freshness = latency;
        _message = _sharing ? 'Foreground sharing active' : 'Server tracking status refreshed'; });
    } on Object {
      _invalidate();
    } finally { if (_current) { setState(() => _busy = false); } }
  }
  Future<void> _permission() async {
    try {
      await _native.requestPermission();
      if (_current) { setState(() => _message = 'Grant precise location if requested. Reopen tracking after permission dialog.'); }
    } on Object { _invalidate(); }
  }
  Future<void> _start() async {
    if (!_current || _busy || _started || _role != 'driver' || !NativeAmbulanceGps.supported || (roleGapOperationsStaged && !_stationary)) { return; }
    setState(() => _busy = true);
    try {
      if (!await _native.permission()) {
        if (_current) { setState(() => _message = 'Grant precise GPS permission first.'); }
        return;
      }
      if (!_current) { return; }
      _started = true;
      await _api.start();
      if (!_current) { return; }
      setState(() => _sharing = true);
    } on Object { _invalidate(); }
    finally { if (_current) { setState(() => _busy = false); } }
    if (_current && _sharing) { await _tick(); }
  }
  Future<void> _stop() async {
    if (!_current || !_sharing || (roleGapOperationsStaged && !_stationary)) { return; }
    if (_busy) { _invalidate(); return; }
    setState(() { _sharing = false; _busy = true; _snapshot = null; _freshness = null; });
    try {
      await _api.stop();
      if (_current) { setState(() => _message = 'Server confirmed tracking stopped.'); }
    } on Object { _invalidate(); }
    finally { if (_current) { setState(() => _busy = false); } }
  }
  @override
  Widget build(BuildContext context) {
    final s = _snapshot;
    final age = (s?.ageMs ?? 0) + (_freshness?.elapsedMilliseconds ?? 0);
    final point = age > 120000 ? null : s?.point;
    final stale = (s?.stale ?? false) || age > 30000;
    return Scaffold(appBar: AppBar(title: Text('Trip ${widget.tripId} GPS (staged)')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Foreground only. Keep this workspace visible while sharing. Do not handle the phone while driving. Road routes are advisory; no verified traffic.'),
        Text(_message),
        if (s != null) ...[
          Text(point == null ? 'Vehicle location unavailable' : stale ? 'STALE — last known position' : 'Recent server-confirmed position'),
          if (point != null) Text('Accuracy ${point.accuracy.toStringAsFixed(1)} m · age ${(age / 1000).floor()} s'),
          if (ambulanceMapStaged && !_closed)
            AmbulanceStreetMap(gps:_api,snapshot:s,point:point,stale:stale,invalidate:_invalidate),
          SizedBox(height: 240, child: CustomPaint(painter: _CoordinatePlot(s.pickup, s.destination, point?.coordinate, stale))),
          const Text('Coordinate plot, not a road map. P = pickup; D = destination; V = vehicle. Distances and routes not inferred.'),
        ],
        if (_role == 'driver' && NativeAmbulanceGps.supported && !_closed) ...[
          if (roleGapOperationsStaged) CheckboxListTile(value: _stationary,
            title: const Text('I am stationary and can safely control GPS'),
            onChanged: _busy ? null : (value) => setState(() => _stationary = value == true)),
          OutlinedButton(onPressed: _busy || _started || s == null || (roleGapOperationsStaged && !_stationary) ? null : _permission, child: const Text('Grant precise location permission')),
          FilledButton(onPressed: _busy || _started || s == null || (roleGapOperationsStaged && !_stationary) ? null : _start, child: const Text('Start sharing GPS for this trip')),
          OutlinedButton(onPressed: !_sharing || (roleGapOperationsStaged && !_stationary) ? null : _stop, child: const Text('Stop sharing GPS')),
          const Text('Leaving, backgrounding or losing authority stops local collection. If stop is not confirmed, the server expires the point within its 120-second window.'),
        ],
      ]));
  }
}

class _CoordinatePlot extends CustomPainter {
  _CoordinatePlot(this.pickup, this.destination, this.vehicle, this.stale);
  final GpsCoordinate? pickup, destination, vehicle;
  final bool stale;
  @override
  void paint(Canvas canvas, Size size) {
    final points = <GpsCoordinate>[?pickup, ?destination, ?vehicle];
    if (points.isEmpty) { return; }
    // Unwrap around the first point to avoid false global paths at the dateline.
    final origin = points.first.longitude;
    double lon(GpsCoordinate p) => ((p.longitude - origin + 540) % 360) - 180;
    final xs = points.map(lon), ys = points.map((p) => p.latitude);
    final minX = xs.reduce(math.min), maxX = xs.reduce(math.max);
    final minY = ys.reduce(math.min), maxY = ys.reduce(math.max);
    final width = math.max(size.width - 64, 1.0), height = math.max(size.height - 64, 1.0);
    Offset xy(GpsCoordinate p) => Offset(32 + width * (lon(p) - (minX+maxX)/2) / math.max(maxX-minX, .0001) + width/2,
      32 + height/2 - height * (p.latitude - (minY+maxY)/2) / math.max(maxY-minY, .0001));
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xffe4ecf2));
    for (var i = 1; i < 5; i++) {
      final pen = Paint()..color = const Color(0xffb8c8d4);
      canvas.drawLine(Offset(size.width*i/5, 0), Offset(size.width*i/5, size.height), pen);
      canvas.drawLine(Offset(0, size.height*i/5), Offset(size.width, size.height*i/5), pen);
    }
    void marker(GpsCoordinate? p, String label, Color color, double offset) {
      if (p == null) { return; }
      final position = xy(p);
      canvas.drawCircle(position, 7, Paint()..color = color);
      final tp = TextPainter(text: TextSpan(text: label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 13)), textDirection: TextDirection.ltr)..layout();
      tp.paint(canvas, position + Offset(offset, -23));
    }
    marker(pickup, 'P', const Color(0xff2357a4), -18);
    marker(destination, 'D', const Color(0xff9d2424), 0);
    marker(vehicle, 'V', stale ? const Color(0xff8a5c00) : const Color(0xff116b42), 15);
  }
  @override
  bool shouldRepaint(covariant _CoordinatePlot oldDelegate) => true;
}
