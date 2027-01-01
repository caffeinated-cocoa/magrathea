#!/usr/bin/env python3
"""Build one city whose boundary runs along a state line.

Usage: border.py ID TITLE REGION ZONE LAT LON RELATION WEST,SOUTH,EAST,NORTH SLUG SLUG ...
"""
import json, os, subprocess, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]; os.chdir(ROOT)
ident, title, region, zone, lat, lon, relation, corner, *slugs = sys.argv[1:]
PY, env = str(ROOT / ".build/streets-env/bin/python"), dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
def run(*a): subprocess.run([PY, "-u", *map(str, a)], env=env, check=True)
E = Path(".build/extracts-fix"); made = []
try:
    whole = None
    for n, s in enumerate(slugs):
        cut = E / f"one-{ident}-{n}.osm.pbf"; made.append(cut)
        run(".build/stage/slice.py", E / f"{s}.osm.pbf", cut, corner)
        if whole is None: whole = cut
        else:
            joined = E / f"one-{ident}-joined-{n}.osm.pbf"; made.append(joined)
            run(".build/stage/merge.py", whole, cut, joined); whole = joined
    spec = Path(f".build/stage/{ident}-spec.json")
    spec.write_text(json.dumps([dict(id=ident, title=title, region=region, zone=zone, center=[float(lat), float(lon)],
                                     relations=[int(r) for r in relation.split(",")], districts="place")], ensure_ascii=False))
    run("Tools/cities.py", "build", whole, spec)
    run("Tools/cities.py", "surround", whole, ident)
finally:
    for p in made: p.unlink(missing_ok=True)
