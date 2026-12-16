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

# Resume at the exact snapshot tick. An ordinary point between two overlapping
# brushes must drain standing water at most once per positive column change.
sample="$terrain/Examples/Sample.terrainproject"
"$generator" simulate "$sample" --ticks 4 --rain-mm 4 --save-session "$work/Wet.terrainsession" \
    --out "$work/Wet.terrain" > "$work/start.json"
map=("$work/Wet.terrain" --region 18,35,64 --cell-cm 50)
edits=(--excavate 50,67,6,145,bowl --dig 50,67,70 --excavate 54,69,4,25,flat)
"$voxel" recipe "${map[@]}" "${edits[@]}" --out "$work/Pit.svoproject" >/dev/null
"$voxel" digs "$work/Pit.svoproject" --json > "$work/plan.json"
"$voxel" digs "$work/Pit.svoproject" > "$work/cuts.txt"
"$voxel" compare "$work/Pit.svoproject" --json > "$work/pit.json"
"$voxel" bake "$work/Pit.svoproject" --out "$work/Pit.svo" >/dev/null
"$voxel" bake "${map[@]}" "${edits[@]}" --partitioned --out "$work/Split.svo" >/dev/null
cmp "$work/Pit.svo" "$work/Split.svo"

cuts=()
while read -r flag values; do
    [[ "$flag" == --dig && "$values" =~ ^4,[0-9]+,[0-9]+,[0-9]+$ ]]
    cuts+=("$flag" "$values")
done < "$work/cuts.txt"
[[ "${#cuts[@]}" == 326 ]]
"$generator" simulate "$sample" --ticks 4 --resume "$work/Wet.terrainsession" "${cuts[@]}" \
    --out "$work/Replay.terrain" > "$work/replay.json"
read_value() { plutil -extract "$2" raw "$work/$1.json"; }
[[ "$(read_value plan dig_count)" == "$(read_value replay digs)" ]]
[[ "$(read_value plan removed_ground_litres)" == "$(read_value replay excavatedL)" ]]
[[ "$(read_value plan drained_water_litres)" == "$(read_value replay drainedWaterL)" ]]
[[ "$(read_value replay waterL)" == "$(( $(read_value start waterL) - $(read_value plan drained_water_litres) ))" ]]
for key in changed_columns removed_ground_litres removed_sediment_litres removed_soil_litres \
           removed_bedrock_litres drained_water_litres removed_cells; do
    [[ "$(read_value plan "$key")" == "$(read_value pit "$key")" ]]
done
[[ "$(read_value pit remaining_water_litres)" == "$(( $(read_value pit initial_water_litres) - $(read_value replay drainedWaterL) ))" ]]
printf 'After %s digs at tick 4, %s L ground and %s L water removed. ' \
    "$(read_value replay digs)" "$(read_value replay excavatedL)" "$(read_value replay drainedWaterL)"
"$work/check" "$work/Replay.terrain" "$work/Pit.svo" 257 18 35 64 50
"$voxel" bake "$work/Replay.terrain" --region 18,35,64 --cell-cm 50 --out "$work/Replay.svo" >/dev/null
# The 128-byte headers name distinct source manifests. Every payload byte
# (topology, leaves and chunk directory) must match.
cmp "$work/Pit.svo" "$work/Replay.svo" 128 128
echo 'Terrain session replay and voxel payload match.'
