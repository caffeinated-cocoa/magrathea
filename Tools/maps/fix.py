#!/usr/bin/env python3
"""Find boundaries around known points and add them to a state's specification.

Usage: fix.py STATE "Title|lat|lon|Boundary name" ...
"""
import json, math, re, sys, unicodedata
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools"))
import osmium
from shapely import from_wkb
from shapely.geometry import Point
state, *items = sys.argv[1:]
text = (ROOT / ".build/stage/discover.py").read_text()
zones = {}
exec(text[text.index("ZONES = {"):text.index("def identifier")], zones)
slug = state.lower().replace(" ", "-")
wanted = []
for i in items:
    title, lat, lon, *name = i.split("|")
    wanted.append((title, float(lat), float(lon), name[0] if name else title, []))
factory = osmium.geom.WKBFactory()
for area in osmium.FileProcessor(str(ROOT / f".build/extracts-fix/{slug}.osm.pbf")).with_areas(
        osmium.filter.TagFilter(("boundary", "administrative"), ("boundary", "census"))).with_filter(
        osmium.filter.EntityFilter(osmium.osm.AREA)):
    name, level = area.tags.get("name", ""), area.tags.get("admin_level", "-")
    if level in {"2", "3", "4", "5"} or area.tags.get("boundary") not in {"administrative", "census"} or "tract" in name.lower() or not name:
        continue
    try:
        shape = from_wkb(bytes.fromhex(factory.create_multipolygon(area))).buffer(0)
    except (RuntimeError, ValueError):
        continue
    for title, lat, lon, boundary, found in wanted:
        if shape.covers(Point(lon, lat)):
            km = shape.area * 111.32 ** 2 * math.cos(math.radians(lat))
            found.append((km, -area.orig_id() if area.from_way() else area.orig_id(), name, level, area.tags.get("boundary")))
path = ROOT / f".build/stage/{slug}-spec.json"
spec = json.loads(path.read_text())
for title, lat, lon, boundary, found in wanted:
    found.sort()
    match = [f for f in found if f[2].casefold() == boundary.casefold()] or [f for f in found if boundary.casefold() in f[2].casefold()]
    print(title, "->", match[0] if match else f"nothing among {found}", flush=True)
    if not match:
        continue
    ident = re.sub(r"[^A-Za-z0-9]", "", unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode())
    if any(c["id"] == ident for c in spec):
        continue
    c = dict(id=ident, title=title, region=state, zone=zones["ZONES"][state], center=[lat, lon], districts="place")
    c["relations" if match[0][1] > 0 else "ways"] = [abs(match[0][1])]
    spec.append(c)
path.write_text(json.dumps(spec, ensure_ascii=False, indent=2) + "\n")
