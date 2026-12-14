#!/bin/bash
# Compare the selected cut with two independent SVOB snapshots and a C++23 reader.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
if [[ $# -gt 1 ]]; then echo "Usage: $0 [path-to-svo-bake]" >&2; exit 2; fi
cli="$root/Command Line/svo-bake"
if [[ $# -eq 1 ]]; then cli="$1"
elif [[ ! -x "$cli" ]]; then cli="$(command -v svo-bake || true)"
fi
if [[ ! -x "$cli" ]]; then echo "Supply the path to svo-bake." >&2; exit 2; fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/svo-removed.XXXXXXXX")"
cleanup_removed_check() {
    if [[ "$scratch" == */svo-removed.???????? && -d "$scratch" && ! -L "$scratch" ]]; then
        rm -rf -- "$scratch"
    fi
}
trap cleanup_removed_check EXIT
clang++ -std=c++23 -O2 "$root/Tests/Runtime/removed.cpp" -o "$scratch/read"
source_mesh="$root/Examples/Cube.obj"
source_project="$root/Examples/StrokeReview.svoproject"
"$cli" bake "$source_mesh" --solid --cell-cm 4 --out "$scratch/before.svo"
"$cli" bake "$source_mesh" --solid --cell-cm 4 --edit cut,0.5,0.5,0.5,0.18 --out "$scratch/after.svo"
for step in 1 2; do
    "$cli" removed-cells "$source_project" --step "$step" --out "$scratch/$step.ply" --json
    "$cli" removed-cells "$source_project" --step "$step" --partitioned --out "$scratch/p$step.ply" --json
    cmp "$scratch/$step.ply" "$scratch/p$step.ply"
done
"$scratch/read" "$scratch/before.svo" "$scratch/after.svo" "$scratch/1.ply"
"$scratch/read" "$scratch/after.svo" "$scratch/after.svo" "$scratch/2.ply"
