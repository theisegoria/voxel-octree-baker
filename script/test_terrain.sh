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
# Terrain 1.3 distance bricks, read directly from the exporter-written fixture.
caves=Examples/Hollow.terrain
"$cli" recipe "$caves" --sdf --out "$out/hollow.svoproject"
"$cli" bake "$out/hollow.svoproject" --out "$out/hollow-replay.svo"
"$cli" bake "$caves" --sdf --out "$out/hollow.svo"
cmp "$out/hollow.svo" "$out/hollow-replay.svo"
"$cli" compare "$out/hollow.svoproject" --json > "$out/hollow.json"
"$cli" inspect "$out/hollow.svo" --json > "$out/hollow-inspection.json"
[[ "$(plutil -extract manifest_sha256 raw -o - "$out/hollow-inspection.json")" == "$(shasum -a 256 "$caves/manifest.json" | cut -d' ' -f1)" ]]
[[ "$(plutil -extract dense_brick_count raw -o - "$out/hollow-inspection.json")" == 15 ]]
[[ "$(plutil -extract occupied_cells raw -o - "$out/hollow.json")" == 51255 ]]
[[ "$(plutil -extract extra_cells raw -o - "$out/hollow.json")" == 0 ]]
[[ "$(plutil -extract missing_cells raw -o - "$out/hollow.json")" == 0 ]]
[[ "$("$cli" compare "$caves" --sdf --cell-cm 50 --json | plutil -extract occupied_cells raw -o - -)" == 410111 ]]
if "$cli" bake "$caves" --sdf --dig 1,1,5 --out "$out/rejected.svo" 2>/dev/null; then echo "Accepted a dig on distance bricks." >&2; exit 1; fi
# Cut the original distance field, then replay the embedded project with partitioning.
cuts=(--edit cut,40,14,24,2 --edit cut-box,49,18,30,2 --edit cut-capsule,33,13,29,49,18,31,1.2)
"$cli" recipe "$caves" --sdf "${cuts[@]}" --out "$out/carved.svoproject"
"$cli" bake "$caves" --sdf "${cuts[@]}" --out "$out/carved.svo"
"$cli" bake "$out/carved.svoproject" --partitioned --out "$out/carved-replay.svo"
cmp "$out/carved.svo" "$out/carved-replay.svo"
"$cli" compare "$out/carved.svoproject" --json > "$out/carved.json"
[[ "$(plutil -extract cut_count raw -o - "$out/carved.json")" == 3 ]]
[[ "$(plutil -extract removed_cells raw -o - "$out/carved.json")" == 295 ]]
[[ "$(plutil -extract occupied_cells raw -o - "$out/carved.json")" == 50960 ]]
[[ "$(plutil -extract extra_cells raw -o - "$out/carved.json")" == 0 ]]
[[ "$(plutil -extract missing_cells raw -o - "$out/carved.json")" == 0 ]]
for check in check stream; do "$out/$check" "$out/carved.svo"; done
# Partitioned columns and distance bricks write the one-pass bytes.
"$cli" bake "$bundle" --cell-cm 2 --dig 3,2,100 --out "$out/fine.svo"
"$cli" bake "$bundle" --cell-cm 2 --dig 3,2,100 --partitioned --out "$out/fine-partitioned.svo"
cmp "$out/fine.svo" "$out/fine-partitioned.svo"
"$cli" bake "$caves" --sdf --cell-cm 25 --out "$out/hollow-fine.svo"
"$cli" bake "$caves" --sdf --cell-cm 25 --partitioned --out "$out/hollow-fine-partitioned.svo"
cmp "$out/hollow-fine.svo" "$out/hollow-fine-partitioned.svo"
[[ "$("$cli" compare "$caves" --sdf --cell-cm 50 --partitioned --json | plutil -extract occupied_cells raw -o - -)" == 410111 ]]
# One centimetre is past the eight-million-leaf limit of the one-pass encoder.
if "$cli" bake "$bundle" --cell-cm 1 --dig 3,2,100 --out "$out/large.svo" 2>/dev/null; then echo "Baked 23 million leaves in one pass." >&2; exit 1; fi
"$cli" bake "$bundle" --cell-cm 1 --dig 3,2,100 --partitioned --out "$out/large.svo"
[[ "$("$cli" inspect "$out/large.svo" --json | plutil -extract voxels raw -o - -)" == 23000000 ]]
[[ "$("$cli" inspect "$out/large.svo" --json | plutil -extract removed_cells raw -o - -)" == 1000000 ]]
rm "$out/large.svo" "$out/hollow-fine.svo" "$out/hollow-fine-partitioned.svo" "$out/fine.svo" "$out/fine-partitioned.svo"
# The default import of the same bundle stays the combined mesh.
"$cli" bake "$caves" --out "$out/hollow-mesh.svo"
"$cli" bake "$caves/scene.gltf" --cell-cm 100 --out "$out/hollow-gltf.svo"
cmp "$out/hollow-mesh.svo" "$out/hollow-gltf.svo"
for check in check stream; do "$out/$check" "$out/hollow.svo"; done
