#!/usr/bin/env python3
"""Generate local street packs. Run from the repository root:

  .build/streets-env/bin/python Tools/streets.py

Requires pyosmium, shapely, the two BBBike extracts in .build, and the
DataSF Analysis Neighborhoods GeoJSON at .build/sf-neighborhoods.geojson:
  https://data.sfgov.org/resource/j2bu-swwd.geojson?$limit=5000

No network access is used. OSM data © OpenStreetMap contributors, ODbL;
SF neighborhoods from DataSF. Keep the source extracts for reproducibility.

For another city:
  .build/streets-env/bin/python Tools/streets.py --pbf city.osm.pbf \
    --city "Los Angeles" --output App/LosAngeles.json
Use --relation to disambiguate an OSM administrative relation, or --bounds
WEST SOUTH EAST NORTH instead of a relation. Optional --districts GeoJSON
and --name-field NAME use named districts clipped to the city boundary.
"""
import argparse
import collections
import json
import math
import tempfile
from pathlib import Path

import osmium
from shapely import from_wkb
from shapely.geometry import LineString, box, shape
from shapely.ops import substring, transform, unary_union
from shapely.strtree import STRtree

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / ".build"
OUT = ROOT / "App"
TOWNS = {"Boston", "Cambridge", "Somerville", "Brookline"}
HIGHWAYS = {
    "residential", "living_street", "unclassified", "tertiary", "tertiary_link",
    "secondary", "secondary_link", "primary", "primary_link", "service",
    "pedestrian", "footway", "path", "steps", "track", "cycleway",
}
DENIED = {"private", "no"}


def walkable(tags):
    h = tags.get("highway")
    if h not in HIGHWAYS or tags.get("area") == "yes":
        return False
    if tags.get("access") in DENIED or tags.get("foot") in DENIED:
        return False
    if tags.get("service") in {"driveway", "parking_aisle", "private", "drive-through"}:
        return False
    if tags.get("footway") in {"sidewalk", "crossing", "traffic_island"}:
        return False
    if tags.get("crossing") is not None:
        return False
    if tags.get("bicycle") == "designated" and h == "cycleway" and tags.get("foot") not in {"yes", "designated", "permissive"}:
        return False
    return True


class Boundaries(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.found = collections.defaultdict(list)
        self.factory = osmium.geom.WKBFactory()

    def area(self, area):
        name = area.tags.get("name")
        if name not in TOWNS or area.tags.get("boundary") != "administrative" or area.from_way():
            return
        try:
            self.found[name].append(from_wkb(bytes.fromhex(self.factory.create_multipolygon(area))))
        except (RuntimeError, ValueError):
            pass


class Ways(osmium.SimpleHandler):
    def __init__(self):
        super().__init__()
        self.ways = []
        self.count = collections.Counter()

    def way(self, way):
        tags = dict(way.tags)
        if not walkable(tags):
            return
        nodes = []
        for n in way.nodes:
            if not n.location.valid():
                return
            nodes.append((n.ref, n.lon, n.lat))
        if len(nodes) < 2:
            return
        h = tags["highway"]
        name = tags.get("name") or ("Steps" if h == "steps" else "Path" if h in {"path", "footway", "cycleway", "track", "pedestrian"} else "Road")
        self.ways.append((nodes, name))
        self.count.update({n[0] for n in nodes})


def districts(city, pbf):
    if city == "SanFrancisco":
        data = json.loads((BUILD / "sf-neighborhoods.geojson").read_text())
        return [(f["properties"]["nhood"], shape(f["geometry"]).buffer(0)) for f in data["features"]]
    handler = Boundaries()
    handler.apply_file(str(pbf), locations=True)
    missing = TOWNS - handler.found.keys()
    if missing:
        raise RuntimeError(f"Missing complete OSM administrative areas: {sorted(missing)}")
    return [(name, unary_union(handler.found[name]).buffer(0)) for name in sorted(TOWNS)]


def generate(city, filename, regions=None, output=None):
    pbf = Path(filename) if regions is not None else BUILD / filename
    regions = regions if regions is not None else districts(city, pbf)
    polygons = [p for _, p in regions]
    tree = STRtree(polygons)
    # Local equirectangular projection: accurate enough for these city-scale packs.
    latitude = (37.77 if city == "SanFrancisco" else 42.35) if output is None else unary_union(polygons).centroid.y
    sx = 111320 * math.cos(math.radians(latitude))
    sy = 111320
    project = lambda x, y, z=None: (x * sx, y * sy)
    unproject = lambda x, y: (round(x / sx, 6), round(y / sy, 6))
    ways = Ways()
    ways.apply_file(str(pbf), locations=True)
    node_ids = {}
    next_id = -1
    # Synthetic nodes are shared only within the same original line section:
    # coincident coordinates on bridges and tunnels must not create junctions.
    def identifier(xy, section, endpoints):
        nonlocal next_id
        if xy in endpoints:
            return endpoints[xy]
        key = (section, xy)
        if key not in node_ids:
            node_ids[key] = next_id
            next_id -= 1
        return node_ids[key]

    result = []
    for way_index, (nodes, name) in enumerate(ways.ways):
        cuts = [0] + [i for i in range(1, len(nodes) - 1) if ways.count[nodes[i][0]] > 1] + [len(nodes) - 1]
        for start, end in zip(cuts, cuts[1:]):
            endpoints = {(round(nodes[i][1], 6), round(nodes[i][2], 6)): nodes[i][0]
                         for i in (start, end)}
            section = (way_index, start, end)
            line = LineString([(x, y) for _, x, y in nodes[start:end + 1]])
            if line.length == 0:
                continue
            for index in sorted(tree.query(line)):
                district, polygon = regions[index]
                clipped = line.intersection(polygon)
                parts = [clipped] if clipped.geom_type == "LineString" else list(getattr(clipped, "geoms", []))
                for part in parts:
                    if part.geom_type != "LineString" or part.length == 0:
                        continue
                    metric = transform(project, part)
                    count = max(1, math.ceil(metric.length / 100))
                    for i in range(count):
                        piece = substring(metric, metric.length * i / count, metric.length * (i + 1) / count)
                        points = [unproject(x, y) for x, y in piece.coords]
                        points = [p for j, p in enumerate(points) if j == 0 or p != points[j - 1]]
                        if len(points) < 2 or piece.length < 0.05:
                            continue
                        a, b = (identifier(points[0], section, endpoints),
                                identifier(points[-1], section, endpoints))
                        if a == b:
                            continue
                        result.append({"a": a, "b": b, "name": name, "district": district,
                                       "meters": round(piece.length, 1), "points": points})
    output = Path(output) if output else OUT / f"{city}.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, separators=(",", ":"), ensure_ascii=False) + "\n")
    parent = {}
    def find(x):
        parent.setdefault(x, x)
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x
    for edge in result:
        parent[find(edge["a"])] = find(edge["b"])
    components = collections.Counter(find(n) for n in parent)
    counts = collections.Counter(e["district"] for e in result)
    print(f"{city}: {len(result)} segments, {sum(e['meters'] for e in result)/1000:.1f} km, "
          f"{len(counts)} districts, {len(components)} components, largest {max(components.values(), default=0)}/{len(parent)} nodes")
    print("district segments:", dict(sorted(counts.items())))


class RelationFinder(osmium.SimpleHandler):
    def __init__(self, city, relation):
        super().__init__()
        self.city, self.relation_id = city, relation
        self.matches = []

    def relation(self, r):
        if r.tags.get("boundary") != "administrative":
            return
        if self.relation_id is not None:
            match = r.id == self.relation_id
        else:
            match = r.tags.get("name") == self.city
        if match:
            self.matches.append((r.id, r.tags.get("name"), r.tags.get("admin_level")))


class RelationWriter(osmium.SimpleHandler):
    def __init__(self, writer, relation):
        super().__init__()
        self.writer, self.relation_id = writer, relation

    def relation(self, r):
        if r.id == self.relation_id:
            self.writer.add_relation(r)


class OneBoundary(osmium.SimpleHandler):
    def __init__(self, relation):
        super().__init__()
        self.relation_id = relation
        self.geometry = None
        self.factory = osmium.geom.WKBFactory()

    def area(self, a):
        if not a.from_way() and a.orig_id() == self.relation_id:
            self.geometry = from_wkb(bytes.fromhex(self.factory.create_multipolygon(a))).buffer(0)


class NodesInBounds(osmium.SimpleHandler):
    def __init__(self, bounds):
        super().__init__()
        self.bounds = bounds
        self.ids = osmium.index.IdSet()

    def node(self, n):
        west, south, east, north = self.bounds
        if west <= n.location.lon <= east and south <= n.location.lat <= north:
            self.ids.set(n.id)


class WaysInBounds(osmium.SimpleHandler):
    def __init__(self, ids, writer):
        super().__init__()
        self.ids, self.writer = ids, writer
        self.count = 0

    def way(self, w):
        if walkable(dict(w.tags)) and any(n.ref in self.ids for n in w.nodes):
            self.writer.add_way(w)
            self.count += 1


def city_boundary(args, temp):
    if args.bounds:
        west, south, east, north = args.bounds
        if not (-180 <= west < east <= 180 and -90 <= south < north <= 90):
            raise ValueError("Invalid --bounds; expected west south east north")
        return box(west, south, east, north)
    finder = RelationFinder(args.city, args.relation)
    finder.apply_file(str(args.pbf))
    matches = finder.matches
    if args.relation is None:
        level8 = [match for match in matches if match[2] == "8"]
        if level8:
            matches = level8
    if len(matches) != 1:
        raise ValueError(f"Expected one administrative relation for {args.city!r}; found {finder.matches}. Use --relation or --bounds.")
    relation, name, level = matches[0]
    print(f"Boundary: OSM relation {relation}, name={name!r}, admin_level={level}", flush=True)
    boundary_pbf = temp / "boundary.osm.pbf"
    with osmium.BackReferenceWriter(str(boundary_pbf), str(args.pbf), relation_depth=1) as writer:
        RelationWriter(writer, relation).apply_file(str(args.pbf))
    boundary = OneBoundary(relation)
    boundary.apply_file(str(boundary_pbf), locations=True)
    if boundary.geometry is None or boundary.geometry.is_empty:
        raise ValueError("Cannot assemble boundary; extract may not contain all relation members. Use a complete extract or --bounds.")
    return boundary.geometry


def generic(args):
    with tempfile.TemporaryDirectory(prefix="streets-", dir=BUILD) as tmp:
        temp = Path(tmp)
        boundary = city_boundary(args, temp)
        print(f"City bounds (west south east north): {boundary.bounds}", flush=True)
        if args.districts:
            data = json.loads(args.districts.read_text())
            regions = []
            for feature in data["features"]:
                name = feature["properties"].get(args.name_field)
                if not name:
                    raise ValueError(f"Missing district property {args.name_field!r}")
                geom = shape(feature["geometry"]).buffer(0).intersection(boundary)
                if not geom.is_empty:
                    regions.append((str(name), geom))
            if not regions:
                raise ValueError("No district polygons intersect the city boundary")
        else:
            regions = [(args.city, boundary)]
        # Coarse bbox plus margin catches ways crossing the boundary. The final
        # geometry is clipped exactly to the chosen polygon(s).
        west, south, east, north = boundary.bounds
        nodes = NodesInBounds((west - .02, south - .02, east + .02, north + .02))
        nodes.apply_file(str(args.pbf))
        selected = temp / "ways.osm.pbf"
        with osmium.BackReferenceWriter(str(selected), str(args.pbf)) as writer:
            ways = WaysInBounds(nodes.ids, writer)
            ways.apply_file(str(args.pbf))
            print(f"Selected {ways.count} candidate ways", flush=True)
        del nodes
        generate(args.city, selected, regions, args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pbf", type=Path)
    parser.add_argument("--city")
    parser.add_argument("--output", type=Path)
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--relation", type=int)
    choice.add_argument("--bounds", type=float, nargs=4, metavar=("WEST", "SOUTH", "EAST", "NORTH"))
    parser.add_argument("--districts", type=Path)
    parser.add_argument("--name-field", default="name")
    args = parser.parse_args()
    if args.pbf or args.city or args.output:
        if not all((args.pbf, args.city, args.output)):
            parser.error("--pbf, --city and --output are all required")
        generic(args)
    elif args.relation or args.bounds or args.districts or args.name_field != "name":
        parser.error("city options require --pbf, --city and --output")
    else:
        generate("SanFrancisco", "SanFrancisco.osm.pbf")
        generate("Boston", "CambridgeMa.osm.pbf")
