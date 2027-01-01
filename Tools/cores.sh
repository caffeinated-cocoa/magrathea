#!/bin/zsh
# See cores.swift.
set -e
cd "$(dirname "$0")/.."
mkdir -p .build/tools
swift build -c release > /dev/null
swiftc -O -swift-version 5 -I .build/release -I .build/checkouts/GRDB.swift/Sources/GRDBSQLite -L .build/release -lMagratheaKit -lsqlite3 Tools/cores.swift -o .build/tools/cores
.build/tools/cores
