# Local benchmarks

Both gates measure the aqueduct surface build, exact SVOB file digest, bytes per occupied cell, and 128 × 128 depth comparisons against the triangle reference. The GPU gate uses the Metal surface backend. This single-shot command includes first-use costs. For warm medians see the [engine guide](Engine.md#metal-surface-voxelisation).

Run a Release build on the same Mac as previous runs. Each command appends to `.bench/history.jsonl` in the working directory. This directory is ignored by Git. Choose an empty destination directory name for the report.

```sh
swift build -c release --product svo-bake
cli="$(swift build -c release --show-bin-path)/svo-bake"
"$cli" bench --gate cpu
"$cli" bench --gate gpu
mkdir -p build
"$cli" bench report .bench/history.jsonl --out build/benchmark-board
```

Open `index.html` or `index.md` in the result directory. Both work offline. The HTML trend covers at most the last 30 values in each group. To combine tools, supply multiple JSONL paths or project directories after `bench report`. Use `--out other.jsonl` on a measurement to choose another history. Existing histories are validated before appending. Avoid putting personal or unrelated data in a history file.

## First use of Metal

Run the native CLI in a fresh process for each measurement. The default command uses the coverage library compiled into the Xcode binary. The second command compiles the same source at runtime for comparison.

```sh
svo-bake profile-surface --json
svo-bake profile-surface --source --samples 9 --json
```

The `library` field reports `embedded` for a successful native load, `source` for SwiftPM or explicit source testing, or `source-fallback` if the native library or pipeline could not load. The diagnostic performs one complete aqueduct surface bake followed by 1–101 warm bakes, nine by default. It checks each encoded snapshot against the first and compares the final bytes with a CPU bake. Encoding, hashing and parity checks are outside the timed regions. The command writes no benchmark history.

The persistent `bench --gate gpu` metric still times the first call to `Engine.grid`. It includes geometry preparation, device and command queue creation, library loading, pipeline creation, GPU work, synchronization and CPU merging. The existing threshold and timing boundary are unchanged.

### Local measurements

On one Apple M5 Mac, two independent Release CLI builds used the same 2 cm aqueduct, 47,468 candidates and 16,198 occupied cells. The first build used the earlier source path at revision `bec56ec`. The second embedded the kernel. Across 16 alternating pairs of fresh processes, after one discarded pair, the ordinary GPU gate's median went from **19.598 ms to 17.604 ms**. The newer executable was faster in 13 pairs. The median within-pair saving was **0.435 ms**. Device startup varied enough that the 10.2% difference between the two medians should not be treated as a guaranteed saving.

A second, separate 16-pair test compared both library paths within the newer executable. Each row below gives the median over independent launches. The warm row takes the median of each launch's nine warm bakes before comparing launches.

| Phase | Source (ms) | Embedded (ms) |
|---|---:|---:|
| Device and queue | 9.376 | 8.946 |
| Library and function | 0.333 | 0.033 |
| Pipeline | 0.285 | 0.329 |
| First complete surface | 12.527 | 11.748 |
| Warm surface | 1.167 | 1.155 |

Library loading improved in all 16 pairs. The first surface improved in 15, with a median paired saving of 0.259 ms. Warm results were mixed, with seven faster pairs. These are fresh launches using the existing OS caches. No system cache was cleared. A first installation, concurrent workloads and a different GPU can yield different results.

For a repeatable comparison in a source checkout, supply the actual native Release executable. The optional previous build must support the same benchmark. The script runs isolated copies in a temporary directory and compares their full SVOB SHA-256 digest.

```sh
python3 script/measure_startup.py /path/to/current/svo-bake --pairs 16
python3 script/measure_startup.py /path/to/current/svo-bake --before /path/to/prior/svo-bake
```

The extended native test compared CPU, embedded and source-compiled coverage on 1,000 seeded scenes with overlapping and reversed triangles. All occupancy, ordering and attribute bytes matched. The workload checked 3,057,564 candidates and 326,452 occupied cells. Three additional sheets touching a grid plane or offset by one Float32 step exercised 26,700 boundary checks. The tests also cross a dispatch batch boundary. These are small-scene checks, separate from the large-scene throughput target.

## Confirm a timing alert

Keep the original report and history. From the same clean revision, machine, build and gate, record four fresh runs in a **separate** file. Use a new folder for each investigation. This CPU example uses the executable selected above.

~~~sh
mkdir -p build
check=$(mktemp -d "$PWD/build/repeat.XXXXXXXX")
for trial in 1 2 3 4; do
  "$cli" bench --gate cpu --out "$check/repeats.jsonl" || break
done
"$cli" bench report .bench/history.jsonl --confirm-with "$check/repeats.jsonl" --out "$check/board" --fail-on-confirmed
~~~

The original alert still requires a change strictly worse than three noise units. To confirm it, all four fresh values must be worse by more than two units against the **same** five original clean samples. Repeated values never enter that baseline. `--fail-on-confirmed` also fails on incomplete evidence and immediate hash or acceptance-limit failures. `--fail-on-regression` keeps the original alert gate. Choose just one exit policy. A missing or stale repeat file cannot confirm a result.

The extra column reports each repeat. Independent noise can cancel an isolated spike. Repeating the same interference can confirm a false signal, and genuine changes can fail to reproduce. Keep the original alert visible when investigating.

## Interpreting the report

- Each row is scoped by the originating tool, local installation, hardware, OS, build configuration, gate, seed, metric, unit and direction. Seed zero denotes a deterministic fixture without a dedicated random seed. Histories never require a network connection.
- A random installation ID in `~/Library/Application Support/StudioBench/installation.txt` distinguishes similar Macs on the same configuration. The tools read no hardware serial number. Records contain the chip name, model identifier, memory size, OS, UTC time and Git revision when run at the matching repository root. That revision describes the checkout. Rebuild after edits to measure the intended code. Unknown revisions and dirty trees cannot supply baseline values.
- Copied records with the same run ID and metric count once. Conflicting copies are rejected. Separate runs in one millisecond have distinct IDs. A metric absent from the most recent run is marked missing. Use `--aliases names.json` with a JSON object mapping earlier metric names directly to their current names. Alias chains are rejected.
- An exact-byte metric compares the full SHA-256 against the last clean result. A numeric threshold violation is flagged immediately. Other numeric checks compare against the median of five prior clean results. The noise estimate is the larger of 1.4826 times the median absolute deviation and 1% of the absolute median. Worsening by more than three noise units flags a regression. The command writes the report before returning nonzero when `--fail-on-regression` is set and a regression is found.
- The [suite’s Swift reference experiment](https://github.com/theisegoria/studio-suite/blob/main/STUDIO_BENCH.md) uses seed 761 with a fixed generator and 100 histories of 50 observations. The initial rule flagged 13 of 4,500 steady samples at 1% variability and 339 at 5%. It detected all deterministic shifts of four estimated noise units. With measurement noise, it detected 69.78% and 80.02% of four-standard-deviation shifts. Confirm noisy alerts with four independent repeats against the original five-run baseline.

## Leaf attributes and checksums

`script/test_stream.sh` checks two candidate encodings in memory. The public SVOB layouts are unchanged. A palette stores distinct eight-byte attributes per chunk and a packed index per leaf. The run variant stores the starts and packed indices of consecutive equal attributes. Either variant keeps raw attributes when compression would make the chunk larger.

On one Apple silicon Mac, the C++20 check decoded every chunk and compared all bytes with the original. These file-size estimates include the unchanged nodes, directory and header. Random lookup times cover four million queries per scene in the same run and exclude storage I/O.

| Scene | Original file | Palette size | Run size | Raw ns/lookup | Palette ns/lookup | Run ns/lookup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Aqueduct | 162,712 B | 26.7% | 30.8% | 0.64 | 1.08 | 20.25 |
| Crater | 1,752,920 B | 18.5% | 18.8% | 1.94 | 3.40 | 5.28 |
| Carved cube | 4,774,896 B | 19.7% | 21.0% | 2.51 | 3.88 | 7.77 |

The palette cut simulated 4 MiB cache misses on the carved cube from 74,478 to 8,749. Every compressed variant slowed individual lookups on these scenes. The reader still uses raw attributes. Repeat with a less repetitive material library before choosing a storage format.

The version 2 reader now computes the same CRC-32 eight bytes at a time. The C++20 check compared 32,812 slices at all eight alignments with a bitwise implementation, then checked three files and loaded 11,624 live subtrees. On a single 4 MiB buffer the table measured 2.14 GB/s and the bitwise loop 0.154 GB/s. That difference measures checksum computation alone. A complete paged-reader comparison also needs file reads and cache misses.

## Source and scope

The CLI uses the same `studio.bench` schema 1 implementation in each independent repository. [StudioBench.swift](../Sources/Kit/StudioBench.swift) has SHA-256 `56038f34a992d909c4a6649537c5965c0761642c1e3f64079c0c1d63de462507`. [BenchMeasurements.swift](../Sources/Kit/BenchMeasurements.swift) contains the tool-specific fixture and metric list. Tests cover threshold direction, machine separation, clean-history selection, duplicates, missing and renamed metrics, deterministic reporting and malformed input. Longer validation suites remain separate from these quick runs.
