"""Pack public-domain Natural Earth 1:10m names into App/PlaceNames.bin.

Download admin_0_countries, admin_0_map_units, admin_1_states_provinces, populated_places and
parks_and_protected_lands from https://naciscdn.org/naturalearth/10m/cultural/ne_10m_<name>.zip;
lakes, geography_regions_polys, geography_regions_points and geography_marine_polys from 10m/physical.
The parks layer only covers the U.S. Install pyshp in a virtual environment, then run:

    python3 -I Tools/place-names.py DOWNLOADS App/PlaceNames.bin

The xz payload is a little-endian name table (UTF-8, kind and length), a few outlines too small for
the grid, then 18,000 rows from the South Pole north. Rows hold offsets at 0.01° and name IDs.
"""
import collections
import heapq
import lzma
import math
import pathlib
import re
import struct
import sys
import zipfile

import shapefile

source, output = map(pathlib.Path, sys.argv[1:])
rows = [[] for _ in range(18_000)]
columns = 36_000
water, country, province, town, feature = range(5)
names = {("", water): 0}
items = []
enclaves = []
large = set("ARG AUS BRA CAN CHN IND IDN KAZ MEX RUS USA".split())
island_names = set("ABW AIA ATG BHS BLM BRB CYM CUW DMA GLP GRD KNA LCA MAF MSR MTQ NLY SXM TCA VCT VGB".split())
# Names of separate islands within a Natural Earth territory. The shapes are the territory's own coastlines.
island_components = {
    "CYM": [(-81.27, 19.32, "Grand Cayman"), (-80.06, 19.68, "Little Cayman"), (-79.81, 19.72, "Cayman Brac")],
    "NLY": [(-68.26, 12.18, "Bonaire"), (-63.24, 17.63, "Saba"), (-62.97, 17.48, "Sint Eustatius")],
    "KNA": [(-62.77, 17.31, "Saint Kitts"), (-62.59, 17.15, "Nevis")],
    "PRI": [(-66.49, 18.22, "Puerto Rico"), (-65.44, 18.12, "Vieques"), (-65.3, 18.31, "Culebra")],
    "VIR": [(-64.93, 18.34, "Saint Thomas"), (-64.73, 18.34, "Saint John"), (-64.78, 17.74, "Saint Croix")],
}


def records(layer, suffix=""):
    base = f"ne_10m_{layer}{suffix}"
    with zipfile.ZipFile(source / f"{layer}.zip") as archive:
        with shapefile.Reader(**{ext: archive.open(f"{base}.{ext}") for ext in ("shp", "shx", "dbf")}) as reader:
            for record in reader.iterShapeRecords():
                yield {k.lower(): v for k, v in record.record.as_dict().items()}, record.shape


def text(record):
    return (record.get("name_en") or record.get("name") or "").strip()


def item(name, kind, priority, size, code="", mask=""):
    name = name.replace("\n", " ").strip()
    number = names.setdefault((name, kind), len(names))
    # Smaller, more specific features win within a layer.
    items.append((-priority, size, name, number, kind, code, mask))
    return len(items) - 1


def cell(value, origin):
    return math.ceil((value - origin) * 100 - 0.5)


def span(row, left, right, index):
    if 0 <= row < len(rows):
        left, right = max(0, left), min(columns, right)
        if left < right:
            rows[row].append((left, right, index))


def polygon(shape, index):
    crossings = collections.defaultdict(list)
    starts = [*shape.parts, len(shape.points)]
    # Natural Earth splits polygons at ±180°. Even/odd crossings preserve their islands and holes.
    for start, end in zip(starts, starts[1:]):
        ring = shape.points[start:end]
        for (x0, y0), (x1, y1) in zip(ring, ring[1:] + ring[:1]):
            if y0 > y1:
                x0, y0, x1, y1 = x1, y1, x0, y0
            for row in range(cell(y0, -90), cell(y1, -90)):
                y = (row + 0.5) / 100 - 90
                crossings[row].append(x0 + (x1 - x0) * (y - y0) / (y1 - y0))
    for row, points in crossings.items():
        points.sort()
        for left, right in zip(points[::2], points[1::2]):
            span(row, cell(left, -180), cell(right, -180), index)


def area(shape):
    x0, y0, x1, y1 = shape.bbox
    return (x1 - x0) * (y1 - y0) * math.cos(math.radians((y0 + y1) / 2)) * 111**2


def circle(shape, radius, index):
    x, y = shape.points[0]
    dy = radius / 111.195
    for row in range(cell(y - dy, -90), cell(y + dy, -90)):
        lat = (row + 0.5) / 100 - 90
        dx = min(180, math.sqrt(max(0, dy * dy - (lat - y)**2)) / max(1e-6, math.cos(math.radians(lat))))
        for offset in (-360, 0, 360):
            span(row, cell(x - dx + offset, -180), cell(x + dx + offset, -180), index)


def country_name(record, code):
    label = {
        "USA": "United States", "GBR": "United Kingdom", "CZE": "Czechia", "KOR": "South Korea",
        "PRK": "North Korea", "FLK": "Falkland Islands", "PSE": "Palestinian Territories",
        "PRI": "Puerto Rico", "SXM": "Sint Maarten", "MAF": "Saint Martin", "ESH": "Western Sahara",
        "VIR": "U.S. Virgin Islands",
    }.get(code, text(record))
    return label


for r, shape in records("geography_marine_polys"):
    name = text(r)
    if r["featurecla"] == "ocean":
        name = re.sub(r"^(North|South) (?=(Atlantic|Pacific))", "", name)
    if name == "Gulf of Mexico":
        name = "Gulf of America"
    if name:
        polygon(shape, item(name, water, 0, area(shape)))

for layer, priority in (("admin_0_countries", 10), ("admin_0_map_units", 11)):
    for r, shape in records(layer):
        code = r["gu_a3"] if layer.endswith("units") else r["adm0_a3"]
        # Subunits with the same state-like status use the parent country's identity for town matching.
        match = code if code in island_names or code == "PRI" else r["adm0_a3"]
        name = country_name(r, code)
        if name:
            index = item(name, country, priority, area(shape), match)
            polygon(shape, index)
            if layer.endswith("countries") and code in {"MCO", "VAT", "GIB"}:
                enclaves.append((items[index][3], shape))
        if layer.endswith("units") and code in island_components:
            geometry = shape.__geo_interface__
            parts = geometry["coordinates"] if geometry["type"] == "MultiPolygon" else [geometry["coordinates"]]
            for rings in parts:
                lon = (min(x for x, _ in rings[0]) + max(x for x, _ in rings[0])) / 2
                lat = (min(y for _, y in rings[0]) + max(y for _, y in rings[0])) / 2
                _, _, island = min(island_components[code], key=lambda a: math.hypot(lon - a[0], lat - a[1]))
                points, starts = [], []
                for ring in rings:
                    starts.append(len(points))
                    points.extend(ring)
                part = shapefile.Shape(shapeType=shapefile.POLYGON, points=points, parts=starts)
                polygon(part, item(island, feature, 42, 0, match, "admin"))

for r, shape in records("admin_1_states_provinces"):
    code, name = r["adm0_a3"], text(r)
    if "Crimea" in name:
        name = "Crimea"
    if code in large and name:
        polygon(shape, item(name, province, 20, area(shape), code, "admin"))

for r, shape in records("populated_places"):
    code, name = r["adm0_a3"], text(r)
    if name and code not in island_names and ("capital" in r["featurecla"].lower() or "populated place" in r["featurecla"].lower()):
        radius = min(9, max(2.2, (max(1, r["pop_max"]) / 2_000)**0.24 * 2.2))
        circle(shape, radius, item(name, town, 30, radius, code, "admin"))

for r, shape in records("geography_regions_polys"):
    name, size = text(r), area(shape)
    if name and (r["featurecla"] == "Island" and size < 45_000 or r["featurecla"] == "Island group" and size < 3_000):
        polygon(shape, item(name, feature, 40, size, mask="island"))

for r, shape in records("geography_regions_points"):
    name = text(r)
    if name and r["featurecla"] == "island":
        circle(shape, 1.4, item(name, feature, 39, 1, mask="island"))

# The 1:10m coastline omits Klein Bonaire. Keep the island and its shore under the Bonaire name.
circle(shapefile.Shape(shapeType=shapefile.POINT, points=[(-68.31, 12.158)]), 1.4, item("Bonaire", feature, 42, 0))

for r, shape in records("lakes"):
    name = {"Nyanza": "Lake Victoria", "Geneva": "Lake Geneva"}.get(text(r), text(r))
    if name and r["scalerank"] <= 8:
        if r["featurecla"] == "Lake" and not re.search(r"\b(lake|lac|loch|lough|lago|sea)\b", name, re.I):
            name = f"Lake {name}"
        polygon(shape, item(name, feature, 50, area(shape), mask="land"))

for suffix in ("_area", "_point"):
    for r, shape in records("parks_and_protected_lands", suffix):
        kind, name = r["unit_type"], text(r)
        if kind == "National Park and Preserve":
            kind = "National Park"
        if not name or kind not in {"National Park", "National Preserve", "National Seashore", "National Lakeshore", "National Monument"}:
            continue
        # Drop the abbreviations that appear in some of the labels, then say the whole name.
        name = re.sub(r" (NP|NM|NS|NL|N Pres)$", "", name)
        if kind.lower() not in name.lower():
            name += f" {kind}"
        if suffix == "_area":
            polygon(shape, item(name, feature, 45, area(shape), mask="land"))
        else:
            circle(shape, 2.2, item(name, feature, 44, 1, mask="land"))


def runs(spans):
    edges = collections.defaultdict(list)
    for start, end, index in spans:
        edges[start].append((index, 1))
        edges[end].append((index, -1))
    active = collections.Counter()
    order, admins = [], []
    last = 0
    for x, changes in sorted(edges.items()):
        if x == columns:
            break
        for index, change in changes:
            if change > 0 and not active[index]:
                entry = (*items[index][:3], index)
                heapq.heappush(order, entry)
                if items[index][4] == country:
                    heapq.heappush(admins, entry)
            active[index] += change
        while admins and not active[admins[0][-1]]:
            heapq.heappop(admins)
        admin = items[admins[0][-1]][5] if admins else ""
        deferred = []
        best = 0
        while order:
            index = order[0][-1]
            if not active[index]:
                heapq.heappop(order)
                continue
            _, _, _, value, _, code, mask = items[index]
            if not mask or mask == "admin" and admin == code or mask == "land" and admin or mask == "island" and admin not in island_names:
                best = value
                break
            deferred.append(heapq.heappop(order))
        for entry in deferred:
            heapq.heappush(order, entry)
        if best != last:
            yield x, best
            last = best


data = bytearray(b"PN02")
data += struct.pack("<H", len(names) - 1)
for (name, kind), i in names.items():
    if i:
        label = name.encode()
        data += struct.pack("<BH", kind, len(label)) + label
data += struct.pack("<H", len(enclaves))
for label, shape in enclaves:
    data += struct.pack("<HH", label, len(shape.parts))
    starts = [*shape.parts, len(shape.points)]
    for start, end in zip(starts, starts[1:]):
        data += struct.pack("<H", end - start)
        for longitude, latitude in shape.points[start:end]:
            data += struct.pack("<ii", round(longitude * 100_000), round(latitude * 100_000))
for spans in rows:
    cuts = list(runs(spans))
    data += struct.pack("<H", len(cuts))
    last = 0
    for column, value in cuts:
        data += struct.pack("<HH", column - last, value)
        last = column
output.write_bytes(lzma.compress(data, preset=9))
print(f"{output}: {len(names) - 1:,} names, {len(data):,} bytes before compression, {output.stat().st_size:,} bytes packed")
