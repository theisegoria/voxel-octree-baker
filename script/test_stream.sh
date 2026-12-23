#!/bin/bash
# Check the optional SVOB version 2 stream against version 1 with the portable reader.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
out="$(mktemp -d "$PWD/build/stream.XXXXXXXX")"
if [[ -n "${1:-}" ]]; then
    cli="$1"
else
    swift build -j 3
    cli="$(swift build --show-bin-path)/svo-bake"
fi
flags=(--solid --cell-cm 1.25)
cut=(--edit cut-box,0.5,0.5,0.5,0.2)
"$cli" bake Examples/Cube.obj "${flags[@]}" --out "$out/base.svo"
"$cli" bake Examples/Cube.obj "${flags[@]}" "${cut[@]}" --out "$out/cut.svo"
"$cli" stream Examples/Cube.obj "${flags[@]}" --json --out "$out/live.svo" > "$out/first.json"
"$cli" stream Examples/Cube.obj "${flags[@]}" "${cut[@]}" --previous "$out/live.svo" --json --out "$out/next.svo" > "$out/second.json"
[[ "$(plutil -extract generation raw -o - "$out/first.json")" == 1 ]]
[[ "$(plutil -extract generation raw -o - "$out/second.json")" == 2 ]]
[[ "$(plutil -extract emptied_at_generation raw -o - "$out/second.json")" -gt 0 ]]
"$cli" flatten "$out/live.svo" --out "$out/flat-base.svo"
"$cli" flatten "$out/next.svo" --out "$out/flat-cut.svo"
cmp "$out/base.svo" "$out/flat-base.svo"
cmp "$out/cut.svo" "$out/flat-cut.svo"
# An unchanged scene republishes the same bytes.
"$cli" stream Examples/Cube.obj "${flags[@]}" "${cut[@]}" --previous "$out/next.svo" --out "$out/same.svo" > /dev/null
cmp "$out/next.svo" "$out/same.svo"
"$cli" bake Examples/Crater.terrain --cell-cm 5 --dig 3,2,100 --out "$out/crater.svo"
"$cli" stream Examples/Crater.terrain --cell-cm 5 --dig 3,2,100 --out "$out/crater-stream.svo" > /dev/null
"$cli" demo --out "$out/demo.svo"
"$cli" stream "$out/demo.svo" --out "$out/demo-stream.svo" > /dev/null
cat "$out/second.json"
xcrun clang++ -std=c++23 -Wall -Wextra -Werror -O2 Tests/Runtime/chunks.cpp -o "$out/chunks"
"$out/chunks" "$out/crater.svo" "$out/crater-stream.svo"
"$out/chunks" "$out/demo.svo" "$out/demo-stream.svo"
"$out/chunks" "$out/cut.svo" "$out/next.svo"
"$out/chunks" "$out/base.svo" "$out/live.svo" "$out/cut.svo" "$out/next.svo"
# The multi-subtree reader, rays with empty-space skipping, and version 2 read without flattening.
xcrun clang++ -std=c++23 -Wall -Wextra -Werror -O2 Tests/Runtime/paged.cpp -o "$out/paged"
"$out/paged" "$out/crater.svo" "$out/crater-stream.svo"
"$out/paged" "$out/demo.svo" "$out/demo-stream.svo"
# The rename above left the second generation at live.svo.
"$out/paged" "$out/cut.svo" "$out/live.svo"
"$out/paged" --miss-rays "$out/cut.svo" "$out/live.svo"
# The outer surface hides the cut. Interior samples must distinguish these files.
if "$out/paged" --miss-rays "$out/base.svo" "$out/live.svo" > /dev/null; then
    echo "Accepted mismatched v1 and v2 interiors." >&2
    exit 1
else
    status=$?
    [[ "$status" == 1 ]] || exit "$status"
fi
"$out/paged" "$out/base.svo"
# The iPhone bridge includes the same reader under C++20. Check the older
# dialect too, including CRCs on live chunks and byte-for-byte leaf decoding.
xcrun clang++ -std=c++20 -Wall -Wextra -Werror -O2 Tests/Runtime/crc.cpp -o "$out/crc"
"$out/crc" "$out/demo.svo" "$out/crater-stream.svo" "$out/live.svo"
xcrun clang++ -std=c++20 -Wall -Wextra -Werror -O2 Tests/Runtime/leaves.cpp -o "$out/leaves"
"$out/leaves" "$out/demo.svo" "$out/crater.svo" "$out/cut.svo"
"$out/leaves" --noise "$out/cut.svo"
