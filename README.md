<img src="Resources/IconArtwork/Previews/Default-128.png" width="112" alt="">

# Voxel Octree Baker

Bake triangle meshes into compact sparse octrees and inspect their hierarchy in a native viewer.

**Developer preview** · macOS 27 on Apple silicon · Swift 6 · Apache-2.0

## Try the sample

Open `VoxelOctreeBaker.xcodeproj` with Xcode 27 and run the app, or use `./script/build_and_run.sh`. Open [Sample.svoproject](Examples/Sample.svoproject) from the File menu. The sample uses generated data and runs locally.

Orbit the aqueduct and switch diagnostic views. Export the tree and inspect its chunk statistics from the command line.

The ray view shows the live chunk count and snapshot size. **Export** reuses an up-to-date ray preview. Choose **Cancel** during a long bake and **Resume Preview** to start again. Editing the recipe also starts a new preview.

Switch to **Relief** to inspect the shape of overlapping shells. Light catches the stored normals and roughness, while nearby occupied cells darken creases.

Choose **Measure** (⇧⌘M) to [inspect a baked cell or measure between two surfaces](docs/Engine.md#measure-the-baked-surface). Click two points or aim the crosshair and press Return. The ruler shows the hit cell, entry face, colour, roughness and distance in metres. **Copy JSON** gives you both world positions for a game-side check.

Drag to orbit, use the zoom slider to inspect details, and double-click to reset the camera. Save the project to preserve the inputs. Export creates a separate runtime artifact.

You can import a UTF-8 OBJ with concave outlines and [per-vertex RGB](docs/Engine.md#wavefront-obj). Use `v x y z r g b` to keep colour gradients through baking and solid cuts. A single U-shaped face keeps its notch open. Split polygons with holes or nonplanar faces into triangles in your modelling tool first.

For accurate mesh picking, choose **Inspector → Export Precise Ray Pair…**. This writes the same conservative octree and a separate triangle index. Try the [grazing-ray example](docs/Engine.md#precise-ray-hits) with the CLI or the portable C++23 reader.

Choose **Inspector → Compare Views…** to [compare triangle and voxel hits](docs/Engine.md#other-views) from all six axes and the current camera. Click a view name or choose **Depth map** to inspect the largest voxel error and select individual rays. On a CPU surface bake, turn on **Precise hits** to compare both maps at the same pixel. **Save JSON…** retains per-view measurements. The camera entry can be replayed with `svo-bake compare --view`.

Choose **Inspector → Inspect Surface Coverage…** to find missing or stray cells, including hidden surfaces. Check the current bake or a saved `.svo`, step between defects and save a report. The [coverage guide](docs/Engine.md#surface-coverage) includes a command-line check for automated builds.

Try [Weave.gltf](Examples/Weave.gltf), three corrugated knots in different materials. Import the mesh at 2 cm for a single pass. At 1 cm enable **Partitioned bake**. The [geometry tests](docs/Benchmarks.md#complex-surface-coverage) include a much denser version.

Bake [glTF vertex colours and embedded PNG or JPEG textures](docs/Engine.md#mesh-materials) into the octree. Each surface cell samples colour, roughness and metalness. Solid interiors inherit the finish of the entry surface. Choose **Relief** to inspect the finish or **Measure → Copy JSON** to check the stored bytes.

For a portable mesh recipe, choose **File → Import Portable Recipe…** and try [Cube.svobake](Examples/Cube.svobake). Save the new editable project, enable **Partitioned bake**, then use **Inspector → Export Portable Recipe…** with the original [Cube.obj](Examples/Cube.obj). Keep the recipe and mesh together when moving them. [Recipe guide](docs/SVO_FORMAT.md#portable-scene-recipes)

## Light a voxel scene

Choose **Inspector → Sample Light Field…** to preview a [Neural Light field](docs/Irradiance.md) on occupied voxels, change layer gains and save a paired tree and HDR light file. Use **Compare Samples…** to [measure the light field and the saved voxels against the same traced surfaces](docs/Irradiance.md#compare-a-bake-with-traced-surfaces). The C++ reader uses the same attribute index as ray hits.

## Solid interiors and edits

Open [StrokeReview.svoproject](Examples/StrokeReview.svoproject) and choose **Inspector → Review Solid Edits…**. The first cut removes 624 cells. An identical second cut removes none. Move the addition between them to see the second cut remove the restored material. **Apply** records one undo step. **Save JSON…** writes the [per-stroke report](docs/SVO_FORMAT.md#review-solid-edits) for the current draft.

Select the first cut and choose **Save Removed Cells…** to export a coloured PLY point cloud. The [C++23 example](docs/SVO_FORMAT.md#removed-cells-as-a-ply-point-cloud) checks all 624 points and their material bytes against two independent octrees. A game can use the centres for debris placement. The host controls how pieces move.

Try **Inspector → Solid interiors** on the aqueduct, then **Cut sphere → Apply edit**. The default centre passes through the front of the left pier. **Mesh** and **Cutaway depth** show a coarse cross-section. Return to the ray view for the actual export resolution and edit counts. Save a project to keep the source and edits. Export creates a read-only SVOB v1 snapshot.

For a hollow model, import [Nested.obj](Examples/Nested.obj), enable **Solid interiors** and switch **Shell fill** between **Union** and **Even–odd**. Set **Cutaway depth** near halfway to see the centre insert inside the cavity. The [fill guide](docs/SVO_FORMAT.md#nested-shells-and-cavities) covers overlapping meshes and the portable [Nested.svobake](Examples/Nested.svobake) recipe.

Choose **Cut capsule** to carve between two endpoints. Try **Paint capsule** to colour a strip, then **Roughness capsule** to change the finish without touching colour or normals. Select **Roughness** above the ray view to inspect the result. The [brush guide](docs/SVO_FORMAT.md#capsule-and-attribute-brushes) covers coordinates, the `repaint` command and local updates.

Use **Save Log** to write ordered edits separately and **Replay Log** to apply them to the original solid recipe. The [binary edit log guide](docs/SVO_FORMAT.md#binary-edit-logs) includes CLI append, base verification and a byte-for-byte replay check.

**Add brick** and **Cut brick** stamp a small signed distance field instead of a primitive. Load a 1,024-byte brush such as [Knob.i16](Examples/Knob.i16), or pass `--edit add-brick,x,y,z,halfExtent --brick Examples/Knob.i16`. See [distance brick brushes](docs/SVO_FORMAT.md#distance-brick-brushes).

The [solid authoring guide](docs/SVO_FORMAT.md) describes supported meshes, controls, measurements and limits. To reproduce the sphere and capsule cavities and test 100,000 rays per shape, run `./script/test_solids.sh`. For hosts that update chunks, `svo-bake stream` writes the optional [version 2 layout](docs/SVO_FORMAT.md#svob-version-2-streaming-layout) with per-chunk versions. Check it with `./script/test_stream.sh`.

**Export Streaming Octree…** reuses the current chunked solid bake. A new file starts at generation one. Saving over a compatible stream keeps that file’s unchanged versions, even after undo.

From the ray view, open **Inspector → Export Engine Data…**. Choose a new filename for each export.

- **Occluders** writes interior boxes and a glTF preview. For culling the original mesh, enable **Use original triangles** on its unedited solid project. Voxel-only boxes can hide visible parts of the original.
- **Density** shows the grid dimensions, spacing and file size before saving. Choose packed occupancy or signed distances. Triangle distances require one closed shell. Edited solids, imported solid v2 streams and meshes with several shells use the baked voxel boundary.
- **Far-field proxies** shows the box count and file size at the selected level. When merging, the count is the number of boxes before merging. Surface bakes and v1 snapshots support this output too.

For ground probes and picking, [cast a bounded ray in metres](docs/WorldQueries.md) from C++20 or Swift. The hit includes the exact voxel coordinates, entry faces and material, even after the streaming cache evicts the cell.

## Metal baking

Use **Metal surface bake** in the inspector or `svo-bake bake Examples/Cube.obj --gpu --out cube.svo`. Both paths produce the same SVOB format. The [comparison and repeatable timings](docs/Engine.md#metal-surface-voxelisation) explain when the CPU is faster. For surfaces above two million cells add `--partitioned` or enable **Partitioned bake**. The [partitioned baker](docs/Engine.md#partitioned-bakes) streams the same bytes with bounded memory. From the CLI it also covers `--solid` interiors, the edit log, terrain columns and `--sdf` distance bricks.

The native app and standalone Xcode CLI carry a precompiled coverage kernel. Try `svo-bake profile-surface --json` to check [first use and warm bakes](docs/Benchmarks.md#first-use-of-metal). SwiftPM compiles the same kernel from source at runtime.

## Import an iPhone scan

Choose **File → Import Capture…**, select [Block.voxelscan](Examples/Block.voxelscan), then save a new project beside the capture. The editor opens the embedded mesh. The [import guide](docs/Engine.md#import-a-voxel-scan) explains the manifest reference, suggested cell size and closed-solid option. The example uses generated geometry and six flat colours.

The live Voxel Scan map projects the mesh onto the floor plan. Each square touched by the projection counts once, including furniture and walls viewed from above. The area is an estimate of coverage. It uses 10 cm squares up to 25.6 m across, then scales both axes together to fit the longest side in 256 cells. This display does not change the exported geometry or voxel size.

New scans keep the sampled colour of each surviving triangle even if the palette has fewer entries. Voxel Scan uses those colours for Review, thumbnails and iPhone bakes. The Mac app and CLI use them when opening the scan. Use `scan-gltf` to give another editor a standard mesh with vertex colours. The exported file contains room geometry, so check it before sharing.

```sh
mkdir -p build
work=$(mktemp -d "$PWD/build/scan.XXXXXXXX")
cp -R Examples/Block.voxelscan "$work/"
swift run svo-bake scan-gltf "$work/Block.voxelscan" --out "$work/Block.gltf"
swift run svo-bake import-scan "$work/Block.voxelscan" --cell-cm 2 --out "$work/Block.svoproject"
swift run svo-bake compare "$work/Block.svoproject" --view axes --json
swift run svo-bake bake "$work/Block.svoproject" --out "$work/Block.svo"
```

## Import a terrain bundle

For Terrain 1.0–1.2, choose **Import** and select a `.terrain` folder. Drag on the [shaded map](docs/Engine.md#choose-a-region) to select a square, or enter its starting X, Z and width. Change the voxel edge to see the occupied cell count before importing. A 2,049 × 2,049 landscape can supply several adjoining high-resolution bakes. Each one keeps its world position and accepts digs in the original map coordinates. Save a project to keep the selected ground layers, initial water depths when available and editable cuts. Export writes a read-only octree of solid ground.

```sh
swift run svo-bake bake Examples/Crater.terrain --cell-cm 5 --dig 3,2,100 --out crater.svo
swift run svo-bake inspect crater.svo --json
./script/test_terrain.sh
```

Choose **Excavate Area…** to preview a bowl or an even-depth cut. The [excavation preview](docs/Engine.md#excavate-an-area) shows the actual depth, material volumes, protected columns and standing water that will drain. Apply the whole area in one undo step. **Copy Terrain Digs** sends the ordered arguments to the clipboard for Terrain Studio.

```sh
swift run svo-bake recipe Examples/Crater.terrain --cell-cm 25 --excavate 1,1,2,100,bowl --out bowl.svoproject
swift run svo-bake digs bowl.svoproject --json
swift run svo-bake bake bowl.svoproject --out bowl.svo
```

Choose **Review Routes…** to see whether a path between two points survives excavation and voxel rounding. Click the map to move A and B, adjust the grade and water limits, then compare **Source**, **After digs** and **Voxel surface**. An orange ring marks the first point where the path changes. [Export the three passability maps](docs/Engine.md#review-terrain-routes) and the route report for your game. This is a one-metre grid estimate.

~~~sh
swift run svo-bake route Examples/Crater.terrain --cell-cm 50 --dig 2,0,30 --dig 2,4,30 \
    --from 0,0 --to 4,0 --out RouteMaps
~~~

Terrain 1.3 bundles with caves and overhangs import as [combined surfaces](docs/Engine.md#caves-and-overhangs). The viewer keeps the mesh in the document and uses the standard mesh tools. Column digs are unavailable on this surface.

For a solid volume [straight from the distance bricks](docs/Engine.md#direct-distance-bricks), choose **Read Distance Bricks** on import or add `--sdf`. Choose **New Cut…** to carve a sphere, box or tunnel. A horizontal slice shows the exact cells that will disappear. Save a project to adjust or remove the cuts later. The source bundle stays intact.

```sh
swift run svo-bake recipe Examples/Hollow.terrain --sdf --edit cut,40,14,24,2 --out hollow.svoproject
swift run svo-bake bake hollow.svoproject --out hollow.svo
swift run svo-bake compare hollow.svoproject --json
```

See [direct terrain columns](docs/Engine.md#direct-terrain-columns) for supported versions, material mapping and limits.

## Xcode

Open [VoxelOctreeBaker.xcodeproj](VoxelOctreeBaker.xcodeproj) directly. Select **My Mac** on Apple silicon. XcodeGen and a development team are unnecessary for local builds.

| Shared scheme | What to run |
| --- | --- |
| `VoxelOctreeBaker` | ⌘R opens the editor. Choose File → Open Demo. ⌘U runs the kit tests. Product → Archive includes the CLI. |
| `VoxelOctreeBakerCLI` | ⌘R runs `svo-bake --help` in the debug console. Edit the Run arguments to try a command with an absolute sample path. |
| `VoxelOctreeBakerTests` | ⌘U runs the Swift Testing suite without opening a document. |

The static library target `VoxelOctreeBakerKit` contains the processing code used by all three schemes. It shares its sources with the Swift package. The checked-in project contains no machine-specific paths or signing team.

## Command line

```sh
swift build
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
"$cli" inspect Examples/Sample.svoproject
"$cli" preview Examples/Sample.svoproject
"$cli" export Examples/Sample.svoproject --out build/Example.svo
"$cli" --help
```

[Engine guide](docs/Engine.md) · [Runtime](Runtime) · [Architecture and roadmap](docs/Roadmap.md) · [Contributing](CONTRIBUTING.md) · [Packaging](docs/Release.md)

## Project history

After an edit, choose **Keep History** to save undo and redo with the `.svoproject` file. Use **Project History** in the toolbar to inspect edits, change the storage limit or relink a moved asset. Save history in the editable viewer document. The smaller [portable bake recipe](docs/SVO_FORMAT.md) keeps a relative mesh path and SHA-256 without a journal. Try [Cube.svobake](Examples/Cube.svobake) beside [Cube.obj](Examples/Cube.obj).

Open a writable copy of [History.svoproject](Examples/History.svoproject) to try it. Three edits are active. Choose **Edit → Redo** for “Add a slate cap to the arch”, then undo to return to the saved state.

A project with history may contain deleted data. Use the [history commands](docs/STUDIO_PROJECT.md) to make a clean copy of the current content before sharing.

```sh
mkdir -p build
work=$(mktemp -d "$PWD/build/history-demo.XXXXXXXX")
swift build -c release --product svo-bake
cli=.build/release/svo-bake
"$cli" history init Examples/Sample.svoproject --out "$work/Working.svoproject"
"$cli" history verify "$work/Working.svoproject"
"$cli" history extract "$work/Working.svoproject" --out "$work/Current.svoproject"
```

## Send to Game

Use **Send to Game** (⌥⌘L) to publish a snapshot into a local development channel. The [Studio Link guide](docs/STUDIOLINK.md) covers optional sending after save, file transfer and host acknowledgements. This tool supports `.svo` octrees and `.svoedits` edit logs. An edit log needs a compatible solid source recipe. Check the base size, checksum and expected sequence before replay.

To send an existing asset, substitute its path in `svo-bake link send Aqueduct.svo --channel preview --id sample`. Use the returned sequence number with `svo-bake link status --channel preview --seq 1`. Run `./script/check_link.sh` for an isolated sender and C99 receiver check. Run `python3 script/check_svo_link.py` after a Release build for both SVOB and SVOE versions. Use **Send File** to transfer an existing stream or brick log intact. The inspection receiver deliberately rejects updates.

## Local benchmarks

Run `svo-bake bench` to record a local measurement. The [benchmark guide](docs/Benchmarks.md) explains how to compare measurements, combine histories and interpret alerts.

Both gates measure the aqueduct surface build, exact SVOB file digest, bytes per occupied cell, and 128 × 128 depth comparisons against the triangle reference. The GPU gate uses the Metal surface backend. The CPU gate also times a partitioned half-centimetre aqueduct bake and checks that its bytes match the single-pass bake. This single-shot command includes first-use costs. For warm medians see the [engine guide](docs/Engine.md#metal-surface-voxelisation).

The following metric names use schema 1. The edit fixture is the one-metre cube at 1.25 cm. All three sphere centres are (0.5, 0.5, 0.2 − radius) m so the cut extends 20 cm into the near face. Centring a 1 or 2 m sphere would remove every cell. Timings include the edit, stream validation and atomic file publication from a loaded base. Counts exclude the resident chunk and distinguish rewritten payloads from emptied entries.

| Metric | Gate | Item |
| --- | --- | --- |
| `voxel.aqueduct.surface`, `voxel.aqueduct.file`, `voxel.aqueduct.resident` | both | 0.2-S2 |
| `voxel.aqueduct.missed_triangle_hits`, `voxel.aqueduct.extra_voxel_hits` | both | 0.2-S2 |
| `voxel.aqueduct.mean_absolute_depth_m`, `voxel.aqueduct.p95_absolute_depth_m` | both | 0.2-S2 |
| `voxel.aqueduct5mm.partitioned`, `voxel.aqueduct5mm.partitioned_mismatch` | cpu | 0.2-P0-1 |
| `voxel.aqueduct.nodes`, `voxel.aqueduct.chunks` | both | U1-3 |
| `voxel.aqueduct.gpu_parity.cell_mismatch` (occupancy or packed attribute, limit 0) | gpu | U1-3 |
| `voxel.solidcube.edit.sphere_0_5m.ms`, `voxel.solidcube.edit.sphere_1m.ms`, `voxel.solidcube.edit.sphere_2m.ms` | cpu | U1-3 |
| `voxel.solidcube.edit.chunks_rewritten`, `voxel.solidcube.edit.chunks_total` | cpu | U1-3 |
| `voxel.solidcube.edit.upload.bytes`, `voxel.solidcube.edit.upload.control_bytes`, `voxel.solidcube.edit.upload.ms` | gpu | U2-2 |
| `voxel.solidcube.occluders.boxes`, `voxel.solidcube.occluders.coverage` (5 cm cube) | cpu | U5-1 |
| `voxel.solidcube.density.ms`, `voxel.solidcube.density.file`, `voxel.solidcube.density.occupancy` (5 cm cube, factor 4) | cpu | U5-2 |
| `voxel.solidcube.farfield.boxes`, `voxel.solidcube.farfield.triangles`, `voxel.solidcube.farfield.file` (5 cm cube, level 3) | cpu | U5-3 |

For the same 1 m cut the GPU gate records uploaded payload, separate header and relocation metadata, and time through GPU completion. The initial upload and pipeline creation are excluded. The host still edits on the CPU.

Engine sidecars use new paths and leave the input untouched. See the [interior box specification](docs/OCCLUDERS.md). Use `--source` to cull source geometry. Without a matching original the guarantee applies to occupied voxels only.

## Feature status

| Capability | Checked behaviour |
| --- | --- |
| Solid publications | The Mac preview and StudioKit reuse an exact recipe prefix. The CLI supports `--incremental` with a verified `--previous` base and a `--full-rebuild` reference. Ordered edits and both log versions matched the reference on the cube. Every intermediate generation in the 30 seeded scenes matched the reference. |
| Metal uploads | Cut, restore and paint matched the full mapping, pixel colours, depth and picks offscreen. One box cut reused 8,289 ranges, wrote 321,744 payload bytes and used 265,376 control bytes. |
| Brick brushes | All 100,000 seeded rays hit the octahedral cavity wall within a voxel diagonal. |
| Edit cost | [Three CPU timings](docs/SVO_FORMAT.md#edit-timings) include file publication. Metal edit voxelisation is unavailable. |
| Studio Link | Both versions of SVOB and SVOE passed ordered C99 inspection, with explicit old-host refusal and corruption checks. [Shared revision](docs/proposals/studiolink-svo-v2.md) c96ae45. |
| Signed terrain rows | Add `--sdf-below-zero` with `--sdf` on bake, stream or compare. Two independent checks on Hollow at 100 and 50 cm matched. Default files at 100 and 25 cm retained their hashes. |
| Direct terrain backend | CPU only. The [Hollow measurements](docs/Engine.md#direct-distance-bricks) distinguish baking from display. |
| Occluders | The solid v2 exporter writes .svoocc and embedded glTF. Supplying the matching unedited source excludes the conservative triangle shell. |
| [Density](docs/DENSITY.md) | Float signed distance to the voxel solid or a matching original single shell. Packed occupancy uses one bit per block. |
| [Far field](docs/FARFIELD.md) | Level-selected occupied boxes with optional merging for v1 or v2 input. These outer proxies are unsuitable for occlusion. |

## Verification

Run `swift test` for package checks. Run `./script/verify_xcode.sh` to check the three Mac schemes and compare the standalone and embedded commands. On a Mac with a graphical login, `./script/test.sh` also checks sample reproducibility and export, opens the sample in a dedicated instance, checks offscreen mesh pixels and a change of ray camera, and verifies the test process exits. Use a new output path for each export.

Both scripts default to Debug. Set `SVO_CONFIGURATION=Release` for optimised local checks. The scripts limit the build to two jobs and request serial testing. Run them one at a time.

| Check | Evidence |
| --- | --- |
| Build | Swift package and Xcode application |
| Tests | [Test sources](Tests) and the local verification script |
| Device | The smoke check covers a Mac GPU frame. External hardware and host-game behaviour require separate testing. |
| Reference | See the [engine guide](docs/Engine.md) for methods, limits and reproducible checks. |

This is a source preview. Published binaries, when available, are distributed through GitHub Releases.

## License

[Apache License 2.0](LICENSE) · [NOTICE](NOTICE)
