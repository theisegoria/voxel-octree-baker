#!/bin/bash
# Native cross-tool check. Use two local Release builds and a writable temporary folder.
set -euo pipefail
cd "$(dirname "$0")/.."
voxel="${1:-.build/release/svo-bake}"
terrain="${2:-../Terrain Studio}"
generator="${3:-$terrain/.build/release/terrain-studio}"
[[ -x "$voxel" && -x "$generator" ]] || { echo "Build both Release tools first." >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/terrain-region.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
clang++ -std=c++20 -O2 -ffp-contract=off -Wall -Wextra -Werror Tests/Runtime/terrain_region.cpp -o "$work/check"
"$generator" build --size 2049 --seed 19 --out "$work/Large.terrain" >/dev/null
"$generator" simulate "$terrain/Examples/Sample.terrainproject" --ticks 4 --rain-mm 4 --dig 1,50,67,100 \
    --out "$work/Edited.terrain" > "$work/rain.json"
"$generator" water-check "$work/Edited.terrain"
"$voxel" compare "$work/Edited.terrain" --partitioned --json > "$work/valley.json"
[[ "$(plutil -extract initial_water_litres raw "$work/valley.json")" == "$(plutil -extract waterL raw "$work/rain.json")" ]]

check_region() {
    local name="$1" bundle="$2" x="$3" z="$4" width="$5" cell="$6"
    shift 6
    local out="$work/$name"
    local options=(--region "$x,$z,$width" --cell-cm "$cell")
    if (( $# == 3 )); then options+=(--dig "$1,$2,$3"); fi
    "$voxel" recipe "$bundle" "${options[@]}" --out "$out.svoproject" >/dev/null
    "$voxel" bake "$out.svoproject" --out "$out.svo" >/dev/null
    "$voxel" bake "$bundle" "${options[@]}" --partitioned --out "$out-split.svo" >/dev/null
    cmp "$out.svo" "$out-split.svo"
    "$voxel" inspect "$out.svo" --json > "$out.json"
    [[ "$(plutil -extract manifest_sha256 raw "$out.json")" == "$(shasum -a 256 "$bundle/manifest.json" | cut -d' ' -f1)" ]]
    printf '%s: ' "$name"
    "$work/check" "$bundle" "$out.svo" "$(plutil -extract width raw "$bundle/manifest.json")" "$x" "$z" "$width" "$cell" "$@"
}

check_region Edge "$work/Large.terrain" 1921 1921 128 100 2000 2000 85
check_region Valley "$work/Edited.terrain" 18 35 64 50
check_region Fine Examples/Crater.terrain 2 1 3 5 3 2 30
"$voxel" stream "$work/Valley.svoproject" --out "$work/first.svo" >/dev/null
if "$voxel" stream "$work/Edited.terrain" --region 19,35,64 --cell-cm 50 --previous "$work/first.svo" --out "$work/changed.svo" 2>"$work/rejection"; then
    echo "Stream accepted a shifted region." >&2
    exit 1
fi
grep -q 'grid changed' "$work/rejection"
echo 'Water total, terrain identity, paired bakes and shifted-grid rejection passed.'
