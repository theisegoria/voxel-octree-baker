# Voxel project status · 14 December 2026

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

## Partitioned baking and runtime follow-up

The three drafts from `83a7b24` have been integrated and tested on main. The [engine guide](Engine.md) covers
multi-view comparisons, mapped bakes, partitioned refinement and the CPU/Metal comparison on 96,132,060 cells.
The [runtime experiments](Benchmarks.md#leaf-attributes-and-checksums) preserve both file formats.

The extended Release run passed all 114 Kit tests and 56 companion tests on macOS. Native Release ran 112 Kit tests and
skipped the two opt-in refinement cases covered by the extended run. The portable stream, solid, terrain, history,
offline link and release-input scripts passed. No iPhone or controller hardware was exercised.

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

1. Settle `project.yml`, then do the `SVOReader` move in one step and `svo-bake import-scan` with **File > Import
   Capture…** (the importer's checklist is in the 14 December iPhone agent report, summarised: `VoxelScan.read`, embed
   `scene.gltf` unchanged, cell size from `suggestedCellCm`, `--solid` only when `closed`, a `suite.references` entry of
   kind `capture`, role `scan`).
2. Voxel View P0-3: the Metal caster (`iOS/Shared/ViewCast.metal` including `Runtime/svo_cast.metal` unchanged), checked
   against `OctreeRayCaster`. The viewer draws on the CPU today (68–275 ms a frame at 144 by 192 in the simulator).
3. Voxel View P0-4: AR placement and LiDAR occlusion.
4. Investigate two light specks in the aqueduct render (ray slipping between cells in the skipping traversal, or light
   cells in the model).
5. App polish checked on screen: the distance-brick import alert, volume controls, Load Brick…, partitioned solid
   controls. Japanese strings added since 13 December are marked `needs_review`.
6. `CompanionLink` (View P1-5, Scan P1-3) waits for the first copy, written in the Face Animation Studio repository.

Briefs: `voxel-ar-viewer.md` and `voxel-scan.md` (owner's, not in this repository) and the shared companion spec.
Device checks: `iOS/docs/DEVICE_CHECKS.md`, all Unverified.

## Session rules that applied

Work on `main`; agents inherit the session's model and effort; Serena with codebase-memory for code; no GPU work in
agents, one GPU job at a time in the main session; commit with explicit paths and scan before every push.
