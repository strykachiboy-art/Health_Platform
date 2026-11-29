"""Bounded loopback-only transport for staged private mapping. No public fallback."""
import http.client
import json
import math
import struct
from dataclasses import dataclass
from threading import BoundedSemaphore


class ProviderUnavailable(Exception):
    pass


@dataclass(frozen=True)
class Region:
    name: str
    bounds: tuple
    route_port: int
    tile_port: int

    @classmethod
    def parse(cls, item):
        if not isinstance(item, dict) or set(item) != {"name", "bounds", "route_port", "tile_port"}:
            raise ProviderUnavailable()
        name, bounds = item["name"], item["bounds"]
        if not isinstance(name, str) or not name.isascii() or not name.isalnum() or len(name) > 24:
            raise ProviderUnavailable()
        if not isinstance(bounds, (list, tuple)) or len(bounds) != 4:
            raise ProviderUnavailable()
        south, west, north, east = bounds
        if not all(type(v) in (int, float) and math.isfinite(v) for v in bounds):
            raise ProviderUnavailable()
        if not (-85.05112878 <= south < north <= 85.05112878 and -180 <= west < east <= 180):
            raise ProviderUnavailable()
        if any(type(item[k]) is not int or not 1024 <= item[k] <= 65535 for k in ("route_port", "tile_port")):
            raise ProviderUnavailable()
        return cls(name, tuple(bounds), item["route_port"], item["tile_port"])

    def contains(self, point):
        s, w, n, e = self.bounds
        return s <= point[0] <= n and w <= point[1] <= e

    def tile_allowed(self, z, x, y):
        if not all(type(v) is int for v in (z, x, y)) or not 5 <= z <= 18:
            return False
        scale = 2 ** z
        if not (0 <= x < scale and 0 <= y < scale):
            return False
        def lat(t):
            return math.degrees(math.atan(math.sinh(math.pi * (1 - 2*t/scale))))
        west, east = x/scale*360-180, (x+1)/scale*360-180
        north, south = lat(y), lat(y+1)
        s, w, n, e = self.bounds
        return south <= n and north >= s and west <= e and east >= w


_slots = BoundedSemaphore(4)


def fetch(port, path, *, body=None, mime, limit):
    # No arbitrary hosts, redirects, proxy environment, credentials or retry.
    if not _slots.acquire(blocking=False):
        raise ProviderUnavailable()
    conn = None
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
        conn.request("POST" if body is not None else "GET", path, body=body,
                     headers={"Accept": mime, "Content-Type": "application/json", "Connection": "close"})
        response = conn.getresponse()
        if response.status != 200 or response.getheader("Content-Type", "").split(";", 1)[0].strip().lower() != mime:
            raise ProviderUnavailable()
        if response.getheader("Content-Encoding", "identity").lower() != "identity":
            raise ProviderUnavailable()
        length = response.getheader("Content-Length")
        if length is None or not length.isdecimal() or not 0 < int(length) <= limit:
            raise ProviderUnavailable()
        raw = response.read(int(length))
        if len(raw) != int(length):
            raise ProviderUnavailable()
        return raw
    except (OSError, http.client.HTTPException, ValueError, OverflowError):
        raise ProviderUnavailable() from None
    finally:
        if conn is not None:
            conn.close()
        _slots.release()


def decode_shape(text):
    if not isinstance(text, str) or not 2 <= len(text) <= 240000:
        raise ProviderUnavailable()
    coords, lat, lng, i = [], 0, 0, 0
    def delta():
        nonlocal i
        value = 0
        for shift in range(0, 35, 5):
            if i >= len(text):
                raise ProviderUnavailable()
            digit = ord(text[i]) - 63
            i += 1
            if not 0 <= digit <= 63:
                raise ProviderUnavailable()
            value |= (digit & 31) << shift
            if digit < 32:
                return ~(value >> 1) if value & 1 else value >> 1
        raise ProviderUnavailable()
    while i < len(text):
        lat += delta(); lng += delta()
        if not (-90000000 <= lat <= 90000000 and -180000000 <= lng <= 180000000) or len(coords) >= 20000:
            raise ProviderUnavailable()
        coords.append((lat / 1e6, lng / 1e6))
    if len(coords) < 2:
        raise ProviderUnavailable()
    return coords


def distance_m(a, b):
    lat1, lon1 = map(math.radians, a); lat2, lon2 = map(math.radians, b)
    h = math.sin((lat2-lat1)/2)**2 + math.cos(lat1)*math.cos(lat2)*math.sin((lon2-lon1)/2)**2
    return 12742000 * math.asin(math.sqrt(min(1, max(0, h))))


class ValhallaProvider:
    def route(self, region, origin, target):
        if not region.contains(origin) or not region.contains(target):
            raise ProviderUnavailable()
        body = json.dumps({"locations": [{"lat": p[0], "lon": p[1], "type": "break"} for p in (origin, target)],
                           "costing": "auto", "units": "kilometers", "directions_type": "none"}, allow_nan=False).encode()
        raw = fetch(region.route_port, "/route", body=body, mime="application/json", limit=1024*1024)
        try:
            trip = json.loads(raw)["trip"]
            if type(trip["status"]) is not int or trip["status"] != 0 or trip["units"] != "kilometers" or len(trip["legs"]) != 1:
                raise ProviderUnavailable()
            length, seconds = trip["summary"]["length"], trip["summary"]["time"]
            if not all(type(v) in (int, float) and math.isfinite(v) for v in (length, seconds)) or not (0 < length <= 2000 and 0 < seconds <= 172800):
                raise ProviderUnavailable()
            points = decode_shape(trip["legs"][0]["shape"])
            if not all(region.contains(p) for p in points) or distance_m(points[0], origin) > 250 or distance_m(points[-1], target) > 250:
                raise ProviderUnavailable()
            if length*1000 + 500 < distance_m(origin, target):
                raise ProviderUnavailable()
            return {"distance_m": round(length*1000), "duration_s": math.ceil(seconds),
                    "geometry": [{"latitude": p[0], "longitude": p[1]} for p in points]}
        except (KeyError, TypeError, ValueError, IndexError, OverflowError, RecursionError):
            raise ProviderUnavailable() from None

    def tile(self, region, z, x, y):
        if not region.tile_allowed(z, x, y):
            raise ProviderUnavailable()
        raw = fetch(region.tile_port, f"/tiles/{z}/{x}/{y}.png", mime="image/png", limit=512*1024)
        # Bounded PNG envelope; client decoder handles image integrity.
        if len(raw) < 45 or raw[:16] != b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR' or struct.unpack('>II', raw[16:24]) != (256, 256) or raw[-12:] != b'\x00\x00\x00\x00IEND\xaeB`\x82':
            raise ProviderUnavailable()
        return raw
