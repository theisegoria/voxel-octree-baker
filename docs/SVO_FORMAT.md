# Solid authoring format

The first solid authoring preview keeps [SVOB version 1](Engine.md) as a read-only occupancy snapshot. A solid contributes ordinary occupied leaves. Readers cannot infer whether they came from a filled mesh or from a surface. The binary has no new flags or offsets. Import the original OBJ, embedded glTF or saved source project for editing.

An editable `.svoproject` stores an optional Boolean `solid` and up to 128 ordered `edits`. Each edit stores `operation`, `center` (three numbers in scaled world metres) and `radius` in metres (half-extent for boxes). A capsule uses `center` and `end` for the centres of its two caps. For additions and colour paint, an optional `material` selects amber, slate or chalk. Absent material keeps the original amber default. Leaving `solid` and `edits` out reproduces the original project bytes. Disabled solid mode retains edits but does not apply them. Keep the source project for later edits. Older tools ignore these optional fields and would re-export a shell.

Optional [SVOE logs](#binary-edit-logs) carry ordered operations separately from the recipe. They are version 1 unless they hold a [brick brush](#distance-brick-brushes). The optional [SVOB version 2 stream](#svob-version-2-streaming-layout) adds a solid flag, an interior material table and per-chunk versions for hosts that update chunks. Ordinary export rebuilds a source recipe and writes the snapshot atomically. Streaming export can reuse the matching deep solid preview. The preview, edit state and engine export sheet share the stream reader's validated canonical tree.

## Review solid edits

**Review Solid Edits…** opens the ordered strokes of an editable solid. The number beside each stroke counts the cells it changes. Select a row to see occupancy before and after that step, the change in volume, and where the affected cells are centred. The panel reuses a matching ray preview. Reordering or removing a stroke measures the new draft in the background. A failed bake leaves the document unchanged. Choose **Apply** to commit the entire draft as a single undoable edit, or **Cancel** to discard it. **Save JSON…** exports the measurements without applying the draft.

Run the following from the checkout or the disk image with the command-line tool on your path.

```sh
svo-bake edit-impact Examples/StrokeReview.svoproject
svo-bake edit-impact Examples/StrokeReview.svoproject --partitioned --json
svo-bake edit-impact Examples/Cube.obj --solid --cell-cm 4 \
  --edit cut,0.5,0.5,0.5,0.18 --edit cut,0.5,0.5,0.5,0.18 --json
```

The [six-stroke example](../Examples/StrokeReview.svoproject) bakes a one-metre cube on a 4 cm grid. Boundary cells count toward the voxel volume. This is a discrete occupancy measurement, so the original cube can occupy more than one cubic metre.

| Step | Operation | Changed cells | Occupied after | Volume change |
|---|---|---:|---:|---:|
| 1 | Cut sphere | 624 | 16,952 | −39.936 L |
| 2 | Repeat the cut | 0 | 16,952 | 0 L |
| 3 | Add a smaller sphere | 136 | 17,088 | +8.704 L |
| 4 | Paint the addition slate | 136 | 17,088 | 0 L |
| 5 | Repeat the paint | 0 | 17,088 | 0 L |
| 6 | Change roughness | 136 | 17,088 | 0 L |

### JSON report version 1

The report is independent of SVOB and SVOE. It contains no source mesh or signed-distance samples. It describes the ordered sequence, including steps that had no effect. Reordering can change every later measurement.

- `cellM` is the stored cell edge in metres. `initial` counts the filled shell and interior before the first stroke. `final` is checked against the encoded leaf count.
- Each entry in `steps` has its one-based `sequence`, `operation`, and `before` and `after` occupancy. `removed` and `added` count actual occupancy transitions. A cut can update normals on surviving neighbours. Those neighbours are excluded from the removed material.
- For cuts and additions `touched` equals the transitions. For paint it counts occupied cells inside the brush. `changed` counts transitions or changes to the stored colour or roughness bytes. Reapplying a colour that quantises to the same bytes changes zero cells.
- `volumeDeltaM3` equals the signed occupancy difference times the cube of `cellM`. Paint has zero volume change. Convert cubic metres to litres by multiplying by 1,000.
- `minimumM` and `maximumM` bound the changed cell boxes. `centroidM` is the mean of their centres. Each is a world-space XYZ array in metres. All three fields are absent when `changed` is zero.
- The partitioned solver counts each cell in its owning block and ignores halo repetitions. Integer sums keep centres independent of processing order. The report describes the effect of a brush, without storing a per-cell list or creating debris.

## Removed cells as a PLY point cloud

Select a cut in **Review Solid Edits…** and choose **Save Removed Cells…**. The export uses the draft order shown in the sheet. Applying that order to the project remains a separate step. Save to a new file. The command accepts the same mesh, cell, scale, fit, CPU or GPU and partition settings as the edit report.

```sh
svo-bake removed-cells Examples/StrokeReview.svoproject --step 1 --out cut.ply --json
svo-bake removed-cells Examples/StrokeReview.svoproject --step 2 --out repeated.ply --json
```

**What the points mean.** The step number starts at 1 and counts every stroke, including paints and additions. Only cuts can be exported. Each vertex represents one occupied cell removed by that step, with its stored colour and roughness immediately before removal. Later edits do not change that event. Cells whose normals change on a surviving wall are excluded. A repeated cut with no effect produces a valid empty PLY on the command line. The app disables export for that row.

For the example, step 1 produces 624 vertices centred around (0.5, 0.5, 0.5) m. That is 39.936 L at 4 cm per cell. Step 2 produces zero vertices. The point cloud carries no normals, velocity, mass, shape samples or original mesh. The host chooses a physics model and can group cells into fragments. A grid key identifies a location within the current bake. Keep the source revision or recipe hash with a cached point cloud, since the file does not authenticate the scene.

### Binary layout

The ASCII header declares `binary_little_endian 1.0`, a vertex count, the properties below and no faces. Its comments store the one-based sequence, cell edge and grid origin in metres. The payload begins immediately after the newline following `end_header`. Records are 32 bytes in strictly increasing Morton order. Positions are cell centres in the scaled world coordinates used by `edit-impact`.

| Byte | Property | Encoding |
| ---: | --- | --- |
| 0, 8, 16 | x, y, z | Three little-endian Float64 values in metres |
| 24, 25, 26 | red, green, blue | The stored RGB bytes |
| 27 | roughness | The fourth material byte |
| 28 | morton | UInt32 grid key with X, Y and Z bits interleaved from least significant, ten bits per axis |

The ordinary bake allocates no point list. Exporting one cut stores one 64-bit key and material pair per removal before sorting. Each partition records only its own cells. The export rejects more than two million points, even in partitioned mode. At that limit the records use 64 MB and the unsorted keys use 16 MB, plus ordinary bake and sorting storage. The file is published only after successful validation and never overwrites an existing destination.

### Host check

The [C++23 reader](../Runtime/svo_removed.hpp) expects the exact property order and header written here. Keep the input bytes alive and immutable. Opening checks size, grid values, coordinate consistency and order. `at(i)` returns the world centre, RGB bytes, roughness, Morton key and a `position()` helper for octree lookup. The [standalone check](../Tests/Runtime/removed.cpp) verifies membership and material against the before and after snapshots and rejects truncated, reordered or inconsistent records.

From the disk image root, run `./Tests/Runtime/check_removed.sh`. From a checkout, pass a built tool as the first argument. The script compiles with Clang in temporary storage and leaves the inputs unchanged.

```sh
./Tests/Runtime/check_removed.sh /path/to/svo-bake
```

## Reproduce a bake

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 2 \
  --edit cut,0.5,0.5,0.5,0.2 --out cavity.svoproject
"$cli" compare cavity.svoproject --width 128 --json
"$cli" bake cavity.svoproject --out cavity.svo
"$cli" inspect cavity.svo --json
```

The `recipe` command saves a normal source project with embedded mesh bytes. Append more edits by passing the saved project as input and a new project as output. The same `--solid` and repeatable `--edit` options work with `bake`, `demo` and `compare`. An edit enables solid mode. Each argument has the form `operation,x,y,z,radius`. For additions or colour painting you can append `,amber`, `,slate` or `,chalk`. Comparison uses the original triangles as its depth reference. A deliberate opening can produce missed triangle hits. The report separates surface cells, cells filled before edits, counts removed, added and painted across operations, and final occupancy.

## Nested shells and cavities

Choose **Solid interiors → Shell fill** in the inspector. **Union** fills every shell independently and remains the default. Use it for overlapping masonry. **Even–odd** leaves a cavity inside the second shell, fills an island inside the third and continues alternating. Winding direction does not change the filled region. Two intersecting shells leave the interior of their overlap empty under this rule. Original surface cells and their attributes survive either choice. A gap narrower than the voxel size can close.

Try [Nested.obj](../Examples/Nested.obj). It has a one-metre block, an inner boundary from 0.25 to 0.75 m and a central insert from 0.4 to 0.6 m on each axis. In **Mesh** mode set **Cutaway depth** near one half. The ray viewer still shows the outer surface at export resolution.

```sh
mkdir -p build
work="$(mktemp -d "$PWD/build/shells.XXXXXXXX")"
svo-bake inspect Examples/Nested.svobake --json
svo-bake bake Examples/Nested.svobake --out "$work/hollow.svo"
svo-bake bake Examples/Nested.svobake --shell-union --out "$work/union.svo"
svo-bake recipe Examples/Nested.obj --shell-parity --cell-cm 2 --out "$work/insert.svoproject"
svo-bake bake "$work/insert.svoproject" --partitioned --out "$work/packed.svo"
cmp "$work/hollow.svo" "$work/packed.svo"
```

Either shell option enables solid fill for meshes. `--shell-parity` selects even–odd and `--shell-union` restores union. They cannot be combined. At 2 cm, the fixture has 132,651 occupied cells with union and 121,815 with even–odd. Conservative triangle coverage keeps a 23 × 23 × 23 air region around an 11 × 11 × 11 solid insert. Replaying a log after changing fill rules requires an identical unedited SVOB base.

Each component must have even crossing counts independently. Even–odd then pairs the combined crossings in height order within each column. The single-pass limit is four million combined crossings for this rule. Partitioning uses the same order and splits busy column windows. A point shared by disconnected triangle fans, duplicate coincident faces, a face that collapses at bake precision or a lost grid margin causes the strict even–odd check to fail. Separate touching shells or recenter distant coordinates. This check cannot prove that arbitrary surfaces are free of self-intersections.

The stored Float32 origin and edge define the grid. Even when the mesh coordinates themselves are exactly representable, moving a surface near a cell boundary can change coverage. In a two-shell control with 2 cm cells, translating the model by 1,000 m on every axis shifted the inner planes from about 13.0000003 and 38.0000008 to 13.0004886 and 38.0004891 cells. The open interior grew from 23³ to 24³ cells. Use local coordinates for a repeatable boundary placement.

### Save and exchange

Existing surface and union recipes remain version 1 with no `shellParity` field. A version 2 `.svoproject` requires both `solid: true` and `shellParity: true` on an editable mesh. Version 2 `.svobake` files set both fields under `options` and set `suite.toolFormatVersion` to 2. Older readers reject the new recipe instead of silently filling its cavities. Switching back to union, or turning off **Solid interiors**, returns to a version 1 recipe. History keeps each choice. Ordinary SVOB snapshots and version 2 streams retain their existing binary formats.

## Capsule and attribute brushes

Choose **Solid interiors** in the inspector and select a brush. Coordinates use the scaled world space of the baked scene, in metres. For a capsule supply both endpoints and the radius. Identical endpoints give a sphere. Use the **Roughness** ray display to inspect the byte channel directly. Dark means smooth and light means rough. Switch back to **Shaded** for colours. Roughness is a diagnostic channel here. The preview does not simulate a physical surface finish.

| Action | Sphere | Cube | Capsule | Last argument |
|---|---|---|---|---|
| Remove occupancy | `cut` | `cut-box` | `cut-capsule` | None |
| Add occupancy | `add` | `add-box` | `add-capsule` | Optional material |
| Change RGB | `paint` | `paint-box` | `paint-capsule` | Optional material |
| Change roughness | `roughness` | `roughness-box` | `roughness-capsule` | Required byte from 0 to 255 |

```sh
cli=.build/release/svo-bake
mkdir -p build
work=$(mktemp -d "$PWD/build/stroke.XXXXXXXX")
"$cli" recipe Examples/Cube.obj --solid --cell-cm 1.5 \
    --edit cut-capsule,0.42,0.44,0.5,0.58,0.56,0.5,0.2 --out "$work/Base.svoproject"
"$cli" repaint "$work/Base.svoproject" \
    --edit paint-capsule,0.2,0.5,0.02,0.8,0.5,0.02,0.04,chalk \
    --edit roughness-capsule,0.2,0.5,0.02,0.8,0.5,0.02,0.04,32 \
    --json --out "$work/Painted.svo"
```

Use `recipe` with the same edits and a fresh `.svoproject` path to keep editing. `repaint` accepts only colour and roughness edits on a solid `.svoproject` or `.svobake`. It refuses baked input and existing destinations. The CLI first builds the source once. The local phase tests only the brush bounds, resolves occupied Morton keys through the existing nodes and writes only the requested attribute bytes in a detached copy of the contiguous snapshot. An empty brush has no effect. Nodes, occupancy, unrelated attributes and the chunk directory remain byte-identical. The previous snapshot stays valid.

The app uses this path for appended paint on a solid ray preview without a chunk cache. On deeper cached trees, cuts, additions and paint can all update individual subtrees. Undo, a changed mesh or modified grid controls rebuild from the source. The mesh preview uses a coarser grid. For both paths the capsule test minimises segment-to-cell-box squared distance on the intervals between the six box planes. This covers oblique crossings and tangencies. Exposed cut faces point toward the nearest point on the segment.

`written_chunks` counts distinct leaf chunks receiving changes. `leaf_writes` counts changed leaves per stroke, so two channels on the same leaf may count twice. The directory has one root chunk for trees up to depth six. Deeper trees group leaves under depth-five prefixes. The patch path still copies the whole byte buffer and the viewer uploads a whole buffer. It provides no mutable file. Publish chunk versions with the separate [version 2 stream](#svob-version-2-streaming-layout).

## Distance brick brushes

`add-brick` and `cut-brick` stamp a small signed distance field into a solid volume. The brush is one 8 × 8 × 8 brick in the encoding of a Terrain 1.3 dense brick: 512 little-endian signed 16-bit samples, X fastest, then Y, then Z, 8192 units per brick cell, clamped to ±24576, with zero and negative solid. A brush must contain at least one solid sample. Its file is exactly 1,024 bytes.

```sh
svo-bake brick Examples/Hollow.terrain --json
svo-bake brick Examples/Hollow.terrain --at 2,1,1 --out knob.i16
svo-bake recipe Examples/Cube.obj --solid --cell-cm 5 --out base.svoproject
svo-bake bake base.svoproject --brick Examples/Knob.i16 \
  --edit add-brick,0.5,1.31,0.5,0.3,slate --edit cut-brick,0.8,0.2,1.0,0.28 --out stamped.svo
```

`brick` lists the dense bricks of a bundle that hold a solid sample, or copies one to a new `.i16` file. [Knob.i16](../Examples/Knob.i16) is brick [2, 1, 1] of the [Hollow fixture](../Examples/Hollow.terrain), the cap of its outcrop. Any other source of 512 samples works too. An edit has the form `add-brick,x,y,z,halfExtent` with an optional material, or `cut-brick,x,y,z,halfExtent`. One `--brick` file serves every brick edit of a command. Use `recipe` or `append` in steps to combine different brushes. In the app, choose **Add brick** or **Cut brick** under **Solid interiors**, then **Load Brick…**.

The brick spans the centre plus and minus the half-extent on each axis, so its samples are two sevenths of the half-extent apart. A cell is stamped when its centre lies inside that cube and the trilinear field there is zero or negative. This is a centre test. Spheres, boxes and capsules test the whole cell box, so a brush is not conservative in that sense. An addition fills empty cells with the chosen material and the brush gradient as normal. A cut removes occupied cells and gives the six neighbours that remain the gradient pointing into the opening. Cells outside the power-of-two root are ignored, as for other edits. Removed and added counts appear with the other solid statistics.

The editable JSON stores the samples as a base64 `brick` string on those two operations only. Projects, recipes and logs without a brush keep their earlier bytes, and earlier releases of this tool refuse a project or portable recipe that contains one. Brick edits count towards the 128-edit limit and the shared candidate budget. A brush is resampled at the bake resolution, so cells much larger than its sample spacing lose detail.

On the 1 m cube at 1.25 cm (531,441 cells, 9,262 chunks), adding the knob with a 0.25 m half-extent on the top face added 5,665 cells, and a [version 2 stream](#svob-version-2-streaming-layout) rewrote 147 chunks. Cutting it at the centre with a 0.5 m half-extent removed 85,277 cells, rewrote 667 chunks, emptied 1,109 and kept 7,486. Each command took 0.23 to 0.28 s of user time against 0.25 s for the unedited bake on an Apple M5, single Release runs on a shared machine. The full rebuild dominates. [The tests](../Tests/KitTests/BrickBrushTests.swift) replay four stamps of two brushes against an independent eight-corner evaluation with no differing cell, and check that a 0.25 m ball brush stamps every 5 cm cell centred within 0.24 m and none beyond 0.26 m. The CPU check in Tests/Runtime/brick.cpp now tests an octahedral 8³ brick cut at (0.5, 0.5, 0.5) m with a 0.2 m half-extent on a 2 cm solid cube. The independent eight-corner field is monotone along rays from its centre, allowing bisection of the first zero. All 100,000 directions (seed 20261219) reached solid material. Maximum absolute error was 14.025 mm, below the 34.641 mm diagonal. This check covers that cavity, not arbitrary non-monotone stamps.

## Portable scene recipes

A `.svobake` is a small, external-scene recipe for the CLI. Keep it alongside its OBJ or self-contained glTF 2.0 scene (`.gltf` or `.glb`), or put the scene in a subfolder and move the full tree together. The [sample recipe](../Examples/Cube.svobake) uses [Cube.obj](../Examples/Cube.obj) at 5 cm, cuts a sphere, adds a slate box and paints a chalk inset. It produces 8,475 occupied cells.

Use `resolve` to make a self-contained `.svoproject` for the native editor. The recipe keeps a stable UUID and the SHA-256 of exactly one scene. Its own format version is independent of SVOB and SVOE. The recipe has no undo journal. Resolution creates a new editor document, without the recipe envelope. Existing `.svoproject` files can still be baked directly.

In the Mac app choose **File → Import Portable Recipe…**. Select a recipe and a new project name. The importer checks the original file and validates the bake before opening the editable project. **Inspector → Export Portable Recipe…** is available for embedded OBJ and glTF sources. Select the original mesh and a new recipe beside it or in an enclosing folder. For an imported Voxel Scan, select the original `scene.gltf` inside the capture and save the recipe outside the capture. Changed meshes and occupied destinations are rejected.

### Reproduce the sample

Run these commands from the checkout root.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
work="$(mktemp -d "$PWD/build/portable.XXXXXXXX")"
cp Examples/Cube.obj Examples/Cube.svobake "$work/"
"$cli" inspect "$work/Cube.svobake" --json
"$cli" bake "$work/Cube.svobake" --out "$work/Recipe.svo"
"$cli" resolve "$work/Cube.svobake" --out "$work/Edited.svoproject"
"$cli" bake "$work/Edited.svoproject" --out "$work/Embedded.svo"
"$cli" bake "$work/Cube.obj" --cell-cm 5 --solid \
  --edit cut,0.5,0.5,0.95,0.33 --edit add-box,0.5,0.5,0.745,0.14,slate \
  --edit paint,0.5,0.5,0.89,0.07,chalk --out "$work/Direct.svo"
cmp "$work/Recipe.svo" "$work/Embedded.svo"
cmp "$work/Recipe.svo" "$work/Direct.svo"
```

Both comparisons should be silent. The three outputs have SHA-256 `f2a350a51c28697123d260f9a0b979cae20def11067109967e852499f50fc05a` on the supplied CPU fixture.

### Pack, inspect and relink

Use the same working folder to make a clean solid recipe, apply the example's ordered operations through SVOE, then convert the self-contained editor document back to an external recipe.

```sh
"$cli" pack "$work/Cube.obj" --cell-cm 5 --scale 1 --solid --out "$work/Base.svobake"
"$cli" edit-log "$work/Cube.svobake" --out "$work/Changes.svoedits"
"$cli" replay "$work/Base.svobake" "$work/Changes.svoedits" --expect-count 3 --out "$work/Replay.svo"
cmp "$work/Direct.svo" "$work/Replay.svo"
"$cli" pack "$work/Edited.svoproject" --scene "$work/Cube.obj" --out "$work/Converted.svobake"
cp "$work/Cube.obj" "$work/Replacement.obj"
"$cli" relink "$work/Converted.svobake" --scene "$work/Replacement.obj" --out "$work/Relinked.svobake"
"$cli" inspect "$work/Relinked.svobake" --json
```

`pack` creates a new identity. For an existing editor project the named source must match its embedded mesh byte for byte. Packing an OBJ or glTF directly also accepts `--fit`, `--partitioned`, `--cpu` or `--gpu`, and repeated `--edit` arguments. The `recipe` command also selects this format when its output ends in `.svobake`. A recipe can be used as input to `compare`, `edit-log`, `append` and `replay`.

The optional `partitioned` flag preserves a large mesh's bake path through packing, inspection, resolution and relinking. Ordinary single-pass recipes keep the original bytes and omit this key. Older readers with a fixed option list reject recipes that use it. The SVOB output format stays unchanged.

`inspect` reports `current`, `changed`, `missing` or `unsafe`. Even a comment changes the source hash. A stale, missing or unsafe scene blocks resolution and baking. After reviewing a new scene, run `relink` with the file to accept, even if its name stayed the same. Relinking validates the replacement using the saved options, preserves the UUID, requires the same scene kind and writes a new recipe. Keep the previous recipe until its replacement is checked. Portable outputs require fresh paths.

### JSON layout and limits

| Field | Meaning |
| --- | --- |
| `format`, `version` | `io.github.theisegoria.voxeloctreebaker.recipe`, integer 1 for surface or union, 2 for even–odd, 3 for a selected morph pose |
| `suite` | `studio.project` schema 1, UUID `projectId`, tool `svo-bake`, `toolFormatVersion` matching the recipe version, `createdWith` version and one reference |
| `suite.references[0]` | Role `scene`, kind `obj`, `gltf` or `glb`, relative path and lowercase SHA-256 of the source bytes |
| `options` | `cellCM` in 0.5–100, `sourceScale` in 0.001–4, Boolean `fit` and `solid`, `shellParity: true` required in version 2 and optional for version 3 solids, optional Boolean `partitioned`, `surface` set to `cpu` or `metal` and up to 128 ordered `edits` with the editor's operation and material semantics |

Version 3 requires `options.morphPose` with a zero-based integer `clip` and finite nonnegative `seconds`. The scene must be GLB or glTF. The equivalent editor project uses a top-level `morphPose`. Versions 1 and 2 omit this field. Clearing the pose restores the previous format for that fill rule. Older readers reject a posed document so it cannot silently bake the base shape. The SVOB runtime file layout is unchanged.

Recipes are limited to 512 KiB and scenes to 256 MiB. Use local regular files. Absolute stored paths, parent traversal, links, hidden files and credential paths are rejected. Only the selected mesh is referenced. Embedded glTF buffers are required. OBJ sidecars, terrain folders, procedural demos and baked SVOB files cannot act as portable scene sources. Viewer settings are omitted. Choosing a Metal surface still leaves solid filling and edits on the CPU.

## Binary edit logs

**Inspector → Solid interiors → Save Log** writes the current edits to a new `.svoedits` file. Keep the original solid `.svoproject`. **Replay Log** validates the source and the resulting occupancy before changing the document. Undo restores the previous list. Replay accepts a clean source or a source whose existing edits are a matching prefix. It replaces that prefix with the full list exactly once. Conflicting edits are rejected.

The CLI also supports appending to an existing log. Try this in a new folder under the checkout.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
work="$(mktemp -d "$PWD/build/svoe.XXXXXXXX")"
base="$work/base.svoproject"
log="$work/changes.svoedits"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 10 --out "$base"
"$cli" edit-log "$base" --edit cut,0.5,0.5,0.5,0.16 --out "$log"
"$cli" append "$base" "$log" --expect-count 1 \
  --edit add-box,0.5,0.5,0.5,0.05,slate --edit paint,0.5,0.5,0.5,0.04,chalk
"$cli" inspect "$log" --json
"$cli" replay "$base" "$log" --expect-count 3 --out "$work/replayed.svo"
"$cli" replay "$base" "$log" --expect-count 3 --out "$work/edited.svoproject"
"$cli" bake "$base" --edit cut,0.5,0.5,0.5,0.16 \
  --edit add-box,0.5,0.5,0.5,0.05,slate --edit paint,0.5,0.5,0.5,0.04,chalk \
  --out "$work/direct.svo"
cmp "$work/direct.svo" "$work/replayed.svo"
```

`edit-log` includes the source project's edits before any additional `--edit` options. At least one operation is required. The three-operation example produces a 192-byte log. A receiver needs the source mesh and bake settings to reconstruct a new snapshot. The original baked file stays immutable. Opening a v1 `.svo` directly, choosing a surface recipe or selecting a terrain bundle cannot start a solid replay.

`append` locks the file, validates all previous records, verifies the unedited base and checks the proposed final occupancy before appending and syncing the new records. It rejects symbolic links and multiple hard links. The optional `--expect-count` compares the count before append or replay. Use it whenever the caller knows which revision to expect. An incomplete last record fails validation. A log cut at a complete record boundary is itself a valid earlier revision, so only an external expected count can detect that loss. Recheck the count after a storage error. A batch can end on a complete prefix. Creating a log and replaying to disk both publish to a new destination without replacing existing files.

### SVOE version 2 for brick brushes

A log that holds a [brick brush](#distance-brick-brushes) is written as version 2. Every other log is still version 1, byte for byte as before, and a version 2 file without a brush is invalid, so each list of edits has one encoding. The header layout is unchanged apart from the version value 2. The reader in earlier releases requires version 1 and rejects these files at the header. The current Studio Link pin sends both versions unchanged. A host supporting v1 alone acknowledges rejection of a v2 log.

Version 2 adds operation 14 `cut-brick`, 15 `add-brick` and 16 brick samples. A brush occupies 33 consecutive 56-byte records. The first carries the operation, the material payload, the centre and the half-extent in the usual fields. The next 32 have operation 16, a payload counting 0 through 31, and 32 raw sample bytes in offsets 16 through 47, in file order. All 33 have consecutive sequence numbers and the same chained checksums as any record. Samples out of order, a brush cut short and samples outside ±24576 are rejected. The largest version 2 file is 236,568 bytes. The CLI still counts logical edits.

`append` cannot add a brush to a version 1 log, because the version is part of the checksummed header. Save a new log with `edit-log`. A version 2 log accepts further brushes and ordinary edits without rewriting its prefix. `inspect` reports the version and a `brick_crc32` for each brush.

### SVOE v1 wire format

Integers are unsigned little-endian. All CRCs use CRC-32/ISO-HDLC as in zlib. The target is the **entire canonical unedited solid SVOB file**, including header, cells and directory. Every record uses the same immutable target. The 24-byte header has no mutable count.

| Header offset | Contents |
| ---: | --- |
| 0 | Four ASCII bytes SVOE |
| 4 | UInt32 version 1 |
| 8 | UInt32 target CRC |
| 12 | UInt64 target byte count |
| 20 | UInt32 CRC of header bytes 0 through 19 |

The header is followed by up to 128 logical edits. Each occupies one 56-byte record, or two for a capsule. The largest extended file is 14,360 bytes. Existing single-record operations retain their original encoding. Older readers must reject unknown operation codes.

| Record offset | Contents |
| ---: | --- |
| 0 | UInt64 sequence, starting at 1 and increasing by exactly 1 |
| 8 | UInt16 operation, 1 cut, 2 add, 3 paint, 4 cut-box, 5 add-box, 6 paint-box, 7 cut-capsule, 8 add-capsule, 9 paint-capsule, 10 roughness, 11 roughness-box, 12 roughness-capsule, 13 endpoint |
| 10 | UInt16 payload, 0 for cuts and endpoint records, 1 amber, 2 slate or 3 chalk for additions and colour, 0…255 for roughness |
| 12 | UInt32 target CRC matching the header |
| 16, 24, 32 | Three little-endian IEEE 754 Float64 centre coordinates in scaled world metres |
| 40 | Float64 radius or cube half-extent in metres |
| 48 | UInt32 previous record CRC, or the header CRC for the first record |
| 52 | UInt32 CRC of this record's bytes 0 through 51 |

A capsule record stores its first endpoint in the centre fields and requires a following type 13 record containing the second endpoint at offsets 16, 24 and 32. It repeats the radius bit for bit. The two records have consecutive physical sequence numbers and independent chained checksums. An isolated endpoint or an incomplete capsule is invalid. The CLI reports logical edit counts, including for `--expect-count`. Appending a capsule never rewrites the existing prefix.

The editable JSON adds optional `end` (three world coordinates) only for capsule operations and `roughness` (integer 0…255) only for roughness operations. A roughness edit replaces byte 3 of existing leaf attributes. Colour paint replaces bytes 0…2. Neither alters the other channels or occupancy. SVOB snapshot layout and read-only semantics are unchanged.

Centres are finite and limited to ±4 × 10¹² metres per axis. Size must be positive, finite and at most 4 × 10¹² metres. Palette RGB values before quantisation are amber (0.88, 0.43, 0.17), slate (0.27, 0.42, 0.52) and chalk (0.85, 0.82, 0.74).

`Engine.validateEditLog(_:)` checks the structure and returns the logical edit count. A Swift host with the original SVOB can use `Engine.validateEditLog(_:against:expectedCount:)` to verify the target and count before accepting a transfer. CRCs detect accidental damage and mismatches. They provide no authentication. `Engine.replayEditLog(_:onto:expected:)` builds a checked project from the source and ordered edits. [Regression tests](../Tests/KitTests/EditLogTests.swift) cover byte-identical replay, unsupported fields with recomputed checksums, missing records, conflicting recipes, concurrent writers and unchanged files on validation failure.

## Rules and limits

- Use a triangulated, watertight mesh with exactly two incident triangles per undirected edge. Vertex positions are welded by exact coordinate equality after import. Open, non-manifold and degenerate inputs fail explicit solid requests. Disable **Solid interiors** to bake a surface. Edge pairing alone cannot detect every self-intersection or a non-manifold vertex.
- A positive-Z scan through XY cell centres pairs crossings within each edge-connected shell by default. Half-open projected triangle edges assign a shared diagonal to one face. Independent shells combine by union unless [even–odd fill](#nested-shells-and-cavities) is selected. Original surface attributes win. Interiors take 62% of the entry face’s base colour and a placeholder negative-Z normal. Cut faces use the shape’s inward normal.
- Sphere, capsule and axis-aligned cube operations touch cells whose boxes overlap the primitive, including tangencies. Cuts only remove occupied cells, additions populate empty cells with the selected material, and painting affects only existing cells. Operations outside the power-of-two root have no effect. The preview uses its own coarser grid, so inspect the full ray view before export. An entirely empty result is rejected.
- The baker limits total occupancy to two million leaves, projected crossings to four million per component and combined fill spans and edit candidates to 75 million. It still applies the original triangle test budget. Raise cell size, split large scenes or add `--partitioned`. The [partitioned baker](Engine.md#partitioned-solids-and-edit-logs) fills and edits one block at a time, writes the same bytes and raises these limits to the 4 GiB file, 256 million crossings and 4.8 billion span and edit cells. GPU fill and custom materials remain open. A host can pick up changed chunks from a [version 2 stream](#svob-version-2-streaming-layout).

## Reference checks

The [nested-shell tests](../Tests/KitTests/SolidTests.swift) compare every cell in the example, reverse the winding, check overlapping blocks and compare packed output with the single pass under forced column splits. A second fixture uses two concentric torus skins. It checks the analytic inner void and wall outside a 3 cm band covering voxel and tessellation error.

Three additional local 1 cm CPU bakes tested curved surfaces at depth ten. A pair of corrugated tubular knots with 184,320 triangles and 3.1 mm between skins held 9,549,086 cells with union and 2,094,333 with even–odd. The 4,096 sampled positions along the two centrelines were all occupied under union and all empty under even–odd. At this resolution the conservative surfaces cover the thin wall. A single trefoil with 4,774,467 cells and three interwoven knots with 14,546,426 cells produced identical bytes under both rules. These are procedural mesh checks on a local Apple silicon build.

`script/test_solids.sh` compares a saved project replay against direct export, then tests the portable C++ reader on the one-metre cube with 2 cm cells. The 20 cm cavity removed 5,233 of 132,651 cells. All 100,000 directions from its centre reached solid material. The maximum absolute hit error was 3.1941 cm, below the 3.4641 cm voxel diagonal. These results cover this particular cavity.

The same test casts 100,000 directions from the middle of a tilted capsule with a 20 cm radius and a 20 cm segment. The analytic reference independently intersects the cylindrical side or the forward hemisphere. No ray escaped. Mean absolute radial error was 16.032 mm and maximum was 34.723 mm. One oblique ray exceeded the 34.641 mm diagonal by 0.082 mm. All rays met the geometric bound for a conservative cut, between the original shape and that shape expanded by one diagonal. Expansion is measured normal to the surface and can give a longer distance along an oblique ray.

A separate 1.5 cm cube fixture painted chalk and roughness 32 into 1,263 of 314,432 leaves across 47 of 4,914 chunks. The C++ reader confirmed RGB and roughness changes and unchanged normal, metalness and emission bytes. A full rebake, local repaint and appended-log replay produced identical files. The Swift test also checks every unaffected chunk, immutable source data and invalidation after a topology or cell-size change.

### Edit timings

The Mac streaming export reuses the current deep solid preview when the complete recipe matches.
Each save compares its live payloads with the destination. A fresh file or a different grid starts
at generation one without stale empty entries. A separate file history keeps its own chunk versions.
An old preview, including one from before an undo, falls back to the reference bake.


The December Release benchmark on one Apple M5 (24 GiB, macOS 27.3 build 26C62) used the one-metre solid cube at 1.25 cm. Each sphere enters the near face by 20 cm to leave a valid solid at all three radii. Two clean runs per commit, in milliseconds, include validated stream assembly and atomic replacement. The initial loaded base and mesh import are outside the incremental timer. The full path receives the previous file bytes and rebuilds the edited recipe. These are single-shot observations on a shared Mac.

| Radius | Full at e06af99 | Incremental at 8a91d99 | Incremental with viewer code at 2556f2f |
| --- | ---: | ---: | ---: |
| 0.5 m | 208.813, 205.290 | 40.572, 47.424 | 51.966, 47.704 |
| 1 m | 188.452, 205.619 | 59.230, 54.005 | 57.870, 59.236 |
| 2 m | 280.506, 198.575 | 87.309, 71.378 | 71.280, 65.056 |

The 1 m edit rewrote 593 live payloads among 9,261 subtree entries on every run. Empty entries and the resident block are separate. This measures CPU publication only. Metal covers triangle tests and display. It has no solid edit kernel.

#### Earlier slab measurements

Build the Release CLI, then run `python3 script/measure_edits.py`. Set `SVO_METAL_SURFACE=1` to repeat the cut with the Metal triangle path and compare output bytes. Each number below is the median of three Apple M5 runs in milliseconds. Each sphere sat at the centre of a closed 5 × 0.2 × 5 m slab at the default 2 cm cell size. All radii cross the slab faces.

| Radius | Local roughness | Source bake | Full roughness command | CPU cut command | Metal surface cut command |
|---|---:|---:|---:|---:|---:|
| 0.5 m | 1.782 | 198.258 | 214.710 | 209.450 | 224.121 |
| 1 m | 8.066 | 194.852 | 220.339 | 215.213 | 223.284 |
| 2 m | 45.776 | 196.306 | 289.747 | 332.501 | 276.189 |

The first two columns time separate phases inside `repaint` and exclude file publication. The last three include process startup, geometry construction, editing, encoding and disk output. Metal accelerates the initial triangle pass only. Solid fill and all brush operations run on CPU. CPU and Metal-assisted cuts matched byte for byte in these trials. The local phase is relevant to a cached editor preview. It cannot predict display refresh or total command time.

The 2 cm aqueduct had 16,198 surface and 12,356 interior cells. The 48 × 48 comparison missed zero source hits. With solid mode off the aqueduct export and sample project matched their pre-change bytes. The Swift tests also cover add-back occupancy, paint, open and non-manifold failures, invalid edits, masked edits and read-only imports.

## SVOB version 2 streaming layout

Keep the primary input separate from the output. The CLI rejects a stream output that points back to the input through a hard link, symbolic link or different spelling on a case-insensitive disk. For a live update, use the original mesh or project as input and pass the stream path to both `--previous` and `--out`. When reading a terrain bundle, save streams, snapshots, recipes and extracted bricks outside the source folder.

Version 2 is optional. Every bake, export, edit log and refinement pair still reads and writes [version 1](Engine.md#svob-version-1), byte for byte as before. Only `svo-bake stream` and **Inspector → Export → Export Streaming Octree…** write version 2. The viewer, `inspect`, `render` and `stream` read both versions. Version 1 readers, including `Runtime/svo.hpp` and `Runtime/svo_stream.hpp`, reject a version 2 file at the version field. `svo-bake flatten` converts a stream back to the canonical version 1 bytes.

A stream holds the same tree as version 1. It stores each chunk as one independent byte range with its own version and checksum, behind a directory at the front of the file. A host that already holds generation N can read the directory of generation N+1 and fetch only the chunks whose version changed.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
work="$(mktemp -d "$PWD/build/v2.XXXXXXXX")"
"$cli" stream Examples/Cube.obj --solid --cell-cm 1.25 --json --out "$work/live.svo"
"$cli" stream Examples/Cube.obj --solid --cell-cm 1.25 --edit cut-box,0.5,0.5,0.5,0.2 \
    --previous "$work/live.svo" --json --out "$work/live.svo"
"$cli" inspect "$work/live.svo" --json
"$cli" flatten "$work/live.svo" --out "$work/flat.svo"
./script/test_stream.sh
```

`stream` accepts any bake input and the usual bake options, or an existing `.svo` of either version. `--previous` names the last published stream of the same grid. The output may replace it. Publication writes a temporary file and renames it, so a reader sees the complete old file or the complete new one. The editor command treats a valid stream of the same grid at the chosen destination as the previous generation, and starts again at generation 1 otherwise. A file on its own cannot prove the source mesh or the existing edit prefix. The default stateless command therefore recomputes the input. Use the following commands to compare an explicitly bound incremental run with the reference.

~~~sh
svo-bake stream Examples/Cube.obj --solid --cell-cm 1.25 --out base.svo
svo-bake stream Examples/Cube.obj --solid --cell-cm 1.25 --previous base.svo --incremental --edit cut-box,0.5,0.5,0.5,0.2 --out edited.svo
svo-bake stream Examples/Cube.obj --solid --cell-cm 1.25 --previous base.svo --full-rebuild --edit cut-box,0.5,0.5,0.5,0.2 --out reference.svo
cmp edited.svo reference.svo
~~~

The CLI verifies the unextended recipe against the previous canonical bytes and materials before applying the new strokes. In a live host, initialise a StudioKit SolidPublication once and keep the result of each throwing appending call. The cached state includes the exact solid fill, prior edits, packed attributes and remaining budget. The Mac ray preview reuses this state for a matching recipe prefix. Undo, source changes, root-only files and strokes whose combined boxes cover over two million potential block cells use a full rebuild. Pass fullRebuild set to true to select the reference explicitly.

Each appended shape selects depth-five Morton ranges from its clipped bounds plus a one-cell margin. The baker decodes just these subtrees, applies the ordered operations with the original intersection rules, updates the six exposed neighbours of removed cells and encodes changed blocks with chunk-relative links. Rebuilding all resident masks and child indices propagates occupancy to the root. SVOB has no internal colour averages. The writer preserves unchanged ranges and versions and validates the assembled file. Publication still copies the finished byte stream and builds the canonical reader view. This limits the speedup for large files.

### Generations and chunk versions

- A new stream has generation 1 and every entry has version 1.
- With a previous stream, a chunk whose bytes are unchanged keeps its version and its bytes. A changed or new chunk takes the new generation as its version.
- A depth-five block that lost all its cells keeps a directory entry with no payload. This explicitly empty entry takes the generation in which the block was emptied and stays until the block is occupied again.
- The generation advances by one when a chunk, the solid flag, the material table or source metadata changes. For example, a terrain cut that touches only air updates the cut count without changing any chunk version. Republishing an unchanged scene returns the previous bytes.
- The grid must match the previous stream in depth, cell size and origin, bit for bit. Otherwise start a new stream.

### Header

Integers are unsigned 32-bit little-endian. CRC-32 is the zlib convention used by SVOE. The header is 160 bytes. Offsets 12 through 43 and 56 through 127 have their version 1 meaning, including the optional [terrain provenance](#optional-terrain-provenance).

| Offset | Meaning |
|---:|---|
| 0, 4, 8 | ASCII `SVOB`, version 2, header length 160 |
| 12, 16, 20 | Tree depth, node count and attribute count over all live chunks |
| 24 | Directory entry count, 1–65,536, including empty entries |
| 28–43 | Cell size and origin as in version 1 |
| 44, 48, 52 | Byte offsets of the directory (160), the interior material table and the first chunk |
| 56–127 | Source triangle count and reserved bytes as in version 1 |
| 128 | Flags. Bit 0 marks a snapshot baked with solid interiors. Other bits are zero |
| 132 | Generation, starting at 1 |
| 136 | Interior material count, 0–65,535. Nonzero only with the solid flag |
| 140 | Live chunk count |
| 144 | File byte count |
| 148 | CRC-32 of the directory and material table |
| 152 | Reserved, zero |
| 156 | CRC-32 of header bytes 0 through 155 |

### Directory, materials and chunks

Each directory entry is 32 bytes. Entry zero is the resident chunk with prefix 0 and level 0. It is always live. Later entries have level 5 and strictly increasing Morton prefixes below 32,768. A tree of depth six or less has only the resident entry.

| Entry offset | Meaning |
|---:|---|
| 0, 4 | Morton prefix and level |
| 8 | Version, from 1 to the header generation |
| 12 | Byte offset of the chunk, or 0 for an empty entry |
| 16, 20 | Node count and attribute count. Both are 0 for an empty entry |
| 24 | CRC-32 of the chunk bytes, or 0 for an empty entry |
| 28 | Reserved, zero |

The material table follows the directory. It holds one 8-byte attribute record per closed source shell in order of lowest source triangle index. Each record uses that triangle’s roughness, metalness, 62% of its base colour and a placeholder negative-Z normal. This is the nominal interior material of the shell. Each fill span takes its material from its own entry face, so interior cells in a multi-material shell can differ from this record. Surface bakes, terrain and version 1 input have an empty table.

Live chunks follow in directory order with no gaps. A chunk is its 8-byte nodes followed by its 8-byte attributes, in version 1 order. Child indices are relative to the chunk.

- In the resident chunk, nodes above level five index nodes of the resident chunk. A level-five node keeps its occupancy mask and stores zero as its index. Find its subtree by Morton prefix in the directory. That subtree must be live.
- In a subtree chunk, the children of the level-five node start at node 0. Inner nodes index nodes of the chunk. Nodes at the last level index attributes of the chunk.
- With depth six or less, the last-level nodes of the resident chunk index its own attributes.

The Swift reader uses the portable reader's CRC-32 routine for both header checksums and every chunk. It checks the packing, ordering, local indices and live links before rebuilding the version 1 layout.

The same traversal checks both reconstructed trees and standalone version 1 files. For depths above six, each level-five node must point to the first node of the chunk with its Morton prefix. Every descendant and attribute must stay in that chunk. A shifted boundary is invalid even when all counts add up and every attribute is reachable. The validator records one bit per node and cell, and derives the occupied bounds of each leaf group from its eight-bit mask. The file layouts are unchanged.

### Portable reader

`svo::chunk_stream` in `Runtime/svo_chunks.hpp` reads a stream from a local file. It keeps the header, directory, material table and resident chunk, plus one replaceable subtree chunk, inside a byte budget that defaults to 8 MiB. It checks each chunk checksum on load. `entry(i)` and `find(prefix)` expose versions and empty entries so a host can compare two generations. A reader keeps its file open and continues to serve the old generation after the path is replaced by a rename.

```cpp
#include "svo_chunks.hpp"

std::size_t changed(svo::chunk_stream& held, const std::filesystem::path& path) {
    svo::chunk_stream next(path);
    std::size_t count = 0;
    for (std::uint32_t i = 1; i < next.entries(); ++i) {
        const auto slot = held.find(next.entry(i).prefix);
        if (!slot || held.entry(*slot).version != next.entry(i).version) ++count;
    }
    return count;
}
```

### Measurements

`script/test_stream.sh` and the [Swift tests](../Tests/KitTests/StreamTests.swift) use the one-metre cube with solid interiors at 1.25 cm, a depth-seven tree of 531,441 cells in 9,262 chunks. Version 1 took 5,112,064 bytes and the first stream 5,186,200 bytes, 1.4% more. Cutting a 40 cm box from the centre published generation 2 with 495,504 cells. Of 9,261 subtree entries it kept 8,289 with identical bytes and version 1, rewrote 460 and left 512 explicitly empty. The resident chunk was rewritten because the occupancy masks above the emptied blocks changed. Flattening each generation reproduced the direct version 1 bake byte for byte. Adding the box back in the Swift test gave every emptied block a live entry at the new generation.

The portable check compared all 2,097,152 coordinates of each cube generation and of the 5 cm Crater terrain, and all 262,144 of the root-only aqueduct, against the version 1 reader. It replaced the live stream by rename half way through a scan. The open reader finished and repeated the old generation without a mismatch, and a new reader saw generation 2. The Swift tests also reject ten single-byte corruptions and eleven structurally inconsistent files whose checksums were recomputed.

**Limits.** A stream is limited to 4 GiB. The in-memory edit path keeps the original stream and a canonical snapshot while constructing a replacement. Studio Link accepts v1 and v2. The edit-log target and refinement pair still use canonical v1 snapshots. The stream has no per-chunk compression, authentication or partial-file transport of its own. A host that skips generations must compare the whole directory.

## Optional terrain provenance

Direct terrain bakes preserve the SVOB v1 header size, node, leaf and directory layout. ASCII `TRN1` at byte 60 introduces terrain-only provenance in the former reserved area. Bytes 64–95 store the 32-byte SHA-256 digest of the exact source manifest. The next six little-endian UInt32 values at offsets 96, 100, 104, 108, 112 and 116 are the baked square width in samples, subdivisions per metre, source minor version, removed centimetres summed across samples, removed voxel count and operation count. For a [cropped region](Engine.md#choose-a-region), the word at byte 120 holds the original map width. Full maps retain the original zero at 120. The word at 124 stays zero. The source triangle count is zero. Readers that only traverse the tree may ignore this block.

The [area brush](Engine.md#excavate-an-area) stores its expanded point digs in the existing project. The operation count at byte 116 counts individual points. The baker rejects a removed-cell count above UInt32 capacity. The material and drainage breakdown is available from `svo-bake digs --json` using the saved project. It is absent from the runtime header.

A [direct distance-brick bake](Engine.md#direct-distance-bricks) uses ASCII `TRV1` at byte 60 instead. Bytes 64–95 again hold the SHA-256 digest of the source manifest. The six UInt32 values at offsets 96 through 116 are the square sample width, voxels per volume cell edge, source minor version 3, the volume cell in millimetres, the brick count and the dense brick count. The source triangle count is zero.

For [volume cuts](Engine.md#carve-a-distance-volume), little-endian UInt32 at byte 120 counts the applied shapes and UInt32 at byte 124 counts the unique solid voxels removed. Both stay zero for an unedited bake. A shape that touches only air still counts as an operation. `inspect --json` reports `cut_count` and `removed_cells` when the shape count is nonzero. `compare --json` also reports `removed_cubic_metres` using the voxel edge cubed. The editable shape list belongs to the project. The octree stores only the final geometry and counts.

For a full map the first voxel starts at (−0.5, 0, −0.5) m. For a region starting at (X, Z), the world origin stored at bytes 32–43 is (X − 0.5, 0, Z − 0.5) m. Region placement is unchanged when the voxel size changes. A terrain sample owns the square metre centred on its integer X,Z coordinates. One metre is divided into an integral number of voxel edges. The highest occupied boundary rounds the remaining ground height to the nearest voxel edge, ties upward. At a material boundary the lower stratum owns a voxel whose centre is exactly on that boundary.

## Optional triangle refinement (SVOR 1)

The CPU surface baker can emit `Scene.svorefine` beside `Scene.svo`. The snapshot keeps its normal SVOB 1 encoding, occupancy, attributes and traversal semantics. A reader with the extra data can ask a different question. Which triangle does the ray actually intersect first? Keep both files together and rebuild the pair after changing the mesh or its grid settings. A bare snapshot loses triangle membership and cannot reconstruct it.

All integers are unsigned 32-bit little-endian. The header is 32 bytes.

| Offset | Field |
|---:|---|
| 0 | Four ASCII bytes `SVOR` |
| 4 | Version 1 |
| 8 | Matched SVOB byte count |
| 12 | CRC-32 of the complete SVOB |
| 16 | Source triangle count T, 1–1,000,000 |
| 20 | Leaf attribute count L, 1–2,000,000 |
| 24 | Triangle reference count R, L–8,000,000 |
| 28 | CRC-32 of the bytes after this header |

The payload is exactly three contiguous arrays in the following order.

1. L + 1 offsets into the reference array. Offset zero is 0. Each successive offset increases strictly, ending at R. A leaf's index is its zero-based SVOB **attribute index**.
2. R triangle IDs. The half-open range for each leaf lists all overlapping source triangles once, in increasing order. IDs are zero-based in source order.
3. T records of nine little-endian binary32 values. Each unindexed triangle is A.xyz, B.xyz, C.xyz in grid coordinates after the bake's scale and origin transform. Degenerate faces keep their place in this array but get no references.

CRC-32 uses the same IEEE convention as SVOE. Checksums identify accidental corruption or mismatched pairs. They cannot establish provenance or prove that a malicious producer listed every triangle. The companion file contains recoverable geometry. Consider that when sharing it.

With a Release test build, set `SVO_EDIT_SEQUENCES=1` when running the partitionedEditsMatchSinglePassBytes test to compare every intermediate generation in the 30 seeded edit scenes. The ordinary stream tests include per-step cube comparisons, unchanged ranges, complete block retirement and restoration, checked v1 and v2 log replay and an unrelated base rejection.
