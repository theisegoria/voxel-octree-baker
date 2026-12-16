#!/bin/bash
# Rebuild two static scenes and compare StudioKit with the C++ game reader.
# A fourth argument supplies a second Voxel CLI for byte-for-byte comparisons.
set -euo pipefail
cd "$(dirname "$0")/.."
voxel="${1:-.build/release/svo-bake}"
root="${2:-../Neural Light Studio}"
light="${3:-$root/.build/release/neural-light}"
alternate="${4:-}"
if (( $# > 4 )) || [[ -n "$alternate" && ( ! -x "$alternate" || "$alternate" -ef "$voxel" ) ]]; then
    echo "Usage: $0 [voxel-cli [lighting-repo [lighting-cli [second-voxel-cli]]]]" >&2
    echo "Use two distinct executable Voxel CLI paths for the parity check." >&2
    exit 2
fi
[[ -x "$voxel" && -x "$light" ]] || { echo "Build both release CLIs first." >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/voxel-light.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
clang++ -std=c++23 -O2 -ffp-contract=off -Wall -Wextra -Werror Tests/Runtime/irradiance.cpp -o "$work/check"
echo 'scene cm gains held matched normal_disagreements field_rel_MSE voxel_rel_MSE'
for scene in Screen Gallery; do
    mesh="$root/Examples/$scene.gltf"
    asset="$work/$scene"
    "$light" import "$mesh" --out "$asset.nlightproject" >/dev/null
    "$light" train "$asset.nlightproject" --out "$asset.nlight" >/dev/null
    "$light" sample "$asset.nlightproject" --cpu --out "$asset.f32" >/dev/null
    for cm in 10 5 2.5; do
        base="$asset-$cm"
        "$voxel" bake "$mesh" --cell-cm "$cm" --cpu --out "$base.svo" >/dev/null
        for gains in 1,1 0.1,2; do
            out="$base-$gains"
            options=(irradiance "$base.svo" --field "$asset.nlight" --reference "$asset.f32" --gains "$gains" --json)
            "$voxel" "${options[@]}" --out "$out" > "$out.json"
            if [[ -n "$alternate" ]]; then
                "$alternate" "${options[@]}" --out "$out-alt" > "$out-alt.json"
                for member in Scene.svo Scene.svolight Lighting.json; do
                    cmp "$out/$member" "$out-alt/$member"
                done
                cmp "$out.json" "$out-alt.json"
            fi
            result="$("$work/check" "$out" "$asset.nlight" --reference "$asset.f32" "${gains%,*}" "${gains#*,}")"
            # Compare the runtime against the actual file users receive.
            values=()
            for key in heldOut matched normalDisagreements field.relativeMSE voxel.relativeMSE; do
                # plutil's raw real numbers are rounded to six decimal places.
                values+=("$(plutil -extract "comparison.$key" xml1 -o - "$out/Lighting.json" |
                    sed -nE 's|^<([a-z]+)>([^<]+)</[^>]+>$|\2|p')")
            done
            awk -v observed="$result" -v expected="${values[*]}" 'BEGIN {
                if (split(observed,a) != 5 || split(expected,b) != 5 || a[1] != a[2] || a[2] < 1) exit 1
                for (i=1; i<=5; ++i) {
                    difference = a[i] - b[i]
                    if (difference > 1e-7 || difference < -1e-7) exit 1
                }
            }'
            echo "$scene $cm $gains $result"
        done
    done
done
if [[ -n "$alternate" ]]; then
    echo "All 12 lighting exports and JSON reports matched byte for byte." >&2
fi
