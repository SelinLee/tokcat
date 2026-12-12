#!/bin/bash
# Run from any directory. Optional arguments select one or more benchmarks.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/tokcat-benchmark.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT

if [[ -n "${TOKCAT_PRODUCTS_PATH:-}" ]]; then
    products="$TOKCAT_PRODUCTS_PATH"
else
    swift build -c release --target TokcatKit --scratch-path "$work/build"
    products="$work/build/release"
fi
if [[ -f "$products/TokcatKit.o" ]]; then
    modules="$products"
    objects=("$products/TokcatKit.o")
else
    modules="$products/Modules"
    objects=("$products"/TokcatKit.build/*.swift.o)
fi
swiftc -O -I "$modules" "${objects[@]}" -lsqlite3 -framework IOKit "$here/monitor.swift" -o "$work/monitor"
"$work/monitor" "$@"
