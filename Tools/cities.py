#!/usr/bin/env python3
"""Build compact street packs for many cities from OpenStreetMap extracts.

    PY=.build/streets-env/bin/python
    $PY Tools/cities.py find EXTRACT.osm.pbf Paris Versailles
    $PY Tools/cities.py build EXTRACT.osm.pbf SPEC.json [--stage DIR]
    $PY Tools/cities.py surround EXTRACT.osm.pbf ID...      # append outside streets
    $PY Tools/cities.py places EXTRACT.osm.pbf ID...        # collect places only
    $PY Tools/cities.py weigh ID...                         # add nearby-place counts
    $PY Tools/cities.py bayarea EXTRACT.osm.pbf             # nine counties, no ring
    $PY Tools/cities.py convert Boston App/Boston.json      # from Tools/streets.py output
    $PY Tools/cities.py index                               # rewrite App/Cities.json
    $PY Tools/cities.py check

SPEC.json is a list of objects:
    id             file name, letters and digits only, such as "NewYork"
    title          display name
    region         state or country, such as "New York" or "France"
    zone           IANA time zone
    relations      OSM relation ids whose union is the city
    ways           closed OSM way ids to include as boundaries, or
    radius         meters around center when no usable boundary exists
    circles        optional [{title, center: [latitude, longitude], radius}]
                   for named places without boundaries in a combined city
    center         [latitude, longitude] of the lively center, for the first view
    districts      optional: an admin_level number, or "place" for mapped
                    neighbourhood/quarter/suburb/borough areas, or "relations"
                    to use each listed relation as a district. Parts of the city
                     outside any district keep the city's title. Left out when
                     they cover less than 65% of the city.
                   "towns" uses US municipalities and named census places,
                   retaining them even in sparsely settled regional packs.
    outside_levels optional list of administrative levels used for neighboring
                   town names; defaults to [8]

Build packs and metadata go to .build/stage/packs and .build/stage/meta by
default; surround packs go to .build/packs. No network access.
Data (c) OpenStreetMap contributors, ODbL.
"""
import bisect
import collections
import json
import math
import re
import sys
import time
import zlib
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
PACKS = ROOT / "App/Cities"
META = ROOT / "Tools/cities"
MAGIC = b"MAG1"
PIECE = 100  # meters
PLACES = ("neighbourhood", "quarter", "suburb", "borough")


# MARK: Pack format. Sources/MagratheaKit/StreetPack.swift reads this.

def encode(segments):
    """MAG1, then raw deflate of LEB128 columns. Signed values are zigzag deltas."""
    out = bytearray()

    def put(n):
        while n > 127:
            out.append(n & 127 | 128)
            n >>= 7
        out.append(n)

    def signed(n):
        put(n << 1 if n >= 0 else (-n << 1) - 1)

    strings, nodes = {}, {}
    for s in segments:
        for text in (s["name"], s["district"]):
            strings.setdefault(text, len(strings))
        for end in "ab":
            nodes.setdefault(s[end], len(nodes))
    put(len(strings))
    for text in strings:
        raw = text.encode()
        put(len(raw))
        out.extend(raw)
    put(len(segments))
    last = 0
    for s in segments:
        a, b = nodes[s["a"]], nodes[s["b"]]
        signed(a - last)
        signed(b - a)
        last = b
    for key in ("name", "district"):
        for s in segments:
            put(strings[s[key]])
    for s in segments:
        put(max(1, round(s["meters"] * 10)))
    for s in segments:
        put(len(s["points"]))
    x = y = 0
    for s in segments:
        for lon, lat in s["points"]:
            nx, ny = round(lon * 1e6), round(lat * 1e6)
            signed(nx - x)
            signed(ny - y)
            x, y = nx, ny
    if any("places" in s for s in segments):
        if not all("places" in s for s in segments):
            raise ValueError("Place counts must be present for every segment")
        for s in segments:
            put(s["places"])
    deflate = zlib.compressobj(9, zlib.DEFLATED, -15)
    return MAGIC + deflate.compress(bytes(out)) + deflate.flush()


def decode(data):
    """Read the same columns as StreetPack, retaining its decoded node IDs."""
    if not data.startswith(MAGIC):
        raise ValueError("Not a MAG1 street pack")
    body = zlib.decompress(data[4:], -15)
    pos = 0

    def get():
        nonlocal pos
        n = shift = 0
        while True:
            b = body[pos]
            pos += 1
            n |= (b & 127) << shift
            if b < 128:
                return n
            shift += 7
            if shift >= 56:
                raise ValueError("Invalid varint")

    def signed():
        n = get()
        return -(n // 2) - 1 if n & 1 else n // 2

    strings = []
    for _ in range(get()):
        size = get()
        strings.append(body[pos:pos + size].decode())
        pos += size
    total = get()
    ends, last = [], 0
    for _ in range(total):
        a = last + signed()
        b = a + signed()
        ends.append((a, b))
        last = b
    names = [get() for _ in range(total)]
    districts = [get() for _ in range(total)]
    lengths = [get() for _ in range(total)]
    sizes = [get() for _ in range(total)]
    x = y = 0
    result = []
    for i, (a, b) in enumerate(ends):
        points = []
        for _ in range(sizes[i]):
            x += signed()
            y += signed()
            points.append((x / 1e6, y / 1e6))
        result.append(dict(a=a, b=b, name=strings[names[i]], district=strings[districts[i]],
                           meters=lengths[i] / 10, points=points))
    if pos < len(body):
        for segment in result:
            segment["places"] = get()
    if pos != len(body):
        raise ValueError("Trailing pack data")
    return result


def outline(geometry):
    """Simplified exterior rings, [longitude, latitude], for choosing a city on the map."""
    simple = geometry.buffer(0.001).simplify(0.001)
    parts = sorted(getattr(simple, "geoms", [simple]), key=lambda p: -p.area)
    return [[[round(x, 4), round(y, 4)] for x, y in p.exterior.coords]
            for p in parts[:12] if p.area > parts[0].area * 0.002]


def save(city, segments, rings, source, packs=PACKS, metadata=META, cap_warning=True):
    if not segments:
        raise SystemExit(f"{city['id']}: no streets inside the boundary")
    packs.mkdir(parents=True, exist_ok=True)
    metadata.mkdir(parents=True, exist_ok=True)
    lons = [p[0] for s in segments for p in s["points"]]
    lats = [p[1] for s in segments for p in s["points"]]
    data = encode(segments)
    meta = {k: city[k] for k in ("id", "title", "region", "zone", "center")}
    if city.get("relations"):
        meta["relations"] = city["relations"]
    if city.get("ways"):
        meta["ways"] = city["ways"]
    if city.get("radius"):
        meta["radius"] = city["radius"]
    if city.get("circles"):
        meta["circles"] = city["circles"]
    if city.get("outside_levels"):
        meta["outside_levels"] = city["outside_levels"]
    if city.get("main"):
        meta["main"] = True
    counts = collections.Counter(s["district"] for s in segments)
    meta.update(bounds=[min(lons), min(lats), max(lons), max(lats)], outline=rings, segments=len(segments),
                kilometers=round(sum(s["meters"] for s in segments) / 1000), districts=len(counts), source=source)
    meta_tmp = metadata / f".{city['id']}.json.tmp"
    meta_tmp.write_text(json.dumps(meta, ensure_ascii=False) + "\n")
    meta_tmp.replace(metadata / f"{city['id']}.json")
    pack_tmp = packs / f".{city['id']}.streets.tmp"
    pack_tmp.write_bytes(data)
    pack_tmp.replace(packs / f"{city['id']}.streets")
    print(f"{city['id']}: {len(segments):,} segments, {meta['kilometers']:,} km, {len(data) / 1e6:.1f} MB, "
          f"{len(counts)} districts, bounds {[round(b, 3) for b in meta['bounds']]}")
    if len(counts) > 1:
        print("   ", ", ".join(f"{n} {c}" for n, c in counts.most_common(12)))
    if cap_warning and len(segments) > 450_000:
        print("    WARNING: over 450,000 segments. Use a smaller, more central set of relations.")


# MARK: OpenStreetMap

def find(pbf, names):
    import osmium
    wanted = [n.casefold() for n in names]
    keys = ("name", "name:en", "int_name", "short_name")
    for r in osmium.FileProcessor(pbf, osmium.osm.RELATION).with_filter(osmium.filter.KeyFilter("boundary")):
        labels = [r.tags.get(k, "") for k in keys]
        if any(w in label.casefold() for w in wanted for label in labels):
            print(r.id, repr(labels[0]), labels[1] and repr(labels[1]), "boundary=" + r.tags.get("boundary"),
                  "level=" + r.tags.get("admin_level", "-"), "place=" + (r.tags.get("place") or r.tags.get("border_type") or "-"),
                  f"members={len(r.members)}")


def boundaries(pbf, cities):
    """Assembled geometry for each city, and named district candidates by kind."""
    import osmium
    from shapely import from_wkb
    factory = osmium.geom.WKBFactory()
    ids = {i for c in cities for i in c.get("relations", [])}
    way_ids = {i for c in cities for i in c.get("ways", [])}
    found = {}
    candidates = collections.defaultdict(list)

    def collect(*filters):
        for area in osmium.FileProcessor(pbf).with_areas(*filters).with_filter(
                osmium.filter.EntityFilter(osmium.osm.AREA)):
            relation = None if area.from_way() else area.orig_id()
            way = area.orig_id() if area.from_way() else None
            name = area.tags.get("name:en") or area.tags.get("name")
            level, place = area.tags.get("admin_level"), area.tags.get("place")
            census = (towns and area.tags.get("boundary") == "census"
                      and (area.tags.get("gnis:feature_id") or area.tags.get("wikidata"))
                      and name and "census tract" not in name.casefold())
            if relation not in ids and way not in way_ids and not (
                    name and (level in levels or (places and place in PLACES) or census)):
                continue
            try:
                shape = from_wkb(bytes.fromhex(factory.create_multipolygon(area))).buffer(0)
            except (RuntimeError, ValueError):
                continue
            name = re.sub(r"^(London Borough of|Royal Borough of|City of(?= Westminster)) ", "", name or "")
            if relation in ids:
                found[relation] = (name, shape)
            if way in way_ids:
                found[("way", way)] = (name, shape)
            if name and level in levels and area.tags.get("boundary") == "administrative":
                candidates[level].append((name, shape))
                if towns and level == "8":
                    candidates["towns"].append((name, shape))
            if census:
                candidates["towns"].append((name, shape))
            if name and places and place in PLACES:
                candidates["place"].append((name, shape))

    levels = {str(c["districts"]) for c in cities if str(c.get("districts", "")).isdigit()}
    levels.update(str(level) for c in cities for level in c.get("outside_levels", []))
    towns = any(c.get("districts") == "towns" for c in cities)
    if towns:
        levels.add("8")
    places = any(c.get("districts") == "place" for c in cities)
    if ids or way_ids:
        collect(osmium.filter.IdFilter(ids | way_ids))
    if levels:
        collect(osmium.filter.TagFilter(*(("admin_level", v) for v in levels)))
    if places:
        collect(osmium.filter.TagFilter(*(("place", v) for v in PLACES)))
    if towns:
        collect(osmium.filter.TagFilter(("boundary", "census")))
    missing = ids - found.keys()
    if missing:
        raise SystemExit(f"Relations missing or incomplete in this extract: {sorted(missing)}")
    missing_ways = way_ids - {key[1] for key in found if isinstance(key, tuple) and key[0] == "way"}
    if missing_ways:
        raise SystemExit(f"Boundary ways missing or incomplete in this extract: {sorted(missing_ways)}")
    return found, candidates


def regions_for(city, found, candidates):
    """Non-overlapping (name, polygon) districts covering the whole city."""
    from shapely import make_valid, set_precision, unary_union
    from shapely.affinity import scale
    from shapely.errors import GEOSException
    from shapely.geometry import Point
    def circle(center, radius):
        lat, lon = center
        sx, sy = 111320 * math.cos(math.radians(lat)), 111320
        return scale(Point(lon * sx, lat * sy).buffer(radius), xfact=1/sx, yfact=1/sy, origin=(0, 0))

    named_circles = [(c["title"], circle(c["center"], c["radius"])) for c in city.get("circles", [])]
    city_parts = [found[i] for i in city.get("relations", [])] + [found[("way", i)] for i in city.get("ways", [])]
    shapes = [p for _, p in city_parts] + [p for _, p in named_circles]
    if city.get("radius"):
        shapes.append(circle(city["center"], city["radius"]))
    whole = unary_union(shapes).buffer(0)
    if city.get("main"):
        # Leaves out faraway islands that belong to the city on paper.
        middle = Point(city["center"][1], city["center"][0])
        whole = min(getattr(whole, "geoms", [whole]), key=lambda part: part.distance(middle))
    kind = city.get("districts")
    options = (city_parts + named_circles
               if kind == "relations" else candidates.get(str(kind), []))
    regions, rest = [], whole
    # Smallest first, so a neighborhood wins over the borough around it.
    for name, shape in sorted(options, key=lambda o: o[1].area):
        try:
            if not shape.intersects(rest):
                continue
            part = shape.intersection(rest).buffer(0)
        except GEOSException:
            rest = set_precision(make_valid(rest), 1e-8)
            shape = set_precision(make_valid(shape), 1e-8)
            if not shape.intersects(rest):
                continue
            part = shape.intersection(rest).buffer(0)
        # Neighboring towns only touch the edge.
        if part.area < shape.area * 0.2 or part.area < 1e-7:
            continue
        regions.append((name, part))
        try:
            rest = rest.difference(part).buffer(0)
        except GEOSException:
            rest = set_precision(make_valid(rest), 1e-8).difference(
                set_precision(make_valid(part), 1e-8)).buffer(0)
    # A few stray neighborhoods are worse than none: they'd make the rest look unnamed.
    if kind != "towns" and rest.area > whole.area * 0.35:
        if kind:
            print(f"{city['id']}: districts cover only {100 - 100 * rest.area / whole.area:.0f}%, so they were left out")
        return whole, [(city["title"], whole)]
    if rest.area > whole.area * 1e-4:
        regions.append((city["title"], rest))
    return whole, regions


def build(pbf, spec, stage=ROOT / ".build/stage"):
    import osmium
    from shapely.geometry import Point
    from streets import walkable
    cities = json.loads(Path(spec).read_text())
    for c in cities:
        if not re.fullmatch(r"[A-Za-z0-9]+", c["id"]):
            raise SystemExit(f"Bad id {c['id']!r}")
        ZoneInfo(c["zone"])
        if not (c.get("relations") or c.get("ways") or c.get("radius") or c.get("circles")) or len(c["center"]) != 2:
            raise SystemExit(f"{c['id']}: needs boundaries or radius, and center")
    began = time.time()
    found, candidates = boundaries(pbf, cities)
    prepared = [regions_for(c, found, candidates) for c in cities]
    for c, (whole, _) in zip(cities, prepared):
        if not whole.covers(Point(c["center"][1], c["center"][0])):
            raise SystemExit(f"{c['id']}: center is outside the city")
    boxes = [whole.bounds for whole, _ in prepared]
    print(f"Boundaries ready after {time.time() - began:.0f} s", flush=True)
    ways = [[] for _ in cities]
    for way in osmium.FileProcessor(pbf, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(
            osmium.filter.EntityFilter(osmium.osm.WAY)).with_filter(osmium.filter.KeyFilter("highway")):
        tags = dict(way.tags)
        if not walkable(tags):
            continue
        nodes = [(n.ref, n.location.lon, n.location.lat) for n in way.nodes if n.location.valid()]
        if len(nodes) < 2 or len(nodes) != len(way.nodes):
            continue
        west, east = min(n[1] for n in nodes), max(n[1] for n in nodes)
        south, north = min(n[2] for n in nodes), max(n[2] for n in nodes)
        h = tags["highway"]
        name = tags.get("name:en") or tags.get("name") or (
            "Steps" if h == "steps" else
            "Path" if h in {"path", "footway", "cycleway", "track", "pedestrian"} else "Road")
        for i, box in enumerate(boxes):
            if west <= box[2] and east >= box[0] and south <= box[3] and north >= box[1]:
                ways[i].append((nodes, name))
    print(f"Ways read after {time.time() - began:.0f} s", flush=True)
    for i, city in enumerate(cities):
        whole, regions = prepared[i]
        segments = split(ways[i], regions, whole.centroid.y)
        if len(segments) < 2000:
            print(f"{city['id']}: WARNING: fewer than 2,000 segments; check plausibility", flush=True)
        stage = Path(stage)
        save(city, segments, outline(whole), Path(pbf).name, stage / "packs", stage / "meta")
        ways[i] = None
    print(f"Done in {time.time() - began:.0f} s")


def split(ways, regions, latitude):
    """Cut ways at junctions, district edges, and every 100 m."""
    from shapely import make_valid, prepare, set_precision
    from shapely.errors import GEOSException
    from shapely.geometry import LineString
    from shapely.strtree import STRtree
    sx, sy = 111320 * math.cos(math.radians(latitude)), 111320
    uses = collections.Counter()
    for nodes, _ in ways:
        uses.update({n[0] for n in nodes})
    regions = [(name, shape if shape.is_valid else make_valid(shape)) for name, shape in regions]
    tree = STRtree([p for _, p in regions])
    for _, polygon in regions:
        prepare(polygon)
    result = []
    synthetic = -1
    for nodes, name in ways:
        cuts = [0] + [i for i in range(1, len(nodes) - 1) if uses[nodes[i][0]] > 1] + [len(nodes) - 1]
        for start, end in zip(cuts, cuts[1:]):
            section = [(x, y) for _, x, y in nodes[start:end + 1]]
            line = LineString(section)
            ends = {(round(nodes[i][1], 6), round(nodes[i][2], 6)): nodes[i][0] for i in (start, end)}
            parts = []
            for index in tree.query(line):
                district, polygon = regions[index]
                try:
                    if polygon.contains(line):
                        parts = [(district, section)]
                        break
                    clipped = line.intersection(polygon)
                except GEOSException:
                    polygon = set_precision(make_valid(polygon), 1e-8)
                    regions[index] = (district, polygon)
                    prepare(polygon)
                    if polygon.contains(line):
                        parts = [(district, section)]
                        break
                    clipped = line.intersection(polygon)
                parts += [(district, list(g.coords)) for g in getattr(clipped, "geoms", [clipped])
                          if g.geom_type == "LineString" and not g.is_empty]
            for district, points in parts:
                for piece, meters in pieces(points, sx, sy):
                    if meters < 0.05:
                        continue
                    a, b = ends.get(piece[0]), ends.get(piece[-1])
                    # Pieces of a section share their cut point, and only with each other.
                    if a is None:
                        a = ends[piece[0]] = synthetic
                        synthetic -= 1
                    if b is None:
                        b = ends[piece[-1]] = synthetic
                        synthetic -= 1
                    if a != b:
                        result.append({"a": a, "b": b, "name": name, "district": district,
                                       "meters": meters, "points": piece})
    return result


def pieces(points, sx, sy):
    lengths = [0.0]
    for (ax, ay), (bx, by) in zip(points, points[1:]):
        lengths.append(lengths[-1] + math.hypot((bx - ax) * sx, (by - ay) * sy))
    total = lengths[-1]
    count = max(1, math.ceil(total / PIECE))

    def at(d):
        i = min(max(1, bisect.bisect_left(lengths, d)), len(points) - 1)
        span = lengths[i] - lengths[i - 1]
        t = (d - lengths[i - 1]) / span if span else 0
        (ax, ay), (bx, by) = points[i - 1], points[i]
        return (ax + (bx - ax) * t, ay + (by - ay) * t)

    for k in range(count):
        low, high = total * k / count, total * (k + 1) / count
        inner = points[bisect.bisect_right(lengths, low):bisect.bisect_left(lengths, high)]
        first = points[0] if k == 0 else at(low)
        last = points[-1] if k == count - 1 else at(high)
        rounded = [(round(x, 6), round(y, 6)) for x, y in [first, *inner, last]]
        rounded = [p for i, p in enumerate(rounded) if i == 0 or p != rounded[i - 1]]
        if len(rounded) > 1:
            yield rounded, total / count


PLACE_TAGS = {
    "amenity": {"restaurant", "cafe", "bar", "pub", "ice_cream", "theatre", "cinema", "nightclub",
                "marketplace", "arts_centre", "music_venue", "place_of_worship", "library", "fast_food"},
    "tourism": None, "shop": None,
    "leisure": {"park", "garden", "marina", "stadium", "nature_reserve"},
    "natural": {"beach"}, "historic": None,
}


def place_kind(tags):
    for key, allowed in PLACE_TAGS.items():
        value = tags.get(key)
        if value and (allowed is None or value in allowed) and not (key == "tourism" and value == "information"):
            return key + "=" + value
    return None


def write_places(ident, places, area, dest=ROOT / ".build/places"):
    from shapely.geometry import Point
    from shapely import prepare
    prepare(area)
    selected = [[round(x, 5), round(y, 5), kind] for x, y, kind in places if area.covers(Point(x, y))]
    dest = Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    tmp = dest / f".{ident}.json.tmp"
    tmp.write_text(json.dumps(selected, ensure_ascii=False, separators=(",", ":")) + "\n")
    tmp.replace(dest / f"{ident}.json")
    return selected


def add_weights(segments, places):
    if not segments:
        return
    latitude = segments[0]["points"][0][1]
    sx, sy = 111320 * math.cos(math.radians(latitude)), 111320
    grid = collections.defaultdict(list)
    for x, y, _ in places:
        x, y = x * sx, y * sy
        grid[(math.floor(x / 250), math.floor(y / 250))].append((x, y))
    empty = total = maximum = 0
    for s in segments:
        first, last = s["points"][0], s["points"][-1]
        x, y = (first[0] + last[0]) * sx / 2, (first[1] + last[1]) * sy / 2
        cx, cy = math.floor(x / 250), math.floor(y / 250)
        count = sum((x - px) ** 2 + (y - py) ** 2 <= 250 ** 2
                    for dx in (-1, 0, 1) for dy in (-1, 0, 1)
                    for px, py in grid.get((cx + dx, cy + dy), ()))
        s["places"] = count
        if not s["district"].startswith("+"):
            total += s["meters"]
            empty += s["meters"] if not count else 0
            maximum = max(maximum, count)
    percent = 100 * empty / total if total else 0
    print(f"    places: {len(places):,}, city length with none {percent:.1f}%, max {maximum}", flush=True)
    return percent


def logged(ident, path=ROOT / ".build/packs/LOG.md"):
    path = Path(path)
    return path.exists() and any(line.startswith(f"| {ident} |") for line in path.read_text().splitlines())


def log_result(ident, title, own, outside, size, radius, empty, path=ROOT / ".build/packs/LOG.md"):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    if logged(ident, path):
        return
    with path.open("a") as out:
        out.write(f"| {ident} | {title} | {own} | {outside} | {size / 1e6:.2f} | {radius} km | {empty:.1f}% |\n")


def log_skip(ident, reason, path=ROOT / ".build/packs/LOG.md"):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    line = f"- {ident}: {reason}"
    if not path.exists() or line not in path.read_text().splitlines():
        with path.open("a") as out:
            out.write(line + "\n")


def weigh(ids, stage=ROOT / ".build/stage", places_dir=ROOT / ".build/places", log=ROOT / ".build/packs/LOG.md"):
    dest = ROOT / ".build/packs"
    dest.mkdir(parents=True, exist_ok=True)
    for ident in ids:
        if not re.fullmatch(r"[A-Za-z0-9]+", ident):
            raise SystemExit(f"Bad id {ident!r}")
        if logged(ident, log):
            print(f"{ident}: already logged; skipped", flush=True)
            continue
        path = dest / f"{ident}.streets"
        source = path if path.exists() else PACKS / f"{ident}.streets"
        segments = decode(source.read_bytes())
        original = [{k: v for k, v in s.items() if k != "places"} for s in segments]
        places = json.loads((Path(places_dir) / f"{ident}.json").read_text())
        print(ident, flush=True)
        percent = add_weights(segments, places)
        data = encode(segments)
        decoded = decode(data)
        if [{k: v for k, v in s.items() if k != "places"} for s in decoded] != original:
            raise RuntimeError(f"{ident}: weigh changed the street network")
        tmp = dest / f".{ident}.streets.tmp"
        tmp.write_bytes(data)
        tmp.replace(path)
        meta_path = Path(stage) / "meta" / f"{ident}.json"
        if not meta_path.exists():
            meta_path = META / f"{ident}.json"
        title = json.loads(meta_path.read_text())["title"]
        radius = {"LosAngeles": 2, "LongBeach": 3, "SantaBarbara": 5, "PalmSprings": 5}.get(ident, "?")
        own = sum(not s["district"].startswith("+") for s in segments)
        log_result(ident, title, own, len(segments) - own, len(data), radius, percent, log)


def collect_data(pbf, boxes, want_ways=True, classify=False):
    import osmium
    from shapely import from_wkb
    from streets import walkable
    factory = osmium.geom.WKBFactory()
    ways = [[] for _ in boxes]
    places = [[] for _ in boxes]

    def add_place(x, y, kind):
        for i, (west, south, east, north) in enumerate(boxes):
            if west <= x <= east and south <= y <= north:
                places[i].append((x, y, kind))

    keys = (["highway"] if want_ways else []) + list(PLACE_TAGS)
    for obj in osmium.FileProcessor(pbf).with_areas(osmium.filter.KeyFilter(*PLACE_TAGS)).with_filter(
            osmium.filter.KeyFilter(*keys)):
        tags = dict(obj.tags)
        kind = place_kind(tags)
        if obj.is_node():
            if kind and obj.location.valid():
                add_place(obj.location.lon, obj.location.lat, kind)
        elif obj.is_way():
            walking = want_ways and walkable(tags)
            if not walking and not kind:
                continue
            nodes = [(n.ref, n.location.lon, n.location.lat) for n in obj.nodes if n.location.valid()]
            if len(nodes) < 2 or len(nodes) != len(obj.nodes):
                continue
            west, east = min(n[1] for n in nodes), max(n[1] for n in nodes)
            south, north = min(n[2] for n in nodes), max(n[2] for n in nodes)
            if kind:
                add_place((west + east) / 2, (south + north) / 2, kind)
            if walking:
                h = tags["highway"]
                name = tags.get("name:en") or tags.get("name") or (
                    "Steps" if h == "steps" else "Path" if h in {"path", "footway", "cycleway", "track", "pedestrian"} else "Road")
                for i, box in enumerate(boxes):
                    if west <= box[2] and east >= box[0] and south <= box[3] and north >= box[1]:
                        ways[i].append((nodes, name, h, bool(tags.get("name:en") or tags.get("name")))
                                       if classify else (nodes, name))
        elif obj.is_area() and kind and not obj.from_way():
            try:
                center = from_wkb(bytes.fromhex(factory.create_multipolygon(obj))).centroid
                if not center.is_empty:
                    add_place(center.x, center.y, kind)
            except (RuntimeError, ValueError):
                pass
    return ways, places


def places_only(pbf, ids, places_dir=ROOT / ".build/places"):
    from shapely import unary_union
    from shapely.affinity import scale
    radii = {"LosAngeles": 2, "LongBeach": 3, "SantaBarbara": 5, "PalmSprings": 5}
    cities = []
    for ident in ids:
        if ident not in radii:
            raise SystemExit(f"{ident}: recorded surround radius is not known")
        city = json.loads((META / f"{ident}.json").read_text())
        city["districts"] = "8"
        cities.append(city)
    found, candidates = boundaries(pbf, cities)
    areas = []
    for city in cities:
        whole = unary_union([found[r][1] for r in city["relations"]]).buffer(0)
        sx, sy = 111320 * math.cos(math.radians(whole.centroid.y)), 111320
        area = scale(scale(whole, xfact=sx, yfact=sy, origin=(0, 0)).buffer(radii[city["id"]] * 1000),
                     xfact=1/sx, yfact=1/sy, origin=(0, 0))
        if city["id"] == "LosAngeles":
            required = {"Santa Monica", "Beverly Hills", "West Hollywood", "Culver City"}
            area = unary_union([area] + [p for n, p in candidates["8"] if n in required])
        area = scale(scale(area, xfact=sx, yfact=sy, origin=(0, 0)).buffer(300),
                     xfact=1/sx, yfact=1/sy, origin=(0, 0))
        areas.append(area)
    _, all_places = collect_data(pbf, [a.bounds for a in areas], want_ways=False)
    for city, area, found_places in zip(cities, areas, all_places):
        selected = write_places(city["id"], found_places, area, places_dir)
        print(f"{city['id']}: {len(selected):,} places", flush=True)


def bayarea(pbf):
    import gc
    import osmium
    from shapely import from_wkb, make_valid, set_precision, unary_union
    from shapely.affinity import scale
    from shapely.errors import GEOSException
    from shapely.geometry import Point

    ident = "BayArea"
    if logged(ident):
        print("BayArea: already logged; skipped")
        return
    county_ids = [111968, 396461, 396462, 396463, 396468, 396498, 396499, 396501, 396513]
    city = dict(id=ident, title="Bay Area", region="California", zone="America/Los_Angeles",
                center=[37.80, -122.27], relations=county_ids, districts="8")
    found, candidates = boundaries(pbf, [city])
    whole = unary_union([found[r][1] for r in county_ids]).buffer(0)
    if not whole.covers(Point(city["center"][1], city["center"][0])):
        raise RuntimeError("BayArea: center is outside the county union")
    factory = osmium.geom.WKBFactory()
    census = []
    for area in osmium.FileProcessor(pbf).with_areas(osmium.filter.TagFilter(("boundary", "census"))).with_filter(
            osmium.filter.EntityFilter(osmium.osm.AREA)).with_filter(osmium.filter.TagFilter(("boundary", "census"))):
        name = area.tags.get("name:en") or area.tags.get("name")
        if not name or "census tract" in name.casefold():
            continue
        try:
            shape = from_wkb(bytes.fromhex(factory.create_multipolygon(area))).buffer(0)
            if shape.intersects(whole):
                census.append((name, shape))
        except (RuntimeError, ValueError):
            pass
    towns = [(n, p) for n, p in candidates["8"] if n != "San Francisco" and p.intersects(whole)]
    counties = [(found[i][0], found[i][1]) for i in county_ids[1:]]
    choices = ([("San Francisco", found[111968][1])] + sorted(towns, key=lambda item: item[1].area)
               + sorted(census, key=lambda item: item[1].area) + counties)
    rest, regions = whole, []
    for name, shape in choices:
        try:
            if not shape.intersects(rest):
                continue
            part = shape.intersection(rest).buffer(0)
        except GEOSException:
            rest = set_precision(make_valid(rest), 1e-8)
            shape = set_precision(make_valid(shape), 1e-8)
            part = shape.intersection(rest).buffer(0)
        if not part.is_empty and part.area > 1e-12:
            regions.append((name, part))
            rest = rest.difference(part).buffer(0)
    if not rest.is_empty and rest.area > 1e-10:
        raise RuntimeError("BayArea: county districts do not cover the union")
    sx, sy = 111320 * math.cos(math.radians(whole.centroid.y)), 111320
    area = scale(scale(whole, xfact=sx, yfact=sy, origin=(0, 0)).buffer(300),
                 xfact=1/sx, yfact=1/sy, origin=(0, 0))
    ways, found_places = collect_data(pbf, [area.bounds], classify=True)
    classified = ways[0]
    print(f"BayArea: {len(classified):,} candidate ways and {len(found_places[0]):,} places", flush=True)

    def version(predicate):
        selected = [(nodes, name) for nodes, name, highway, named in classified if predicate(highway, named)]
        segments = split(selected, regions, whole.centroid.y)
        seen = set()
        unique = []
        for s in segments:
            points = tuple(s["points"])
            key = (s["name"], min(points, points[::-1]), min(s["a"], s["b"]), max(s["a"], s["b"]))
            if key not in seen:
                seen.add(key)
                unique.append(s)
        duplicates = len(segments) - len(unique)
        if duplicates:
            print(f"BayArea: removed {duplicates:,} exactly duplicated segments", flush=True)
        segments = unique
        count = len(segments)
        packed = encode(segments)
        del segments, selected, seen
        gc.collect()
        return count, packed

    protected_count, protected_data = version(lambda h, named: named or h not in {"service", "track"})
    print(f"BayArea without unnamed service and tracks: {protected_count:,} segments, "
          f"{len(protected_data)/1e6:.2f} MB", flush=True)
    if protected_count > 950000:
        log_skip(ident, f"{protected_count:,} segments after permitted reductions, above 950,000")
        raise RuntimeError("BayArea exceeds 950,000 even after permitted reductions and exact deduplication")
    all_count, all_data = version(lambda h, named: True)
    print(f"BayArea (a) all walkable: {all_count:,} segments, {len(all_data)/1e6:.2f} MB", flush=True)
    lean_count, lean_data = version(lambda h, named: h not in {"service", "track"})
    print(f"BayArea (b) no service or track: {lean_count:,} segments, {len(lean_data)/1e6:.2f} MB", flush=True)
    del lean_data
    if all_count <= 950000:
        data = all_data
    else:
        del all_data
        count, data = version(lambda h, named: h != "service" or named)
        print(f"BayArea without unnamed service: {count:,} segments, {len(data)/1e6:.2f} MB", flush=True)
        if count > 950000:
            del data
            count, data = protected_count, protected_data
            print(f"BayArea also without unnamed tracks: {count:,} segments, {len(data)/1e6:.2f} MB", flush=True)
        if count > 950000:
            raise RuntimeError("BayArea exceeds 950,000 even after permitted reductions")
    del classified, ways
    gc.collect()
    segments = decode(data)
    if any(s["meters"] <= 0 or len(s["points"]) < 2 or s["district"].startswith("+") for s in segments):
        raise RuntimeError("BayArea: invalid segments or outside districts")
    parent = {}

    def root(n):
        parent.setdefault(n, n)
        while parent[n] != n:
            parent[n] = parent[parent[n]]
            n = parent[n]
        return n

    for s in segments:
        parent[root(s["a"])] = root(s["b"])
    components = collections.Counter(root(s["a"]) for s in segments)
    largest = components.most_common(1)[0][1] if components else 0
    print(f"BayArea: largest connected network {largest}/{len(segments)} segments", flush=True)
    del parent, components
    place_list = write_places(ident, found_places[0], area)
    percent = add_weights(segments, place_list)
    weighted = encode(segments)
    if decode(weighted) != segments:
        raise RuntimeError("BayArea: weighted round-trip failed")
    stage = ROOT / ".build/stage"
    save(city, segments, outline(whole), Path(pbf).name, stage / "packs", stage / "meta", cap_warning=False)
    dest = ROOT / ".build/packs"
    dest.mkdir(parents=True, exist_ok=True)
    meta_tmp = dest / f".{ident}.json.tmp"
    meta_tmp.write_bytes((stage / "meta" / f"{ident}.json").read_bytes())
    meta_tmp.replace(dest / f"{ident}.json")
    tmp = dest / f".{ident}.streets.tmp"
    tmp.write_bytes(weighted)
    tmp.replace(dest / f"{ident}.streets")
    log_result(ident, city["title"], len(segments), 0, len(weighted), 0, percent)
    print(f"BayArea: {len(segments):,} segments, {len(weighted)/1e6:.2f} MB, no ring", flush=True)


def surround(pbf, ids, stage=ROOT / ".build/stage", places_dir=ROOT / ".build/places", log=ROOT / ".build/packs/LOG.md"):
    import osmium
    from shapely import from_wkb, make_valid, set_precision, unary_union
    from shapely.affinity import scale
    from shapely.errors import GEOSException
    from shapely.geometry import Point
    from streets import TOWNS

    cities = []
    stage = Path(stage)
    for ident in ids:
        if not re.fullmatch(r"[A-Za-z0-9]+", ident):
            raise SystemExit(f"Bad id {ident!r}")
        if logged(ident, log):
            print(f"{ident}: already logged; skipped", flush=True)
            continue
        stage_meta = stage / "meta" / f"{ident}.json"
        stage_pack = stage / "packs" / f"{ident}.streets"
        if stage_meta.exists() != stage_pack.exists():
            raise SystemExit(f"{ident}: incomplete staged city")
        staged = stage_meta.exists()
        city = json.loads((stage_meta if staged else META / f"{ident}.json").read_text())
        if city.get("region") == "New York" and "outside_levels" not in city:
            city["outside_levels"] = [7, 8]
        city["_pack"] = stage_pack if staged else PACKS / f"{ident}.streets"
        city["_staged"] = staged
        if any(s["district"].startswith("+") for s in decode(city["_pack"].read_bytes())):
            print(f"{ident}: already surrounded; refused", flush=True)
            continue
        if ident == "SanFrancisco":
            city["relations"] = [111968]
        if ident == "Boston":
            matches = collections.defaultdict(list)
            for r in osmium.FileProcessor(pbf, osmium.osm.RELATION):
                if r.tags.get("boundary") == "administrative" and r.tags.get("name") in TOWNS \
                        and r.id != 361301:  # Brookline, New Hampshire
                    matches[r.tags["name"]].append(r.id)
            if any(len(matches[n]) != 1 for n in TOWNS):
                raise SystemExit(f"Boston: ambiguous or missing town relations: {dict(matches)}")
            city["relations"] = [matches[n][0] for n in sorted(TOWNS)]
        city["districts"] = "8"
        cities.append(city)
    if not cities:
        return
    found, candidates = boundaries(pbf, cities)
    wholes = [regions_for(c, found, {})[0] for c in cities]
    options = [(level, name, shape) for level, items in candidates.items()
               for name, shape in items if level.isdigit()]
    factory = osmium.geom.WKBFactory()
    census, fallback = [], []
    for area in osmium.FileProcessor(pbf).with_areas(
            osmium.filter.TagFilter(*([("place", p) for p in ("city", "town", "village")]
                                     + [("boundary", "census")]))).with_filter(
            osmium.filter.EntityFilter(osmium.osm.AREA)):
        name = area.tags.get("name:en") or area.tags.get("name")
        is_census = (area.tags.get("boundary") == "census"
                     and (area.tags.get("gnis:feature_id") or area.tags.get("wikidata"))
                     and name and "census tract" not in name.casefold())
        if name and (is_census or area.tags.get("place") in {"city", "town", "village"}):
            try:
                (census if is_census else fallback).append(
                    (name, from_wkb(bytes.fromhex(factory.create_multipolygon(area))).buffer(0)))
            except (RuntimeError, ValueError):
                pass
    scales = [(111320 * math.cos(math.radians(w.centroid.y)), 111320) for w in wholes]
    boxes = []
    for w, (sx, sy) in zip(wholes, scales):
        a, b, c, d = w.bounds
        boxes.append((a - 5300 / sx, b - 5300 / sy, c + 5300 / sx, d + 5300 / sy))
    ways, places = collect_data(pbf, boxes)
    print("Ways, places and boundaries read", flush=True)

    for city, whole, (sx, sy), cityways, cityplaces in zip(cities, wholes, scales, ways, places):
        ident = city["id"]
        old = decode(city["_pack"].read_bytes())
        broad = {"SantaCruz", "Monterey", "LakeTahoe", "Maui", "Kauai", "BigIsland", "CapeCod", "Gatlinburg"}
        limit = min(max(250000 if ident in broad else 120000, len(old)), 450000 - len(old))
        if limit < 0:
            print(f"{ident}: existing pack exceeds 450,000; skipped", flush=True)
            log_skip(ident, "existing pack exceeds 450,000 segments", log)
            continue
        projected = scale(whole, xfact=sx, yfact=sy, origin=(0, 0))
        required = {"Santa Monica", "Beverly Hills", "West Hollywood", "Culver City"} if ident == "LosAngeles" else set()
        search_area = scale(projected.buffer(5000), xfact=1/sx, yfact=1/sy, origin=(0, 0))
        outside_levels = {str(level) for level in city.get("outside_levels", [8])}
        selected = [(re.sub(r"^(?:City|Town|Village|Town/Village) of ", "", name)
                     if city.get("region") == "New York" else name, shape)
                    for level, name, shape in options
                    if level in outside_levels and shape.intersects(search_area)]
        missing = required - {n for n, _ in selected}
        if missing:
            print(f"{ident}: missing required municipal boundaries {sorted(missing)}; skipped", flush=True)
            log_skip(ident, f"missing municipal boundaries {sorted(missing)}", log)
            continue
        for radius in (range(5, 4, -1) if ident == "StLouis" else range(5, 0, -1)):
            area = scale(projected.buffer(radius * 1000), xfact=1/sx, yfact=1/sy, origin=(0, 0))
            if required:
                area = unary_union([area] + [p for n, p in selected if n in required])
            rest = area.difference(whole).buffer(0)
            regions = []
            for name, shape in (sorted(selected, key=lambda item: item[1].area)
                                + sorted(census, key=lambda item: item[1].area)
                                + sorted(fallback, key=lambda item: item[1].area)):
                try:
                    if not shape.intersects(rest):
                        continue
                    part = shape.intersection(rest).buffer(0)
                except GEOSException:
                    rest = set_precision(make_valid(rest), 1e-8)
                    shape = set_precision(make_valid(shape), 1e-8)
                    if not shape.intersects(rest):
                        continue
                    part = shape.intersection(rest).buffer(0)
                if not part.is_empty and part.area > 1e-12:
                    regions.append(("+" + name, part))
                    try:
                        rest = rest.difference(part).buffer(0)
                    except GEOSException:
                        rest = set_precision(make_valid(rest), 1e-8).difference(
                            set_precision(make_valid(part), 1e-8)).buffer(0)
            if not rest.is_empty:
                regions.append(("+", rest))
            added = split(cityways, regions, whole.centroid.y)
            print(f"{ident}: {radius} km, {len(added):,} candidates (limit {limit:,})", flush=True)
            if len(added) <= limit:
                break
        else:
            minimum = 5 if ident == "StLouis" else 1
            print(f"{ident}: cannot meet segment limit at {minimum} km; skipped", flush=True)
            log_skip(ident, f"cannot meet segment limit at {minimum} km", log)
            continue

        # Old node numbers are the decoded IDs, not the source OSM IDs.
        old_points = {}
        near = collections.defaultdict(list)
        boundary = projected.boundary
        for segment in old:
            for key, point in (("a", segment["points"][0]), ("b", segment["points"][-1])):
                old_points.setdefault(tuple(point), segment[key])
                x, y = point[0] * sx, point[1] * sy
                near[(math.floor(x / 3), math.floor(y / 3))].append((x, y, segment[key]))
        next_node = max((max(s["a"], s["b"]) for s in old), default=-1) + 1
        mapped = {}
        old_lines = {(s["name"], tuple(s["points"])) for s in old}
        seen = set()
        clean = []
        for s in added:
            points = tuple(s["points"])
            key = (s["name"], min(points, points[::-1]))
            if key in seen or (s["name"], points) in old_lines or (s["name"], points[::-1]) in old_lines:
                continue
            seen.add(key)
            for end, point in (("a", points[0]), ("b", points[-1])):
                source = s[end]
                if source not in mapped:
                    node = old_points.get(point)
                    if node is None:
                        x, y = point[0] * sx, point[1] * sy
                        cell = (math.floor(x / 3), math.floor(y / 3))
                        choices = [(math.hypot(x - px, y - py), n)
                                   for dx in (-1, 0, 1) for dy in (-1, 0, 1)
                                   for px, py, n in near.get((cell[0] + dx, cell[1] + dy), ())]
                        if choices and min(choices)[0] <= 3 and boundary.distance(Point(x, y)) <= 4:
                            node = min(choices)[1]
                    if node is None:
                        node = next_node
                        next_node += 1
                    mapped[source] = node
                s[end] = mapped[source]
            if s["a"] != s["b"]:
                clean.append(s)
        place_area = scale(scale(area, xfact=sx, yfact=sy, origin=(0, 0)).buffer(300),
                           xfact=1/sx, yfact=1/sy, origin=(0, 0))
        place_list = write_places(ident, cityplaces, place_area, places_dir)
        original = [dict(s) for s in old]
        empty_percent = add_weights(old + clean, place_list)
        data = encode(old + clean)
        decoded = decode(data)
        if ([{k: v for k, v in s.items() if k != "places"} for s in decoded[:len(old)]] != original
                or len(decoded) != len(old) + len(clean)):
            raise RuntimeError(f"{ident}: pack round-trip failed")
        if any(s["meters"] <= 0 or len(s["points"]) < 2 for s in decoded):
            raise RuntimeError(f"{ident}: invalid segment")
        parent = {}

        def root(n):
            parent.setdefault(n, n)
            while parent[n] != n:
                parent[n] = parent[parent[n]]
                n = parent[n]
            return n

        for s in decoded:
            a, b = root(s["a"]), root(s["b"])
            parent[a] = b
        city_roots = {root(s["a"]) for s in decoded[:len(old)]}
        connected = sum(root(s["a"]) in city_roots for s in decoded[len(old):])
        counts = collections.Counter(s["district"] for s in decoded[len(old):])
        checks = {
            "LosAngeles": (34.0155, -118.4965, "+Santa Monica"),
            "Oakland": (37.8702, -122.2680, "+Berkeley"),
            "SanFrancisco": (37.8325, -122.4950, None),
        }
        if ident in checks:
            lat, lon, district = checks[ident]
            nearby = [s for s in decoded[len(old):] if (district is None or s["district"] == district)
                      and any(math.hypot((x - lon) * sx, (y - lat) * sy) < 300 for x, y in s["points"])]
            if not nearby:
                raise RuntimeError(f"{ident}: expected outside streets not found near {lat}, {lon}")
            print(f"{ident}: target check passed ({len(nearby)} nearby segments)", flush=True)
        if ident == "StLouis":
            spots = [
                ("Forest Park", 38.6365, -90.2850, None),
                ("Gateway Arch", 38.6247, -90.1848, None),
                ("Delmar Loop", 38.6556, -90.3045, "+University City"),
                ("Clayton", 38.6504, -90.3362, "+Clayton"),
                ("East St. Louis riverfront", 38.6255, -90.1645, None),
            ]
            for label, lat, lon, district in spots:
                if not any((district is None or s["district"] == district)
                           and any(math.hypot((x - lon) * sx, (y - lat) * sy) < 500 for x, y in s["points"])
                           for s in decoded):
                    raise RuntimeError(f"{ident}: no expected streets near {label}")
            print("StLouis: Forest Park, Arch, Delmar Loop, Clayton and Illinois riverfront checks passed", flush=True)
        dest = ROOT / ".build/packs"
        dest.mkdir(parents=True, exist_ok=True)
        if city["_staged"]:
            metadata = json.loads((stage / "meta" / f"{ident}.json").read_text())
            metadata.update(segments=len(decoded), kilometers=round(sum(s["meters"] for s in decoded) / 1000),
                            districts=len({s["district"] for s in decoded}))
            meta_tmp = dest / f".{ident}.json.tmp"
            meta_tmp.write_text(json.dumps(metadata, ensure_ascii=False) + "\n")
            meta_tmp.replace(dest / f"{ident}.json")
        tmp = dest / f".{ident}.streets.tmp"
        tmp.write_bytes(data)
        tmp.replace(dest / f"{ident}.streets")
        log_result(ident, city["title"], len(old), len(clean), len(data), radius, empty_percent, log)
        print(f"{ident}: {len(old):,} -> {len(decoded):,}, {len(data)/1e6:.2f} MB, {radius} km, "
              f"connected {connected}/{len(clean)}; {counts.most_common(8)}", flush=True)


# MARK: Conversion and index

def convert(name, path):
    from shapely.geometry import MultiPoint
    known = {
        "SanFrancisco": ("San Francisco", "California", "America/Los_Angeles", [37.763, -122.445]),
        "LosAngeles": ("Los Angeles", "California", "America/Los_Angeles", [34.052, -118.25]),
        "Boston": ("Boston", "Massachusetts", "America/New_York", [42.351, -71.085]),
    }
    title, region, zone, center = known[name]
    segments = json.loads(Path(path).read_text())
    points = MultiPoint(sorted({(round(x, 3), round(y, 3)) for s in segments for x, y in s["points"][:1]}))
    save({"id": name, "title": title, "region": region, "zone": zone, "center": center}, segments,
         outline(points.buffer(0.003).buffer(-0.002)), Path(path).name)


def index():
    cities = []
    path = ROOT / "Tools/cores.json"
    cores = json.loads(path.read_text()) if path.exists() else {}
    for path in sorted(META.glob("*.json")):
        meta = json.loads(path.read_text())
        if not (PACKS / f"{meta['id']}.streets").exists():
            raise SystemExit(f"Missing pack for {meta['id']}")
        city = {k: meta[k] for k in ("id", "title", "region", "zone", "center", "bounds", "outline")}
        # From Tools/cores.sh. A city without one still works.
        if meta["id"] in cores:
            city["core"] = cores[meta["id"]]["box"]
        cities.append(city)
    cities.sort(key=lambda c: c["title"])
    (ROOT / "App/Cities.json").write_text(json.dumps(cities, ensure_ascii=False, separators=(",", ":")) + "\n")
    size = sum(p.stat().st_size for p in PACKS.glob("*.streets"))
    print(f"{len(cities)} cities, {size / 1e6:.0f} MB")


def check():
    """Flag packs whose numbers look wrong for a city."""
    bad = 0
    for path in sorted(META.glob("*.json")):
        m = json.loads(path.read_text())
        west, south, east, north = m["bounds"]
        lat, lon = m["center"]
        notes = []
        if not (west <= lon <= east and south <= lat <= north):
            notes.append("center is outside the city")
        if m["segments"] < 500:
            notes.append("very few streets")
        if m["segments"] > (950_000 if m["id"] == "BayArea" else 450_000):
            notes.append("too large")
        if not (PACKS / f"{m['id']}.streets").exists():
            notes.append("pack missing")
        bad += bool(notes)
        print(f"{m['id']:22} {m['title']:24} {m['region']:20} {m['segments']:>8,} {m['kilometers']:>7,} km "
              f"{m['districts']:>4} districts  {'; '.join(notes)}")
    print(f"{bad} with problems")


if __name__ == "__main__":
    command, args = (sys.argv[1] if len(sys.argv) > 1 else ""), sys.argv[2:]
    if command in {"surround", "places", "weigh"}:
        import argparse
        parser = argparse.ArgumentParser(prog=f"cities.py {command}")
        parser.add_argument("--stage", type=Path, default=ROOT / ".build/stage")
        parser.add_argument("--places-dir", type=Path, default=ROOT / ".build/places")
        parser.add_argument("--log", type=Path, default=ROOT / ".build/packs/LOG.md")
        parser.add_argument("items", nargs="+" )
        opts = parser.parse_args(args)
        if command == "weigh":
            weigh(opts.items, opts.stage, opts.places_dir, opts.log)
        elif len(opts.items) < 2:
            parser.error("an extract and at least one city ID are required")
        elif command == "surround":
            surround(opts.items[0], opts.items[1:], opts.stage, opts.places_dir, opts.log)
        else:
            places_only(opts.items[0], opts.items[1:], opts.places_dir)
    elif command == "find" and len(args) >= 2:
        find(args[0], args[1:])
    elif command == "build" and (len(args) == 2 or len(args) == 4 and args[2] == "--stage"):
        build(*args[:2], stage=args[3] if len(args) == 4 else ROOT / ".build/stage")
    elif command == "bayarea" and len(args) == 1:
        bayarea(args[0])
    elif command == "convert" and len(args) == 2:
        convert(*args)
    elif command == "index":
        index()
    elif command == "check":
        check()
    else:
        raise SystemExit(__doc__)
