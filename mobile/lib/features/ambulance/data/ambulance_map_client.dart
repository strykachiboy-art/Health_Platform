import 'dart:math' as math;
import 'dart:typed_data';
import '../../chat/data/chat_f_scoped_client.dart';
import 'ambulance_gps_client.dart';

class MapRegion {
  MapRegion._(this.name, this.south, this.west, this.north, this.east);
  final String name;
  final double south, west, north, east;
  static const limit = 85.05112878;
  factory MapRegion.parse(Map<String, dynamic> data, int trip) {
    final name = data['region'];
    final bounds = data['bounds'];
    if (data['trip_id'] != trip || name is! String ||
        !RegExp(r'^[A-Za-z0-9]{1,24}$').hasMatch(name) ||
        data['advisory'] != true || data['routing'] != 'valhalla' ||
        data['min_zoom'] != 5 || data['max_zoom'] != 18 ||
        data['tile_size'] != 256 || data['format'] != 'png' ||
        data['attribution'] != '© OpenStreetMap contributors' ||
        bounds is! List || bounds.length != 4 ||
        !bounds.every((v) => v is num && v.isFinite)) {
      throw const FormatException('Invalid map manifest');
    }
    final b = bounds.cast<num>().map((v) => v.toDouble()).toList();
    if (b[0] < -limit || b[2] > limit || b[0] >= b[2] ||
        b[1] < -180 || b[3] > 180 || b[1] >= b[3]) {
      throw const FormatException('Invalid region');
    }
    return MapRegion._(name,b[0],b[1],b[2],b[3]);
  }
  bool contains(GpsCoordinate p) => p.latitude >= south && p.latitude <= north &&
      p.longitude >= west && p.longitude <= east;
  bool allows(int z, int x, int y) {
    if (z < 5 || z > 18) { return false; }
    final n = 1 << z;
    if (x < 0 || y < 0 || x >= n || y >= n) { return false; }
    return x/n*360-180 <= east && (x+1)/n*360-180 >= west &&
        tileLatitude(y,z) >= south && tileLatitude(y+1,z) <= north;
  }
}

double tileLatitude(int y, int z) {
  final a = math.pi * (1 - 2*y/(1 << z));
  return (2 * math.atan(math.exp(a)) - math.pi/2) * 180/math.pi;
}

// Continuous Web Mercator tile coordinates, not metres or navigation distance.
({double x, double y}) tilePosition(GpsCoordinate p, int z) {
  if (z < 5 || z > 18 || p.latitude.abs() > MapRegion.limit) {
    throw const FormatException('Outside map projection');
  }
  final n = 1 << z;
  final a = p.latitude * math.pi/180;
  return (x: ((p.longitude+180)/360*n).clamp(0.0,n.toDouble()).toDouble(),
      y: ((1-math.log(math.tan(a)+1/math.cos(a))/math.pi)/2*n)
          .clamp(0.0,n.toDouble()).toDouble());
}

class MapRoadRoute {
  MapRoadRoute._(this.target,this.capturedMs,this.calculatedMs,this.distanceM,
      this.durationS,this.geometry);
  final String target;
  final int capturedMs, calculatedMs, distanceM, durationS;
  final List<GpsCoordinate> geometry;
  factory MapRoadRoute.parse(Map<String,dynamic> data, int trip, MapRegion region,
      GpsSnapshot snapshot) {
    final target = data['target'];
    final captured = data['origin_captured_ms'];
    final calculated = data['calculated_ms'];
    final distance = data['distance_m'];
    final duration = data['duration_s'];
    final points = data['geometry'];
    final origin = snapshot.point;
    if (data['trip_id'] != trip || data['region'] != region.name ||
        data['provider'] != 'valhalla' || data['advisory'] != true ||
        data['traffic_verified'] != false ||
        (target != 'pickup' && target != 'destination') ||
        origin == null || snapshot.stale || !snapshot.tracking ||
        captured is! int || captured != origin.capturedMs ||
        calculated is! int || calculated < captured-5000 || calculated > captured+30000 ||
        distance is! int || distance <= 0 || distance > 2000000 ||
        duration is! int || duration <= 0 || duration > 172800 ||
        points is! List || points.length < 2 || points.length > 20000) {
      throw const FormatException('Invalid or superseded route');
    }
    final endpoint = target == 'pickup' ? snapshot.pickup : snapshot.destination;
    final geometry = points.map(GpsCoordinate.parse).toList(growable:false);
    if (endpoint == null || !geometry.every(region.contains) ||
        _distance(geometry.first,origin.coordinate) > 250 ||
        _distance(geometry.last,endpoint) > 250) {
      throw const FormatException('Invalid route endpoints');
    }
    return MapRoadRoute._(target as String,captured,calculated,distance,duration,
        List.unmodifiable(geometry));
  }
}

double _distance(GpsCoordinate a, GpsCoordinate b) {
  final lat = (b.latitude-a.latitude)*math.pi/180;
  final lon = (b.longitude-a.longitude)*math.pi/180;
  final h = math.pow(math.sin(lat/2),2) + math.cos(a.latitude*math.pi/180)*
      math.cos(b.latitude*math.pi/180)*math.pow(math.sin(lon/2),2);
  return 12742000*math.asin(math.sqrt(h.clamp(0,1)));
}

class AmbulanceMapClient {
  AmbulanceMapClient(this.gps);
  final AmbulanceGpsClient gps;
  String get _path => 'api/v1/ambulance/trips/${gps.tripId}/map';
  Future<void> _check() async {
    if (!ambulanceMapStaged) { throw const FormatException('Maps held'); }
    await gps.role();
  }
  Future<MapRegion> manifest() async {
    await _check();
    return MapRegion.parse(await gps.scoped.request(_path),gps.tripId);
  }
  Future<MapRoadRoute> route(MapRegion region,GpsSnapshot snapshot) async {
    await _check();
    if (snapshot.point == null || snapshot.stale || !snapshot.tracking) {
      throw const FormatException('Fresh GPS required');
    }
    return MapRoadRoute.parse(await gps.scoped.request('$_path/route',body:{}),
        gps.tripId,region,snapshot);
  }
  Future<Uint8List> tile(MapRegion region,int z,int x,int y) async {
    await _check();
    if (!region.allows(z,x,y)) { throw const FormatException('Outside region'); }
    return gps.scoped.mapTile('$_path/tiles/$z/$x/$y.png');
  }
}
