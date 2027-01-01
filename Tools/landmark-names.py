"""Writes App/LandmarkNames.json: what you'd call each landmark in App/Landmarks.json, in the same order, for titling
adventures. Run it after Tools/landmarks.py. It uses no network.
"""
import json, pathlib, re

root = pathlib.Path(__file__).parent.parent
source = (root / "Tools/landmarks.py").read_text().split('LANDMARKS = """')[1].split('"""')[0]
spots = json.load(open(root / "App/Landmarks.json"))
# Where an article's title isn't what you'd say, or isn't somewhere you go.
SHORT = {
    "Painted ladies": "Painted Ladies", "San Francisco–Oakland Bay Bridge": "Bay Bridge",
    "Lands End (San Francisco)": "Lands End", "Lombard Street (San Francisco)": "Lombard Street",
    "Tribune Tower (Oakland)": "", "Cathedral of Christ the Light": "", "Port of Oakland": "",
    "Cathedral Basilica of St. Joseph (San Jose, California)": "", "Tech Interactive": "The Tech", "White Stag sign": "",
}

names = {}
for line in source.strip().splitlines():
    city, entries = line.split(": ", 1)
    names[city] = []
    for entry in entries.split("; "):
        name = entry.partition("|")[0].partition("@")[0]
        short = SHORT.get(name, re.sub(r" \(.*\)$|, .*$", "", name))
        names[city].append(short)
names["BayArea"] = names["SanFrancisco"] + names["BayArea"]
for city, list_ in names.items():
    assert len(list_) == len(spots[city]), f"{city}: {len(list_)} names for {len(spots[city])} landmarks"
(root / "App/LandmarkNames.json").write_text(
    "{\n" + ",\n".join(f'"{c}": {json.dumps(v, ensure_ascii=False)}' for c, v in sorted(names.items())) + "\n}\n")
