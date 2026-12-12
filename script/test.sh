#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swift test -j 3
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
example="$PWD/Examples/Sample.svoproject"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
"$cli" demo --out "$work/Sample.svoproject"
cmp "$example" "$work/Sample.svoproject"
"$cli" inspect "$example"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.svo"
test -s "$work/Baked.svo" || test -d "$work/Baked.svo"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/Debug/Voxel Octree Baker.app"
open -n -g --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$app" "$example"
for ((i=0;i<120;i++)); do
    if test -s "$work/render.txt"; then
        cat "$work/render.txt"
        grep -q 'Sample: Metal frame completed' "$work/render.txt"
        exit 0
    fi
    sleep 0.5
done
echo 'No Metal frame received from the sample document.' >&2
exit 1
