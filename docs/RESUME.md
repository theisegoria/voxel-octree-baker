# Resume notes (paused 14 December 2026)

Work paused so another project could use the machine. `main` is clean and pushed at the commit that adds this file.
One branch holds unfinished work: `wip/paused-2026-12-14`.

## What landed on main on 14 December

| Commit | What |
|---|---|
| `bc02593` | Direct reading of Terrain distance bricks (`--sdf`) and SDF brick brushes (SVOE version 2 logs) |
| `7a9460a` | Partitioned solid fill, edit logs, terrain columns and distance bricks, byte-identical to the single pass; the inspector allows partitioned solids |
| `38b1947` | Runtime `svo::paged_tree` multi-subtree cache, direct version 2 reads, empty-space lookup skipping |
| `d5b4a67` | iPhone companions: `iOS/` project with Voxel Scan and Voxel View, `SVOReader`, `CompanionFormat`, `ScanCore` |

Gates at those commits: Kit tests including Metal, `script/test.sh` with the app launch, the stream, solid, terrain,
history, link and release-input scripts, and the three companion suites on macOS. The iPhone simulator tests (17) were
run by the agent that wrote them, not re-run by the main session.

## The WIP branch

`wip/paused-2026-12-14` (one commit, `83a7b24`) is the work of three agents stopped mid-task. **It has not been built or
tested.** Rebase it on `main`, build, run the gates, and keep or drop each part:

1. **Comparison at scale** (`ViewComparison.swift`, `FileComparison.swift`, `DepthComparison.swift`, compare wiring in
   `Engine.swift`, `ViewComparisonTests.swift`): the triangle comparison from all six axes and arbitrary cameras
   (Roadmap item 1), and compare, ray preview and edit-log checksums working from the file above 24 million leaves.
   Stopped while hashing a baseline of default outputs.
2. **Partitioned refinement and Metal** (`PartitionedBake.swift`, `RefinedScene.swift`, `MetalVoxelizer.swift`,
   `TerrainColumns.swift`, `VolumeField.swift`, `PartitionedTests.swift`, `PartitionedRefinementTests.swift`,
   `PartitionedMetalTests.swift`): refinement pairs and the Metal surface path in partitioned mode. The Metal parity
   tests were written but never run on the GPU.
3. **Runtime CRC and compressed leaves** (`Runtime/svo_chunks.hpp`, `Tests/Runtime/crc.cpp`, `Tests/Runtime/leaves.cpp`):
   a table-driven CRC-32 with identical checksums, to remove the 2–8x version 2 slowdown on miss-heavy reads, and an
   evaluation (no format change) of compressed leaves for Roadmap item 3. `svo_chunks.hpp` is also compiled into the
   Swift package as C++20; keep it valid C++20.

Delete the branch once its parts are merged or dropped (main-only rule).

## Open decisions

- **Mac `project.yml` and the shared targets.** The Mac app does not build from `Package.swift`: `project.yml` compiles
  `Sources/Kit` as the `VoxelOctreeBakerKit` library (module alias `StudioKit`). Voxel View brief item P0-2 (moving
  `Octree.swift` and `StreamedOctree.swift` into `SVOReader`) and Voxel Scan P0-4 (`svo-bake import-scan`, which needs
  `CompanionFormat` in Kit) both need `project.yml` changed and the Mac project regenerated. The move also takes
  `Grid`, `StudioError` and the edit-log CRC with it. Until then `SVOReader` is a separate Swift reader, checked bit for
  bit against `Runtime/svo.hpp` and `svo_chunks.hpp`.
- **`CaptureBundle.swift`** is a byte-for-byte copy of Terrain Studio's, with no pinned hash between the repositories.
- **`.svo` type identifier.** Voxel View imports `io.github.theisegoria.voxeloctreebaker.svo`; the Mac app declares no
  type for `.svo` and should export the same identifier.
- Releases, tags and notarization are the owner's call; none was made.

## Next, in order

1. Merge or drop the WIP branch (above).
2. Settle `project.yml`, then do the `SVOReader` move in one step and `svo-bake import-scan` with **File > Import
   Capture…** (the importer's checklist is in the 14 December iPhone agent report, summarised: `VoxelScan.read`, embed
   `scene.gltf` unchanged, cell size from `suggestedCellCm`, `--solid` only when `closed`, a `suite.references` entry of
   kind `capture`, role `scan`).
3. Voxel View P0-3: the Metal caster (`iOS/Shared/ViewCast.metal` including `Runtime/svo_cast.metal` unchanged), checked
   against `OctreeRayCaster`. The viewer draws on the CPU today (68–275 ms a frame at 144 by 192 in the simulator).
4. Voxel View P0-4: AR placement and LiDAR occlusion.
5. Investigate two light specks in the aqueduct render (ray slipping between cells in the skipping traversal, or light
   cells in the model).
6. App polish checked on screen: the distance-brick import alert, volume controls, Load Brick…, partitioned solid
   controls. Japanese strings added since 13 December are marked `needs_review`.
7. `CompanionLink` (View P1-5, Scan P1-3) waits for the first copy, written in the Face Animation Studio repository.

Briefs: `voxel-ar-viewer.md` and `voxel-scan.md` (owner's, not in this repository) and the shared companion spec.
Device checks: `iOS/docs/DEVICE_CHECKS.md`, all Unverified.

## Session rules that applied

Work on `main`; agents inherit the session's model and effort; Serena with codebase-memory for code; no GPU work in
agents, one GPU job at a time in the main session; commit with explicit paths and scan before every push.
