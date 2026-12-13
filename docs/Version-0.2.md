# Voxel Octree Baker 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `svo-bake` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Accelerate baking and edit solid volumes

The [current baker](Engine.md) builds a conservative surface shell on the CPU, sorts Morton keys and writes SVOB v1. The SwiftUI app already opens `.svoproject` and previews validated octrees with Metal. Keep that viewer alongside `svo-bake`. Existing imported `.svo` assets remain read-only. The C++23 readers in `Runtime/svo.hpp` and `Runtime/svo_stream.hpp` and the Metal caster need common fixtures before changing any layout.

### 0.2-P0-1 · Metal voxelisation

**Implemented preview.** The [Metal bake comparison](Engine.md#metal-surface-voxelisation) covers all 1,000 seeded scenes, two timings and exact bytes. CPU attributes and boundary checks remain part of the algorithm. The CPU remains the default after the smaller fixture ran faster there. Large partitioned scenes remain open.

Port the triangle–box test in `Geometry.swift` to a compute kernel. Reuse arithmetic order and the CPU’s last-source-triangle rule. Dispatch small triangles individually and large ones by triangle and tile. Feed Morton records to the existing deterministic merge. Start with CPU attribute generation and enable GPU attributes only after parity. Keep bake-path metadata in the comparison report for v1 so changing backend alone cannot change file bytes.

- Compare occupancy on procedural scenes and 1,000 seeded triangle soups. Require exact equality to promote Metal to the default and keep `--cpu` for reference. An experimental fallback may differ only inside the conservative epsilon band and by fewer than one voxel per million. Report any mismatch and retain CPU as default.
- For equal sets require byte-identical canonical bakes. Check individual GPU attributes within one code value and retain CPU attributes if needed for exact files. Measure time and speedup on the aqueduct, a small room and a scene near 100 million voxels. Large-scene testing first needs partitioned processing beyond the current two-million-cell and 75-million-candidate limits. Mark the gate blocked until that exists.

### 0.2-P0-2 · Solid interiors and local edits

**Implemented preview.** [Solid authoring](SVO_FORMAT.md) supports CPU fill, ordered sphere and cube edits, amber paint, a saved source project and SVOB v1 snapshots. The v2 streaming layout, copy-on-write commits, standalone edit log, additional shapes and host integration below remain proposed.

Build this on validated subtree chunks. The CPU path must work independently of P0-1. Specify `SVO_FORMAT.md` for SVOB v2 with a solid flag, per-mesh interior materials, chunk versions and explicitly empty entries. Fill closed meshes by parity on one axis and use a darkened base colour as the initial interior material. Detect open meshes and retain surface-only mode. Explain how to rebake an unsupported v1, open or shared-subtree asset before editing.

Add or subtract spheres, boxes, capsules and small signed distance bricks. Support attribute painting. Restrict conservative tests to affected Morton ranges, derive exposed attributes from the interior material and shape normals, then rebuild touched subtrees and ancestor aggregates. Publish copy-on-write chunk versions at a host-selected boundary. Report removed voxels so the host can handle debris.

Define append-only `.svoedits` with `SVOE` magic, version, sequence, operation, Float64 shape parameters, material and expected target CRC. Reject missing records and base mismatches. Replay must produce identical output bytes.

- Subtract a sphere from a solid cube and compare 100,000 analytic rays. Allow at most a voxel diagonal of hit-distance error and no passage through solid regions.
- Verify untouched subtree bytes, boundary edits, a fully emptied chunk and restoration by addition. Confirm readers see either the complete old or complete new version. Measure 0.5, 1 and 2 m radii at the default 2 cm cell size on CPU and, when available, GPU.

### 0.2-P1-1 · Terrain bundle import

**Implemented preview.** [Direct terrain columns](Engine.md#direct-terrain-columns) and [SVOB provenance](SVO_FORMAT.md#optional-terrain-provenance) support ground rasters from v1.0 through v1.2, protected top-down cuts, a saved project and exhaustive comparisons. The current exporter has no material index or volume bricks. Those extensions and host-side water and scatter updates remain outside this preview.

The existing importer accepts OBJ, embedded glTF and SVOB. Add a direct column reader after P0-2, using the published terrain bundle and deformation contracts. Validate the manifest and record its hash. For v1 read `height.u16`, `bedrock.u16`, `soil.u16` and `sediment.u16` in centimetres. Define an explicit stratum-to-material mapping when no index exists. Fill from bedrock upward and optionally apply documented `volume/` bricks. Translate a top-down dig into an equivalent voxel edit. Leave under-overhang digging outside the contract.

Check every column to half a voxel of the source height, verify each depth’s material and reproduce the reference crater volume within one voxel layer per column. Test using redistributable fixtures without a sibling checkout.

## Shared suite work

Define the three contracts first in a proposed `studio-suite` package with a C99 header, Swift utilities and conformance vectors. Pin each imported file by version and SHA-256. Test the vendored vectors here so this project can build independently. The work below is part of this tool’s 0.2 scope.

### 0.2-S1 · Local live link

Send `svo` and `svoedits` for validated `.svo` and `.svoedits` as presentation data. Validate the base CRC and sequence before accepting an edit stream. Add **Send to Game**, a channel picker, the last acknowledgement and optional send-on-save with a 500 ms debounce. Expose `svo-bake link send <asset> --channel <name>`. Use a watched `StudioLink/<channel>` folder in per-user Application Support, with no network or socket. Aim for a visible change within one second.

Specify `STUDIOLINK.md`. Flush and atomically rename the staged asset before publishing its ticket the same way. Use sorted JSON `studiolink.ticket` schema 1 with sender identity, monotonically increasing 64-bit `seq`, tool and version, `assetKind`, stable `assetId`, relative path, byte count, CRC32, format version and authority. Retain at most 32 tickets per asset, removing only sender-owned data. The single-threaded `studiolink.h` receiver has no global state and exposes `sl_open`, `sl_poll` and `sl_ack`. The host validates the asset, chooses a frame boundary and returns applied or rejected with a reason. Only the authoritative host may accept simulation changes.

Test 1,000 tickets across two senders in per-sender order and 1,000 interrupted writes with zero incomplete published assets. Require rejection acknowledgements for CRC and version errors, bounded offline retention and no allocations after warm-up. Measure rename-to-poll latency at 60 Hz against a 100 ms target and report idle polling cost.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. Additional metrics and long-duration gates remain proposed.

Add `svo-bake bench [--gate cpu|gpu|long] [--out file]`. Record occupancy, node and chunk counts, resident bytes, bake and ray timings, shared depth errors and missed and additional hits from `DepthComparison.swift`, GPU parity and edit cost. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The proposed `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Portable bake recipes

Keep the existing `.svoproject` document and viewer. Introduce an optional `.svobake` recipe containing a relative scene path, hash and options. Apply the envelope to this recipe only. The recipe has no undo journal. The append-only `.svoedits` stream records runtime changes separately. Validate recipe round trips, stale sources and equal output to a direct CLI bake.

Specify `STUDIO_PROJECT.md` with `studio.project` schema 1, project UUID, tool, tool format version, creating version and references by kind, role, relative path and SHA-256 of the file or folder manifest. Use CryptoKit for hashes. Identify stale references and offer explicit relinking.

## Migration and release evidence

Write format specifications before changing writers. Generate small golden fixtures with the existing project and asset writers. Load them in new readers, check equivalent results with optional sections absent and reject malformed lengths and unsupported versions. `Project.read` in [Types.swift](../Sources/Kit/Types.swift) currently requires `version == 1`. Preserve v1 projects unchanged and run them through both readers.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
