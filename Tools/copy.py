"""Writes Copy.html, a page for reviewing all the words in the app. Fails if any of them aren't in the source anymore."""
import html, json, pathlib, re, sys

root = pathlib.Path(__file__).parent.parent
welcome = (root / "App/Welcome.swift").read_text()
welcome_copy = dict(re.findall(r'let (rediscover|promise) = "([^"]+)"', welcome))
points = [line.replace("**", "") for line in re.findall(r'point\("[^"]+", "([^"]+)"\)', welcome)]
if len(welcome_copy) != 2 or len(points) != 3: sys.exit("Could not read the Mac welcome copy")

# (section, [(key, where it appears, current copy, exact source text or None if it's the same as the copy)])
COPY = [
("First launch", [
    ("welcome.title", "App name, under the icon", "Magrathea", None),
    ("welcome.body", "Under the name on Mac", welcome_copy["rediscover"], None),
    ("welcome.points", "Three lines under that on Mac, each with a symbol and its first word in bold", "\n".join(points), 'your travels around the world'),
    ("welcome.connect", "Button", "Allow Photos Access", None),
    ("welcome.settings", "Button, if you said no to Photos access", "Open Settings", None),
    ("welcome.privacy", "Small print on Mac", welcome_copy["promise"].replace(r"\(device)", "Mac"), welcome_copy["promise"]),
    ("welcome.permission", "macOS asks for Photos access with this explanation", "Magrathea shows your photos on an interactive map. It does not modify anything in your Photos Library.", None),
]),
("Sidebar", [
    ("sidebar.search", "Placeholder in the search field", "Search", '"Search"'),
    ("sidebar.explored", "Inside the ring, under the percentage", "Explored", '"Explored"'),
    ("sidebar.trips", "Under the city name on iPhone. Only the time range at home", "{8} trips • {Jul 2012 – Aug 2017}, or {2} trips • Past {2 Years}", '"trip" : "trips"'),
    ("city.subtitle", "Under a city’s name on Mac", "{1,284} photos • {May 2013 – Sep 2026}", '.joined(separator: " • ")'),
    ("city.viewTrips", "Below that city’s latest two trips", "View All {12} Trips", 'View All \\(rows.count.formatted()) Trips'),
    ("city.also", "Below a trip with photos from a second place", "Also {Boston}", 'Also \\($0.elsewhere'),
    ("sidebar.ringHelp", "Tooltip on the percentage", "Streets near where you’ve walked. Livelier areas count more.", None),
    ("sidebar.noCity", "When there’s no city on the map", "Choose a city", None),
    ("sidebar.loading", "In the ring, while a city’s streets load", "Loading", 'Text("Loading")'),
    ("sidebar.noPhotos", "If no photos have locations", "No Photos", None),
    ("sidebar.cities", "First row at the top of the Mac sidebar", "Cities", 'title: "Cities", symbol: "globe.americas.fill"'),
    ("sidebar.regions", "Headings. Also states and countries, depending on where you’ve been", "California, West, Midwest & East, Latin America, Europe…", '"Midwest & East"'),
    ("sidebar.elsewhere", "Heading for whatever’s left", "Elsewhere", '"Elsewhere"'),
    ("totals.cities", "At the top, zoomed out, on iPhone", "Cities", '? "City" : "Cities"'),
    ("totals.trips", "Second row at the top of the Mac sidebar", "Trips", 'title: "Trips", symbol: "airplane"'),
    ("totals.adventures", "Third row at the top of the Mac sidebar", "Adventures", 'title: "Adventures", symbol: "figure.hiking"'),
    ("totals.period", "Above them, once another time is picked", "Past {2 Years}", 'Text("Past \\(streets.window.span)")'),
    ("trips.empty", "When the trips panel has no trips in the selected range", "No trips in this time range.", None),
    ("trips.picked", "In a panel, after a click where a few trips pass", "{3} trips", '\\(count == 1 ? "trip" : "trips")", years: years'),
    ("trips.back", "Back from a trip opened in a city’s full Trips list", "Back to Trips", None),
    ("trips.adventure", "Back from an adventure opened from a trip", "Back to Trip", None),
    ("trips.photos", "Heading above the photos of a place on a trip", "Photos", '"Photos").padding'),
    ("trips.otherPlaces", "Photos from another place on the trip with no name", "Other Places", None),
    ("adventures.empty", "When the worldwide list is empty in the selected range", "No adventures in this time range.", None),
    ("sidebar.now", "End of a city’s dates, if you’ve been there this month", "{Jun 2010} – Now", "\\(first.formatted(style)) – Now"),
    ("sidebar.credit", "Link at the bottom. OpenStreetMap requires a credit", "Streets © OpenStreetMap", None),
    ("search.none", "When a search finds nothing", "No places found.", None),
    ("panel.noPhotos", "In a panel, when none of a place's photos are from the time range", "No photos from the past {month}.", "No photos from the past"),
    ("search.noPhotos", "When a date or a trip has no photos", "No photos found.", None),
    ("search.everywhere", "Under a date, for photos from all over", "Everywhere", None),
    ("search.photos", "After the number in a result, for more than one", "photos", '"photos"'),
    ("search.unnamed", "A search result without a name", "Place", '"Place"'),
]),
("Adventures", [
    ("adventures.back", "Tooltip on the back button, from a day or from all of them", "Back", 'title: "Back"'),
    ("adventures.atPlace", "Heading in a place’s panel, above the days with photos there", "Adventures", 'Text("Adventures")'),
    ("adventures.viewAll", "Button under the latest few, if there are more", "View All {24} Adventures", 'View All \\(days.count.formatted()) Adventures'),
    ("adventures.loading", "While finding days in your photos", "Finding adventures…", None),
    ("adventures.week", "Date heading for the latest seven calendar days", "Past Week", None),
    ("adventures.month", "Date heading for the preceding days", "Past Month", None),
    ("adventures.date", "Recent dates", "Today, Yesterday, Last {Saturday}", 'return "Last \\('),
]),
("Reading your library", [
    ("progress.loading", "In the ring at launch and while photos are read", "Loading", 'Text("Loading")'),
    ("progress.reading", "Under it, during the first scan", "{5,000} of {80,000} photos", '\\($0) photos'),
    ("progress.opening", "Under a city’s name on iPhone, while photos are read", "Loading Photos", None),
    ("progress.updating", "In the same place, as the scan finishes", "Updating Map", None),
    ("error.title", "Alert title if the library can’t be read. macOS supplies the details", "Couldn’t update your map", None),
    ("error.retry", "Alert button", "Try Again", None),
    ("error.cancel", "Alert button", "Cancel", None),
]),
("Time slider", [
    ("fog.past", "Small first line beside the slider", "Past", 'Text("Past")'),
    ("fog.month", "Second line", "Month", '"Month"'),
    ("fog.sixMonths", "Second line", "6 Months", None),
    ("fog.year", "Second line", "Year", '"Year"'),
    ("fog.twoYears", "Second line", "2 Years", None),
    ("fog.threeYears", "Second line", "3 Years", None),
    ("fog.fiveYears", "Second line", "5 Years", None),
    ("fog.all", "By itself, on one line", "All Time", '"All Time"'),
    ("fog.helpAll", "Tooltip on the slider at All Time", "Visited at any time", None),
]),
("Street panel", [
    ("street.visit", "Under the number of days you were there, for one", "visit", '"visit"'),
    ("street.visits", "The same, for more than one. A ~ in front means some are inferred", "visits", '"visits"'),
    ("street.photo", "Under the number of photos, for one", "photo", '"photo"'),
    ("street.photos", "The same, for more than one", "photos", '"photos"'),
    ("street.lastVisit", "Under the month you were last there", "last visit", None),
    ("street.close", "Tooltip on the x", "Close", '.help("Close")'),
]),
("Photo viewer", [
    ("viewer.back", "Tooltip on the back button", "Back to the map", None),
    ("viewer.previous", "Tooltip on the left arrow", "Previous Photo", None),
    ("viewer.next", "Tooltip on the right arrow", "Next Photo", None),
    ("viewer.more", "Tooltip on the … button", "More", '.help("More")'),
    ("viewer.share", "Tooltip on the share button", "Share", '.help("Share")'),
    ("viewer.copy", "In the … menu, for photos", "Copy", 'ViewerMenuItem("Copy"'),
    ("viewer.show", "In the … menu", "Show on Map", None),
    ("viewer.play", "In the … menu. Flies the map between that day’s photos", "Play This Day", None),
    ("viewer.exclude", "In the … menu. Hides the photo from Magrathea only", "Hide from Magrathea", None),
    ("viewer.position", "Position under the date in the photo viewer", "{5} of {20}", "\\(viewing.position + 1) of \\(viewing.photos.count)"),
    ("viewer.unavailable", "If iCloud can’t provide the photo", "This photo isn’t available right now.", None),
    ("viewer.videoUnavailable", "If iCloud can’t provide the video", "This video isn’t available right now.", None),
    ("viewer.loading", "VoiceOver label for the download indicator", "Loading", '.accessibilityLabel("Loading")'),
    ("flyby.position", "On the playback controls", "{1} of {16}", "\\(flyby.position + 1) of \\(flyby.count)"),
]),
("Menus", [
    ("menu.about", "Magrathea menu", "About Magrathea", None),
    ("menu.import", "File menu", "Import City…", None),
    ("menu.refresh", "File menu", "Refresh Photo Library", None),
    ("menu.restore", "File menu", "Restore Hidden Photos ({3})", "Restore Hidden Photos (\\(atlas.excluded.count))"),
]),
("Importing a city", [
    ("import.open", "At the top of the file picker", "Choose a street pack made with Tools/cities.py or Tools/streets.py.", None),
    ("import.zoneTitle", "Alert title", "Time zone for {Lyon}", "Time zone for \\(title)"),
    ("import.zoneBody", "Alert text", "Enter an IANA time zone identifier, such as Europe/Paris. No location is sent over the network.", None),
    ("import.zoneWrong", "If it isn’t a time zone", "That time zone was not recognized. Enter an IANA identifier, such as Europe/Paris.", None),
    ("import.confirm", "Alert button", "Import", '"Import"'),
    ("import.badFile", "If the file can’t be read", "Choose a nonempty JSON file smaller than 256 MB.", None),
    ("import.badStreets", "If the file isn’t a city", "The file does not contain valid city-sized street geometry.", None),
]),
("About window", [
    ("about.name", "Title", "Magrathea", None),
    ("about.version", "Under the title", "Version {2.0} · Preview", "· Preview"),
    ("about.company", "Bold line", "Caffeinated Cocoa Software", None),
    ("about.tagline", "Under it", "From Mac OS X Tiger to today, one photo at a time.", None),
    ("about.archive", "Button that opens the 2007 website", "Visit Magrathea 0.4 · June 2007", None),
    ("about.copyright", "Bottom", "© 2007–2026 Caffeinated Cocoa Software", None),
]),
("Read aloud by VoiceOver", [
    ("voice.range", "The time slider", "Time range", None),
    ("voice.home", "The house on your home city", "Home", 'accessibilityLabel("Home")'),
    ("voice.preview", "A thumbnail that couldn’t load", "Preview unavailable", None),
    ("voice.back", "The viewer’s back button", "Back", 'Button("Back", systemImage'),
    ("voice.flyby", "Playback buttons", "Previous, Play, Pause, Next, Stop", '"Previous"'),
]),
]

source = "\n".join(p.read_text() for p in sorted((root / "App").glob("*.swift")) + [root / "Sources/MagratheaKit/Regions.swift"] if p.name != "Home.swift") + (root / "Magrathea.xcconfig").read_text()
missing = [key for _, items in COPY for key, _, text, exact in items if (exact or text) not in source]
if missing: sys.exit("Not in the source anymore: " + ", ".join(missing))

e = html.escape
sections = []
for title, items in COPY:
    rows = "".join(f"""
<div class="item" data-key="{e(key)}">
  <div class="where" id="w-{e(key)}">{e(where)}</div>
  <div class="now">{e(text)}</div>
  <div class="edit"><textarea rows="1" aria-labelledby="w-{e(key)}" spellcheck="true">{e(text)}</textarea>
  <button type="button" class="undo" hidden>Undo</button></div>
</div>""" for key, where, text, _ in items)
    sections.append(f"<section><h2>{e(title)}</h2>{rows}</section>")

page = """<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Magrathea copy</title>
<style>
:root { color-scheme: light dark; --line: light-dark(#0002, #fff2); --soft: light-dark(#6b6b70, #9d9da5); --box: light-dark(#fff, #1d1e26); --page: light-dark(#f5f5f7, #12131a); --edited: light-dark(#a3138a, #ff6fd8); }
* { box-sizing: border-box; }
body { margin: 0; background: var(--page); font: 15px/1.45 system-ui, sans-serif; }
header { position: sticky; top: 0; z-index: 1; background: var(--page); border-bottom: 1px solid var(--line); }
header > div, main { max-width: 1040px; margin: auto; padding: 14px 24px; }
header > div { display: flex; flex-wrap: wrap; align-items: center; gap: 8px 16px; }
h1 { font-size: 20px; margin: 0; }
#count { flex: 1; color: var(--soft); }
h2 { font-size: 17px; margin: 34px 0 4px; }
p { max-width: 62ch; }
.item { display: grid; grid-template-columns: 1fr 1.15fr 1.5fr; gap: 6px 22px; padding: 12px 0; border-top: 1px solid var(--line); align-items: start; }
.where { color: var(--soft); font-size: 13px; padding-top: 7px; }
.now { white-space: pre-line; padding-top: 6px; overflow-wrap: anywhere; }
.edit { display: flex; gap: 8px; align-items: start; }
textarea { flex: 1; min-width: 0; resize: vertical; field-sizing: content; font: inherit; color: inherit; background: var(--box); border: 1px solid var(--line); border-radius: 8px; padding: 6px 10px; }
.edited textarea { border-color: var(--edited); }
.edited .now { color: var(--soft); text-decoration: line-through; }
button { font: inherit; padding: 6px 14px; border-radius: 8px; border: 1px solid var(--line); background: var(--box); color: inherit; cursor: pointer; }
button.main { background: #0a6cff; border-color: transparent; color: #fff; font-weight: 600; }
.undo { font-size: 13px; padding: 6px 10px; }
:focus-visible { outline: 3px solid #0a84ff; outline-offset: 1px; }
.only .item:not(.edited), .only section:not(:has(.edited)):not(.keep) { display: none; }
dialog { width: min(680px, 92vw); border: 1px solid var(--line); border-radius: 14px; padding: 22px; background: var(--page); }
dialog textarea { width: 100%; height: 45vh; field-sizing: fixed; margin: 12px 0; font: 13px/1.5 ui-monospace, monospace; }
#notes { width: 100%; min-height: 110px; }
@media (max-width: 760px) { .item { grid-template-columns: 1fr; } .where, .now { padding-top: 0; } }
</style>
<header><div>
  <h1>Magrathea copy</h1>
  <span id="count" role="status"></span>
  <label><input type="checkbox" id="only"> Only my edits</label>
  <button type="button" class="main" id="copy">Copy my edits</button>
</div></header>
<main>
<p>Type over anything you’d like to change. Your edits are saved in this browser as you go. When you’re done, choose <b>Copy my edits</b> and paste them into our chat.</p>
<p>Anything in {braces} is filled in by the app, so keep the braces and move them wherever you like. To remove something entirely, clear its box.</p>
SECTIONS
<section class="keep"><h2>Anything else?</h2>
<textarea id="notes" aria-label="Other notes" placeholder="Tone, words to avoid, things that are missing…"></textarea></section>
</main>
<dialog id="done" aria-labelledby="done-title">
  <h2 id="done-title" style="margin-top:0"></h2>
  <textarea readonly aria-label="Your edits"></textarea>
  <button type="button" class="main" onclick="this.closest('dialog').close()">Done</button>
</dialog>
<script>
const original = ORIGINAL, store = 'magrathea-copy', items = [...document.querySelectorAll('.item')], notes = document.querySelector('#notes')
let saved = {}
try { saved = JSON.parse(localStorage.getItem(store)) ?? {} } catch {}
const edits = () => items.map(i => [i.dataset.key, i.querySelector('textarea').value]).filter(([k, v]) => v !== original[k])
function update() {
  for (const item of items) {
    const changed = item.querySelector('textarea').value !== original[item.dataset.key]
    item.classList.toggle('edited', changed)
    item.querySelector('.undo').hidden = !changed
  }
  const n = edits().length
  document.querySelector('#count').textContent = n ? `${n} ${n === 1 ? 'edit' : 'edits'}` : 'No edits yet'
  try { localStorage.setItem(store, JSON.stringify({ ...Object.fromEntries(edits()), notes: notes.value })) } catch {}
}
for (const item of items) {
  const box = item.querySelector('textarea'), key = item.dataset.key
  if (key in saved) box.value = saved[key]
  box.addEventListener('input', update)
  item.querySelector('.undo').addEventListener('click', () => { box.value = original[key]; update(); box.focus() })
}
notes.value = saved.notes ?? ''
notes.addEventListener('input', update)
document.querySelector('#only').addEventListener('change', e => document.body.classList.toggle('only', e.target.checked))
document.querySelector('#copy').addEventListener('click', async () => {
  const lines = edits().map(([k, v]) => `[${k}]\\nWas: ${original[k]}\\nNow: ${v.trim() ? v : '(remove)'}`)
  if (notes.value.trim()) lines.push(`[notes]\\n${notes.value.trim()}`)
  const dialog = document.querySelector('#done'), box = dialog.querySelector('textarea'), title = dialog.querySelector('h2')
  box.value = lines.length ? 'Copy edits for Magrathea\\n\\n' + lines.join('\\n\\n') : ''
  dialog.showModal()
  if (!lines.length) { title.textContent = 'No edits yet'; return }
  box.select()
  let copied = false
  try { await navigator.clipboard.writeText(box.value); copied = true } catch { copied = document.execCommand('copy') }
  title.textContent = copied ? 'Copied. Paste this into our chat.' : 'Press ⌘C to copy, then paste into our chat.'
})
update()
</script>
</html>
"""
original = {key: text for _, items in COPY for key, _, text, _ in items}
out = page.replace("SECTIONS", "\n".join(sections)).replace("ORIGINAL", json.dumps(original, ensure_ascii=False).replace("</", "<\\/"))
(root / "Copy.html").write_text(out)
print(len(original), "pieces of copy")
