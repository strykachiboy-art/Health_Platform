import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../data/ambulance_gps_client.dart';
import '../data/ambulance_map_client.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';

/// No global image cache, external tile URLs, automatic routing or persistent storage.
class AmbulanceStreetMap extends StatefulWidget {
  const AmbulanceStreetMap({super.key, required this.gps, required this.snapshot,
    required this.point, required this.stale, required this.invalidate});
  final AmbulanceGpsClient gps;
  final GpsSnapshot snapshot;
  final GpsSample? point;
  final bool stale;
  final VoidCallback invalidate;
  @override
  State<AmbulanceStreetMap> createState() => _AmbulanceStreetMapState();
}

class _AmbulanceStreetMapState extends State<AmbulanceStreetMap> {
  AmbulanceMapClient get _api => AmbulanceMapClient(widget.gps);
  MapRegion? _region;
  MapRoadRoute? _route;
  final _tiles = <(int,int),ui.Image>{};
  int _z = 14, _x = 0, _y = 0, _generation = 0;
  bool _busy = false, _miles = false;
  String _message = 'Private street map not loaded.';
  bool get _current => mounted && widget.gps.scoped.current &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _valid(int generation) => _current && generation == _generation;
  @override
  void didUpdateWidget(covariant AmbulanceStreetMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.gps,widget.gps)) { _clear(); _generation++; _busy=false; }
    if (widget.point == null || widget.stale ||
        widget.point?.capturedMs != _route?.capturedMs ||
        !identical(oldWidget.snapshot,widget.snapshot)) {
      _route = null;
    }
  }
  void _dropTiles() {
    final old = _tiles.values.toList();
    _tiles.clear();
    // Retire after the next frame so the old painter never draws disposed images.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final image in old) { image.dispose(); }
    });
  }
  void _clear() { _dropTiles(); _region = null; _route = null; }
  @override
  void dispose() { _generation++; _clear(); super.dispose(); }
  Future<void> _verify() async {
    await widget.gps.role();
    if (!await ChatFScreenProtection.verified() || !_current) {
      throw const ChatFUnconfirmed();
    }
  }
  GpsCoordinate? get _centre => widget.point?.coordinate ??
      widget.snapshot.pickup ?? widget.snapshot.destination;
  (int,int) _origin(GpsCoordinate p,int z) {
    final xy = tilePosition(p,z);
    final max = (1<<z)-2;
    return ((xy.x.floor()-1).clamp(0,max).toInt(),(xy.y.floor()-1).clamp(0,max).toInt());
  }
  Future<void> _load({int? z,int? x,int? y}) async {
    if (!_current || _busy) { return; }
    final generation = ++_generation;
    setState(() { _busy = true; _clear(); _message = 'Loading private map…'; });
    final images = <(int,int),ui.Image>{};
    try {
      await _verify();
      final region = await _api.manifest();
      if (!_valid(generation)) { return; }
      final centre = _centre;
      if (centre == null || !region.contains(centre)) {
        throw const FormatException('No covered coordinates');
      }
      final zoom = z ?? _z;
      final (ox,oy) = _origin(centre,zoom);
      final tx = x ?? ox, ty = y ?? oy;
      for (var dx=0; dx<2; dx++) {
        for (var dy=0; dy<2; dy++) {
          if (!region.allows(zoom,tx+dx,ty+dy)) { continue; }
          final bytes = await _api.tile(region,zoom,tx+dx,ty+dy);
          if (!_valid(generation)) { return; }
          final codec = await ui.instantiateImageCodec(bytes);
          try {
            if (codec.frameCount != 1) { throw const FormatException('Invalid tile frames'); }
            final frame = await codec.getNextFrame();
            if (!_valid(generation) || frame.image.width != 256 || frame.image.height != 256) {
              frame.image.dispose();
              throw const FormatException('Invalid tile dimensions or session');
            }
            images[(dx,dy)] = frame.image;
          } finally { codec.dispose(); }
        }
      }
      if (images.isEmpty) { throw const FormatException('Outside regional coverage'); }
      await _verify();
      if (!_valid(generation)) { return; }
      setState(() {
        _region=region; _z=zoom; _x=tx; _y=ty;
        _tiles.addAll(images); images.clear();
        _message='Private map · ${region.name} · zoom $_z';
      });
    } on Object catch (error) {
      if (_valid(generation)) { await _failed(error,generation); }
    } finally {
      for (final image in images.values) { image.dispose(); }
      if (_valid(generation)) { setState(() => _busy=false); }
    }
  }
  Future<void> _failed(Object error,int generation) async {
    try {
      if (error is ChatFRejected && (error.status==401 || error.status==403)) {
        throw const ChatFUnconfirmed();
      }
      await _verify();
    } on Object {
      if (_valid(generation)) { widget.invalidate(); }
      return;
    }
    if (_valid(generation)) {
      setState(() { _clear(); _message='Private map or route unavailable. Use the coordinate plot below.'; });
    }
  }
  Future<void> _calculate() async {
    final region = _region;
    final snapshot = widget.snapshot;
    if (!_current || _busy || region==null || widget.stale || widget.point==null) { return; }
    final generation = ++_generation;
    setState(() { _busy=true; _route=null; });
    try {
      await _verify();
      final result = await _api.route(region,snapshot);
      await _verify();
      if (!_valid(generation)) { return; }
      if (widget.stale || widget.point?.capturedMs != result.capturedMs ||
          !identical(snapshot,widget.snapshot)) {
        setState(() => _message='GPS changed. Calculate a new advisory route.');
        return;
      }
      setState(() { _route=result; _message='Advisory road route for confirmed GPS sample.'; });
    } on Object catch (error) {
      if (_valid(generation)) { await _failed(error,generation); }
    } finally { if (_valid(generation)) { setState(() => _busy=false); } }
  }
  void _pan(int dx,int dy) {
    final max = (1<<_z)-2;
    unawaited(_load(z:_z,x:(_x+dx).clamp(0,max).toInt(),y:(_y+dy).clamp(0,max).toInt()));
  }
  @override
  Widget build(BuildContext context) {
    final route = _route;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(_message),
      OutlinedButton(onPressed:_busy ? null : () => unawaited(_load()),child:const Text('Load / centre private street map')),
      if (_tiles.isNotEmpty && _region!=null) ...[
        SizedBox(height:320,child:Center(child:AspectRatio(aspectRatio:1,
          child:ClipRect(child:CustomPaint(painter:_StreetPainter(Map.of(_tiles),_z,_x,_y,
            widget.snapshot.pickup,widget.snapshot.destination,widget.point?.coordinate,widget.stale,route)))))),
        const Text('© OpenStreetMap contributors · https://www.openstreetmap.org/copyright'),
        const Text('P = pickup · D = destination · V = vehicle. Blank areas are outside coverage.'),
        Wrap(alignment:WrapAlignment.center,children:[
          IconButton(tooltip:'Pan west',onPressed:_busy ? null : () => _pan(-1,0),icon:const Icon(Icons.arrow_back)),
          IconButton(tooltip:'Pan north',onPressed:_busy ? null : () => _pan(0,-1),icon:const Icon(Icons.arrow_upward)),
          IconButton(tooltip:'Pan south',onPressed:_busy ? null : () => _pan(0,1),icon:const Icon(Icons.arrow_downward)),
          IconButton(tooltip:'Pan east',onPressed:_busy ? null : () => _pan(1,0),icon:const Icon(Icons.arrow_forward)),
          IconButton(tooltip:'Zoom in',onPressed:_busy || _z>=18 ? null : () => unawaited(_load(z:_z+1)),icon:const Icon(Icons.add)),
          IconButton(tooltip:'Zoom out',onPressed:_busy || _z<=5 ? null : () => unawaited(_load(z:_z-1)),icon:const Icon(Icons.remove)),
        ]),
        OutlinedButton(onPressed:_busy || widget.stale || widget.point==null ? null : () => unawaited(_calculate()),child:const Text('Calculate advisory road route')),
        if (route!=null) ...[
          Text('To ${route.target}: ${_miles ? (route.distanceM/1609.344).toStringAsFixed(1) : (route.distanceM/1000).toStringAsFixed(1)} ${_miles ? 'mi' : 'km'} · estimated journey ${(route.durationS/60).ceil()} min'),
          const Text('No verified traffic. Advisory estimate only; not emergency navigation.'),
          TextButton(onPressed:() => setState(() => _miles=!_miles),child:Text(_miles ? 'Use kilometres' : 'Use miles')),
        ],
      ],
      if (_busy) const LinearProgressIndicator(),
    ]);
  }
}

class _StreetPainter extends CustomPainter {
  _StreetPainter(this.tiles,this.z,this.x,this.y,this.pickup,this.destination,this.vehicle,this.stale,this.route);
  final Map<(int,int),ui.Image> tiles;
  final int z,x,y;
  final GpsCoordinate? pickup,destination,vehicle;
  final bool stale;
  final MapRoadRoute? route;
  @override
  void paint(Canvas canvas,Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size,Paint()..color=const Color(0xffeeeeee));
    final step=size.width/2;
    for (final tile in tiles.entries) {
      canvas.drawImageRect(tile.value,const Rect.fromLTWH(0,0,256,256),
        Rect.fromLTWH(tile.key.$1*step,tile.key.$2*step,step,step),Paint());
    }
    Offset xy(GpsCoordinate p) {
      final pos=tilePosition(p,z);
      return Offset((pos.x-x)*step,(pos.y-y)*step);
    }
    final road=route;
    if (road!=null) {
      final path=Path();
      for (var i=0;i<road.geometry.length;i++) {
        final p=xy(road.geometry[i]);
        if (i==0) { path.moveTo(p.dx,p.dy); } else { path.lineTo(p.dx,p.dy); }
      }
      canvas.drawPath(path,Paint()..color=const Color(0xff1658bf)..style=PaintingStyle.stroke..strokeWidth=4);
    }
    void marker(GpsCoordinate? p,String label,Color color) {
      if (p==null || p.latitude.abs()>MapRegion.limit) { return; }
      final pos=xy(p);
      if (!(Offset.zero & size).contains(pos)) { return; }
      canvas.drawCircle(pos,10,Paint()..color=color);
      final text=TextPainter(text:TextSpan(text:label,style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold,fontSize:12)),textDirection:TextDirection.ltr)..layout();
      text.paint(canvas,pos-Offset(text.width/2,text.height/2));
      text.dispose();
    }
    marker(pickup,'P',const Color(0xff2357a4));
    marker(destination,'D',const Color(0xff9d2424));
    marker(vehicle,'V',stale ? const Color(0xff8a5c00) : const Color(0xff116b42));
    canvas.restore();
  }
  @override
  bool shouldRepaint(covariant _StreetPainter oldDelegate) => true;
}
