#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
out="$(mktemp -d "$PWD/build/terrain.XXXXXXXX")"
if [[ -n "${1:-}" ]]; then
    cli="$1"
else
    swift build -j 3
    cli="$(swift build --show-bin-path)/svo-bake"
fi
bundle=Examples/Crater.terrain
flags=(--cell-cm 5 --dig 3,2,100)
"$cli" recipe "$bundle" "${flags[@]}" --out "$out/crater.svoproject"
"$cli" bake "$out/crater.svoproject" --out "$out/replay.svo"
"$cli" bake "$bundle" "${flags[@]}" --out "$out/direct.svo"
cmp "$out/direct.svo" "$out/replay.svo"
"$cli" compare "$out/crater.svoproject" --json > "$out/metrics.json"
"$cli" inspect "$out/direct.svo" --json > "$out/inspection.json"
[[ "$(plutil -extract manifest_sha256 raw -o - "$out/inspection.json")" == "$(shasum -a 256 "$bundle/manifest.json" | cut -d' ' -f1)" ]]
[[ "$(plutil -extract removed_ground_litres raw -o - "$out/metrics.json")" == 1000 ]]
[[ "$(plutil -extract removed_cells raw -o - "$out/metrics.json")" == 8000 ]]
[[ "$(plutil -extract occupied_cells raw -o - "$out/metrics.json")" == 184000 ]]
cat "$out/metrics.json"
for check in check stream; do
    xcrun clang++ -std=c++23 -Wall -Wextra -Werror -O2 "Tests/Runtime/$check.cpp" -o "$out/$check"
    "$out/$check" "$out/direct.svo"
done
