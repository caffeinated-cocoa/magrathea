# extra.sh STATE-SLUG ID ...   Builds and surrounds a few cities added to a state's specification.
cd "$(dirname "$0")/../.."; export PYTHONDONTWRITEBYTECODE=1; P=.build/streets-env/bin/python
s=$1; shift
$P - $s $@ <<'X'
import json,sys
s,*ids=sys.argv[1:]
c=[x for x in json.load(open(f'.build/stage/{s}-spec.json')) if x['id'] in ids]
assert len(c)==len(ids),(ids,[x['id'] for x in c]); json.dump(c,open(f'.build/stage/{s}-extra.json','w'),ensure_ascii=False)
X
$P -u Tools/cities.py build .build/extracts-fix/$s.osm.pbf .build/stage/$s-extra.json && $P -u Tools/cities.py surround .build/extracts-fix/$s.osm.pbf $@
