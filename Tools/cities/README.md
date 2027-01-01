# City pack batches

How to build one batch. `Tools/cities.py` does the work; run it without arguments for its full help.
Run everything from the repository root with `PY=.build/streets-env/bin/python`.

1. **Get an extract** into `.build/extracts/`, one at a time:
   - Geofabrik: `https://download.geofabrik.de/north-america/us/texas-latest.osm.pbf`. Browse the site for others.
   - BBBike: `https://download.bbbike.org/osm/bbbike/Paris/Paris.osm.pbf`. Smaller and faster, but only a rectangle
     around the city. If a boundary turns out incomplete, use Geofabrik instead.
   - Use `curl -fL --retry 3 -o`. If a download fails twice, move on and report it. Never hammer a server.
2. **Find boundaries**: `$PY Tools/cities.py find EXTRACT "Austin" "Dallas"`. In the US the city is nearly always
   `boundary=administrative level=8` (consolidated city-counties and independent cities can be 6). Check that you
   have the right place: many states have several towns, counties or districts with similar names.
3. **Write a spec** at `.build/specs/BATCH-EXTRACT.json` with every city you need from that extract, then
   `$PY Tools/cities.py build EXTRACT SPEC` once. A big extract takes several minutes, so run it in the background
   and wait for the notification. Run one build at a time in your batch; other batches can build alongside yours.
4. **Check the output** for each city: plausible street length for its size, sensible bounds, no WARNING, and district
   names that locals would recognize. Use `"districts": "place"` or an admin level when they give good names. When
   they give junk, leave `districts` out and rebuild only that city.
5. **Delete the extract** once its cities are done.

Street kilometers include paths and alleys. Rough guide: San Francisco 2,500 km, Greater Boston 3,200, Los Angeles 16,000.

Rules: OpenStreetMap data only. Never read photos or anything outside this repository. Don't edit `Tools/cities.py`,
Swift files or another batch's files; don't run `index`. If the tool has a bug, stop and report it. Don't guess a
relation id: only use ones you saw in `find` output for that extract.
