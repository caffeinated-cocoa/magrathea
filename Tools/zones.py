"""Writes App/Zones.bin, which says which time zone each place on Earth is in.

The boundaries are timezone-boundary-builder's, made from OpenStreetMap (ODbL). Download timezones-1970.geojson.zip from
https://github.com/evansiroky/timezone-boundary-builder/releases (2026f was used), unzip it in an empty folder, then:

    python3 -I Tools/zones.py PATH/combined-1970.json

"1970" joins zones whose clocks have agreed since 1970, which is all a photo needs, so Reykjavik says Africa/Abidjan.

The file is xz-compressed: the zone names, one per line after their length, then 18,000 rows of 0.01° from the South
Pole up. Each row is a count, that many steps east from 180° W in hundredths of a degree, and the zone that starts at
each step: 0 for none, else its line number. All numbers are 16-bit little-endian.
"""
import collections, json, lzma, math, pathlib, struct, sys

STEP = 0.01
ROWS, COLUMNS = 18_000, 36_000

features = json.load(open(sys.argv[1]))["features"]
rows = [collections.defaultdict(list) for _ in range(ROWS)]
for zone, feature in enumerate(features, 1):
    shape = feature["geometry"]
    for polygon in shape["coordinates"] if shape["type"] == "MultiPolygon" else [shape["coordinates"]]:
        # Where each row's middle crosses the outline and its holes.
        crossings = collections.defaultdict(list)
        for ring in polygon:
            for (x0, y0), (x1, y1) in zip(ring, ring[1:]):
                if y0 > y1:
                    x0, y0, x1, y1 = x1, y1, x0, y0
                for row in range(math.ceil((y0 + 90) / STEP - 0.5), math.ceil((y1 + 90) / STEP - 0.5)):
                    y = (row + 0.5) * STEP - 90
                    crossings[row].append(x0 + (x1 - x0) * (y - y0) / (y1 - y0))
        for row, xs in crossings.items():
            xs.sort()
            for west, east in zip(xs[::2], xs[1::2]):
                first, end = (math.ceil((x + 180) / STEP - 0.5) for x in (west, east))
                if first < end:
                    rows[row][zone] += [(first, 1), (end, -1)]

data = bytearray()
names = "\n".join(f["properties"]["tzid"] for f in features).encode()
data += struct.pack("<H", len(names)) + names
for spans in rows:
    edges = collections.defaultdict(list)
    for zone, ends in spans.items():
        for x, step in ends:
            edges[x].append((zone, step))
    inside = collections.Counter()
    starts, zones = [], []
    for x in sorted(edges):
        for zone, step in edges[x]:
            inside[zone] += step
            if not inside[zone]:
                del inside[zone]
        # Where two claim a place, the first in the file: in Xinjiang, the official Beijing time.
        zone = min(inside, default=0)
        if zone != (zones[-1] if zones else 0) and x < COLUMNS:
            starts.append(x)
            zones.append(zone)
    steps = [b - a for a, b in zip([0] + starts, starts)]
    data += struct.pack(f"<H{len(steps)}H{len(zones)}H", len(steps), *steps, *zones)

output = pathlib.Path(__file__).resolve().parent.parent / "App/Zones.bin"
output.write_bytes(lzma.compress(bytes(data), filters=[{"id": lzma.FILTER_LZMA2, "preset": 9, "dict_size": 1 << 21}]))
print(f"{output}: {len(features)} zones, {output.stat().st_size:,} bytes")
