#!/bin/bash
# Xcode generates one Swift source in this target's derived files. Keep the
# SwiftPM fallback and the embedded metallib on the same kernel and math mode.
set -euo pipefail
source_file="$1"
destination="$2"
work="$(mktemp -d "${TMPDIR:-/tmp}/VoxelCoverage.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT

# The literal contains Metal only. Refuse an empty/unterminated or escaped
# literal rather than accidentally compiling different Swift and Metal text.
awk '
    /^    private static let kernel = """$/ { active=1; next }
    active && /^    """$/ { active=0; done=1; next }
    active {
        if (index($0,"\\") || ($0!="" && !sub(/^    /,""))) exit 1
        print
        count++
    }
    END { if (!done || active || count<10) exit 1 }
' "$source_file" >"$work/Coverage.metal"

# Safe disables unsafe floating point optimizations. Keep the normal single
# precision math functions selected by the existing runtime compiler.
xcrun --sdk macosx metal -target "air64-apple-macos${MACOSX_DEPLOYMENT_TARGET:-27.0}" \
    -fmetal-math-mode=safe -fmetal-math-fp32-functions=fast \
    -fmodules-cache-path="$work/Modules" "$work/Coverage.metal" -o "$work/Coverage.metallib"
test -s "$work/Coverage.metallib"
{
    printf 'enum EmbeddedCoverage { static let base64 = "'
    /usr/bin/base64 -i "$work/Coverage.metallib" | tr -d '\n'
    printf '" }\n'
} >"$destination"
