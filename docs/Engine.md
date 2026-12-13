# Voxel Octree Baker

The bundled scene is an aqueduct assembled from 3D blocks. Start with the 2 cm bake and compare a cutaway of the preview with a CPU render of the saved octree.

```sh
swift run svo-bake demo --out aqueduct.svo
swift run svo-bake inspect aqueduct.svo --json
swift run svo-bake compare --width 64 --json
swift run -c release svo-bake render aqueduct.svo --width 512 --out aqueduct.ppm
swift run -c release svo-bake bake scene.gltf --cell-cm 10 --out scene.svo
```

The app opens the full-resolution octree in a Metal compute viewport. Drag to orbit, zoom with the slider and double-click to reset. You can also import an existing `.svo` file as a read-only view. Exporting that file copies the original validated bytes. To change its voxel size, import the source mesh again.

Use a self-contained glTF 2.0 file or a UTF-8 Wavefront OBJ. The glTF reader applies scene hierarchy transforms and reads indexed or unindexed triangle primitives, dense float positions and material base colors. Supply embedded base64 buffers. Skins, required extensions, textures, external resources and GLB containers are outside this importer. OBJ polygons are triangulated as fans, so triangulate concave faces before importing them.

Coordinates are in metres with Y up. The **Shaded** view shows surface colors. **Level** shows discrete near-to-far distance bands calibrated to the tree depth. All leaves in this file version have the same depth. **Normal** decodes the octahedral surface normals. **Chunks** assigns colors to the depth-five Morton prefixes, with a single cyan color for a root-only file. The GPU renderer keeps all chunks resident.

Enable **Fly** to switch to a perspective camera. Drag or use the arrow keys to turn. W and S move along the view direction, A and D strafe, Q and E move vertically, and Shift increases the step size. Double-click to return to the initial view. Select **Mesh** to edit cutaway depth and cell separation, with a preview limited to 40 cells per axis. Cutaway and cell separation affect the preview only. Export uses the requested resolution. Fit allows a larger effective step for scenes exceeding 1024 cells per axis. A single-pass bake is bounded to two million occupied cells and 75 million candidate box tests. A [partitioned CPU bake](#partitioned-cpu-bakes) lifts both limits for surface shells. For terrain from Terrain Studio, try 100 cm cells on a 65 × 65 or 257 × 257 map.

## Optional solid authoring

Enable [solid interiors](SVO_FORMAT.md) to fill closed geometry and edit the result on the CPU. Surface mode is unchanged. The same validated SVOB v1 snapshots work with the viewer and both portable readers.

## Pipeline

1. Transform static triangles, discard degeneracies and compute a grid around the scene with a half-cell margin. For each candidate cell, test overlap against the triangle normal, nine edge cross products and the three box axes. This produces a conservative surface shell. Overlaps use the last triangle in source order.
2. Interleave X, Y and Z bits into Morton keys. Sort them and partition the ranges recursively by successive three-bit prefixes. Allocate siblings consecutively, starting with six resident node levels. Group deeper subtrees by their five-digit parent prefix.
3. Validate reachability, child ranges, uniform leaf depth, unique ownership of every node and attribute, and section bounds before writing. The app validates the full file. The portable CPU runtime can load subtree ranges on demand.

## SVOB version 1

Numbers are little endian. The fixed 128-byte header contains the following fields. Unused bytes are zero.

| Offset | Encoding | Meaning |
|---|---|---|
| 0 | Four bytes | ASCII SVOB |
| 4, 8 | u32 each | Version 1 and header length 128 |
| 12, 16, 20, 24 | u32 each | Tree depth, node count, attribute count, directory entry count |
| 28 | f32 | Cell size in metres |
| 32, 36, 40 | f32 each | Minimum corner of cell (0, 0, 0) in world metres |
| 44, 48, 52 | u32 each | Byte offsets of nodes, attributes and directory |
| 56 | u32 | Source triangle count |

An 8-byte node stores an occupied-child mask, a leaf mask, two reserved bytes and a u32 first child index. For octant `x | (y << 1) | (z << 2)`, add the population count of lower occupied bits to the first child index. The leaf mask equals the occupied mask at the last level and is zero elsewhere. Leaf indices refer to 8-byte attributes. Their bytes encode sRGB, roughness, two unsigned octahedral normal components, metalness and emission. Roughness defaults to 184, metalness and emission to zero.

The directory holds six u32 values per entry. These give the Morton prefix, prefix length in levels, first node, node count, first attribute and attribute count. Entry zero covers the resident levels.

## Runtime and verification

`Runtime/svo.hpp` is a non-owning C++23 tree view over the mapped bytes. Keep them alive while looking up cells or casting rays. The Swift, C++ and Metal casters walk a uniform grid with a 3D DDA and use octree lookup per visited cell. Rays use grid coordinates. With a unit direction, the returned distance is in cells. To get a raster depth, transform the hit point by the same view-projection matrix used for triangle rendering and divide clip Z by W. The PPM renderer uses an orthographic camera and distance shading.

`Runtime/svo_cast.metal` takes the validated SVOB bytes, two float4 values per ray (origin and direction), a float4 output buffer and a u32 ray count at indices 0 through 3. RGB is normalized sRGB. A negative W marks a miss, otherwise W is the ray parameter. The four diagnostic views share this traversal in a separate compute kernel. Mesh uses a triangle viewport.

```sh
swift test
clang++ -std=c++23 -O2 Tests/Runtime/check.cpp -o /tmp/svo-check
/tmp/svo-check aqueduct.svo
```

Tests cover Morton round trips, an unbroken single-sheet surface, invalid file rejection, transformed glTF, and CPU versus Metal depth and color for 4,096 rays when a GPU is available. The C++ check exhaustively scans fixtures up to 256 cells per axis and compares ray hits to occupied cells.

## File-backed runtime

Use `svo::disk_tree` from `Runtime/svo_stream.hpp` for individual cell queries from a local file. The constructor accepts a path and a maximum payload size in bytes. The default budget is 8 MiB. The reader retains the header budget, directory and root levels plus one replaceable prefix subtree. If the next subtree would exceed the byte limit, it throws `std::length_error`. The measured byte count excludes allocator overhead, stream buffers and operating system caches. Queries return copies of the 8-byte attributes. Use a separate reader per thread. For the optional version 2 stream use `svo::chunk_stream` from `Runtime/svo_chunks.hpp`, described in the [format guide](SVO_FORMAT.md#svob-version-2-streaming-layout).

```sh
clang++ -std=c++23 -Wall -Wextra -Werror -O2 Tests/Runtime/stream.cpp -o /tmp/svo-stream
/tmp/svo-stream aqueduct.svo
```

The reference tool checks every coordinate against an in-memory reader. On a terrain fixture with 1,007 chunks, 2,097,152 lookups agreed. The file contained 192,120 bytes and peak resident payload was 35,504 bytes. The exhaustive scan caused 10,113 reads. Accessing nearby Morton prefixes together reduces that overhead. The root-only aqueduct required all 162,712 bytes.

## Reference depth comparison

`svo-bake compare` traces a square grid of positive-Z rays through the baked tree and separately projects the source triangles onto the same sample positions. Include a source OBJ, embedded glTF or project path to replace the default scene. Use the same `--cell-cm` and `--fit` options as the bake, or pass a saved project to reproduce its grid settings. The 64 × 64 aqueduct run matched 1,152 occupied samples, missed zero triangle samples and included 165 additional voxel hits. Those additional hits include the conservative shell. Mean absolute depth error on shared hits was 1.53 cm and the 95th percentile was 2.00 cm.

## Metal surface voxelisation

In the inspector, enable **Metal surface bake** for an editable mesh. The optional `metal` Boolean is saved in the source project. With no override, the CPU remains the default. The CLI offers `--gpu` and `--cpu` for demo, bake, recipe and compare. A missing GPU or kernel failure produces an error if Metal was requested. A baked octree contains no source triangles, so opening one bypasses surface generation.

```sh
swift build -c release -j 3
cli="$(swift build -c release --show-bin-path)/svo-bake"
mkdir -p build
"$cli" demo --cpu --out build/reference.svo
"$cli" demo --gpu --out build/metal.svo
cmp build/reference.svo build/metal.svo
"$cli" compare --gpu --json
SVO_EXTENDED_METAL=1 swift test -c release -j 3 --no-parallel --filter MetalBakeTests
```

The CPU computes the triangle bounds and separating-axis intervals once. A Metal threadgroup examines up to 256 candidate centres. Each cell owns one output slot containing a Morton key, a rejection sentinel or a request to recheck a projection close to an interval limit. A batch holds at most 1,048,576 candidates and 8,192 triangle segments. CPU arbitration at the boundary avoids differences from dot-product contraction. The CPU assigns colours and normals in source order so the last overlapping triangle wins. Solid filling, edits, sorting and encoding still run on the CPU. Comparison JSON reports the path and candidate counts without changing canonical SVOB bytes.

The Xcode kit build compiles the coverage kernel once and embeds the resulting Metal library into each binary. The app, its nested tool and a standalone copy of that tool all use the same code. No adjacent file is needed for coverage. The compiler uses `-fmetal-math-mode=safe`, matching the runtime source compiler's `.safe` option. Both keep the normal default single-precision math functions. SwiftPM compiles the same source on demand. See the [startup comparison](Benchmarks.md#first-use-of-metal) for the separate first-use cost. `compare --gpu --json` reports the selected path in `metal_library`.

The extended Release test on an Apple M5 checked 1,000 seeded scenes with coincident and reversed faces. Across 3,057,564 candidates and 326,452 occupied cells, 27 candidates required a CPU recheck. Every occupied key and every output byte matched. A separate test crosses a batch boundary inside a single large triangle.

| Fixture | Occupied cells | CPU median | Metal median |
| --- | ---: | ---: | ---: |
| Aqueduct at 2 cm | 16,198 | 0.976 ms | 1.172 ms |
| Cube shell at 5 mm | 240,002 | 8.159 ms | 7.650 ms |

The nine warm measurements alternate backend order and include surface construction, transfers and merging. They exclude file encoding, pipeline compilation and display. The CPU won on the smaller scene and Metal had a small advantage on the larger one. Device load affects these numbers. The two-million-cell and 75-million-candidate limits still apply to the Metal path. The [partitioned CPU baker](#partitioned-cpu-bakes) has baked a 96-million-cell scene. The Metal half of that comparison has not been run, because the Metal path is not partitioned.

## Partitioned CPU bakes

A surface shell above two million cells needs the partitioned baker. In the inspector, enable **Partitioned CPU bake** for an editable mesh. The optional `partitioned` Boolean is saved in the source project. Leaving it out reproduces the original project bytes. The CLI offers `--partitioned` for demo, bake, recipe and compare.

```sh
swift build -c release -j 3 --product svo-bake
cli="$(swift build -c release --show-bin-path)/svo-bake"
mkdir -p build
"$cli" demo --cell-cm 0.5 --out build/single.svo
"$cli" demo --cell-cm 0.5 --partitioned --out build/partitioned.svo
cmp build/single.svo build/partitioned.svo
"$cli" compare --cell-cm 0.5 --partitioned --json
swift test -j 3 --filter partitioned
```

The baker places the grid with the single-pass arithmetic. It then bins each triangle into the depth-five Morton blocks its candidate bounds touch. A block is at most 32 cells per side. The blocks are baked one at a time in Morton order, with the triangles of a block visited in source order, so the last overlapping triangle still wins. Each block becomes one chunk of the [SVOB version 1](#svob-version-1) file. Chunk nodes and attributes go to two hidden temporary files beside the output. The resident levels are built last from the occupied block prefixes. The finished file is validated through a read-only mapping and then renamed over the destination. Temporary files are removed on success and on failure. Free disk space of about twice the output size is needed during the bake.

The file format is unchanged and has no partition marker. A reader cannot tell which baker wrote a file. On every scene that fits the single-pass limits the two bakers must agree byte for byte. A tree of depth six or less is a single chunk and uses the single-pass baker directly.

| Limit | Single pass | Partitioned |
| --- | ---: | ---: |
| Cells per axis | 1,024 | 1,024 |
| Occupied cells | 2,000,000 | Bounded by the 4 GiB file |
| Candidate box tests | 75,000,000 | 4,800,000,000 |
| Triangle and block pairs | Not used | 64,000,000 |
| Cells resident during the surface pass | All | 32,768 |

The partitioned path covers CPU surface shells. It rejects Metal surface generation, solid interiors and edits, triangle refinement, terrain columns and baked input. The 1,024-cell axis limit comes from the ten-level tree and is not lifted. The ray preview and `compare` assemble the tree in memory and stop above 24 million leaves. Export from the Mesh view or with `svo-bake bake` for larger scenes. The viewer still keeps a whole opened file resident.

The [regression tests](../Tests/KitTests/PartitionedTests.swift) compare 48 seeded scenes at depths six through ten, with faces that cross many blocks, coincident reversed faces, a degenerate face, a source scale and Fit. Every file matched the single-pass bytes and candidate count. A 600-cell cube is rejected by the single-pass baker. Its streamed tree held 2,160,002 leaves, and 60,000 sampled cells matched direct per-cell triangle tests for occupancy and attribute bytes.

These Release measurements are from one Apple M5 with 24 GB, using `/usr/bin/time -l` on `svo-bake bake`. They include process startup, OBJ parsing, validation and disk output. The first row is the median of three runs and the others are single runs. Peak memory is the reported peak footprint. The scenes are a 10 m cube, and 30 nested cubes spaced 10 cm apart.

| Scene | Occupied cells | File bytes | Single pass | Partitioned |
| --- | ---: | ---: | ---: | ---: |
| Cube, 560 cells per side | 1,881,602 | 20,110,736 | 0.67 s, 507 MB | 0.24 s, 11.9 MB |
| Cube at 1 cm | 6,000,002 | 64,133,024 | Over the limit | 0.76 s, 17.7 MB |
| 30 nested cubes at 1 cm | 96,132,060 | 1,024,304,864 | Over the limit | 14.14 s, 151 MB |

The two files in the first row were identical. Most of the 151 MB in the last row is the validator's two per-node and per-leaf flag arrays. Mapped file pages raised the resident set to 411 MB. The single-pass default is unchanged. `bench --gate cpu` records `voxel.aqueduct5mm.partitioned` in milliseconds and `voxel.aqueduct5mm.partitioned_mismatch`, which must stay zero.

## Direct terrain columns

Choose **Import** and select a `.terrain` folder. The app switches to the full octree viewer. Choose cell size in the inspector. Enter integer X and Z sample coordinates and a positive depth in centimetres, then choose **Dig**. The inspector shows cumulative removed ground in litres and the corresponding removed voxel count. **Undo last dig** removes the most recent cut. Save a project to embed the source rasters and dig sequence. Export writes a read-only SVOB snapshot with [terrain provenance](SVO_FORMAT.md#optional-terrain-provenance). Importing `scene.gltf` still uses the existing triangle pipeline.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
"$cli" recipe Examples/Crater.terrain --cell-cm 5 --dig 3,2,100 --out crater.svoproject
"$cli" bake crater.svoproject --out crater.svo
"$cli" compare crater.svoproject --json
"$cli" inspect crater.svo --json
./script/test_terrain.sh
```

`bake`, `recipe` and `compare` accept a bundle or a saved project. Repeat `--dig x,z,cm` for up to 512 cuts. Terrain comparison walks the serialized octree and checks occupancy, per-depth material codes and maximum height error against the source columns. The original positive-Z triangle comparison remains available for mesh inputs.

### Caves and overhangs

A Terrain 1.3 bundle can contain vertical walls and more than one surface at the same horizontal coordinate. Importing such a bundle reads its combined `scene.gltf` through the static mesh pipeline. The importer checks the height and mesh CRCs, the volume member names, offsets, lengths and checksums. A missing or stale member stops the import. Use Terrain Studio’s `volume-check` for regeneration from the authoring stack. The viewer embeds the combined mesh, so reopening the saved document does not need the source bundle.

The default voxel edge follows the volume cell size up to one metre. The mesh path uses surface voxels with colours from glTF materials. It does not support height-column digs, preserve the original distance bricks or attach TRN1 column metadata. To bake a solid volume from the signed samples instead, [read the distance bricks directly](#direct-distance-bricks). Use the original Terrain document to edit layers. Large inputs may require `--fit` or an explicit scale.

```sh
svo-bake recipe Caves.terrain --out Caves.svoproject
svo-bake bake Caves.svoproject --out caves.svo
svo-bake bake Caves.terrain/scene.gltf --cell-cm 100 --out mesh.svo
cmp caves.svo mesh.svo
```

The one-metre example in Terrain Studio produced 265,876 triangles. The folder, exported glTF and reopened viewer document each produced 128,512 occupied surface voxels, 42,928 nodes and identical bytes on the test Mac.

### Direct distance bricks

A Terrain 1.3 bundle also bakes straight from its signed distance field, with no mesh in between. The contract is the *Reading the field* section of Terrain Studio's `docs/BUNDLE_FORMAT.md` for bundles 1.0 through 1.3: `volume/bricks.json`, `volume/sdf.i16`, `volume/material.u8` and the centimetre ground raster. In the app, choose **Import**, select the `.terrain` folder and answer **Read Distance Bricks**. **Import Surface Mesh** keeps the path above, which is also what the CLI does without `--sdf`.

```sh
svo-bake bake Examples/Hollow.terrain --sdf --out hollow.svo
svo-bake recipe Examples/Hollow.terrain --sdf --cell-cm 50 --out hollow.svoproject
svo-bake compare hollow.svoproject --json
svo-bake inspect hollow.svo --json
```

The baker rebuilds the lattice the exporter sampled. Node [x, y, z] sits at that index times `cellM`. A dense brick supplies 512 stored codes and material slots, a constant brick supplies one saturated code and slot, and every other node takes the unedited ground: the bilinear height minus Y, divided by `cellM`, clamped to ±3 cells and rounded to a code as the contract describes. Codes at or below zero are solid.

A voxel is solid when the trilinear field at its centre is zero or negative. The voxel edge is `cellM` divided by 1, 2, 4 or 8, limited to 100 cm, so a 2 m volume bakes at 100 (default), 50 or 25 cm and a 1 m volume at 100, 50, 25 or 12.5 cm. At one voxel per cell the centres are the lattice nodes and the test is the stored sign. Finer voxels interpolate the eight surrounding codes in integer arithmetic. The grid origin is half a volume cell below zero on each axis, so node zero is the centre of the first cell. X and Z cover the map. Y starts at the zero plane, and bricks below it are outside the bake.

Every solid voxel becomes a leaf, as with terrain columns. Colour comes from the material slot of the voxel's own node: slot 0 ground (0.35, 0.46, 0.25), then (0.58, 0.44, 0.32), (0.29, 0.35, 0.39) and (0.72, 0.64, 0.49) repeating for layer slots, the same swatches as the bundle's mesh. A carving layer colours the cave walls it exposes. The normal is the field gradient at that node by central differences, or +Y where the field is saturated. The header carries [volume provenance](SVO_FORMAT.md#optional-terrain-provenance).

The saved project embeds the manifest, the ground raster and the three volume members, and checks their sizes and CRCs against the manifest again on every open. It does not embed the mesh, strata, water or scatter. Digs, solid shape edits, edit logs, source scale, Fit, Metal and partitioned surface bakes do not apply. Edit the layers in Terrain Studio and export again. Limits are 48 million lattice nodes, 64 million voxel samples, eight million leaves and 1024 cells per axis. A project written this way is rejected by earlier versions of this tool with a missing terrain source error.

[Hollow.terrain](../Examples/Hollow.terrain) is a 248 KB bundle written by Terrain Studio's own exporter and accepted by its `volume-check`. It comes from [Hollow.terrainproject](../Examples/Hollow.terrainproject), a 65-sample procedural terrain, and the four layers in [Hollow.json](../Examples/Hollow.json): a round outcrop, a box ledge, a tunnel and a chamber at a 2 m volume cell, stored as 15 dense bricks. Regenerate it with `terrain-studio volume Hollow.terrainproject --rules Hollow.json --out Hollow.terrain`.

| Voxel edge | Solid leaves | Tree depth | File bytes | Bake inside `compare` (ms) | `bake` user time (s) | Peak memory (MB) |
|---|---:|---:|---:|---:|---:|---:|
| 100 cm | 51,255 | 7 | 501,448 | 12.4 | 0.01 | 10 |
| 50 cm | 410,111 | 8 | 3,800,920 | 64.5 | 0.06 | 23 |
| 25 cm | 3,280,804 | 9 | 30,121,840 | 917.7 | 0.45 | 144 |

These are single Release runs on an Apple M5 with macOS 27.2.1 while other builds shared the machine, so treat the times as rough. The mesh import of the same bundle at 100 cm gives 7,762 surface voxels. The direct bake holds the 51,255 solid voxels beneath and around that surface.

`compare` walks the serialized octree and tests every leaf against a second evaluator that reads the bundle members through a brick dictionary in floating point, then counts that evaluator over the whole range. It reported zero extra and zero missing cells at all three sizes. [The tests](../Tests/KitTests/VolumeTests.swift) add a third evaluation written from the contract in metres, which agreed on every voxel and every colour at 100 and 50 cm. They also check that each of the 7,762 mesh voxels lies within two voxels of both solid and empty cells of the direct bake, that the authored chamber, tunnel, outcrop and overhang are where the rules put them, and that a hand-built 1 m volume with a constant brick reproduces an analytic ball and ground plane. The portable in-memory and file-backed C++ readers agreed on all 2,097,152 coordinates of the 100 cm bake. No Metal measurement was taken for this path.

### Inputs and unit conversion

The column importer accepts terrain major version 1 with minor 0, 1 or 2. It requires a square grid, one-metre spacing, 2–1024 samples per side, little-endian centimetres and X-fastest row layout. The exact manifest bytes are hashed with SHA-256. The digest identifies the manifest only. The source format has no cryptographic hashes for the four ground arrays. Each sample must satisfy height = bedrock + soil + sediment. The protection byte must be 0 or 255. Missing, linked or incorrectly sized ground members are rejected.

The direct importer uses `height.u16`, `bedrock.u16`, `soil.u16`, `sediment.u16` and `protected.u8`. Water and scatter metadata are checked for compatibility. Their optional payloads are outside the ground import, including their CRC verification. A dig changes only solid cells. Apply the same cut to a host’s water and instance systems if needed. The column importer has no opening beneath overhangs and no custom material-index support. For terrain, the CPU generates occupied octants directly from a maximum-height pyramid. Metal still displays the finished octree. Triangle-only settings such as GPU surface generation, source scaling, Fit and solid shape editing are unavailable.

Each support sample covers 1 m². Its vertical column starts at zero. Quantise the top to the nearest voxel edge, with half steps rounding upward. A dig removes up to the available height, cutting sediment first, then soil, then bedrock. Protected samples reject the operation. One centimetre removed from one sample equals ten litres. The reported voxel volume can differ by at most one horizontal layer per affected column due to independent rounding of the starting and ending heights.

| Stratum | sRGB bytes | Roughness |
| --- | --- | --- |
| Bedrock | 93, 98, 106 | 220 |
| Soil | 136, 99, 68 | 196 |
| Sediment | 223, 179, 119 | 181 |

The current bundle contains no material-index raster. These fixed swatches encode the stratum at the voxel centre. Normals point upward, including on exposed sides. The direct terrain budget is eight million leaves and 1024 cells per axis. Supported voxel edges in centimetres are 100 (default), 50, 25, 20, 10, 5, 4, 2 and 1. Use a larger edge or split the source if it exceeds the limits. A completely empty result cannot be saved as SVOB v1.

### Offline checks

The redistributable [Crater fixture](../Examples/Crater.terrain) contains the minimal five ground rasters and manifest. Its five-by-five landscape has a central empty cell, a protected corner and a 1 m stack elsewhere. Cutting the east neighbour by 100 cm at 5 cm resolution removed exactly 8,000 voxels or 1,000 L, leaving 184,000 occupied leaves. The portable in-memory and file-backed readers agreed on all 2,097,152 coordinates. The project replay and direct bake matched byte for byte.

The initial interop run also exercised 65² v1.0 and 257² v1.1, scatter-only v1.2 and combined v1.2 exports. At a 1 m voxel edge, a 125 cm cut on the 257² sample produced 2,844,095 occupied leaves and a maximum column error of 50 cm. These fixtures do not cover all terrain configurations.

## Precise ray hits

A voxel can contain a triangle without the ray crossing that triangle. At a shallow angle the ray can travel many metres before hitting the surface. Use the regular SVOB caster for conservative occupancy. For picking or surface depth on a mesh, enable triangle refinement. It tests the candidates within each traversed leaf and continues past rejected cells. The closest intersection in the first matching cell wins. Both triangle windings count.

**In the editor**, import a source mesh or combined Terrain 1.3 bundle. Turn off **Solid interiors** and **Metal surface bake**. In **Inspector → Export** choose **Export Precise Ray Pair…** and enter a new folder name. The CPU writes `Scene.svo` and `Scene.svorefine` off the main thread. The extra file contains recoverable source geometry. The Metal viewport, ordinary export and Studio Link still use the conservative tree.

### Try three sheets

The [Grazing fixture](../Examples/Grazing.obj) puts a half-width screen in front of a shallow ramp and a back sheet. Run from the repository root.

```sh
swift build -c release --product svo-bake
cli=.build/release/svo-bake
mkdir -p build
out=$(mktemp -d "$PWD/build/rays.XXXXXXXX")
"$cli" compare Examples/Grazing.obj --cell-cm 25 --width 128 --refine --json
"$cli" refine Examples/Grazing.obj --cell-cm 25 --out "$out/Sheets"
"$cli" bake Examples/Grazing.obj --cell-cm 25 --out "$out/Surface.svo"
cmp "$out/Sheets/Scene.svo" "$out/Surface.svo"
"$cli" cast "$out/Sheets" --ray 0.55,0.1,-1,0,0,1 --json
"$cli" cast "$out/Sheets" --ray 0.55,0.26,-1,0,0,1 --json
"$cli" cast "$out/Sheets" --ray 1.05,0.5,-1,0,0,1 --json
```

The first ray passes the screen and reaches the back sheet at 9 m. The second intersects the ramp at 2.96 m. The third misses. In the 128² comparison both paths matched 64 reference hits. Conservative traversal had 36 extra hits and 8.125 m p95 absolute error. Refinement had zero extras, zero misses and zero measured depth error on those 64 hits.

### Use the portable reader

The [index specification](SVO_FORMAT.md#optional-triangle-refinement-svor-1) describes the binding and storage limits. Open the pair once. Keep both byte spans alive and unchanged for the lifetime of the C++ object. Validate untrusted SVOB files with the full baker before mapping. The portable index reader checks snapshot identity, offsets, reference bounds, vertices and both CRCs.

```cpp
#include "svo_refine.hpp"

std::optional<svo::surface_hit> pick(std::span<const std::uint8_t> snapshot,
                                     std::span<const std::uint8_t> index) {
    const svo::refined_tree surface(snapshot, index);
    return surface.cast({0.55, 0.26, -1}, {0, 0, 1});
}
```

In Swift, open `try RefinedScene(directory: folder)` and call `cast(from:direction:)`. Both APIs accept a world-space origin in scaled metres and a finite nonzero direction. They normalize internally and return distance in metres, a zero-based source triangle ID, barycentric weights in A/B/C order and the containing leaf's attribute index. Leaf colour still follows the voxel bake's last-face rule. Use the triangle ID and weights to interpolate surface attributes in the host. The original `svo::tree::cast` takes grid coordinates. Keep those units separate.

```sh
c++ -std=c++23 -O2 -Wall -Wextra -Werror Tests/Runtime/refine.cpp -o "$out/check"
"$out/check" "$out/Sheets/Scene.svo" "$out/Sheets/Scene.svorefine" grazing
"$out/check" "$out/Sheets/Scene.svo" "$out/Sheets/Scene.svorefine" camera
SVO_REFINED_LONG=1 swift test -c release --filter refined
```

The [portable check](../Tests/Runtime/refine.cpp) and [Swift tests](../Tests/KitTests/RefinementTests.swift) cast 100,000 seeded rays against the analytic planes. Seed 0x2B6EF13 covers forward and reverse directions, interior starts, near-parallel slopes and offsets within 50 nanometres of the front edge. Both readers found 54,211 hits with no extra or missing intersections. Maximum measured error was under 0.00000001 m. The test fails above 0.0000001 m. The unrefined portable caster also covered 16,622 rays that missed the exact sheets.

### Terrain measurements

A separate local check used a 257 × 257 combined Terrain 1.3 scene after 24 water ticks, with 273,572 triangles at 1 m cell size. With a combined bundle of your own, substitute its path below. The smaller three-sheet check above needs no external files.

```sh
"$cli" compare Cut.terrain --width 256 --refine --json
"$cli" refine Cut.terrain --out "$out/Terrain"
"$out/check" "$out/Terrain/Scene.svo" "$out/Terrain/Scene.svorefine" camera
```

The existing projected Float32 triangle raster remains the reference for both sets of +Z depths. The original comparison fields still report raw voxel results. The additional fields begin with `refined_`. The p95 rank is floor(0.95 × (matched count − 1)), with absolute depth errors in metres. Neither path missed a reference hit on these grids.

| Grid | Shared hits | Conservative extras | Conservative p95 | Refined extras | Refined p95 |
|---|---:|---:|---:|---:|---:|
| 128² | 539 | 24 | 23.58005 m | 0 | 0.00000832 m |
| 256² | 2,145 | 102 | 26.19878 m | 0 | 0.00000825 m |
| 512² | 8,619 | 390 | 16.00934 m | 0 | 0.00000830 m |

The C++ camera check uses a different reference. It scans all stored triangles with independent ray–triangle intersections and bypasses the octree and leaf lists. It casts 1,024 seeded oblique rays towards the scene from 10, 50, 150 and 400 m beyond the two Z boundaries. On this terrain, 661 rays hit. Conservative traversal produced 19 additional hits and 12.7594 m p95 error, with no misses. Refined traversal produced no extras or misses and maximum absolute discrepancy below 0.000000000001 m against those same stored vertices. This measures the intersection algorithm. Mesh input, grid transforms and the stored vertices still have Float32 precision.

**Storage and limits.** The 135,230-leaf SVOB remained byte-identical at 1,454,064 bytes. Its 1,031,172 triangle references plus vertex and offset tables added 14,514,236 bytes. The index is resident and uncompressed. Refinement is opt-in and CPU-only. Unsupported inputs include bare baked octrees, older terrain columns and solid edits. A conservative cut can still shift a capsule hit beyond one radial diagonal. See the [solid measurements](SVO_FORMAT.md#reference-checks). Coplanar rays do not count as surface crossings. Numerical results depend on scene scale and conditioning, and these tests do not establish performance for a production renderer.
