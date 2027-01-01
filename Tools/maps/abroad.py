#!/usr/bin/env python3
"""Build the remaining cities abroad without anyone watching. Safe to stop and run again."""
import json
import math
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
os.chdir(ROOT)
sys.path.insert(0, str(ROOT / "Tools"))
from shapely.geometry import Polygon, box
from shapely.ops import unary_union

import cities as tool

STAGE, EXTRACTS = ROOT / ".build/stage-abroad", ROOT / os.environ.get("EXTRACTS", ".build/extracts-abroad")
LOG = ROOT / ".build/packs/LOG-abroad.md"
PYTHON = str(ROOT / ".build/streets-env/bin/python")
ENV = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
G, B = "https://download.geofabrik.de/", "https://download.bbbike.org/osm/bbbike/"


def r(*ids):
    return dict(relations=list(ids))


def around(*circles):
    return dict(circles=[dict(title="", center=[a, b], radius=m) for a, b, m in circles])


# Region, zone, then cities: title, center, boundary, sources to try in order.
NEW = [
    ("Japan", "Asia/Tokyo", [
        ("Nara", [34.6851, 135.8048], r(3227707), ["asia/japan/kansai", "+asia/japan/chubu"]),
        ("Hiroshima", [34.3853, 132.4553], r(4097196), ["asia/japan/chugoku"])]),
    ("Canada", "America/Edmonton", [
        ("Calgary", [51.0447, -114.0631], r(3227127), ["Calgary", "north-america/canada/alberta"]),
        ("Banff", [51.1784, -115.5708], r(8452792), ["north-america/canada/alberta"])]),
    ("Canada", "America/Toronto", [
        ("Ottawa", [45.4215, -75.6972], r(4136816), ["north-america/canada/ontario", "+north-america/canada/quebec"]),
        ("Niagara Falls (Ontario)", [43.0896, -79.0849], r(2388057), ["north-america/canada/ontario"]),
        ("Quebec City", [46.8139, -71.2080], r(2319206), ["north-america/canada/quebec"])]),
    ("Canada", "America/Vancouver", [
        ("Victoria", [48.4284, -123.3656], r(2221062), ["Victoria", "north-america/canada/british-columbia"])]),
    ("Colombia", "America/Bogota", [
        ("Bogotá", [4.5981, -74.0758], r(7426387), ["Bogota", "south-america/colombia"]),
        ("Medellín", [6.2442, -75.5736], r(3541280), ["south-america/colombia"])]),
    ("Peru", "America/Lima", [
        ("Lima", [-12.0464, -77.0428], around((-12.10, -77.035, 9000)), ["Lima", "south-america/peru"]),
        ("Cusco", [-13.5167, -71.9788], around((-13.525, -71.965, 7000)), ["Cusco", "south-america/peru"])]),
    ("Argentina", "America/Argentina/Buenos_Aires", [
        ("Buenos Aires", [-34.6037, -58.3816], r(1224652), ["BuenosAires", "south-america/argentina"])]),
    ("Brazil", "America/Sao_Paulo", [
        ("Rio de Janeiro", [-22.9068, -43.1729], r(2697338), ["RiodeJaneiro", "south-america/brazil/sudeste"])]),
    ("Spain", "Europe/Madrid", [
        ("Seville", [37.3891, -5.9845], r(342563), ["europe/spain/andalucia"]),
        ("Granada", [37.1773, -3.5986], r(344685), ["europe/spain/andalucia"]),
        ("Valencia", [39.4699, -0.3763], r(344953), ["europe/spain/valencia"]),
        ("Palma", [39.5696, 2.6502], dict(r(341321), main=True), ["Palma", "europe/spain/islas-baleares"])]),
    ("Portugal", "Europe/Lisbon", [
        ("Porto", [41.1496, -8.6110], r(3372453), ["Porto", "europe/portugal"])]),
    ("Italy", "Europe/Rome", [
        ("Naples", [40.8518, 14.2681], r(40767), ["europe/italy/sud"]),
        ("Bologna", [44.4949, 11.3426], r(43172), ["europe/italy/nord-est"]),
        ("Siena", [43.3188, 11.3308], r(42398), ["europe/italy/centro"])]),
    ("Belgium", "Europe/Brussels", [
        ("Brussels", [50.8467, 4.3525], r(54094), ["Bruessel", "europe/belgium"]),
        ("Bruges", [51.2093, 3.2247], r(562654), ["Bruegge", "europe/belgium"])]),
    ("Switzerland", "Europe/Zurich", [
        ("Zurich", [47.3769, 8.5417], r(1682248), ["Zuerich", "europe/switzerland"]),
        ("Lucerne", [47.0502, 8.3093], r(1682891), ["europe/switzerland"]),
        ("Geneva", [46.2044, 6.1432], r(1685488), ["Genf", "europe/switzerland"])]),
    ("Austria", "Europe/Vienna", [
        ("Salzburg", [47.8095, 13.0550], r(86538), ["Salzburg", "europe/austria"])]),
    ("Sweden", "Europe/Stockholm", [
        ("Stockholm", [59.3293, 18.0686], r(398021), ["Stockholm", "europe/sweden"])]),
    ("Norway", "Europe/Oslo", [
        ("Oslo", [59.9139, 10.7522], r(406091), ["Oslo", "europe/norway"])]),
    ("Poland", "Europe/Warsaw", [
        ("Kraków", [50.0619, 19.9369], r(449696), ["Cracow", "europe/poland/malopolskie"]),
        ("Warsaw", [52.2297, 21.0122], r(336075), ["Warsaw", "europe/poland/mazowieckie"])]),
    ("Croatia", "Europe/Zagreb", [
        ("Dubrovnik", [42.6407, 18.1077], r(13226684), ["europe/croatia"])]),
    ("Greece", "Europe/Athens", [
        ("Santorini", [36.4166, 25.4324], r(453964), ["europe/greece"])]),
    ("England", "Europe/London", [
        ("Manchester", [53.4794, -2.2453], r(146656), ["Manchester", "europe/united-kingdom/england/greater-manchester"]),
        ("Oxford", [51.7520, -1.2577], r(394037), ["europe/united-kingdom/england/oxfordshire"])]),
    ("Scotland", "Europe/London", [
        ("Glasgow", [55.8609, -4.2514], dict(find="Glasgow City"), ["Glasgow", "europe/united-kingdom/scotland"])]),
    ("Ireland", "Europe/Dublin", [
        ("Galway", [53.2744, -9.0491], r(1390623), ["europe/ireland-and-northern-ireland"])]),
    ("Israel", "Asia/Jerusalem", [
        ("Tel Aviv", [32.0732, 34.7804], r(1382494), ["asia/israel-and-palestine"]),
        ("Jerusalem", [31.7788, 35.2258], r(1381350), ["asia/israel-and-palestine"]),
        ("Mitzpe Ramon", [30.6100, 34.8011], around((30.6100, 34.8011, 3000)), ["asia/israel-and-palestine"])]),
    ("United Arab Emirates", "Asia/Dubai", [
        ("Dubai", [25.1972, 55.2744], around((25.24, 55.31, 11000), (25.12, 55.19, 11000), (25.07, 55.14, 9000)),
         ["asia/gcc-states"])]),
    ("Morocco", "Africa/Casablanca", [
        ("Marrakech", [31.6258, -7.9892], r(2799538), ["africa/morocco"])]),
    ("South Africa", "Africa/Johannesburg", [
        ("Cape Town", [-33.9249, 18.4241], around((-33.935, 18.43, 10000)), ["CapeTown", "africa/south-africa"])]),
    ("Taiwan", "Asia/Taipei", [
        ("Taipei", [25.0478, 121.5170], r(1293250), ["asia/taiwan"])]),
    ("Vietnam", "Asia/Ho_Chi_Minh", [
        ("Ho Chi Minh City", [10.7769, 106.7009], around((10.785, 106.69, 9000)), ["Saigon", "asia/vietnam"]),
        ("Hanoi", [21.0285, 105.8522], around((21.03, 105.84, 8000)), ["asia/vietnam"])]),
    ("Indonesia", "Asia/Makassar", [
        ("Ubud", [-8.5069, 115.2625], r(17824715), ["asia/indonesia/nusa-tenggara"])]),
    ("Thailand", "Asia/Bangkok", [
        ("Chiang Mai", [18.7883, 98.9859], r(18271830), ["asia/thailand"])]),
    ("India", "Asia/Kolkata", [
        ("Delhi", [28.6139, 77.2090], around((28.605, 77.21, 11000)), ["NewDelhi", "asia/india/northern-zone"])]),
    ("Philippines", "Asia/Manila", [
        ("Manila", [14.5904, 120.9804], r(103703), ["asia/philippines"])]),
    ("Australia", "Australia/Melbourne", [
        ("Melbourne", [-37.8136, 144.9631], r(2404870), ["Melbourne", "australia-oceania/australia/victoria"])]),
    ("New Zealand", "Pacific/Auckland", [
        ("Auckland", [-36.8485, 174.7633], around((-36.86, 174.765, 9000)), ["Auckland", "australia-oceania/new-zealand"]),
        ("Queenstown", [-45.0312, 168.6626], around((-45.025, 168.69, 8000)), ["australia-oceania/new-zealand"])]),
    ("Dominican Republic", "America/Santo_Domingo", [
        ("Santo Domingo", [18.4721, -69.8923], r(7407678), ["central-america/haiti-and-domrep"]),
        ("Punta Cana", [18.5820, -68.4055], around((18.63, -68.41, 16000)), ["central-america/haiti-and-domrep"])]),
    ("U.S. Virgin Islands", "America/St_Thomas", [
        ("Charlotte Amalie", [18.3419, -64.9307], r(255299), ["north-america/us/us-virgin-islands"])]),
    ("Costa Rica", "America/Costa_Rica", [
        ("San José (Costa Rica)", [9.9328, -84.0796], r(4069041), ["central-america/costa-rica"])]),
    ("Panama", "America/Panama", [
        ("Panama City", [8.9824, -79.5199], around((8.985, -79.52, 9000)), ["central-america/panama"])]),
    # Added to reach 80% of the world's most visited cities. Not mainland China or Macau, where Apple's map is shifted.
    ("Egypt", "Africa/Cairo", [("Cairo", [30.0444, 31.2357], around((30.045, 31.225, 9000), (29.985, 31.140, 4000)), ["Cairo", "africa/egypt"])]),
    ("United Arab Emirates", "Asia/Dubai", [("Abu Dhabi", [24.4764, 54.3705], around((24.47, 54.38, 9000), (24.49, 54.605, 5000)), ["AbuDhabi", "asia/gcc-states"])]),
    ("Malaysia", "Asia/Kuala_Lumpur", [
        ("Kuala Lumpur", [3.1478, 101.6953], around((3.14, 101.695, 9000)), ["KualaLumpur", "asia/malaysia-singapore-brunei"]),
        ("George Town", [5.4141, 100.3288], around((5.42, 100.31, 7000)), ["asia/malaysia-singapore-brunei"])]),
    ("Thailand", "Asia/Bangkok", [
        ("Phuket", [7.8804, 98.3923], around((7.90, 98.33, 15000)), ["asia/thailand"]),
        ("Krabi", [8.0320, 98.8226], around((8.045, 98.86, 9000)), ["asia/thailand"]),
        ("Pattaya", [12.9276, 100.8771], around((12.92, 100.88, 8000)), ["asia/thailand"])]),
    ("India", "Asia/Kolkata", [
        ("Mumbai", [18.9438, 72.8359], around((18.96, 72.825, 8000), (19.06, 72.84, 7000)), ["Bombay", "asia/india/western-zone"]),
        ("Jaipur", [26.9239, 75.8267], around((26.915, 75.81, 9000), (26.985, 75.851, 2500)), ["asia/india/northern-zone"]),
        ("Agra", [27.1751, 78.0421], around((27.18, 78.02, 7000)), ["asia/india/central-zone"])]),
    ("South Africa", "Africa/Johannesburg", [("Johannesburg", [-26.1463, 28.0416], around((-26.15, 28.04, 11000)), ["Johannesburg", "africa/south-africa"])]),
    ("Brazil", "America/Sao_Paulo", [("São Paulo", [-23.5614, -46.6559], around((-23.565, -46.66, 9000)), ["SaoPaulo", "south-america/brazil/sudeste"])]),
    ("Japan", "Asia/Tokyo", [("Fukuoka", [33.5902, 130.4017], around((33.585, 130.39, 8000)), ["asia/japan/kyushu"])]),
    ("Vietnam", "Asia/Ho_Chi_Minh", [
        ("Da Nang", [16.0678, 108.2208], around((16.06, 108.225, 8000)), ["asia/vietnam"]),
        ("Hội An", [15.8772, 108.3270], around((15.885, 108.34, 5000)), ["asia/vietnam"]),
        ("Ha Long", [20.9517, 107.0480], around((20.955, 107.045, 7000)), ["asia/vietnam"])]),
    ("Greece", "Europe/Athens", [
        ("Rhodes", [36.4435, 28.2270], around((36.435, 28.215, 6000)), ["europe/greece"]),
        ("Heraklion", [35.3387, 25.1330], around((35.33, 25.135, 6000)), ["europe/greece"])]),
    ("Turkey", "Europe/Istanbul", [("Antalya", [36.8841, 30.7056], around((36.885, 30.71, 9000)), ["europe/turkey"])]),
    ("Philippines", "Asia/Manila", [("Cebu City", [10.2930, 123.9020], around((10.315, 123.90, 7000)), ["asia/philippines"])]),
    ("Indonesia", "Asia/Jakarta", [("Jakarta", [-6.1754, 106.8272], around((-6.20, 106.82, 10000)), ["Jakarta", "asia/indonesia/java"])]),
]
OLD = {
    "Barcelona": ["Barcelona", "europe/spain/cataluna"], "Madrid": ["Madrid", "europe/spain/madrid"],
    "Budapest": ["Budapest", "europe/hungary"], "Copenhagen": ["Copenhagen", "europe/denmark"],
    "Dublin": ["Dublin", "europe/ireland-and-northern-ireland"], "Edinburgh": ["Edinburgh", "europe/united-kingdom/scotland"],
    "Istanbul": ["Istanbul", "europe/turkey"], "Lisbon": ["Lisbon", "europe/portugal"],
    "London": ["London", "europe/united-kingdom/england/greater-london"], "Montreal": ["Montreal", "north-america/canada/quebec"],
    "Toronto": ["Toronto", "north-america/canada/ontario"], "Vancouver": ["Vancouver", "north-america/canada/british-columbia"],
    "Prague": ["Prag", "europe/czech-republic"], "Seoul": ["Seoul", "asia/south-korea"],
    "Singapore": ["Singapore", "asia/malaysia-singapore-brunei"], "Vienna": ["Wien", "europe/austria"],
    "Sydney": ["Sydney", "australia-oceania/australia/new-south-wales"], "Bangkok": ["Bangkok", "asia/thailand"],
    "Reykjavik": ["europe/iceland"], "Venice": ["europe/italy/nord-est"], "Milan": ["europe/italy/nord-ovest"],
    "Florence": ["europe/italy/centro"], "Rome": ["europe/italy/centro"], "Athens": ["europe/greece"],
    "HongKong": ["asia/china/hong-kong"], "Cartagena": ["south-america/colombia"], "Nassau": ["central-america/bahamas"],
    "MontegoBay": ["central-america/jamaica"], "SanJuan": ["north-america/us/puerto-rico"],
}


def say(text):
    print(time.strftime("%H:%M"), text, flush=True)


def run(name, *args):
    with (STAGE / f"log-{name}.txt").open("a") as out:
        out.write("+ " + " ".join(map(str, args))[:300] + "\n")
        out.flush()
        return subprocess.run([PYTHON, "-u", *map(str, args)], env=ENV, stdout=out, stderr=out).returncode == 0


def fetch(url, path):
    part = path.with_name("." + path.name + ".part")
    for _ in range(3):
        code = subprocess.run(["curl", "-fsSL", "-C", "-", "--retry", "3", "--max-time", "2400", "-A", "curl/8.7.1",
                               "-o", str(part), url]).returncode
        if code == 0:
            part.replace(path)
            return True
        if code == 22:
            break
        time.sleep(20)
    part.unlink(missing_ok=True)
    return False


def flat(source):
    return source.strip("+").replace("/", "-")


def urls(source, kind):
    source = source.strip("+")
    if "/" not in source:
        return [f"{B}{source}/{source}{'.poly' if kind == 'poly' else '.osm.pbf'}"]
    end = ".poly" if kind == "poly" else "-latest.osm.pbf"
    return [f"{G}{source}{end}", f"{G}{source}/{source.rsplit('/', 1)[1]}{end}"]


def get(source, kind):
    path = EXTRACTS / f"{flat(source)}.{'poly' if kind == 'poly' else 'osm.pbf'}"
    if not path.exists() and not any(fetch(u, path) for u in urls(source, kind)):
        return None
    return path


def outline(source):
    path = get(source, "poly")
    if path is None:
        return None
    rings, ring, hole = [], None, False
    for line in path.read_text().splitlines()[1:]:
        words = line.split()
        if len(words) == 2 and ring is not None:
            ring.append((float(words[0]), float(words[1])))
        elif words == ["END"]:
            if ring and not hole:
                rings.append(Polygon(ring).buffer(0))
            ring = None
        elif words:
            ring, hole = [], words[0].startswith("!")
    return unary_union(rings)


def tidy(keep):
    # Only in this script's own folder. One you chose may hold extracts of yours.
    if "EXTRACTS" in os.environ:
        return
    keep = {flat(s) for s in keep}
    for p in EXTRACTS.glob("*.osm.pbf"):
        if p.name[:-8] not in keep:
            p.unlink()
    while shutil.disk_usage(ROOT).free < 10e9:
        say("Less than 10 GB free, waiting")
        time.sleep(300)


def pick_level(pbf, city):
    """The boundary level that divides this city into the most useful named parts."""
    levels = ["10", "9", "8", "7", "11", "place"]
    found, candidates = tool.boundaries(str(pbf), [dict(city, districts=v) for v in levels])
    whole = tool.regions_for(dict(city, districts=None), found, {})[0]
    best = (0, None)
    for v in levels:
        _, regions = tool.regions_for(dict(city, districts=v), found, candidates)
        names = {n for n, _ in regions if n != city["title"]}
        numbered = sum(any(ch.isdigit() for ch in n) for n in names)
        if 4 <= len(names) <= 250 and numbered < len(names) / 2 and len(names) > best[0]:
            best = (len(names), v)
    x, y = whole.centroid.x, whole.centroid.y
    say(f"{city['title']}: {' + '.join(n for n, _ in found.values()) or 'circle'}, "
        f"{whole.area * 111.32 ** 2 * math.cos(math.radians(y)):.0f} km², level {best[1]} with {best[0]} parts")
    return best[1]


def relation_named(pbf, name):
    code = ("import sys,osmium\nfor r in osmium.FileProcessor(sys.argv[1], osmium.osm.RELATION).with_filter("
            "osmium.filter.KeyFilter('admin_level')):\n if sys.argv[2] in (r.tags.get('name'), r.tags.get('name:en')): print(r.id)")
    ids = subprocess.run([PYTHON, "-c", code, str(pbf), name], capture_output=True, text=True).stdout.split()
    return [int(i) for i in ids[:1]]


def attempt(ident, city, sources):
    """True when the city is finished from the first source that covers it and its surroundings."""
    singles = [s for s in sources if not s.startswith("+")]
    extras = [s for s in sources if s.startswith("+")]
    for source in singles:
        last = source == singles[-1]
        shape = outline(source)
        if shape is None:
            say(f"{ident}: no outline for {source}")
            continue
        if city is None:
            meta = json.loads((tool.META / f"{ident}.json").read_text())
            w, s, e, n = meta["bounds"]
            if not last and not shape.covers(box(w - .07, s - .055, e + .07, n + .055)):
                continue
        pbf = get(source, "pbf")
        if pbf is None:
            say(f"{ident}: couldn't download {source}")
            continue
        if city is not None and not (STAGE / "meta" / f"{ident}.json").exists():
            if "find" in city:
                ids = relation_named(pbf, city["find"])
                if not ids:
                    continue
                city = dict({k: v for k, v in city.items() if k != "find"}, relations=ids)
            try:
                level = pick_level(pbf, city)
            except (Exception, SystemExit) as error:
                say(f"{ident}: {source}: {str(error)[:140]}")
                continue
            spec = STAGE / f"{ident}-spec.json"
            spec.write_text(json.dumps([dict(city, districts=level)], ensure_ascii=False, indent=2) + "\n")
            if not run(ident, "Tools/cities.py", "build", pbf, spec, "--stage", STAGE):
                say(f"{ident}: couldn't be built from {source}")
                continue
        if city is not None:
            w, s, e, n = json.loads((STAGE / "meta" / f"{ident}.json").read_text())["bounds"]
        area = box(w - .07, s - .055, e + .07, n + .055)
        if not shape.covers(area):
            if not last:
                for part in ((STAGE / "meta" / f"{ident}.json"), (STAGE / "packs" / f"{ident}.streets")):
                    part.unlink(missing_ok=True)
                continue
            corner = f"{w - .1:.5f},{s - .08:.5f},{e + .1:.5f},{n + .08:.5f}"
            whole, cuts = None, []
            for i, extra in enumerate(extras):
                other = get(extra, "pbf")
                if other is None:
                    continue
                if whole is None:
                    whole = EXTRACTS / f"cut-{ident}.osm.pbf"
                    cuts.append(whole)
                    if not run(ident, ".build/stage/slice.py", pbf, whole, corner):
                        break
                cut, joined = EXTRACTS / f"cut-{ident}-{i}.osm.pbf", EXTRACTS / f"cut-{ident}-joined-{i}.osm.pbf"
                cuts += [cut, joined]
                joined.unlink(missing_ok=True)
                if run(ident, ".build/stage/slice.py", other, cut, corner) and run(ident, ".build/stage/merge.py", whole, cut, joined):
                    whole = joined
            if whole is None:
                say(f"{ident}: surroundings stop at the edge of {source}")
            else:
                pbf = whole
        good = run(ident, "Tools/cities.py", "surround", "--stage", STAGE, "--places-dir", STAGE / "places",
                   "--log", LOG, pbf, ident) and tool.logged(ident, LOG)
        if not good:
            good = run(ident, ".build/stage-abroad/no-ring.py", pbf, ident)
        if good:
            row = next(l for l in LOG.read_text().splitlines() if l.startswith(f"| {ident} |"))
            say("Finished " + row.strip("| "))
            return True
        say(f"{ident}: couldn't be finished from {source}")
    return False


def ident_for(title):
    import re
    import unicodedata
    plain = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode()
    return re.sub(r"[^A-Za-z0-9]", "", plain)


jobs = []
for region, zone, items in NEW:
    for title, center, boundary, sources in items:
        ident = ident_for(title)
        jobs.append((ident, dict(id=ident, title=title, region=region, zone=zone, center=center, **boundary), sources))
jobs += [(ident, None, sources) for ident, sources in OLD.items()]
app = {c["id"]: c for c in json.loads((ROOT / "App/Cities.json").read_text())}
for ident, city, _ in jobs:
    if city and ident in app and app[ident]["region"] != city["region"]:
        raise SystemExit(f"{ident} already belongs to {app[ident]['region']}")
    if city is None and ident not in app:
        raise SystemExit(f"{ident} isn't in the app")
if sys.argv[1:] == ["check"]:
    raise SystemExit(f"{len(jobs)} cities")
if sys.argv[1:]:
    jobs = [j for j in jobs if j[0] in sys.argv[1:]]
# One big download serves every city that needs it.
while jobs:
    ident, city, sources = jobs.pop(0)
    if not tool.logged(ident, LOG):
        tidy([*sources, *(p.name[:-8] for p in EXTRACTS.glob("*.osm.pbf")
                          if any(p.name[:-8] == flat(s) for _, _, ss in jobs for s in ss))])
        try:
            if not attempt(ident, city, sources):
                tool.log_skip(ident, "couldn't be finished", LOG)
        except (Exception, SystemExit) as error:
            say(f"{ident}: stopped: {str(error)[:200]}")
        for p in EXTRACTS.glob(f"cut-{ident}*"):
            p.unlink()
    big = {flat(s) for s in sources if (EXTRACTS / f"{flat(s)}.osm.pbf").exists()}
    jobs.sort(key=lambda j: not any(flat(s) in big for s in j[2]))
tidy([])
say("All done")
