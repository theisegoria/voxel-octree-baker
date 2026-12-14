#!/bin/bash
# Run against a Release svo-bake. Validate a large streamed file without
# retaining two copies or holding the entire octree in the test process.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
cli="${1:?Supply the path to a Release svo-bake executable}"
[[ -x "$cli" && ! -L build && ! -L build/validation ]] || exit 1
mkdir -p build/validation
budget() {
    df -Pk .
    local free used
    free="$(df -Pk . | awk 'NR==2 {print $4}')"
    used="$(du -sk build/validation | cut -f1)"
    echo "Validation $used KiB, peak addition under 2.2 GiB."
    (( free >= 41943040 && used + 2306868 < 31457280 )) || {
        echo "Need 40 GiB free and space in build/validation for one output and its spools." >&2
        exit 1
    }
}
budget
run="$(mktemp -d "$PWD/build/validation/partitioned.XXXXXXXX")"
echo "Evidence in $run"
file="$run/generated.svo"
cleanup() {
    local before after
    [[ -d "$run" && ! -L "$run" && ! -L build && ! -L build/validation ]] || return 1
    [[ -f "$file" && ! -L "$file" ]] || return 0
    if lsof "$file" >"$run/open.log" 2>&1 || [[ -s "$run/open.log" ]]; then
        echo "Output still in use or use uncertain. Keeping $file." >>"$run/storage.log"
        return 1
    fi
    before="$(du -sk "$run" | cut -f1)"
    unlink "$file"
    after="$(du -sk "$run" | cut -f1)"
    echo "Removed generated.svo. Before $before KiB, after $after KiB." >>"$run/storage.log"
}
trap cleanup EXIT
# Thirty cube shells, 10 m on the outside, 10 cm between consecutive shells.
LC_ALL=C awk '
    $1 == "v" { ++nv; x[nv]=$2; y[nv]=$3; z[nv]=$4 }
    $1 == "f" { ++nf; for(j=2; j<=5; j++) vertex[nf,j]=$j }
    END {
        if (nv!=8 || nf!=6) exit 1
        for(s=0; s<30; s++) {
            lo=s*0.1; hi=10-lo
            for(i=1; i<=nv; i++)
                printf "v %.1f %.1f %.1f\n", x[i]?hi:lo, y[i]?hi:lo, z[i]?hi:lo
            for(i=1; i<=nf; i++) {
                printf "f"
                for(j=2; j<=5; j++) printf " %d", vertex[i,j]+s*nv
                printf "\n"
            }
        }
    }
' Examples/Cube.obj >"$run/shells.obj"
for path in cpu gpu; do
    budget >>"$run/storage.log"
    /usr/bin/time -l "$cli" bake "$run/shells.obj" --partitioned "--$path" --cell-cm 1 --out "$file" \
        >"$run/$path.log" 2>"$run/$path.time"
    leaves="$(od -An -tu4 -j20 -N4 "$file" | tr -d ' ')"
    bytes="$(stat -f %z "$file")"
    digest="$(shasum -a 256 "$file" | cut -d' ' -f1)"
    printf '%s\t%s\t%s\n' "$leaves" "$bytes" "$digest" >"$run/$path.tsv"
    echo "$path $(cat "$run/$path.tsv")"
    grep -E 'real|peak memory footprint' "$run/$path.time"
    [[ "$leaves" == 96132060 && "$bytes" == 1024304864 ]]
    cleanup
done
cmp "$run/cpu.tsv" "$run/gpu.tsv"
echo "CPU and Metal have identical cell counts, sizes and SHA-256 digests."
