#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
out="$(mktemp -d "$PWD/build/solid.XXXXXXXX")"
if [[ -n "${1:-}" ]]; then
    cli="$1"
else
    swift build -j 3
    cli="$(swift build --show-bin-path)/svo-bake"
fi
args=(--solid --cell-cm 2 --edit cut,0.5,0.5,0.5,0.2)
"$cli" recipe Examples/Cube.obj "${args[@]}" --out "$out/cube.svoproject"
"$cli" bake "$out/cube.svoproject" --out "$out/replayed.svo"
"$cli" bake Examples/Cube.obj "${args[@]}" --out "$out/direct.svo"
cmp "$out/direct.svo" "$out/replayed.svo"
"$cli" compare "$out/cube.svoproject" --width 128 --json
xcrun clang++ -std=c++23 -O2 -Wall -Wextra -Werror Tests/Runtime/solid.cpp -o "$out/solid"
"$out/solid" "$out/direct.svo"
