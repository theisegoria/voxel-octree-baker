#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
[[ ! -L build && ! -L build/validation ]] || exit 1
df -Pk .
free="$(df -Pk . | awk 'NR==2 {print $4}')"
if (( free < 41943040 )); then echo "Less than 40 GiB free." >&2; exit 1; fi
mkdir -p build/validation
used="$(du -sk build/validation | cut -f1)"
if (( used+524288 >= 31457280 )); then echo "Insufficient evidence space." >&2; exit 1; fi
run="$(mktemp -d "$PWD/build/validation/solids.XXXXXXXX")"
out="$run/generated"
mkdir "$out"
echo "Evidence in $run"
{ df -Pk .; echo "Previous evidence $used KiB. Peak additional estimate under 512 MiB."; } >"$run/preflight.log"
finish() {
    local status=$? before after
    trap - EXIT
    before="$(du -sk "$run" | cut -f1)"
    if [[ -d "$out" && ! -L "$out" && ! -L "$run" && ! -L build/validation && ! -L build ]]; then
        if lsof +D "$out" > "$run/open.log" 2>&1 || [[ -s "$run/open.log" ]]; then
            echo "Output use uncertain. Kept $out." >> "$run/cleanup.log"
        elif [[ -z "$(find "$out" -type l -print -quit)" ]]; then
            find "$out" -depth -type f -delete
            find "$out" -depth -type d -empty -delete
            echo "Removed generated test reader and temporary bakes." >> "$run/cleanup.log"
        fi
    fi
    after="$(du -sk "$run" | cut -f1)"
    echo "Exit $status. Before $before KiB, after $after KiB." >>"$run/cleanup.log"
    exit "$status"
}
trap finish EXIT
if [[ -n "${1:-}" ]]; then
    cli="$1"
else
    swift build -c release -j 3 --product svo-bake
    cli="$(swift build -c release --show-bin-path)/svo-bake"
fi
args=(--solid --cell-cm 2 --edit cut,0.5,0.5,0.5,0.2)
"$cli" recipe Examples/Cube.obj "${args[@]}" --out "$out/cube.svoproject"
"$cli" bake "$out/cube.svoproject" --out "$out/replayed.svo"
"$cli" bake Examples/Cube.obj "${args[@]}" --out "$out/direct.svo"
cmp "$out/direct.svo" "$out/replayed.svo"
"$cli" compare "$out/cube.svoproject" --width 128 --json | tee "$run/comparison.json"
"$cli" bake Examples/Cube.obj --solid --cell-cm 2 --edit cut-capsule,0.42,0.44,0.5,0.58,0.56,0.5,0.2 --out "$out/capsule.svo"
base="$out/base.svoproject"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 1.5 --out "$base"
"$cli" bake "$base" --out "$out/plain.svo"
stroke=0.2,0.5,0.02,0.8,0.5,0.02,0.04
paint=(--edit "paint-capsule,$stroke,chalk" --edit "roughness-capsule,$stroke,32")
"$cli" repaint "$base" "${paint[@]}" --out "$out/paint.svo" --json | tee "$run/local.json"
"$cli" bake "$base" "${paint[@]}" --out "$out/full.svo"
cmp "$out/full.svo" "$out/paint.svo"
"$cli" edit-log "$base" --edit "paint-capsule,$stroke,chalk" --out "$out/test.svoedits"
"$cli" append "$base" "$out/test.svoedits" --expect-count 1 --edit "roughness-capsule,$stroke,32"
"$cli" inspect "$out/test.svoedits" --json > "$run/operations.json"
"$cli" replay "$base" "$out/test.svoedits" --expect-count 2 --out "$out/log.svo"
cmp "$out/full.svo" "$out/log.svo"
# Brick brushes: the checked-in distance brick, a version 2 log and its replay.
brush=(--edit add-brick,0.5,1.31,0.5,0.3,slate --edit cut-brick,0.8,0.2,1.0,0.28 --brick Examples/Knob.i16)
"$cli" bake "$base" "${brush[@]}" --out "$out/brick.svo"
"$cli" edit-log "$base" "${brush[@]}" --out "$out/brick.svoedits"
"$cli" replay "$base" "$out/brick.svoedits" --expect-count 2 --out "$out/brick-log.svo"
cmp "$out/brick.svo" "$out/brick-log.svo"
if cmp -s "$out/brick.svo" "$out/plain.svo"; then echo "The brick brush changed nothing." >&2; exit 1; fi
"$cli" inspect "$out/brick.svoedits" --json > "$run/brick-operations.json"
[[ "$(plutil -extract version raw -o - "$run/brick-operations.json")" == 2 ]]
[[ "$(plutil -extract version raw -o - "$run/operations.json")" == 1 ]]
[[ "$(stat -f %z "$out/brick.svoedits")" == 3720 ]]
before="$(shasum -a 256 "$out/test.svoedits")"
if "$cli" append "$base" "$out/test.svoedits" "${brush[@]}" 2>/dev/null; then echo "Appended a brick to a version 1 log." >&2; exit 1; fi
[[ "$(shasum -a 256 "$out/test.svoedits")" == "$before" ]]
# Partitioned solids and edit logs reproduce the single-pass bytes. The base cube is seven levels deep.
"$cli" bake "$base" --partitioned --out "$out/plain-partitioned.svo"
cmp "$out/plain.svo" "$out/plain-partitioned.svo"
"$cli" bake "$base" "${paint[@]}" --partitioned --out "$out/full-partitioned.svo"
cmp "$out/full.svo" "$out/full-partitioned.svo"
"$cli" bake "$base" "${brush[@]}" --edit cut-capsule,0.42,0.44,0.5,0.58,0.56,0.5,0.2 --out "$out/carved.svo"
"$cli" bake "$base" "${brush[@]}" --edit cut-capsule,0.42,0.44,0.5,0.58,0.56,0.5,0.2 --partitioned --out "$out/carved-partitioned.svo"
cmp "$out/carved.svo" "$out/carved-partitioned.svo"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 1.5 --partitioned --out "$out/partitioned.svoproject"
"$cli" replay "$out/partitioned.svoproject" "$out/brick.svoedits" --expect-count 2 --out "$out/brick-partitioned.svo"
cmp "$out/brick.svo" "$out/brick-partitioned.svo"
# A solid past the two-million-cell limit of the single pass, with a cut.
if "$cli" bake Examples/Cube.obj --solid --cell-cm 0.625 --out "$out/large.svo" 2>/dev/null; then echo "Baked four million cells in one pass." >&2; exit 1; fi
"$cli" bake Examples/Cube.obj --solid --cell-cm 0.625 --partitioned --out "$out/large.svo"
[[ "$("$cli" inspect "$out/large.svo" --json | plutil -extract voxels raw -o - -)" == 4173281 ]]
"$cli" bake Examples/Cube.obj --solid --cell-cm 0.625 --partitioned --edit cut,0.5,0.5,0.5,0.3 --out "$out/large-cut.svo"
[[ "$("$cli" compare Examples/Cube.obj --solid --cell-cm 0.625 --partitioned --edit cut,0.5,0.5,0.5,0.3 --width 64 --json | plutil -extract occupied_cells raw -o - -)" == "$("$cli" inspect "$out/large-cut.svo" --json | plutil -extract voxels raw -o - -)" ]]
(cd "$out"; shasum -a 256 *.svo *.svoedits) > "$run/hashes.log"
xcrun clang++ -std=c++23 -O2 -Wall -Wextra -Werror Tests/Runtime/solid.cpp -o "$out/solid"
"$out/solid" "$out/direct.svo" "$out/capsule.svo" "$out/plain.svo" "$out/paint.svo" | tee "$run/portable.log"

# An independent trilinear reference for the distance-brick cavity.
xcrun clang++ -std=c++23 -O2 -Wall -Wextra -Werror Tests/Runtime/brick.cpp -o "$out/brick-check"
"$out/brick-check" --write-brick "$out/octahedron.i16"
"$cli" bake Examples/Cube.obj --solid --cell-cm 2 --brick "$out/octahedron.i16" \
    --edit cut-brick,0.5,0.5,0.5,0.2 --out "$out/cavity.svo"
"$out/brick-check" "$out/cavity.svo" | tee "$run/brick-rays.log"
