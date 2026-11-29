"""Pure adapter tests; synthetic local HTTP only, no external map data."""
import json
import struct
import threading
import zlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import pytest
from app.modules.ambulance.services import private_map_provider as p


def encode(points):
    old = [0, 0]; out = []
    for point in points:
        for j, coordinate in enumerate(point):
            v = round(coordinate * 1e6); d = v - old[j]; old[j] = v
            n = ~(d << 1) if d < 0 else d << 1
            while n >= 32:
                out.append(chr(((n & 31) | 32) + 63)); n >>= 5
            out.append(chr(n + 63))
    return ''.join(out)


ORIGIN = (4.123456, 7.123456)
TARGET = (4.13, 7.13)
REGION = p.Region.parse({"name":"testregion", "bounds":[3,6,6,9], "route_port":8002, "tile_port":8081})


def payload():
    return {"trip":{"status":0,"units":"kilometers","summary":{"length":1.5,"time":180.5},
                    "legs":[{"shape":encode([ORIGIN,TARGET])}]}}


def png():
    def chunk(name, body):
        return struct.pack('>I',len(body))+name+body+struct.pack('>I',zlib.crc32(name+body))
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',256,256,8,2,0,0,0))+chunk(b'IDAT',zlib.compress((b'\0'+b'\0'*768)*256))+chunk(b'IEND',b'')


def test_route_decodes_polyline_and_exact_units(monkeypatch):
    def fetch(port,path,**kw):
        assert port == REGION.route_port and path == '/route'
        body=json.loads(kw['body']); assert body['costing']=='auto' and body['units']=='kilometers'
        assert set(body)=={'locations','costing','units','directions_type'}
        assert body['locations']==[{'lat':a,'lon':b,'type':'break'} for a,b in (ORIGIN,TARGET)]
        return json.dumps(payload()).encode()
    monkeypatch.setattr(p,'fetch',fetch)
    result=p.ValhallaProvider().route(REGION,ORIGIN,TARGET)
    assert result=={'distance_m':1500,'duration_s':181,'geometry':[{'latitude':a,'longitude':b} for a,b in (ORIGIN,TARGET)]}


@pytest.mark.parametrize('kind',['miles','nan','shape','wrong_end','short_distance','foreign_point','status'])
def test_bad_route_rejected(monkeypatch,kind):
    body=payload(); trip=body['trip']
    if kind=='miles': trip['units']='miles'
    if kind=='nan': trip['summary']['time']=float('nan')
    if kind=='shape': trip['legs'][0]['shape']='~'
    if kind=='wrong_end': trip['legs'][0]['shape']=encode([ORIGIN,(4.2,7.2)])
    if kind=='short_distance': trip['summary']['length']=0.001
    if kind=='foreign_point': trip['legs'][0]['shape']=encode([ORIGIN,(10,10),TARGET])
    if kind=='status': trip['status']=1
    monkeypatch.setattr(p,'fetch',lambda *a,**k:json.dumps(body).encode())
    with pytest.raises(p.ProviderUnavailable):p.ValhallaProvider().route(REGION,ORIGIN,TARGET)


def test_region_and_tile_bounds(monkeypatch):
    assert REGION.tile_allowed(8,133,125)
    assert not REGION.tile_allowed(8,0,0)
    assert not REGION.tile_allowed(19,1,1)
    assert not REGION.tile_allowed(8,256,1)
    with pytest.raises(p.ProviderUnavailable):p.Region.parse({'name':'x','bounds':[3,6,6,9],'route_port':'https://example.com','tile_port':8000})
    calls=[]
    monkeypatch.setattr(p,'fetch',lambda *a,**k:calls.append(a) or png())
    assert p.ValhallaProvider().tile(REGION,8,133,125)==png()
    with pytest.raises(p.ProviderUnavailable):p.ValhallaProvider().tile(REGION,8,0,0)
    assert calls==[(8081,'/tiles/8/133/125.png')]
    monkeypatch.setattr(p,'fetch',lambda *a,**k:b'<html>not a tile</html>')
    with pytest.raises(p.ProviderUnavailable):p.ValhallaProvider().tile(REGION,8,133,125)


def test_loopback_transport_never_follows_redirect():
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(302);self.send_header('Location','http://example.invalid/private');self.end_headers()
        def log_message(self,*args):pass
    server=HTTPServer(('127.0.0.1',0),Handler)
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    try:
        with pytest.raises(p.ProviderUnavailable):p.fetch(server.server_port,'/tiles/8/133/125.png',mime='image/png',limit=1024)
    finally:
        server.shutdown();server.server_close();thread.join(timeout=5)
