#!/bin/bash
# Regenerates the octree fixtures in iOS/Fixtures with the repository's own CLI.
# Set SVO_BAKE to an existing svo-bake binary to skip the build.
set -euo pipefail
cd "$(dirname "$0")/../.."
cli="${SVO_BAKE:-}"
if [ -z "$cli" ]; then
    swift build -c release -j 2 --product svo-bake
    cli="$(swift build -c release --show-bin-path)/svo-bake"
fi
out="$PWD/iOS/Fixtures"
mkdir -p "$out" build
work="$(mktemp -d "$PWD/build/ios-fixtures.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

# The aqueduct demo at 5 cm, SVOB version 1.
"$cli" bake Examples/Sample.svoproject --cell-cm 5 --out "$work/Aqueduct.svo"
# A one-metre solid cube at 5 cm as a version 2 stream, before and after a box cut.
"$cli" stream Examples/Cube.obj --solid --cell-cm 5 --out "$work/CubeLive.gen1.svo"
"$cli" stream Examples/Cube.obj --solid --cell-cm 5 --edit cut-box,0.5,0.5,0.5,0.2 \
    --previous "$work/CubeLive.gen1.svo" --out "$work/CubeLive.gen2.svo"
# The cube's surface at 1.25 cm: a depth-seven stream with one chunk per depth-five block.
"$cli" stream Examples/Cube.obj --cell-cm 1.25 --out "$work/CubeShell.svo"
# Version 1 bytes of each stream, used only for the hashes below.
for name in CubeLive.gen1 CubeLive.gen2 CubeShell; do
    "$cli" flatten "$work/$name.svo" --out "$work/$name.flat.svo"
done
for name in Aqueduct CubeLive.gen1 CubeLive.gen2 CubeShell; do
    size=$(stat -f %z "$work/$name.svo")
    if [ "$size" -ge 2097152 ]; then echo "$name.svo is $size bytes, over the 2 MiB fixture limit" >&2; exit 1; fi
    cp "$work/$name.svo" "$out/$name.svo"
done
(cd "$work" && shasum -a 256 Aqueduct.svo CubeLive.gen1.svo CubeLive.gen2.svo CubeShell.svo \
    CubeLive.gen1.flat.svo CubeLive.gen2.flat.svo CubeShell.flat.svo)
