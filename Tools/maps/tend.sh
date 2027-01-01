# Adds finished maps to the app folder until enough progress is made or something needs a look.
cd "$(dirname "$0")/../.."; export PYTHONDONTWRITEBYTECODE=1
P=.build/streets-env/bin/python
bad() { cat .build/stage/states.log .build/stage-abroad/abroad.log | grep -c "stopped\|couldn't be\|Less than\|less than" }
start=$(bad); began=$SECONDS
while true; do
  sleep 300
  $P .build/takein.py > .build/takein.log 2>&1; .build/tools/cores > /dev/null 2>&1; $P Tools/cities.py index > /dev/null 2>&1
  $P Tools/cities.py check 2>&1 | tail -1 > .build/check.log
  [ "$(bad)" != "$start" ] && { echo "Needs a look"; break }
  grep -q "^0 with" .build/check.log || { echo "Check failed"; $P Tools/cities.py check | head; break }
  grep -v "^added" .build/takein.log | grep -q . && { echo "Take-in"; grep -v "^added" .build/takein.log | head; break }
  pgrep -f "states.py|abroad.py" >/dev/null || { echo "All runs ended"; break }
  [ $((SECONDS - began)) -gt ${1:-5400} ] && { echo "Regular check"; break }
done
$P Tools/cities.py index | tail -1; cat .build/check.log; tail -12 .build/stage/states.log; grep -v "left out" .build/stage-abroad/abroad.log | tail -30
grep -h "skipped$\|no unamb\|missing" .build/stage/log-*.txt | sort -u | cut -c1-160
df -h / | tail -1 | awk '{print $4}'; date; pgrep -f ".build/unlocked" >/dev/null && echo "still locked"
