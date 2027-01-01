#!/bin/zsh
# The city maps in App/Cities, which Git doesn't keep. Tools/packs.txt has their checksums.
# `zsh Tools/packs.sh get` downloads them, about 700 MB. `check` says whether they still match.
# After changing one, `zsh Tools/packs.sh` records it, and `zip` makes Build/Cities.zip for the release that `get` downloads.
set -eu
cd "$(dirname "$0")/.."
list=$PWD/Tools/packs.txt from=${MAPS:-https://github.com/caffeinated-cocoa/magrathea/releases/download/maps/Cities.zip}
mkdir -p App/Cities Build
case ${1:-} in
get)
    new=$(mktemp -d App/Cities/.new.XXXXXX)
    trap 'rm -rf $new' EXIT
    echo "Downloading the city maps, about 700 MB"
    curl -fL --progress-bar -o $new/Cities.zip $from
    unzip -q $new/Cities.zip -d $new
    (cd $new && shasum -a 256 -c --quiet $list)
    mv $new/*.streets App/Cities/
    echo "The city maps are ready";;
check) cd App/Cities; shasum -a 256 -c --quiet $list;;
zip)
    (cd App/Cities; shasum -a 256 -c --quiet $list)
    rm -f Build/Cities.zip
    # They're already compressed.
    (cd App/Cities; zip -0qX ../../Build/Cities.zip *.streets)
    (cd Tools; zip -qX ../Build/Cities.zip MAPS.txt)
    du -h Build/Cities.zip;;
"") cd App/Cities; shasum -a 256 *.streets > $list;;
*) echo "get, check or zip" >&2; exit 1;;
esac
