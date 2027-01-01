#!/bin/zsh
# Checks the running app on made-up photos, a part at a time: zsh Tools/smoke.sh [part ...] [--capture] [--all]
# With no part, runs all of them. `maps` reads only the maps that changed since they last passed; `maps --all` reads every one.
set -eu -o pipefail
cd "$(dirname "$0")/.."
zmodload zsh/datetime
# These need no window, so they don't wait for the screen.
quick=(fog library maps)
windowed=(far city clusters slider place viewer search places travel adventures welcome again stress1 stress2 stress3 stress4 stress5)
chosen=() flags=()
for word in "$@"; do
    case $word in
        --capture|--all) flags+=$word ;;
        # Too long for one part, so it comes in five.
        stress|--stress) chosen+=(stress{1..5}) ;;
        *)
            name=${word#--}
            if [[ $name != memory ]] && (( ! ${quick[(Ie)$name]} && ! ${windowed[(Ie)$name]} )); then
                echo "No part called $name. There are: $quick $windowed memory" >&2
                exit 2
            fi
            chosen+=$name ;;
    esac
done
(( $#chosen )) || chosen=($quick $windowed)

# Build only if the code has changed.
binary=.build/Smoke/MagratheaSmoke
stamp=$(stat -f '%N %m %z' Package.swift Tools/smoke.sh Tools/Smoke.swift Tools/FogCheck.swift App/*.swift Sources/**/*.swift | shasum)
mkdir -p .build/Smoke .build/logs
if [[ ! -x $binary || ! -f .build/Smoke.stamp || $(<.build/Smoke.stamp) != $stamp ]]; then
    started=$EPOCHREALTIME
    rm -f .build/Smoke.stamp $binary
    # Optimized, as the app is. Unoptimized, reading packed streets on several threads is some ten times slower.
    swift build -c release
    swiftc -O -swift-version 5 -I .build/release -I .build/checkouts/GRDB.swift/Sources/GRDBSQLite \
        -L .build/release -lMagratheaKit -lsqlite3 \
        $(ls App/*.swift | grep -vE "/(MagratheaApp|PhotoLibrary|Home|About)\.swift") \
        Tools/Smoke.swift Tools/FogCheck.swift -o $binary
    echo $stamp > .build/Smoke.stamp
    printf 'Built in %.0f s\n' $(( EPOCHREALTIME - started ))
fi
# The test's own folder stands in for the app's resources. Clones take no time to make.
rm -f .build/Smoke/*.(json|bin|streets)(N)
cp -c App/{Cities,Landmarks,LandmarkNames}.json App/{Zones,PlaceNames}.bin App/Cities/*.streets .build/Smoke/
# A change to what reads maps means reading them all again.
export MAPS_READER=$(cat App/City.swift Sources/MagratheaKit/{StreetPack,Streets}.swift | shasum | cut -c -40)

summary=() failures=()
for part in $chosen; do
    echo "== $part"
    log=.build/logs/$part.log
    run=($binary --$part $flags)
    rm -f .build/logs/started
    started=$EPOCHREALTIME
    if [[ $part == memory ]] || (( ${windowed[(Ie)$part]} )); then
        # MapKit draws nothing while the display sleeps.
        caffeinate -u -t 2
        # Its time starts once it has the screen.
        run=(zsh Tools/screen.sh zsh -c 'zmodload zsh/datetime; echo $EPOCHREALTIME > .build/logs/started; exec "$@"' $part caffeinate -d $run)
    fi
    code=0
    $run 2>&1 | tee $log || code=$?
    [[ -f .build/logs/started ]] && started=$(<.build/logs/started)
    seconds=$(( EPOCHREALTIME - started ))
    cycles=$(grep -c 'AttributeGraph: cycle detected' "$log" || true)
    if (( code == 0 )) && grep -qx PASSED $log; then
        result=passed
    else
        result=FAILED
        why=$(grep -E '^FAILED|Fatal error|^Stopped' $log | head -5 || true)
        [[ -n $why ]] || why="Ended with status $code and no message."
        # What the line that failed was checking.
        if [[ $why =~ 'Smoke\.swift:([0-9]+)' ]]; then why+=$'\n'"$(sed -n "${match[1]}p" Tools/Smoke.swift | sed 's/^ */    /')"; fi
        failures+="$part: $why"$'\n'"    All it printed is in $log"
    fi
    summary+="$(printf '%-9s %6.1f s  %3d cycles  %s' "$part" "$seconds" "$cycles" "$result")"
done

echo
print -l -- $summary
if (( $#failures )); then
    echo
    print -l -- $failures
    exit 1
fi
