#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
shasum -a 256 -c script/capture-bundle-1.0.sha256
configuration=${SVO_CONFIGURATION:-Debug}
case "$configuration" in
    Debug) package=debug ;;
    Release) package=release ;;
    *) echo 'SVO_CONFIGURATION must be Debug or Release.' >&2; exit 2 ;;
esac
swift test --no-parallel -c "$package" -j 2
swift build -c "$package" -j 2
cli="$(swift build -c "$package" --show-bin-path)/svo-bake"
version="$(awk -F '"' '/public static let version = /{print $2}' Sources/Kit/Studio.swift)"
test "$("$cli" --version)" = "svo-bake $version"
example="$PWD/Examples/Sample.svoproject"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
"$cli" demo --out "$work/Sample.svoproject"
cmp "$example" "$work/Sample.svoproject"
"$cli" inspect "$example"
./script/test_history.sh "$cli"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.svo"
test -s "$work/Baked.svo" || test -d "$work/Baked.svo"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/$configuration/Voxel Octree Baker.app"
# Compare the independent SwiftPM and Xcode products before launching the app.
"$cli" inspect "$example" > "$work/swiftpm.json"
"$app/Contents/MacOS/svo-bake" inspect "$example" > "$work/xcode.json"
cmp "$work/swiftpm.json" "$work/xcode.json"
open -n -g -a "$app" --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$work/Sample.svoproject"
for ((i=0;i<180;i++)); do
    if test -s "$work/render.txt" && test -s "$work/render.txt.pid"; then
        pid="$(cat "$work/render.txt.pid")"
        if ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/render.txt"
            grep -q 'Sample: Metal frame completed' "$work/render.txt"
            grep -Eq '^Ray viewport: [1-9][0-9]* pixels changed after orbiting\.$' "$work/render.txt"
            echo 'Verified test application exit.'
            exit 0
        fi
    fi
    sleep 0.5
done
echo 'Sample rendering or application shutdown timed out.' >&2
exit 1
