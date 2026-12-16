#!/bin/bash
# Run from the source tree or the expanded Mac release. No app or GPU is needed.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
if [[ $# -gt 1 ]]; then echo "Usage: $0 [path-to-svo-bake]" >&2; exit 2; fi
cli="$root/Command Line/svo-bake"
if [[ $# -eq 1 ]]; then cli="$1"
elif [[ ! -x "$cli" ]]; then cli="$(command -v svo-bake || true)"
fi
if [[ ! -x "$cli" ]]; then echo "Supply the path to svo-bake." >&2; exit 2; fi
work="$(mktemp -d "${TMPDIR:-/tmp}/svo-world.XXXXXXXX")"
cleanup_world_check() {
    if [[ "$work" == */svo-world.???????? && -d "$work" && ! -L "$work" ]]; then
        rm -f -- "$work/world"
        for name in near far crater cave shell base cut; do
            rm -f -- "$work/$name.svo" "$work/$name.v2.svo"
        done
        rmdir "$work" 2>/dev/null || true
    fi
}
trap cleanup_world_check EXIT
clang++ -std=c++20 -O2 -ffp-contract=off -Wall -Wextra -Werror "$root/Tests/Runtime/world.cpp" -o "$work/world"
compare_pair() {
    local name="$1"
    shift
    "$cli" bake "$@" --cpu --out "$work/$name.svo" >/dev/null
    "$cli" stream "$@" --cpu --out "$work/$name.v2.svo" >/dev/null
    if [[ "$name" == far ]]; then
        "$work/world" "$work/$name.svo" "$work/$name.v2.svo" --range-study
    else
        "$work/world" "$work/$name.svo" "$work/$name.v2.svo"
    fi
}
compare_pair near "$root/Examples/Grazing.obj" --cell-cm 25
compare_pair far "$root/Examples/Grazing.obj" --cell-cm 1
compare_pair crater "$root/Examples/Crater.terrain" --region 2,1,3 --dig 3,2,30 --cell-cm 5
compare_pair cave "$root/Examples/Hollow.terrain" --sdf --edit cut,40,14,24,2
compare_pair shell "$root/Examples/Cube.obj" --cell-cm 1.25
"$work/world" "$work/shell.svo" "$work/shell.v2.svo" --stress
compare_pair base "$root/Examples/Cube.obj" --solid --cell-cm 5
cut=("$root/Examples/Cube.obj" --solid --cell-cm 5 --edit cut-box,0.5,0.5,0.5,0.2 --cpu)
"$cli" bake "${cut[@]}" --out "$work/cut.svo" >/dev/null
"$cli" stream "${cut[@]}" --previous "$work/base.v2.svo" --out "$work/cut.v2.svo" >/dev/null
"$work/world" "$work/cut.svo" "$work/cut.v2.svo"
"$work/world" "$work/cut.svo" "$work/cut.v2.svo" --cavity
