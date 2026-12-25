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

## Partitioned file writer

One Apple silicon Mac ran the Release CLI from `b09b2fa` and the packed writer in alternating order. Each number is the median of five separate processes. Wall time includes startup, import, baking, spooling, file synchronization, validation and publication. Maximum resident set size comes from `/usr/bin/time -l` and includes file-backed pages. The comparison read the file after timing. All 25 pairs matched in SHA-256, byte count and the full `inspect --json` result.

| Scene | Occupied cells | Output bytes | Before (ms) | Packed (ms) | Before (MiB) | Packed (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Aqueduct | 307,056 | 3,232,464 | 62.12 | 31.39 | 20.5 | 14.4 |
| Solid cube | 8,120,601 | 74,851,912 | 868.88 | 312.01 | 169.7 | 35.8 |
| Carved tunnel | 3,278,901 | 30,104,816 | 422.44 | 214.53 | 77.9 | 22.5 |
| River excavation | 1,511,584 | 13,912,088 | 99.82 | 26.01 | 43.8 | 18.3 |
| Full valley | 22,752,544 | 208,339,040 | 1,849.46 | 355.59 | 446.2 | 74.2 |

Run `svo-bake bake` with each argument list below, adding `--partitioned --out <new-file.svo>`. The first three inputs ship with the baker. For the last two run `terrain-studio simulate Examples/Sample.terrainproject --ticks 4 --rain-mm 4 --save-session Wet.terrainsession --out Wet.terrain` from Terrain Studio's project root and pass the resulting bundle by path.

```text
Examples/Sample.svoproject --cell-cm 0.5
Examples/Cube.obj --solid --cell-cm 0.5
Examples/Hollow.terrain --sdf --cell-cm 25 --edit cut,40,14,24,2
Wet.terrain --cell-cm 50 --region 18,35,64 --excavate 50,67,6,145,bowl --dig 50,67,70 --excavate 54,69,4,25,flat
Wet.terrain --cell-cm 50
```

The writer builds a compact tree of child masks for each block, reserves siblings together and emits eight-byte words. It fills whole blocks below the lowest surviving rock surface in one pass. Partial blocks and blocks with a deep cut retain per-cell material checks. The final file is verified directly on a read-only mapping before the destination changes. These figures describe v1 file exports. Interactive previews, comparison and v2 conversion have separate memory costs.

## Large partitioned Metal bakes

On 24 December 2026 an Apple M5 with 24 GiB, macOS 27.3 and Swift 6.4.4 ran the previous and updated SwiftPM Release commands four times per backend. The earlier executable came from `bf16642`. The intervening `4b8a0e0` changed only the iPhone project. Each round reversed both build and backend order. The input was 30 nested cube shells at 1 cm. Wall time includes the process launch, bake, validation and file publication. The subsequent checksum and cleanup are outside the timer.

| Build | CPU median | Metal median | CPU median peak | Metal median peak |
| --- | ---: | ---: | ---: | ---: |
| Previous | 5.220 s | 6.120 s | 36.0 MiB | 121.5 MiB |
| Updated | 4.425 s | 2.895 s | 32.5 MiB | 76.5 MiB |

All 16 files matched at 96,132,060 cells, 1,024,304,864 bytes and SHA-256 `bbdb9f0969a6772e1e5986db9c3b48624770be8bac6331fcf1e2b986b4f7d171`. The updated Metal command took 53% less time than the earlier Metal command and 35% less than the updated CPU command. Peak figures are process memory footprints from `/usr/bin/time -l`. Results depend on scene coverage and machine load.

A separate instrumented run of the previous code measured 192,775,560 candidate tests in 185 batches. The GPU command timestamps totalled 118 ms. The host waited 218 ms for completion, including GPU execution, then spent 2,109 ms gathering results into arrays before applying them to blocks. The new writer reads the completed buffer by triangle segment and uses local Morton bits directly where there is no cut margin. Both backends now pack surface attributes once per clipped face. The 19,068-block stress case fell from 360 to 248 submissions with the same 3,537 CPU boundary checks.

To repeat, supply two independently built Release tools. Omit `--baseline` for a comparison across backends only. The default is one pair. The script keeps `timings.tsv`, the timing logs, checksums and input mesh. It verifies and removes each generated file before the next command.

```sh
./script/measure_partitioned.sh .build/release/svo-bake --pairs 4 --baseline /path/to/previous/svo-bake
```

## Engine export CPU comparison

On 23 December 2026 the input was the one-metre solid cube from `StudioBench.editCube()` at 5 cm, with 9,261 occupied cells in a 32³ grid. Each timed call opens the same in-memory SVOB 2 bytes, validates them and builds and checks the entire sidecar. The timer excludes the source bake, filesystem and result comparison. Both versions of the export code used `swiftc -O`, the same unoptimised StudioKit dependencies and the same process on an Apple M5 with 24 GiB, macOS 27.3 and Swift 6.4.4.

After a warm-up pair, 21 pairs alternated execution order per output. Every pair produced identical bytes. These are median elapsed times for this comparison only. The regular CPU gate times density from an already open source at factor four.

| Output | Earlier code (48a6d7d) | Updated | Faster pairs |
| --- | ---: | ---: | ---: |
| [Voxel distance](DENSITY.md), factor 2 | 12.51 ms | 5.43 ms | 21 / 21 |
| Occupancy, factor 4 | 7.75 ms | 2.70 ms | 21 / 21 |
| [Far-field boxes](FARFIELD.md), level 3, separate | 4.69 ms | 4.31 ms | 14 / 21 |

The far-field timings overlapped considerably. The earlier code ranged from 3.90 to 7.98 ms and the updated code from 2.62 to 7.15 ms. The main change here is that coarse traversal no longer materialises all occupied leaves. Measure larger production scenes separately. See the [partitioned bake comparison](Engine.md#small-cpu-comparison-23-december-2026) for separate measurements of the bake itself.

## Leaf attributes and checksums

`script/test_stream.sh` checks two candidate encodings in memory. The public SVOB layouts are unchanged. A palette stores distinct eight-byte attributes per chunk and a packed index per leaf. The run variant stores the starts and packed indices of consecutive equal attributes. Either variant keeps raw attributes when compression would make the chunk larger.

On one Apple silicon Mac, the C++20 check decoded every chunk and compared all bytes with the original. These file-size estimates include the unchanged nodes, directory and header. Random lookup times cover four million queries per scene in the same run and exclude storage I/O.

| Scene | Original file | Palette size | Run size | Raw ns/lookup | Palette ns/lookup | Run ns/lookup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Aqueduct | 162,712 B | 26.7% | 30.8% | 0.64 | 1.08 | 20.25 |
| Crater | 1,752,920 B | 18.5% | 18.8% | 1.94 | 3.40 | 5.28 |
| Carved cube | 4,774,896 B | 19.7% | 21.0% | 2.51 | 3.88 | 7.77 |

The palette cut simulated 4 MiB cache misses on the carved cube from 74,478 to 8,749. Every compressed variant slowed individual lookups on these scenes. The reader still uses raw attributes. A follow-up with `leaves --noise` uses the same 495,504-leaf carved cube as the stream test. Seed 20261219 replaces only the RGB bytes with an mt19937 field in memory. There were 489,251 distinct attributes. The check compares both decoders and individual lookups against that altered input. One Apple M5 run measured four million random leaf fetches and simulated two million uniform coordinate lookups.

| Scheme | Leaf bytes | 4 MiB misses | 16 MiB misses | 64 MiB misses | ns per fetch |
| --- | ---: | ---: | ---: | ---: | ---: |
| Raw | 3,964,032 | 74,478 | 8,749 | 8,749 | 4.119 |
| Palette | 3,964,032 | 74,478 | 8,749 | 8,749 | 3.351 |
| Runs | 3,964,032 | 74,478 | 8,749 | 8,749 | 3.107 |

Keep raw attributes. Both experiments fell back to raw for all 8,750 chunks, giving exactly the same bytes and misses. The timing spread in this single run therefore provides no evidence of a compression benefit. Highly varied RGB is a stress case. Real game materials can have intermediate repetition.

The version 2 reader now computes the same CRC-32 eight bytes at a time. The C++20 check compared 32,812 slices at all eight alignments with a bitwise implementation, then checked three files and loaded 11,624 live subtrees. On a single 4 MiB buffer the table measured 2.14 GB/s and the bitwise loop 0.154 GB/s. That difference measures checksum computation alone. The [carved cube check](Engine.md#rays-with-repeated-cache-eviction) includes file reads and cache misses for both layouts.

## Embedded glTF import

On 25 December, six pairs of decodes compared `ffa7d20` with `650065c` in one optimised Swift host process
on Apple silicon. The first reader alternated on each pair. The embedded scene was 3,178,399 bytes with two
instances of a 256 × 256 quad grid, totalling 262,144 triangles. Each grid used 66,049 positions and 32-bit indices.
Every transformed vertex, triangle order and colour matched on this unreflected scene.

| Operation | Previous median | New median |
|---|---:|---:|
| Decode the in-memory glTF and instantiate triangles | 17.387 ms | 5.986 ms |

The measurement excludes file I/O, voxelisation, rendering and verification. The
[reflection tests](receipts/2026-12-final.md#mirrored-gltf-on-25-december) check the separate correction to winding.

## Wavefront import

One Apple silicon Mac ran three pairs of Release CLI processes per mesh, alternating which reader ran first. Each process performed a complete partitioned CPU bake to a fresh file. These medians include parsing, voxelisation, validation and writing. The writer and intersection tests were held fixed for this comparison. All 18 output pairs had identical SHA-256 digests.

| Input | Cell edge (cm) | Previous (ms) | New (ms) | Previous peak RSS (MiB) | New peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|
| Trefoil | 1 | 289.22 | 199.44 | 27.75 | 26.14 |
| Double shells | 1 | 1209.01 | 728.37 | 65.44 | 56.75 |
| Layered sheets | 1 | 787.32 | 454.49 | 55.48 | 47.14 |
| Needles | 6.25 | 445.69 | 228.26 | 40.78 | 31.33 |
| Three woven knots, 995,328 triangles | 1 | 4784.79 | 1845.23 | 306.22 | 214.75 |
| S-11 rest mesh at 10× scale | 0.5 | 490.43 | 322.34 | 36.27 | 32.12 |

The S-11 measurement used a local adaptation of [FaceNinja](https://faceninja.net/) geometry under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The OBJ omitted textures, skinning and expressions. These six sources already contained triangles. Separate tests compare a concave outline with an independently triangulated reference across all starting vertices, windings and plane orientations.

## Complex surface coverage

Run the [geometry test](../script/test_geometry.py) from a source checkout with Python 3, a C++20 compiler and a Release CLI. The script generates original triangulated OBJ files in a temporary directory. The app and CLI require no Python setup.

```sh
swift build -j 3 -c release --product svo-bake
python3 script/test_geometry.py --large --metal > geometry.json
```

Omit `--metal` to run just the CPU and two coverage checks. Omit `--large` to skip the high-resolution Weave. Each surface is baked to a v1 file. A stand-alone C++ program walks the node table, clips each source triangle to grid slabs and marks cells in sparse tiles. It uses neither the production reader nor the intersection code. The script compares the counts with the [native coverage check](Engine.md#surface-coverage) and fails on missing or out-of-tolerance cells. The Metal option also compares each complete file by SHA-256.

| Mesh | Triangles | Cell edge (cm) | Reference cells | Missing before | Missing after | Boundary extras after |
|---|---:|---:|---:|---:|---:|---:|
| Corner, centroid on a grid vertex | 70,001 | 6.25 | 2,588,560 | 321 | 0 | 316 |
| Near, one vertex nudged by 1/16,384 cell | 70,001 | 6.25 | 2,522,686 | 97 | 0 | 67,506 |
| Mid, edge through a grid vertex | 70,001 | 6.25 | 2,993,838 | 309 | 0 | 246 |
| Needles, skew triangles with thin tips | 34,001 | 6.25 | 604,017 | 0 | 0 | 104 |
| Layers, five sheets 7 mm apart | 166,400 | 1 | 1,381,480 | 0 | 0 | 48 |
| Trefoil, corrugated tube | 46,080 | 1 | 907,482 | 0 | 0 | 103 |
| Pair, shells 3.1 mm apart | 184,320 | 1 | 2,094,148 | 0 | 0 | 185 |
| Weave, three corrugated knots | 995,328 | 1 | 2,763,984 | 0 | 0 | 265 |
| S-11, coarse | 62,498 | 1 | 365,501 | 0 | 0 | 38 |
| S-11, fine | 62,498 | 0.5 | 1,471,854 | 0 | 0 | 121 |

These local measurements cover 17,693,550 reference cells. No updated cell was outside tolerance. A second C++ pass shrank each cell by 10⁻⁸ cell widths on each side. It confirmed that all 97 earlier Near omissions penetrated the cell interior. Most of Near's extra cells are expected because the imposed shift is comparable to the baker's padding. Extra cells near a boundary can bridge a subcell gap. Choose smaller cells when the gap must stay open.

The two S-11 checks used the same local geometry as the import measurements and are separate from the eight generated scenes. The small [editor sample](../Examples/Weave.gltf) has 18,432 triangles and three embedded materials. A 2 cm bake covered 634,904 reference cells and added 76 boundary cells.

## Comparing interior camera views on 25 December 2026

In a view from inside a mesh, triangles can cross the plane through the camera while lying entirely
outside its field of view. The earlier comparison tested every pixel against each such triangle.
The new comparison checks the four side planes first and keeps the full pixel search for uncertain
cases. It also projects three vertices together without allocating arrays for each triangle.

Each time below is the median of five separate Release CLI runs after one warmup on the same
Apple silicon Mac running macOS 27.3. The baseline ran first. Times include process startup,
glTF import, the CPU surface bake, all requested views and JSON output. All reports matched
byte for byte, including depth errors and extra voxel hits. The exterior control barely changed.

| Scene | Cell | Pixels per view | `--view` argument | `f21df4b` | Updated |
|---|---:|---:|---|---:|---:|
| Weave, interior | 8 cm | 256 × 256 | `persp:0,0,0,0,0,1,55` | 221.9 ms | 106.2 ms |
| Weave, six axes and interior | 8 cm | 128 × 128 | `axes --view persp:0,0,0,0,0,1,55` | 214.4 ms | 170.2 ms |
| Weave, exterior | 8 cm | 128 × 128 | `persp:6,4,6,0,0,0,65` | 67.9 ms | 67.8 ms |
| Hollow, interior | 100 cm | 256 × 256 | `persp:32,10,32,32,10,33,65` | 158.3 ms | 122.7 ms |

```sh
svo-bake compare Examples/Weave.gltf --cell-cm 8 --width 256 --json --view persp:0,0,0,0,0,1,55
svo-bake compare Examples/Hollow.terrain/scene.gltf --cell-cm 100 --width 256 --json --view persp:32,10,32,32,10,33,65
```

A separate [regression test](../Tests/KitTests/ViewComparisonTests.swift) checked every pixel of a
17 × 17 view against 512 triangles at each of four fields of view. Across 591,872 ray tests, the
projected bounds retained every hit found by the exhaustive search.

## Opening saved octrees on 24 December 2026

On an Apple M5 with 24 GiB, macOS 27.3 and Swift 6.4.4, two optimised command-line readers opened the same five files in the same order. The baseline used `67c8c3e`. The second reader checked chunk ownership, used bitsets for coverage and called the existing portable CRC-32 routine. Each pair alternated which process ran first. After one discarded pair, the medians below cover eleven opens per reader. Timing starts immediately before `OctreeFile(contentsOf:)` and ends on return. It includes mapping, validation and any flattening. The file cache was warm.

| Fixture | Cells | Version | Earlier ms | Updated ms |
| --- | ---: | ---: | ---: | ---: |
| Cube with box cut | 495,504 | 1 | 1.661 | 1.722 |
| Cube with box cut | 495,504 | 2 | 19.387 | 8.382 |
| Crater | 184,000 | 1 | 0.453 | 0.485 |
| Crater | 184,000 | 2 | 6.570 | 2.190 |
| CubeShell | 38,402 | 2 | 2.153 | 0.901 |

Every open agreed on version, node and cell counts and occupied bounds. The two version 1 medians increased by 0.061 and 0.032 ms with the extra checks. The three version 2 opens were 2.31 to 3.00 times faster by median. These costs exclude GPU upload and drawing. Shifting the boundary between two chunks by one cell in the version 1 cube preserved the totals. The baseline accepted the file and the updated reader refused it.

## Saving the current ray preview

On the same Mac, the Release library baked a solid [cube](../Examples/Cube.obj) at 2.5 cm. Each of the two modes produced 68,921 cells and a 638,272-byte snapshot. Each round timed a fresh export, a save reusing the matching preview and two ways to open a measurement probe. The order reversed each round. After one warm-up, nine rounds contributed to each median. The comparison read each saved file back outside the timer. All 40 exports, including warm-ups, matched their preview byte for byte.

| Mode | Fresh export ms | Save preview ms | Probe from bytes ms | Probe from preview ms |
| --- | ---: | ---: | ---: | ---: |
| Single pass | 27.584 | 0.585 | 1.348 | 0.541 |
| Partitioned | 32.013 | 0.513 | 1.280 | 0.069 |

The first bake is still required. Preview reuse applies only when the document matches the validated snapshot. Writing over an existing stream also requires resolving its publication history. These times cover ordinary snapshot saves to a local file. Probe timings include scheduling and varied substantially across runs. The [verification record](receipts/2026-12-final.md) identifies the local inputs and logs.

## Source and scope

The CLI uses studio.bench schema 1 with a local two-gate parser. [StudioBench.swift](../Sources/Kit/StudioBench.swift) has SHA-256 `b4574f695ad89b39f3778345a151415494cb72101ba0fdf189b761bf3010a2df`. [BenchMeasurements.swift](../Sources/Kit/BenchMeasurements.swift) contains the tool-specific fixture and metric list. Tests cover threshold direction, machine separation, clean-history selection, duplicates, missing and renamed metrics, deterministic reporting and malformed input. Longer validation suites remain separate from these quick runs.

### Available gates

Only CPU and GPU are accepted. The standalone app and CLI ship without the SwiftPM history test target or a C++ test compiler. Running a build from the caller's working directory would execute an unrelated package outside a checkout. The parser therefore rejects `long` like any other unsupported gate. The opt-in `STUDIO_HISTORY_LONG=1 swift test -c release --filter projectHistoryReplay` and the [paged reader study](Engine.md#multi-subtree-cache) remain separate developer checks. Neither is included in a CPU timing.
