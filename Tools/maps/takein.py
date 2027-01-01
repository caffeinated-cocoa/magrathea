"""Moves verified packs from .build/packs into the app. Run with .build/streets-env/bin/python from the project folder."""
import collections, json, shutil, sys
from pathlib import Path
sys.path.insert(0, 'Tools'); sys.dont_write_bytecode = True
import cities
packs, app, meta = Path('.build/packs'), Path('App/Cities'), Path('Tools/cities')
done, old = Path('.build/packs-done'), Path('.build/packs-old')
key = lambda s: (tuple(s['points']), s['name'], s['district'], round(s['meters'], 1))
titles = {json.loads(p.read_text())['title']: p.stem for p in meta.glob('*.json')}
for f in sorted(packs.glob('*.streets')):
    if f.stem == 'StLouisMissouri': continue  # the same city as StLouis
    new = cities.decode(f.read_bytes()); own = [s for s in new if not s['district'].startswith('+')]
    here, note = app / f.name, packs / f'{f.stem}.json'
    problems = []
    if not all('places' in s for s in new): problems.append('streets without place counts')
    if here.exists():
        was = [s for s in cities.decode(here.read_bytes()) if not s['district'].startswith('+')]
        if collections.Counter(map(key, was)) != collections.Counter(map(key, own)): problems.append('streets changed')
    elif not note.exists(): problems.append('no metadata')
    else:
        m = json.loads(note.read_text()); w, s, e, n = m['bounds']; lat, lon = m['center']
        if m['id'] != f.stem: problems.append('wrong id')
        if titles.get(m['title'], m['id']) != m['id']: problems.append('title taken')
        if not (w <= lon <= e and s <= lat <= n): problems.append('center outside')
    if problems: print('SKIPPED', f.stem, ', '.join(problems)); continue
    if here.exists() and not (old / f.name).exists(): shutil.copy2(here, old / f.name)
    shutil.copy2(f, here)
    if note.exists(): shutil.copy2(note, meta / note.name); shutil.move(note, done / note.name)
    shutil.move(f, done / f.name)
    print('added', f.stem, len(own), '+', len(new) - len(own))
