# Building Magrathea

## Signing

Builds are signed to run on your own Mac, and macOS may ask for Photos access again after each one. To stop that, make a `Local.xcconfig` beside `Magrathea.xcconfig` with your own team:

    CODE_SIGN_IDENTITY = Apple Development
    DEVELOPMENT_TEAM = YOUR_TEAM_ID

## Tests and tools

- `App/` contains the native Mac interface, MapKit renderer and PhotoKit adapter. `Sources/MagratheaKit/` contains the shared Swift package for macOS and iOS.
- `zsh Tools/share.sh` brings `Build/Magrathea-Latest.zip` up to date for a friend's Apple silicon Mac. It needs an Apple Development certificate, whose name is in the signature. It isn't notarized, so they have to click **Open Anyway** in System Settings → Privacy & Security the first time.
- `swift test` runs the shared logic and Mac model tests, using only synthetic photos and no screen, network services, Photos access, or installed street packs. Run just one area with `swift test --filter CityListTests` (or another suite name).
- `zsh Tools/smoke.sh` runs the real Mac UI on 85,000 synthetic photos in memory and checks the city maps that changed since they last passed (`maps --all` checks every one). Name parts to run only those, like `zsh Tools/smoke.sh viewer search`: `fog`, `library`, `maps`, `far`, `city`, `clusters`, `slider`, `place`, `viewer`, `search`, `places`, `travel`, `adventures`, `welcome` and `stress`. It needs the city maps, wakes the display, needs a graphical session with its window uncovered, and never touches Photos. `--capture` saves screenshots under `.build/`.
- `zsh Tools/phone.sh` builds the iPhone app, tries it on a simulator of its own with made-up photos, and saves pictures.
- `swift -O Tools/Icon.swift` regenerates the macOS icon catalog from `Tools/Magrathea-Retina.png` and a procedural star field. `Tools/restore-icon.py` documents the local Real-ESRGAN restoration. To try the Claude Code alternative, run `swift -O Tools/Icon.swift Tools/Magrathea-Claude.png` and rebuild. The original 128×128 PNG remains in `App/OriginalMagrathea.png`.

`Tools/copy.py` writes `Copy.html`, a page for reviewing the words in the app. `Tools/landmarks.py` rebuilds `App/Landmarks.json`, with coordinates from Wikipedia.

## City maps

`zsh Tools/packs.sh get` downloads the maps from this project's releases into `App/Cities/`. `Run.command` does it for you if there aren't any. `zsh Tools/packs.sh check` says whether they're all there.

`App/Cities/` holds the street packs, derivative databases © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) under the [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). SF neighborhoods are [DataSF Analysis Neighborhoods](https://data.sfgov.org/d/j2bu-swwd) (PDDL). No photo data is used to build them.

`App/Zones.bin` holds time zone boundaries from [timezone-boundary-builder](https://github.com/evansiroky/timezone-boundary-builder), a derivative database © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) under the [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). `Tools/zones.py` rebuilds it.

`Tools/cities.py` builds packs from any [Geofabrik](https://download.geofabrik.de) or [BBBike](https://download.bbbike.org/osm/bbbike/) extract, in an environment with `osmium` and `shapely` 2.x:

1. `python Tools/cities.py find EXTRACT.osm.pbf "City name"` lists matching boundaries.
2. Write a spec with the city's boundary ids, time zone and center. Run the script without arguments for the format. Districts are optional.
3. `python Tools/cities.py build EXTRACT.osm.pbf SPEC.json` leaves a `.streets` file in `.build/stage/packs/`. Add it to the app with **File → Import City…**.
4. To bundle it instead, move it to `App/Cities/` and its record from `.build/stage/meta/` to `Tools/cities/`, run `python Tools/cities.py index`, and rebuild the app. That needs the pack for every city in `Tools/cities/`.

`Tools/cities/` records the boundaries and source of each pack. `Tools/streets.py` still builds SF, with its neighborhood polygons, and Greater Boston; `cities.py convert` turns its output into packs.

`App/Cities.json`, `Tools/cities/` and `Tools/cores.json` come from the same OpenStreetMap data and are under the ODbL too. Place names in `App/PlaceNames.bin` are from [Natural Earth](https://www.naturalearthdata.com), in the public domain. [GRDB](https://github.com/groue/GRDB.swift) has its own MIT license.

## What the numbers mean

**Neon streets** are where you probably walked, and most of that is inferred. A photo marks the street within about 30 m of it. Magrathea then fills in likely walking routes between the photos you took each day, preferring streets and trails you already use. It also joins up trails you've visited in several places, even on different days. It leaves out fast movement that looks like driving or transit.

**The percentage** is the share of the city's streets within about 200 m of somewhere you walked. Streets with more restaurants, shops, sights, parks and beaches nearby count for more, so it follows the parts of a city people go to; a street with none still counts a little. It measures how well you know an area, not whether you photographed every block. Streets in the towns around a city light up too, but don't count toward it. At street level the sidebar also shows the neighborhood at the center of the map.

Both are estimates. GPS drift, photos taken from cars, and missing paths in the map data all affect them.

## What it reads and saves

PhotoKit requires read/write authorization to read a library. Magrathea makes no write requests. It skips hidden items, flagged screenshots and screen recordings, and shared-album sources. A saved copy of someone else's photo can be indistinguishable from your own. Live Photos count once. GPS coordinates are those reported by Photos; their accuracy varies.

The app stores asset identifiers, dates, coordinates, and media types in SQLite in its sandbox, plus settings and exclusions in local preferences. Thumbnails are cached in memory. On launch and library changes it reads a metadata snapshot and reconciles changes with the index. Photo quality scores come from private PhotoKit properties, which are only read. The photo for each city is chosen on the Mac with Apple's Vision framework. Apple provides map tiles, place search, and iCloud media. Clicking the map, or a group of photos, asks Apple Maps for the name of that spot. Searching sends it what you type and roughly where the map is. Neither says anything else about your photos. There is no Magrathea server.
