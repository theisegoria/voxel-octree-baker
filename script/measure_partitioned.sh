#!/bin/bash
# Run against a Release svo-bake. Validate a large streamed file without
# retaining two copies or holding the entire octree in the test process.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
cli="${1:?Supply the path to a Release svo-bake executable}"
shift
pairs=1
baseline=
usage() {
    echo "Usage: $0 <release-cli> [--pairs 1..9] [--baseline <earlier-cli>]" >&2
    exit 2
}
while (( $# )); do
    (( $# >= 2 )) || usage
    case "$1" in
        --pairs) [[ "$2" =~ ^[1-9]$ ]] || usage; pairs="$2" ;;
        --baseline) [[ -f "$2" && -x "$2" && ! "$2" -ef "$cli" ]] || usage; baseline="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[[ -f "$cli" && -x "$cli" && ! -L build && ! -L build/validation ]] || usage
export LC_ALL=C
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
printf 'pair\tbuild\tbackend\tseconds\tpeak_bytes\n' >"$run/timings.tsv"
measure() {
    local round="$1" build="$2" backend="$3" executable="$cli" name="$3"
    local leaves bytes digest seconds peak
    if [[ "$build" == baseline ]]; then
        executable="$baseline"
        name="baseline-$name"
    fi
    if (( round > 1 )); then name="$name-$round"; fi
    budget >>"$run/storage.log"
    /usr/bin/time -l "$executable" bake "$run/shells.obj" --partitioned "--$backend" --cell-cm 1 --out "$file" \
        >"$run/$name.log" 2>"$run/$name.time"
    leaves="$(od -An -tu4 -j20 -N4 "$file" | tr -d ' ')"
    bytes="$(stat -f %z "$file")"
    digest="$(shasum -a 256 "$file" | cut -d' ' -f1)"
    printf '%s\t%s\t%s\n' "$leaves" "$bytes" "$digest" >"$run/$name.tsv"
    echo "$name $(cat "$run/$name.tsv")"
    [[ "$leaves" == 96132060 && "$bytes" == 1024304864 ]]
    if [[ ! -e "$run/reference.tsv" ]]; then cp "$run/$name.tsv" "$run/reference.tsv"; fi
    cmp "$run/reference.tsv" "$run/$name.tsv"
    seconds="$(awk '$2=="real" {print $1}' "$run/$name.time")"
    peak="$(awk '/peak memory footprint/ {print $1}' "$run/$name.time")"
    [[ -n "$seconds" && -n "$peak" ]]
    printf '%s\t%s\t%s\t%s\t%s\n' "$round" "$build" "$backend" "$seconds" "$peak" | tee -a "$run/timings.tsv"
    cleanup
}
# Alternate both backend and build order. The digest and cleanup are outside
# the timed command, and only one output exists at a time.
for ((round=1; round<=pairs; round++)); do
    if (( round % 2 )); then
        backends=(cpu gpu)
        builds=(baseline current)
    else
        backends=(gpu cpu)
        builds=(current baseline)
    fi
    for build in "${builds[@]}"; do
        if [[ "$build" == baseline && -z "$baseline" ]]; then continue; fi
        for backend in "${backends[@]}"; do
            measure "$round" "$build" "$backend"
        done
    done
done
echo "CPU and Metal have identical cell counts, sizes and SHA-256 digests."
if (( pairs > 1 )); then
    python3 -B - "$run/timings.tsv" <<'PYTHON'
import csv, statistics, sys
with open(sys.argv[1]) as stream:
    rows = list(csv.DictReader(stream, delimiter='\t'))
for build, backend in sorted({(row["build"], row["backend"]) for row in rows}):
    group = [row for row in rows if (row["build"], row["backend"]) == (build, backend)]
    seconds = statistics.median(float(row["seconds"]) for row in group)
    peak = statistics.median(int(row["peak_bytes"]) for row in group)
    print(f"{build} {backend}, {len(group)} runs, median {seconds:.3f} s, median peak {peak / 2**20:.1f} MiB")
PYTHON
fi
