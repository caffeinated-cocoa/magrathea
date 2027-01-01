# Unattended map builds

Copies of the scripts that built the city maps overnight, kept here so they're in Git. They ran from `.build` (`.build/stage`, `.build/stage-abroad`) and still use those paths.

- `abroad.py`: cities abroad. `fix.py`, `extra.sh`, `border.py`: US cities that were skipped, by location or across a state line.
- `takein.py`: checks finished maps and moves them into `App/Cities`. `tend.sh` runs it every five minutes.
- `next.sh`: builds the Mac app and its test together into `.build/next`.
- `plan.txt`: the list of cities.
