# Voxel Octree Baker 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `svo-bake` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Accelerate baking and edit solid volumes

The [current baker](Engine.md) builds a conservative surface shell on the CPU, sorts Morton keys and writes SVOB v1. The SwiftUI app already opens `.svoproject` and previews validated octrees with Metal. Keep that viewer alongside `svo-bake`. Existing imported `.svo` assets remain read-only. The C++23 readers in `Runtime/svo.hpp` and `Runtime/svo_stream.hpp` and the Metal caster need common fixtures before changing any layout.

### 0.2-P0-1 · Metal voxelisation

**Implemented preview.** The [Metal bake comparison](Engine.md#metal-surface-voxelisation) covers all 1,000 seeded scenes, two timings and exact bytes. CPU attributes and boundary checks remain part of the algorithm. The CPU remains the default after the smaller fixture ran faster there. A [partitioned bake](Engine.md#partitioned-bakes) now streams surface shells past the two-million-cell limit and matches the single-pass bytes on 48 seeded scenes. It baked 96,132,060 cells in 14.14 s with a 151 MB peak footprint on an Apple M5. Partitioned [solid fill and edit logs](Engine.md#partitioned-solids-and-edit-logs) match the single-pass bytes on 54 more seeded scenes, and a 64,481,201-cell solid cube baked in 10.06 s with a 92 MB peak footprint. Partitioned [terrain columns and distance bricks](Engine.md#partitioned-terrain-columns-and-distance-bricks) match their one-pass bytes on 17 bakes, and an 83,960,864-leaf terrain baked in 5.53 s. Use the [partitioned surface benchmark](Engine.md#surface-measurements) to compare Metal and CPU exports on a large mesh.

Port the triangle–box test in `Geometry.swift` to a compute kernel. Reuse arithmetic order and the CPU’s last-source-triangle rule. Dispatch small triangles individually and large ones by triangle and tile. Feed Morton records to the existing deterministic merge. Start with CPU attribute generation and enable GPU attributes only after parity. Keep bake-path metadata in the comparison report for v1 so changing backend alone cannot change file bytes.

- Compare occupancy on procedural scenes and 1,000 seeded triangle soups. Require exact equality to promote Metal to the default and keep `--cpu` for reference. An experimental fallback may differ only inside the conservative epsilon band and by fewer than one voxel per million. Report any mismatch and retain CPU as default.
- For equal sets require byte-identical canonical bakes. Check individual GPU attributes within one code value and retain CPU attributes if needed for exact files. Measure time and speedup on the aqueduct, a small room and a scene near 100 million voxels. Use the partitioned path beyond the two-million-cell or 75-million-candidate single-pass limit.

### 0.2-P0-2 · Solid interiors and local edits

**Implemented preview.** [Solid authoring](SVO_FORMAT.md) supports CPU fill, ordered sphere, cube and capsule edits, three colours, roughness painting and immutable SVOB v1 snapshots. Appended colour and roughness edits reuse the ray preview. The [timing study](SVO_FORMAT.md#edit-timings) separates local paint from new process and rebuild costs. [SVOE v1](SVO_FORMAT.md#binary-edit-logs) supports checked append and full recipe replay. The optional [SVOB version 2 stream](SVO_FORMAT.md#svob-version-2-streaming-layout) now carries a solid flag, an interior material table, per-chunk versions and explicitly empty entries, with a portable reader. Version 1 stays the default and its files are unchanged. On the 1.25 cm solid cube a central cut rewrote 460 of 9,261 subtree chunks and the resident chunk, kept 8,289 unchanged and marked 512 empty. The original measurements used full rebuilds. The current [incremental path](SVO_FORMAT.md#svob-version-2-streaming-layout) binds a cached solid to its source recipe. [Distance brick brushes](SVO_FORMAT.md#distance-brick-brushes) now add or cut an 8 × 8 × 8 signed distance brick, recorded in the project and in an optional [SVOE version 2](SVO_FORMAT.md#svoe-version-2-for-brick-brushes) log. Version 1 logs keep their bytes and earlier readers reject version 2 at the header. On the 1.25 cm cube a 0.5 m brush cut removed 85,277 cells, rewrote 667 of 9,262 chunks and emptied 1,109. Incremental topology, [Mac viewport uploads](Engine.md#incremental-mac-viewport-uploads) and a 100,000-ray brush check are now available. See the [current status](../README.md#feature-status) for checks and exclusions.

Build this on validated subtree chunks. The CPU path must work independently of P0-1. Specify `SVO_FORMAT.md` for SVOB v2 with a solid flag, per-mesh interior materials, chunk versions and explicitly empty entries. Fill closed meshes by parity on one axis and use a darkened base colour as the initial interior material. Detect open meshes and retain surface-only mode. Explain how to rebake an unsupported v1, open or shared-subtree asset before editing.

Add or subtract spheres, boxes, capsules and small signed distance bricks. Support attribute painting. Restrict conservative tests to affected Morton ranges, derive exposed attributes from the interior material and shape normals, then rebuild touched subtrees and ancestor aggregates. Publish copy-on-write chunk versions at a host-selected boundary. Report removed voxels so the host can handle debris.

The [removed-cell export](SVO_FORMAT.md#removed-cells-as-a-ply-point-cloud) provides an optional PLY per cut with its C++23 reader. The host owns debris generation and motion.

The append-only `.svoedits` stream records sequence, operation, Float64 parameters, material and expected target CRC. Recipe replay checks base identity and sequence. Pass an expected count to detect rollback to a valid shorter prefix. Direct mutation of a baked tree remains unsupported.

- Subtract a sphere from a solid cube and compare 100,000 analytic rays. Allow at most a voxel diagonal of hit-distance error and no passage through solid regions.
- Verify untouched subtree bytes, boundary edits, a fully emptied chunk and restoration by addition. Confirm readers see either the complete old or complete new version. Measure 0.5, 1 and 2 m radii at the default 2 cm cell size on CPU and, when available, GPU.

### 0.2-P1-1 · Terrain bundle import

**Optional precise hits.** [SVOR 1](Engine.md#precise-ray-hits) adds triangle tests for CPU surface bakes, including combined Terrain 1.3 scenes. This leaves the conservative occupancy, edited-solid measurements and column checks unchanged.

**Terrain 1.3.** The [combined mesh path](Engine.md#caves-and-overhangs) validates volume members and imports cave surfaces. [Direct distance bricks](Engine.md#direct-distance-bricks) now bake the signed field as a solid volume without the mesh, behind `--sdf` or the import prompt. The mesh import stays the default and its bytes are unchanged. On the exporter-written [Hollow fixture](../Examples/Hollow.terrain) the bake gave 51,255 solid voxels at 100 cm and 3,280,804 at 25 cm, with zero extra and zero missing cells against two independent evaluations of the same bricks. Reversible [sphere, box and tunnel cuts](Engine.md#carve-a-distance-volume) now work on the direct volume. The CLI can include negative brick rows with `--sdf-below-zero`. Both direct paths are CPU-only. Height-column digs under overhangs remain outside the contract. The following column measurements apply only to earlier bundles.

**Implemented preview.** [Direct terrain columns](Engine.md#direct-terrain-columns) and [SVOB provenance](SVO_FORMAT.md#optional-terrain-provenance) support ground rasters from v1.0 through v1.2, protected top-down cuts, a saved project and exhaustive comparisons. [Terrain 1.3 caves](Engine.md#caves-and-overhangs) use the combined surface mesh or, on request, their distance bricks. The [region picker](Engine.md#choose-a-region) retains the source coordinates and initial water snapshot. [Area excavation](Engine.md#excavate-an-area) handles layer volumes, one-time water drainage and ordered replay into a Terrain Studio session. Ongoing flow and scatter remain host responsibilities.

The existing importer accepts OBJ, embedded glTF and SVOB. Add a direct column reader after P0-2, using the published terrain bundle and deformation contracts. Validate the manifest and record its hash. For v1 read `height.u16`, `bedrock.u16`, `soil.u16` and `sediment.u16` in centimetres. Define an explicit stratum-to-material mapping when no index exists. Fill from bedrock upward and optionally apply documented `volume/` bricks. Translate a top-down dig into an equivalent voxel edit. Leave under-overhang digging outside the contract.

Check every column to half a voxel of the source height, verify each depth’s material and reproduce the reference crater volume within one voxel layer per column. Test using redistributable fixtures without a sibling checkout.

**Route checks.** The [terrain route review](Engine.md#review-terrain-routes) compares one-metre source, excavated and quantised passability, records why a crossing opened or closed and exports the masks. It uses the immediate water snapshot. Host navigation, agent clearance and subsequent water flow require separate checks.

## Shared suite work

Transport, benchmark and history code comes from the local `studio-suite` project. This tool includes its own copies and builds independently.

### 0.2-S1 · Local live link

**Available in the source preview.** [Studio Link 1.0](STUDIOLINK.md) supports `.svo` octrees and `.svoedits` edit logs. Use the toolbar, the 500 ms send-on-save option or `svo-bake link send`. [Pinned files](../script/studio-link-1.0.sha256) cover the Swift sender, editor integration, C99 receiver and checks. An edit log needs a compatible solid source recipe. Check the base size, checksum and expected sequence before replay.

The shared test host saw 1,000 ordered tickets from two senders. A separate test exercised 1,000 process exits at 28 points in publication, including incomplete temporary writes. No committed payload was missing or had an incorrect CRC. The 60 Hz polling test measured about 9 ms median and 20 ms maximum from the start of the marker rename to a returned ticket on this Mac. This excludes export and any subsequent host work. No allocator callbacks or direct header allocations were detected after opening. System library internals were outside the measurement.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. The [current metric list](../README.md#local-benchmarks) covers edit publication, cell parity, uploads and the engine exports. Long history tests run separately.

Add `svo-bake bench [--gate cpu|gpu|long] [--out file]`. Record occupancy, node and chunk counts, resident bytes, bake and ray timings, shared depth errors and missed and additional hits from `DepthComparison.swift`, GPU parity and edit cost. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The standalone `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Project history

**Available in the source preview.** The [portable project format](STUDIO_PROJECT.md) stores an optional versioned history block in each `.svoproject` document. The window’s undo manager and `svo-bake history` operate on the same saved cursor. The first edit offers to keep history. File links use relative paths and SHA-256 checks. Editing after undo discards the redo branch.

Save history in the editable viewer document. The smaller [portable bake recipe](SVO_FORMAT.md) keeps a relative mesh path and SHA-256 without a journal. Try [Cube.svobake](../Examples/Cube.svobake) beside [Cube.obj](../Examples/Cube.obj).

The local history covers edits that change the document. A separate CLI export or training run is independent. Record an external model or dataset explicitly with a file or manifest reference. Updating a reference is an undoable action. The linked asset stays intact.

## Migration and release evidence

The history schema has its own version. Existing readers still see their usual fields and tool format version. Test each reader against the included plain sample and an upgraded copy. Older writers can drop unknown fields on save. To keep the original project, use `history extract --original` with a fresh output path. For an inspection folder, use `history unpack`.

Run `./script/test_history.sh` for CLI checks or pass both the new and old executable paths to compare readers. Run `STUDIO_HISTORY_LONG=1 swift test -c release --filter projectHistoryReplay` for 1,000 sequences of 50 edits. Each sequence checks intermediate payloads through undo, redo and reopening. The short suite checks corruption, partial journal recovery, pruning and unchanged source files after failed edits. The shared sources and tests are pinned in `script/studio-project-1.0.sha256`.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
