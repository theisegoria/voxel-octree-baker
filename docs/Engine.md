# Voxel Octree Baker

The bundled scene is an aqueduct assembled from 3D blocks. Start with the 2 cm bake and compare a cutaway of the preview with a CPU render of the saved octree.

```sh
swift run svo-bake demo --out aqueduct.svo
swift run svo-bake inspect aqueduct.svo --json
swift run svo-bake compare --width 64 --json
swift run -c release svo-bake render aqueduct.svo --width 512 --out aqueduct.ppm
swift run -c release svo-bake bake scene.gltf --cell-cm 10 --out scene.svo
```

`demo --out` needs a new path for both editable `.svoproject` samples and baked `.svo` files.
`export project.svoproject --out scene.svo` can replace a separate bake. It rejects an output
that points back to the input project, including hard links and symbolic links.

`bake`, `export` and `stream` replace only an `.svo` file, and `render` replaces only a PPM image. They look
at the contents of the existing file, not at its name. They refuse to replace a project, a mesh, a brick or
any other file, before the work starts. `recipe` always needs a new path, because a project can hold edits
and history that no command can make again.

When a `.svoproject` contains saved history, the CLI checks it before using the project, just as
the Mac editor does. A mismatch between the visible settings and the active history step stops
the command and preserves existing output. Run `svo-bake history verify scene.svoproject` to
check all retained states. Plain projects without saved history still work.

The app opens the full-resolution octree in a Metal compute viewport. Drag to orbit, zoom with the slider and double-click to reset. You can also import an existing `.svo` file as a read-only view. Exporting that file copies the original validated bytes. To change its voxel size, import the source mesh again.

The ray view shows the live chunk count and the size of a normal snapshot export. **Export** saves the validated preview when its source, settings and edits match the document. Imported streams retain their original generation and empty entries. **Export Streaming Octree** resolves the new generation against the destination file. A changed recipe or a cutaway mesh preview requires a fresh full-resolution bake.

Each window finishes or cancels the previous bake before starting another. While the next preview is pending, the previous image can still be orbited. Measurement and export wait for the current result. Choose **Cancel** in the status bar to stop a long preview. **Resume Preview** starts it again, as does changing the recipe. **Retry Preview** also recreates the viewport after a rendering failure.

Use a self-contained glTF 2.0 file (`.gltf` or `.glb`) or a UTF-8 Wavefront OBJ. The glTF reader applies scene hierarchy transforms and reads indexed or unindexed triangle lists, strips and fans, dense float positions and material factors. Use embedded base64 buffers or the [GLB binary buffer](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#glb-file-format-specification). The importer rejects skinned nodes, required extensions and external resources.

The baker uses the **static base mesh** by default. To freeze one moment from a Neural Skin Studio animation, choose **Sample Morph Pose…**, select an animation and scrub or enter the time in seconds. Drag to orbit the voxel preview. **Apply Pose** creates one undo step. **Use Base Mesh** returns to the original positions, which can differ from the first key. A saved `.svoproject` embeds the original bytes, while a portable `.svobake` recipe links to the matching GLB or glTF.

```sh
svo-bake bake elbow.glb --pose-seconds 0.125 --cell-cm 1 --out bent.svo
svo-bake pack elbow.glb --pose-clip 0 --pose-seconds 0.125 --cell-cm 1 --out bent.svobake
svo-bake coverage bent.svobake --against bent.svo --require-pass --json
svo-bake bake bent.svobake --base-mesh --out rest.svo
```

Clip numbers start at zero in source order. The default is clip 0. Use a time from zero through the last key in the clip. A shorter channel holds its nearest end value. The reader supports morph [glTF animations](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#animations) with dense Float32 time and weight tracks, STEP, LINEAR and CUBICSPLINE interpolation, and up to 256 targets per primitive. Each instance blends local position deltas before its node transform. Unanimated instances use node weights, then mesh weights, then zero. Voxel normals come from the deformed triangles. Clips can also animate translation, scale and rotation with dense Float32 keys. LINEAR rotation tracks use spherical interpolation. Skinning, sparse target data and animated texture coordinates require a separate static export. A requested pose that fails validation stops the bake.

You can mix [triangle modes](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#meshes) within a mesh.
Strips and fans keep the source winding, vertex colours and texture coordinates. Use repeated indices to join
strips. The baker skips those connector faces, but counts every candidate toward the one-million-triangle
limit for each placement. Primitive restart markers and strips or fans made entirely of repeated indices
are rejected. Voxel Scan's per-face colour table still requires triangle lists.

For mirrored glTF instances the baker uses the full node transform to determine winding, including any reflections
in parent nodes. Two reflections cancel. This keeps the computed surface normals facing the intended side of a
mirrored part. See [glTF 2.0 §3.7.4](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#instantiation).
Rebake older scenes with mirrored parts to update their stored normals. Existing octree files keep their original data.

For repeated parts, point multiple nodes at the same glTF mesh. Placements share the primitive's vertex colours and
texture coordinates, with a separate corner order for mirrored copies. Each instance still uses its own transform
and counts toward the one-million-triangle limit.

### Mesh materials

The baker combines [glTF metallic-roughness materials](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#metallic-roughness-material) with per-vertex `COLOR_0` and embedded PNG or JPEG images. Supply images as base64 data URIs or buffer views with a media type. For older projects with external texture references, embed the images or remove those references before baking. Export images with straight alpha or without transparency so the baker can retain RGB at transparent texels. Each side can be up to 8,192 pixels. The decoder allows up to 16,777,216 pixels per image and 33,554,432 across referenced images.

- Supply dense RGB or RGBA vertex colours and two-component `TEXCOORD_n` attributes as Float32 or normalized unsigned 8-bit or 16-bit values. Each attribute must have one entry per position. The colour and finish maps can select separate coordinate sets.
- For each surface cell, the baker finds the closest point on the triangle to the cell centre. It interpolates the vertex colours and UVs there. It decodes base-colour texels from sRGB and multiplies them by linear vertex colours and the base-colour factor before applying the baker's display transfer. The finish map supplies linear roughness in green and metalness in blue. Each channel is multiplied by its factor, then rounded to the nearest byte.
- Repeat, mirrored repeat and clamp-to-edge work independently on each axis. Sampling uses the magnification filter, then the minification filter if no magnification filter is specified, then bilinear filtering by default. Only the base image is sampled. Alpha does not cut holes in the surface. Normal and emissive maps are ignored.
- Omitted factors in an assigned material default to 1. An unassigned primitive uses its vertex colours if present, otherwise the original grey-blue swatch. Both unassigned cases use roughness 184 and metalness 0. Re-bake older textured projects to update their exported cells.

For example, the three materials in [Weave.gltf](../Examples/Weave.gltf) specify roughness 0.55 and metalness 0. **Measure → Copy JSON** reports 140 and 0. Where triangles overlap, the last triangle supplies the entire surface material. Solid interiors inherit the entry face's roughness and metalness along with 62% of its colour. Colour paint preserves both values. A roughness brush changes only roughness.

Rebake the source to include these factors in a new snapshot or stream. Old baked files keep their original bytes. If the unedited snapshot changes, keep the original base with any existing edit log and export a new log from the edited project for use with the new base.

### Wavefront OBJ

To keep vertex colours, write six values per painted vertex as `v x y z r g b`. Use display RGB from 0 to 1 throughout the file. You can also use whole bytes from 0 to 255. If any channel exceeds 1, the reader treats **all** RGB values as bytes, including earlier faces. A file containing only zeros and ones uses the 0–1 range.

The baker converts display RGB to linear values with exponent 2.2, interpolates at the closest surface point and applies the inverse transfer when storing the colour. Separate indices at the same position can have different colours. Unpainted vertices keep the teal default, including on mixed faces. Roughness stays at 184 and metalness at 0. A fourth coordinate alone or longer records with seven or more values do not supply RGB. For mapped textures, use embedded glTF.

OBJ faces may use absolute or relative position indices, with optional texture and normal indices. The baker computes surface normals. Strictly convex faces retain their original triangle fan order. For a simple concave outline, the reader projects onto the dominant face plane and clips triangles inside the boundary. Shared collinear vertices stay on the boundary so neighbouring solid faces can still meet edge to edge. Crossing, repeated or collapsed polygon edges produce a line-numbered diagnostic. Triangulate nonplanar faces and polygons with interior holes before import. The limit is one million triangles after triangulation.

### Inspecting a bake

Coordinates are in metres with Y up. The **Shaded** view shows surface colors. **Level** shows discrete near-to-far distance bands calibrated to the tree depth. All leaves in this file version have the same depth. **Normal** decodes the octahedral surface normals. **Chunks** assigns colors to the depth-five Morton prefixes, with a single cyan color for a root-only file. **Roughness** displays the stored byte as greyscale. The GPU renderer keeps all chunks resident.

Use **Relief** to inspect curved shells, close sheets and concavities. The preview combines the entry face with the stored normal and lights the albedo, roughness, metalness and emission. Eight occupancy checks just outside the hit face darken nearby creases. These local cues move with the inspection light and leave the exported lighting and material bytes unchanged. In narrow windows the display control becomes a menu.

Enable **Fly** to switch to a perspective camera. Drag or use the arrow keys to turn. W and S move along the view direction, A and D strafe, Q and E move vertically, and Shift increases the step size. Double-click to return to the initial view. Select **Mesh** to edit cutaway depth and cell separation, with a preview limited to 40 cells per axis. Cutaway and cell separation affect the preview only. Export uses the requested resolution. Fit allows a larger effective step for scenes exceeding 1024 cells per axis. A single-pass bake is bounded to two million occupied cells and 75 million candidate box tests. A [partitioned bake](#partitioned-bakes) lifts both limits for surface shells. For terrain from Terrain Studio, try 100 cm cells on a 65 × 65 or 257 × 257 map.

Use the display menu beside **Measure** to set **Viewport quality**. **Sharp** follows the display’s backing scale up to 1,920 physical pixels on the longer edge. **Economy** uses at most one pixel per point and caps the longer edge at 860 pixels. **Auto** switches to Economy in Low Power Mode and uses Sharp otherwise. The choice is saved on this Mac. Changing quality leaves the bake and existing measurement points intact.

### Measure the baked surface

Open the aqueduct, a terrain project or an exported octree. Turn off **Mesh** if necessary. Choose the ruler icon or press ⇧⌘M to start **Measure**. Click the first visible surface to set A, then a second to set B. To pick without a mouse, focus the viewport, rotate with the arrow keys and press Return on the centre crosshair. In **Fly** mode, move with the usual camera keys between picks.

Select A or B to inspect or replace that point. B remains selected for repeated measurements from a fixed A. **Distance** is the straight-line distance between the two hit positions. **B − A** is signed on each world axis, with Y up. A hit within an occupied cell has no entry face and reads **Inside**. Crossing a tied edge or corner reports every entered face. The colour swatch is the stored sRGB value before lighting. Roughness is an eight-bit value. A Terrain column with a known layer palette also reports bedrock, soil or sediment.

The pins reproject as you rotate, zoom or fly. They stay visible through the model to show separation across an occluder. A point behind the camera or outside the view keeps its readout. A miss preserves the current pins. Use **Clear** or Delete to clear them, and Escape to exit. Rebuilding the preview or leaving measurement mode clears the selection. Measurements are temporary and leave the document unchanged.

The ruler shares the preview's validated reader. A paint operation that detaches the attribute bytes invalidates the old reader. The next measurement opens the painted snapshot so the sampled colour and roughness match the display.

**Copy JSON** copies the selected leaf data, including grid coordinates, entry faces, world position, voxel edge, ray distance from the camera ray's origin, albedo, roughness, decoded material normal, metalness and emission. The normal belongs to the stored material and can differ from the axis-aligned entry face. The report includes the signed offset and distance when both pins are present. It contains no source paths.

The Metal probe uses the displayed drawable's actual dimensions and the same orbit or perspective ray as the render kernel. Traversal returns the occupied cell index, grid coordinates and signed entry faces directly. A stationary axis belongs to its half-open cell. At an exact plane a moving ray chooses the cell ahead. Simultaneous plane crossings advance all tied axes. The portable reader checks the same ray in world space. If rounding at a grazing boundary selects a different cell or face, the panel flags it and the report sets `runtimeAgrees` to false while retaining the visible Metal hit.

These are distances between baked occupancy surfaces. A conservative shell can extend beyond the triangles that produced it. Use the [precise ray pair](#precise-ray-hits) to query the original mesh.

### Sparse Metal traversal

The viewer and `Runtime/svo_cast.metal` skip an entire empty child when a lookup finds a missing octant. Traversal moves to the first exit plane of that block and resolves the next unit cell directly. Near a corner, a fused multiply-add recovers the ray residual at the candidate plane. This distinguishes close crossings even when their single-precision times round to the same value. Exact ties still enter all crossed faces together.

Run `swift test -c release --filter ViewerMeasurementTests` on a Metal-capable Mac to compare sparse jumps against independent intersections with individual occupied cells. The tests include one-float perturbations around shared corners, near-grazing terrain hits, concentric shells and reprojection through both camera modes.

On an Apple M5 running macOS 27.2.1, the following measurements used the same baked files and camera with three versions of the Metal kernel. **Original** is the shaded renderer at `0dca302`. **Unit step** at `ae19ed7` uses the corrected plane comparisons and visits each cell. **Sparse** uses those comparisons at empty-octant exits. Times are medians in milliseconds.

| Model | Target | Original shaded | Unit step shaded | Sparse shaded | Unit step Relief | Sparse Relief |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Three interlocking knots, 2,764,324 cells | 1440 × 900 | 98.86 | 81.71 | 3.68 | 82.07 | 6.27 |
| Close wavy sheets, 1,381,536 cells | 1440 × 900 | 85.39 | 76.87 | 1.99 | 70.59 | 2.44 |
| Edited valley, 1,511,584 cells | 1440 × 900 | 20.58 | 16.77 | 0.92 | 16.89 | 1.20 |
| Three interlocking knots | 1920 × 1080 | 143.53 | 120.74 | 5.92 | 126.41 | 6.56 |
| Close wavy sheets | 1920 × 1080 | 125.06 | 100.94 | 3.11 | 104.28 | 3.64 |
| Edited valley | 1920 × 1080 | 27.61 | 23.73 | 3.26 | 24.30 | 3.53 |

Each sample dispatched `rayViewport` into a BGRA8 texture in 8 × 8 groups at yaw 0.37, pitch 0.76 radians and zoom 1.33. Two warmup rounds preceded nine timed rounds, rotating shader order. Elapsed GPU command time excludes baking, compilation, readback, overlays and presentation. The dense knot stress fixture differs from the smaller example. The corrected unit-step and sparse outputs matched byte for byte for Shaded, Relief, Normal and Roughness in all six rows. The original shader produced different pixels around edges. Results vary with geometry, camera, device and load.

## Optional solid authoring

Enable [solid interiors](SVO_FORMAT.md) to fill closed geometry and edit the result on the CPU. Surface mode is unchanged. The same validated SVOB v1 snapshots work with the viewer and both portable readers.

## Pipeline

1. Transform static triangles, discard degeneracies and compute a grid around the scene, aiming for a half-cell margin. For each candidate cell, test overlap against the triangle normal, nine edge cross products and the three box axes. This produces a conservative surface shell. Overlaps use the last triangle in source order.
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

`Runtime/svo_cast.metal` takes the validated SVOB bytes, two float4 values per ray (origin and direction), a float4 output buffer and a u32 ray count at indices 0 through 3. RGB is normalized sRGB. A negative W marks a miss, otherwise W is the ray parameter. All diagnostic views and surface measurements share this traversal. Mesh uses a triangle viewport.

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

### Multi-subtree cache

`svo::paged_tree`, also in `Runtime/svo_stream.hpp`, keeps many depth-five prefix subtrees inside one byte budget, 64 MiB by default. It opens version 1 files and version 2 streams. The budget covers the header, directory, resident levels, a 128 KiB prefix table and the subtrees it holds. When the next subtree would not fit, the reader evicts the least recently used subtrees until it does. A subtree larger than the budget less the resident data throws `std::length_error`. `stats()` reports subtree hits, misses, evictions and every byte read from the file. `peak_bytes()` and `resident_bytes()` follow the same accounting as `disk_tree`. `disk_tree` and `chunk_stream` keep their single-subtree behaviour.

Least recently used eviction suits the measured access patterns. Rays and nearby lookups revisit the subtrees they have just left, and subtrees have similar sizes, so a size-aware policy has little to gain. No policy helps queries with no locality whose working set exceeds the budget.

A version 2 stream is read directly through `chunk_stream`, without flattening. Each subtree chunk is checked against its CRC when loaded, and explicitly empty entries are never read. On every test scene, version 2 lookups and rays match the flattened version 1 tree.

`disk_tree::cast` and `paged_tree::cast` take grid-space rays and use the same traversal as `tree::cast`. They return a `svo::sample_hit` with a copy of the attribute bytes and the distance.

`tree::cast` and the file-backed casts skip empty space. When a lookup finds an absent child of side 2^k, the walk skips the lookups for the remaining cells of that node. The traversal still steps one cell at a time, so hits and distances are bit-identical to the original traversal. Pass a `svo::cast_stats` to count grid steps and lookups, and clear `skip_empty` to look up every cell. Against the previous header, 200,000 seeded rays per scene on six scenes gave bit-identical hits and distances. The Metal kernel is unchanged.

```sh
clang++ -std=c++23 -Wall -Wextra -Werror -O2 Tests/Runtime/paged.cpp -o /tmp/svo-paged
/tmp/svo-paged scene.svo scene-stream.svo
/tmp/svo-paged --bench scene.svo scene-stream.svo
```

The check compares the in-memory tree, `disk_tree` and `paged_tree` with 400,000 seeded lookups and 36,384 seeded rays. A version 2 stream of the same scene is compared as well, along with every cell up to 256 cells per axis. The check also confirms that every cell of a reported empty node is empty. `script/test_stream.sh` runs it on its fixtures.

The measurements below were taken with two partitioned bakes on an Apple M5 with the file in the operating system cache. *Shell* is `Examples/Cube.obj` at `--scale 4 --cell-cm 0.5`. It has 1,024 cells per axis and 3,840,002 leaves in 3,753 subtrees, for a total of 41,049,488 bytes. *Solid* is the cube with `--solid --scale 1.25 --cell-cm 0.5 --edit cut,0.6,0.6,0.6,0.4`. It has 256 cells per axis and 13,608,014 leaves in 29,275 subtrees, for a total of 125,441,536 bytes. Subtree reads and bytes are deterministic. Times varied by up to a factor of two between runs on the shared machine. `disk_tree` used its 8 MiB default.

| Scene and pattern | Queries | `disk_tree` reads, MB read | `paged_tree` budget | Reads, hit rate, MB read |
| --- | ---: | ---: | ---: | ---: |
| Shell, 256 × 256 camera rays | 65,536 | 15,101, 164.9 | 4 MiB | 1,994, 97.5 %, 22.1 |
| Shell, scattered rays | 20,000 | 24,964, 269.5 | 16 MiB | 13,464, 89.3 %, 146.2 |
| Shell, scattered rays | 20,000 | 24,964, 269.5 | 64 MiB | 3,690, 97.1 %, 40.3 |
| Shell, four XZ slab scans | 4,194,304 | 7,200, 79.2 | 1 MiB | 300, 99.8 %, 3.4 |
| Shell, surface random walk | 2,000,000 | 2,040, 22.4 | 1 MiB | 219, 99.7 %, 2.5 |
| Shell, shuffled surface cells | 15,671 | 15,667, 174.4 | 16 MiB | 9,447, 39.7 %, 105.0 |
| Shell, uniform random cells | 2,000,000 | 114,718, 1,276 | 16 MiB | 68,996, 39.9 %, 760.5 |
| Shell, uniform random cells | 2,000,000 | 114,718, 1,276 | 64 MiB | 3,752, 96.7 %, 41.0 |
| Solid, camera rays | 65,536 | 12,966, 47.1 | 4 MiB | 2,969, 93.3 %, 11.7 |
| Solid, surface random walk | 2,000,000 | 207,445, 904.7 | 16 MiB | 34,195, 97.9 %, 145.0 |
| Solid, uniform random cells | 2,000,000 | 1,666,350, 7,414 | 64 MiB | 794,416, 52.3 %, 3,467 |

Coherent rays, scans and walks gain the most. Camera rays on the shell took 38 to 46 ms with a 4 MiB budget against 119 ms for `disk_tree`. Slab scans of the solid took 15 to 29 ms against 126 ms. Random lookups gain only once the budget holds most of the scene. With 1 to 4 MiB, shuffled surface cells and uniform cells miss on 83 to 98 % of subtree visits. They then read nearly as much as `disk_tree`, and their times were within run-to-run noise of it, up to 30 % slower in some runs. The original version 2 reader checked every byte with a bitwise CRC-32. With that implementation, version 2 took 2 to 8 times as long on patterns with many misses at the same read counts and hit rates. Uniform cells with a 4 MiB budget took 9.2 s against 1.6 s for version 1. The current reader uses a [table-driven CRC](Benchmarks.md#leaf-attributes-and-checksums).

Empty-space skipping on the shell cut 14,777,367 ray lookups to 389,392. Camera rays took 17 ms instead of 40 ms, and scattered rays took 38 ms instead of 100 ms. On the solid, lookups fell from 314,275 to 148,407. The grid step count is unchanged.

### Rays with repeated cache eviction

Run `paged --miss-rays cut.svo live.svo` with the matched [carved cube and generation two stream](SVO_FORMAT.md#svob-version-2-streaming-layout) from `script/test_stream.sh`. The reader gets its resident data plus twice the largest subtree payload. Each run opens a fresh reader for each layout and casts 20,000 axis-aligned rays from random faces (seed 21). Timing includes opening, subtree reads and version 2 checksums. After timing, the check compares hit presence, distance bits and all eight attribute bytes with the in-memory tree. It also samples 4,096 cells (seed 29). Those samples expose the cavity even when the first hit from outside is unchanged. The script requires rejection of a pair containing the uncut snapshot and the cut stream.

On 23 December 2026, Apple M5, macOS 27.3, `clang++ -std=c++23 -O2`, one warm-up and nine measured runs with files in the OS cache yielded these medians. The 8,056 ray hits, 12,365 subtree misses, 16,606 subtree hits and 12,362 evictions agreed across all runs and both layouts.

| Reader | Budget in bytes | Bytes read | Median |
| --- | ---: | ---: | ---: |
| v1 | 424,488 | 3,869,272 | 57.31 ms |
| v2 | 510,912 | 3,955,696 | 29.52 ms |

This measures the complete reader on one fixture. The layouts have different read patterns and the timings cannot isolate the checksum cost. A paired experiment retained directory indices across eviction within the same 128 KiB table. The v1 median fell to 53.65 ms, while v2 rose to 32.23 ms and improved in four of nine pairs. The runtime retains the existing table.

The longer `paged --bench` comparison also checks each layout's hit counts against the same v1 reference for every access pattern. If no surface cell is available to seed its walk, the command reports that the fixture is too sparse.

## Surface coverage

Use **Inspector → Inspect Surface Coverage…** with an editable source mesh. The inspector checks the full-resolution surface, including enclosed sheets and the backs of folds. **Check Octree…** compares the original mesh with a saved v1 or v2 file. **Current Bake** returns to the current settings. Change projection to look along X, Y or Z. Click to pin a column, move with the arrow keys or step through suspect columns with **Previous defect** and **Next defect**. The inspector reports a grid address and the centre in metres.

```sh
mkdir -p build
svo-bake bake Examples/Cube.obj --cell-cm 1 --partitioned --out build/cube.svo
svo-bake coverage Examples/Cube.obj --cell-cm 1 --against build/cube.svo --json --require-pass
svo-bake coverage Examples/Cube.obj --cell-cm 1 --partitioned --gpu
```

Use the same scale, cell size and Fit setting that produced the saved file. The check rejects a different origin, cell size or tree depth. The grid alone cannot identify the mesh. Two meshes can occupy the same bounds, which makes it possible to compare an earlier bake to a revised source. Leave solid interiors and volume edits off. A filled interior would count as additional surface cells.

The baker tests separating axes. The coverage check instead clips each triangle into slabs and marks every intersected cell, including shared boundaries. Both use the source positions and the grid stored in the file. A tolerance of 10⁻⁹ cells settles rounding at exact contacts. Degenerate triangles are counted and skipped. Each nonempty cell belongs to one category.

| Category | Meaning |
|---|---|
| Matched | Both the reference and the bake include this cell. |
| Missing | The triangle touches the cell and the bake omits it. |
| Boundary extra | Only the bake includes the cell. Expanding each side of the reference box by 0.00025 cell widths reaches a triangle. |
| Outside tolerance | The baked cell misses even the expanded reference. |

The report counts every cell once. A projection shows one cell per column, prioritising missing cells, then outside cells, boundary extras and matches. Ties select the highest coordinate on the viewing axis. One visible marker can represent several defects. JSON includes up to 16 example addresses for each failing category. With `--require-pass`, any missing or outside cell makes the command exit unsuccessfully. Combine it with `--json` to keep the report on standard output. A bad input produces a diagnostic on standard error.

The reference processes up to 32 Z layers at a time. For a 1024³ grid the bit masks take 16 MiB and the three projections take 6 MiB. Source triangles, layer ranges and the validated tree need separate storage. A v2 check expands the file in memory. This is a geometry check. It does not verify materials, normals or watertightness.

## Reference depth comparison

`svo-bake compare` traces a square grid of positive-Z rays through the baked tree and separately projects the source triangles onto the same sample positions. Include a source OBJ, embedded glTF or project path to replace the default scene. Use the same `--cell-cm` and `--fit` options as the bake, or pass a saved project to reproduce its grid settings. The 64 × 64 aqueduct run matched 1,152 occupied samples, missed zero triangle samples and included 165 additional voxel hits. Those additional hits include the conservative shell. Mean absolute depth error on shared hits was 1.53 cm and the 95th percentile was 2.00 cm.

### Other views

Choose **Inspector → Compare Views…** while editing a source mesh. **Rays per side** sets a square grid for each axis and, optionally, the current camera. The orbit sample uses the current direction and fits the full grid. The flight sample uses the camera's eye, forward direction and zoom, with the shorter screen dimension defining its square field of view. Move the camera before opening the comparison to inspect a different angle.

The table counts rays that hit both representations, missed triangle samples and extra octree hits. Errors are absolute distances in millimetres on matched rays. A dash indicates no matches. **Precise hits** displays the triangle-index results for a CPU surface and keeps the original voxel results in the saved report. Turn off solid interiors and Metal to enable it. Closing the sheet cancels pending work.

Choose **Depth map** to start in the view with the most voxel errors over two cells, or click a view name in the summary. Each square samples the same rays as the table. Blue-green and pale blue show matches within one and two cells respectively. Gold marks larger depth errors, purple marks extra hits and red marks missed surfaces. A dark pixel means both rays missed. The legend and selected pixel also provide text labels.

Click the map or focus it and use the arrow keys. The X and Y controls select individual rays. Magnify the selection to inspect a 59 × 59 region at high sampling widths. The Camera map follows the viewport horizontally, so the CLI x index increases to the left on this map. The axis maps follow the CLI raster from left to right. Near-vertical flight and orbit views now retain camera roll until the viewing direction is effectively vertical. The readout gives zero-based pixel coordinates (y increases upward), the source triangle index and distances from the ray origin in millimetres. A negative error indicates a closer hit. **Worst voxel error** returns to the first matched ray with the largest absolute voxel error. With no matches, selection starts on a discrepancy if possible. **Precise hits** adds the refined map alongside the voxel map. Both cursors follow the same ray, even when the refined ray hits a different surface or nothing at all.

**Save JSON…** uses the same fields and metre units as the command line. To replay the camera, copy the final `view` string in `views` and pass it as a second `--view` argument after `--view axes`. Use the same source, settings and width. Add `--refine` if the sheet displayed precise hits.

A matched ray hit both representations. Its first occupied cell can still lie far in front of the first triangle. In multi-view JSON, `depth_errors_over_two_cells` counts matched rays whose absolute depth difference exceeds twice the cell size, both per view and across the requested views. The count helps locate large discrepancies. It does not guarantee geometric accuracy.

For each view with a matched ray, inspect `worst_depth_ray`. Ties use the first sample in row order. `pixel_x` and `pixel_y` are zero-based sample indices, with y increasing along camera up. `triangle_index` is the zero-based source face index, and `voxel_attribute_offset` is the byte offset of the occupied cell’s attribute in the compared SVOB. Depths are metres from the ray origin. A negative `signed_error_m` means `voxel_m` is closer than `triangle_m`. With `--refine`, the same sample also reports `refined_hit` and, on a hit, `refined_m` and `refined_triangle_index`. This sample is selected by the original occupancy error even when precise hits are enabled.

Add `--view` to compare from other directions. It accepts `+x`, `-x`, `+y`, `-y`, `+z` and `-z`, `axes` for all six, `ortho:dx,dy,dz` for an orthographic view along any direction, and `persp:eyeX,eyeY,eyeZ,targetX,targetY,targetZ,fov` for a pinhole camera with a vertical field of view of 1–170 degrees. Positions are in scaled world metres. Repeat the option for several views. Without `--view` the original +Z comparison runs and its output is unchanged.

```sh
"$cli" compare --width 128 --view axes --view ortho:1,1,1 --view persp:0,0.5,0,3,0.5,0,90 --json
```

An orthographic view covers the projection of the whole grid with `--width` × `--width` rays that start one cell in front of it. Along an axis this is the original sample grid. A perspective view casts one ray through each pixel centre from the eye, which may lie inside the grid. The reference is the nearest crossing of each ray with any source triangle, from either side, found by an exact double-precision ray–triangle test with edges included. Each view reports its rays, matched, missed and extra hits, and mean, 95th-percentile and maximum absolute depth error under `views`. The top level holds the totals. With `--refine` each view also reports the refined traversal. Terrain columns and distance bricks keep their whole-tree comparison and reject `--view`.

The same rule holds in every view: the conservative shell may add hits but must never miss a triangle sample. On the aqueduct at 128 × 128, a +Z view reproduced the original counts. Across the six axes, `ortho:1,1,1` and the perspective camera above, the 131,072 rays matched 44,162 triangle samples, missed none and added 3,692 voxel hits.

| View | Matched | Extra | Mean (cm) | p95 (cm) | Max (cm) |
| --- | ---: | ---: | ---: | ---: | ---: |
| ±X | 3,176 | 296 | 2.79 | 16.25 | 38.67 |
| +Y | 5,088 | 432 | 3.28 | 5.89 | 61.75 |
| −Y | 5,088 | 432 | 4.04 | 10.75 | 63.00 |
| ±Z | 4,490 | 778 | 1.58 | 2.00 | 8.00 |
| `ortho:1,1,1` | 2,972 | 280 | 2.84 | 4.37 | 77.72 |
| Perspective | 15,682 | 400 | 3.34 | 7.74 | 10.34 |

A ray that grazes a wall can enter its cells well before it reaches the triangle, which explains the larger maxima off the Z axis. With `--refine`, the Grazing fixture at 25 cm and 128 × 128 had no refined extras or misses in any axis view and at most 0.000000000000002 m of refined depth error. Its screens are parallel to X, so the X views see none of them. [The tests](../Tests/KitTests/ViewComparisonTests.swift) compare 36 seeded scenes of random faces, slivers, flat sheets and turned closed boxes, a third of them solid, at 1.5–5 cm and two source scales. Each scene uses the six axes, three random orthographic directions and three random perspective cameras, one of them inside the scene. The 460,800 rays matched 63,773 triangle samples, missed none and added 10,761 voxel hits. The tests also check that a +Z view reproduces the original counts on seven scenes and that partitioned bakes give the single-pass counts in every view.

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

The CPU promotes source coordinates to double precision before applying scale, subtracting the stored origin and dividing by cell size. It computes bounds and separating-axis intervals with a conservative margin of 0.00005 cell widths. Earlier versions could round a triangle past this margin on a 1024³ grid. Rebuilding a mesh near such a boundary can change occupied cells or normal bytes. The file layout is unchanged.

Far from the world origin, rounding the stored Float32 grid corner can put an entire face outside the grid. The baker checks both ends of each axis against the stored corner. If a face would be clipped, the baker adjusts that axis and increases tree depth when needed, keeping the cell size. If the remaining gap exceeds the grid budget, **Fit** increases the step to cover it. The 40-cell mesh preview fits independently and frames the occupied cells in that case. A fixed-size export keeps the requested step and reports a placement error if the mesh still cannot fit. Recenter the source to preserve finer detail. Rebuild affected snapshots and their refinement indices together. Existing files keep their original coordinates.

A Metal threadgroup examines up to 256 candidate centres against single-precision copies of the intervals. Each cell owns one output slot containing a Morton key, a rejection sentinel or a request to recheck a projection close to an interval limit. The CPU resolves those requests with the original double-precision intervals. A batch holds at most 1,048,576 candidates and 8,192 triangle segments. The CPU assigns colours and normals in source order so the last overlapping triangle wins. Solid filling, edits, sorting and encoding still run on the CPU.

The Xcode kit build compiles the coverage kernel once and embeds the resulting Metal library into each binary. The app, its nested tool and a standalone copy of that tool all use the same code. No adjacent file is needed for coverage. The compiler uses `-fmetal-math-mode=safe`, matching the runtime source compiler's `.safe` option. Both keep the normal default single-precision math functions. SwiftPM compiles the same source on demand. See the [startup comparison](Benchmarks.md#first-use-of-metal) for the separate first-use cost. `compare --gpu --json` reports the selected path in `metal_library`.

The extended Release test on an Apple M5 checked 1,000 seeded scenes with coincident and reversed faces. With the double-precision intervals, 27 of 3,057,564 candidates required a CPU recheck. All 326,451 occupied keys and every output byte matched. A separate test crosses a batch boundary inside a single large triangle.

| Fixture | Occupied cells | CPU median | Metal median |
| --- | ---: | ---: | ---: |
| Aqueduct at 2 cm | 16,198 | 0.976 ms | 1.172 ms |
| Cube shell at 5 mm | 240,002 | 8.159 ms | 7.650 ms |

The nine warm measurements alternate backend order and include surface construction, transfers and merging. They exclude file encoding, pipeline compilation and display. The CPU won on the smaller scene and Metal had a small advantage on the larger one. Device load affects these numbers. The two-million-cell and 75-million-candidate limits apply to single-pass CPU and Metal bakes. The [partitioned baker](#partitioned-bakes) has baked a 96-million-cell scene. For either backend, use the partitioned path to stream larger meshes.

## Partitioned bakes

A surface shell or a solid above two million cells needs the partitioned baker, and so does a terrain above eight million. In the inspector, enable **Partitioned bake** for an editable mesh. The optional `partitioned` Boolean is saved in the source project. Leaving it out reproduces the original project bytes. The CLI offers `--partitioned` for demo, bake, recipe, refine, compare and stream. It combines with `--solid`, `--edit` and `--brick`, and a partitioned solid recipe works with `edit-log`, `append` and `replay`. It also applies to [terrain columns and distance bricks](#partitioned-terrain-columns-and-distance-bricks).

```sh
swift build -c release -j 3 --product svo-bake
cli="$(swift build -c release --show-bin-path)/svo-bake"
mkdir -p build
"$cli" demo --cell-cm 0.5 --out build/single.svo
"$cli" demo --cell-cm 0.5 --partitioned --out build/partitioned.svo
cmp build/single.svo build/partitioned.svo
"$cli" compare --cell-cm 0.5 --partitioned --json
"$cli" bake Examples/Cube.obj --solid --cell-cm 0.625 --partitioned --edit cut,0.5,0.5,0.5,0.3 --out build/carved.svo
swift test -j 3 --filter partitioned
```

The baker places the grid with the single-pass arithmetic. It then bins each triangle into the depth-five Morton blocks its candidate bounds touch. A block is at most 32 cells per side. The blocks are baked one at a time in Morton order, with the triangles of a block visited in source order, so the last overlapping triangle still wins. Each block becomes one chunk of the [SVOB version 1](#svob-version-1) file. Chunk nodes and attributes go to two hidden temporary files beside the output. The resident levels are built last from the occupied block prefixes. The finished file is validated through a private mapping and then renamed over the destination. Temporary files are removed on success and on failure. Free disk space of about twice the output size is needed during the bake.

The baker maps local coordinates to Morton order once. In each block it marks one bit per occupied cell and skips empty groups of 64. Margin bits follow the owned bits. Cuts can use these neighbours when computing normals, while counts and output exclude the margin. The precise ray index requires an unedited CPU surface. The baker rejects edits before collecting face references so a neighbour in the cut margin cannot enter the index. It groups hits only for occupied cells and checks its remaining reference budget as it collects each hit.

The file format is unchanged and has no partition marker. A reader cannot tell which baker wrote a file. On every scene that fits the single-pass limits the two bakers must agree byte for byte. A tree of depth six or less is a single chunk and uses the single-pass baker directly.

| Limit | Single pass | Partitioned |
| --- | ---: | ---: |
| Cells per axis | 1,024 | 1,024 |
| Occupied cells | 2,000,000 | Bounded by the 4 GiB file |
| Candidate box tests | 75,000,000 | 4,800,000,000 |
| Triangle and block pairs | Not used | 64,000,000 |
| Cells resident during the surface pass | All | 32,768, or 39,304 with a cut in the edit log |
| Solid column crossings | 4,000,000 per closed shell | 256,000,000 in total |
| Filled span cells plus edit bounds | 75,000,000 | 4,800,000,000 |

Enable **Partitioned bake** and **Metal surface bake** together, or pass `--partitioned --gpu` for mesh coverage. Metal batches candidates across neighbouring blocks in Morton order. The CPU resolves boundary cases, assigns materials and fills solids. Terrain columns and distance bricks still use the CPU. A baked input has no source triangles. The grid limit remains 1,024 cells per axis.

Each partitioned batch holds complete triangle references clipped to their blocks. The next batch can continue in the middle of a block. The writer reads each result directly from a shared Metal buffer and retains the triangle's material once per segment. For unpadded blocks, the low bits of a global Morton key already give the local cell slot. Cut operations still decode coordinates to address the one-cell margin. Ambiguous projections still use the original double-precision test. Buffers are private to a bake and reused only after the command finishes and every segment has been read.

On a surface bake, CPU and Metal paths both pack the material and normal once per clipped triangle. A later hit replaces the entire word, preserving source order. Solid bakes keep editable attributes until the last brush has run. The [large-bake measurements](Benchmarks.md#large-partitioned-metal-bakes) separate coverage, assembly and end-to-end file costs.

For a precise ray pair choose CPU coverage and a surface shell. Both `refine --partitioned` and `compare --partitioned --refine` support meshes that exceed the single-pass candidate limit. The triangle index still holds up to one million triangles, two million leaves and eight million references. Try `compare Examples/Grazing.obj --cell-cm 25 --partitioned --refine --view axes --json` to check every axis.

The partitioned ray preview, comparison and edit-log checksums read a memory-mapped file. Allow temporary disk space for the snapshot and spools. Streaming version 2 still assembles a tree in memory with a 24-million-leaf limit. Opening a finished file in the viewer keeps that file resident.

The [regression tests](../Tests/KitTests/PartitionedTests.swift) compare 48 seeded scenes at depths six through ten, with faces that cross many blocks, coincident reversed faces, a degenerate face, a source scale and Fit. Every file matched the single-pass bytes and candidate count. A 600-cell cube is rejected by the single-pass baker. Its streamed tree held 2,160,002 leaves, and 60,000 sampled cells matched direct per-cell triangle tests for occupancy and attribute bytes.

### Small CPU comparison, 23 December 2026

On one Apple M5 with 24 GiB, Swift 6.4.4, macOS 27.3, both versions of the partitioned baker were compiled together with `-O` and the same unoptimised StudioKit dependencies. Each pair alternated execution order. The table gives medians of five pairs after one warm-up pair, timed in memory, without disk writes or hashing. All six pairs for each fixture produced identical bytes. These measurements isolate the partition code. They do not predict whole-app Release performance.

| Fixture | Before (48a6d7d) | Bitset and sibling reuse |
| --- | ---: | ---: |
| 384 sparse triangles at 1 mm, depth ten | 15.75 ms | 6.01 ms |
| One-metre solid cube at 1/64 m, central 10 cm sphere cut | 467.65 ms | 360.25 ms |

For the sparse fixture, triangle k starts at (k mod 32, floor(k / 32), 7k mod 32) / 32 metres. The other vertices add (1, 0, 0) and (0, 1, 0.5) mm. An earlier bitset-only measurement improved sparse time but the solid median rose from 466.44 to 480.72 ms. Reusing the column scans addressed this case. The tests check paired blocks both with caching and forced overflow, including nested shells, even-odd fill and a cut margin.

### Partitioned solids and edit logs

`--solid` fills closed meshes block by block. The connected shells are found once from the whole triangle list, as in the single pass. Each triangle is also binned by the 32 × 32 column tiles under its projection. For a tile, the baker scan-converts those triangles with the single-pass arithmetic, sorts the crossings of every column by shell, height and triangle, and pairs them into spans. One pass over all tiles checks that every column has an even number of crossings per shell, charges the budget and marks the blocks a span enters. An interior block holds no triangle, so this mark is the only reason it is baked. Pairs of adjacent blocks along Z share one ordered scan of their XY window. At most four lists of 2,048 spans are cached for sibling blocks. A longer list is rescanned in full. Each block clips the spans to its own Z window and fills the cells the shell left empty, the first shell and the lowest span first. More than two million crossings in one tile are sorted in halves of the tile, down to single columns, so memory does not follow the scene.

The edit log then runs over each block in log order: sphere, cube and capsule cuts, additions and paint, roughness, and the brick brushes of log version 2. A cell's occupancy after any edit depends on that cell alone. A cut also turns the normal of each surviving face neighbour, and that neighbour may lie in the next block. When the log holds a cut, a block is therefore baked with a one-cell margin, 34 cells per side at depth ten. The margin supplies the neighbours' occupancy and is not written. Cells are visited in the single-pass order inside the block. An addition marks every block its bounds touch, since it can occupy a block the mesh left empty. A block the edits empty is dropped. A log that removes every cell is rejected, as in the single pass.

The [tests](../Tests/KitTests/PartitionedTests.swift) compare 24 seeded scenes of overlapping, nested, turned and axis-aligned closed boxes at depths six through ten, and the solid aqueduct, against the single-pass bytes and counts. Six of them sort forty crossings at a time to force the column split. Thirty more scenes add logs of four to sixteen edits that together use all fourteen operations, remove whole shells and add far from the mesh. Every file was identical. `edit-log`, `replay`, `compare` and `stream` on a partitioned recipe matched their single-pass results. A solid cube 160 cells wide is rejected by the single pass. Its partitioned file held 4,173,281 leaves, and 40,000 sampled cells matched direct tests. With a cut, a box and a painted capsule it held 3,723,833 leaves, and 40,000 sampled interior cells matched the three shapes.

The solid counts, the interior materials of a [version 2 stream](SVO_FORMAT.md) and local repainting come from the same pass. Brush budgets for later paint strokes start from the partitioned budget. The inspector allows **Partitioned bake** together with **Solid interiors** and **Metal surface bake**.

| Scene | Occupied cells | File bytes | Single pass | Partitioned |
| --- | ---: | ---: | ---: | ---: |
| Solid cube, 120 cells per side | 1,771,561 | 16,979,248 | 1.46 s, 512 MB | 0.33 s, 18.8 MB |
| The same with seven edits | 1,593,015 | 15,315,480 | 1.01 s, 507 MB | 0.57 s, 17.4 MB |
| Solid aqueduct at 5 mm | 1,529,526 | 14,196,544 | 0.83 s, 266 MB | 0.26 s, 14.3 MB |
| Solid cube, 160 cells per side | 4,173,281 | 38,498,312 | Over the limit | 0.68 s, 18.1 MB |
| Solid aqueduct, scale 2 at 5 mm | 11,774,668 | 108,259,384 | Over the limit | 1.76 s, 28.8 MB |
| Solid cube, 400 cells per side | 64,481,201 | 590,701,520 | Over the limit | 10.06 s, 92.0 MB |
| The same with seven edits | 58,902,797 | 539,959,176 | Over the limit | 12.94 s, 83.3 MB |

The first three rows are medians of three runs and their two files were identical. The other rows are single runs. The seven edits are a sphere cut, an added box, a painted capsule, a roughness sphere, a capsule cut and both brick brushes. Peak memory is the peak footprint in megabytes of 10⁶ bytes, measured as below. For the 400-cell cube the resident set peaked at 171 MB. About 74 MB of the footprint is the validator's per-node and per-leaf flags, and the rest of the resident set is mostly mapped file pages. The bake itself stays under 20 MB.

### Partitioned terrain columns and distance bricks

`--partitioned` also applies to a `.terrain` bundle, with `--dig` for height columns or `--sdf` for distance bricks, and to a project saved from one. Both sources feed the block writer of the mesh path, so the file is the one their own encoders write, including the TRN1 or TRV1 provenance. A tree of depth six or less still uses those encoders directly.

```sh
"$cli" bake Examples/Crater.terrain --cell-cm 1 --dig 3,2,100 --partitioned --out build/crater-1cm.svo
"$cli" bake Examples/Hollow.terrain --sdf --cell-cm 25 --partitioned --out build/hollow.svo
"$cli" compare Examples/Hollow.terrain --sdf --cell-cm 25 --partitioned --json
```

For height columns the column tops and their height mip are built as before. They hold one 16-bit value per column, at most 2 MB, and do not grow with the leaf count. A block is baked when the mip shows a column rising into it, the test the one-pass encoder applies at level five. Its cells and materials come straight from the column tops. The eight-million-leaf limit becomes the 4 GiB file limit.

For distance bricks the lattice of stored codes is built as before and keeps its 48-million-node limit. The one-pass encoder then lists the Morton key of every solid voxel. The partitioned baker samples one block at a time with the same integer interpolation and keeps no key list, so the 64-million-sample and eight-million-leaf limits no longer apply. The tree depth depends on the highest solid layer, which a scan from the top finds first. Both paths keep the 1,024-cell axis limit.

| Limit | One pass | Partitioned |
| --- | ---: | ---: |
| Terrain column leaves | 8,000,000 | Bounded by the 4 GiB file |
| Distance brick lattice nodes | 48,000,000 | 48,000,000 |
| Distance brick voxel samples | 64,000,000 | 1,024 per axis |
| Distance brick leaves | 8,000,000 | Bounded by the 4 GiB file |

The tests compare eleven column bakes with the one-pass bytes: the Crater fixture from 100 cm to 2 cm, with and without digs, and a generated 200 m terrain with a bare patch at 100, 50 and 20 cm, the last a ten-level tree. A generated 100 m terrain at 25 cm holds 8,809,232 leaves, which the one-pass encoder rejects. Its streamed tree was walked in full against the source columns. The [distance brick tests](../Tests/KitTests/VolumeTests.swift) compare the Hollow fixture and a generated ball at 100, 50 and 25 cm, six bakes, with the one-pass bytes. At 12.5 cm the ball needs 106 million samples and holds 11,867,960 leaves. Its streamed tree matched the analytic ball and ground on 87,952 sampled voxels. Saved projects, `compare` and `stream` agreed with the one-pass results.

| Source | Leaves | File bytes | One pass | Partitioned |
| --- | ---: | ---: | ---: | ---: |
| Crater columns at 2 cm | 3,000,000 | 27,630,984 | 0.04 s, 58.8 MB | 0.18 s, 14.1 MB |
| Crater columns at 1 cm with a dig | 23,000,000 | 210,481,728 | Over the limit | 1.34 s, 38.0 MB |
| 256 m terrain at 100 cm | 1,312,204 | 12,157,760 | 0.02 s, 31.6 MB | 0.10 s, 13.2 MB |
| 256 m terrain at 50 cm | 10,497,676 | 96,288,840 | Over the limit | 0.75 s, 28.0 MB |
| 256 m terrain at 25 cm | 83,960,864 | 768,548,464 | Over the limit | 5.53 s, 119 MB |
| Hollow bricks at 25 cm | 3,280,804 | 30,121,840 | 0.32 s, 137 MB | 0.38 s, 16.5 MB |
| 128 m cavern bricks at 50 cm | 2,882,400 | 26,438,072 | 0.39 s, 104 MB | 0.30 s, 13.6 MB |
| 128 m cavern bricks at 25 cm | 23,059,451 | 211,075,024 | Over the limit | 2.73 s, 43.6 MB |

Rows with both columns are medians of three runs, except the cavern at 50 cm, and their files were identical. The others are single runs. The 256 m terrain has heights from 5 to 35 m. The cavern is a generated 129-sample bundle with sloping ground near 20 m and a 14 m spherical cavity in 85 dense bricks. Neither is checked in. For the two largest brick and column bakes that still fit in memory, `compare --partitioned` walked the whole tree: the cavern at 25 cm had no extra and no missing cells against the floating-point reference, and the terrain at 50 cm matched every column. The one-pass column encoder is the faster of the two where it fits, since it never sorts or tests cells. In the 84-million-leaf row about 96 MB of the footprint is the validator's flags and the resident set peaked at 221 MB.

### Surface measurements

These Release measurements are from one Apple M5 with 24 GB, using `/usr/bin/time -l` on `svo-bake bake`. They include process startup, OBJ parsing, validation and disk output. The first row is the median of three runs and the others are single runs. Peak memory is the reported peak footprint. The scenes are a 10 m cube, and 30 nested cubes spaced 10 cm apart.

| Scene | Occupied cells | File bytes | Single pass | Partitioned |
| --- | ---: | ---: | ---: | ---: |
| Cube, 560 cells per side | 1,881,602 | 20,110,736 | 0.67 s, 507 MB | 0.24 s, 11.9 MB |
| Cube at 1 cm | 6,000,002 | 64,133,024 | Over the limit | 0.76 s, 17.7 MB |
| 30 nested cubes at 1 cm | 96,132,060 | 1,024,304,864 | Over the limit | 14.14 s, 151 MB |

The partitioned Metal comparison repeats the nested-cube scene with the Release Xcode CLI. Run `./script/measure_partitioned.sh /path/to/svo-bake` to regenerate the mesh, bake each backend and compare cell counts, lengths and SHA-256 digests. It keeps the input, timing logs and checksums. Each generated octree is removed after verification.

| Release run | CPU elapsed | CPU peak | Metal elapsed | Metal peak |
| --- | ---: | ---: | ---: | ---: |
| Initial partitioned implementation | 17.63 s | 147 MB | 18.97 s | 992 MB |
| Drain completed Metal resources after each batch | 16.02 s | 151 MB | 17.15 s | 221 MB |

All four outputs had 96,132,060 cells, 1,024,304,864 bytes and SHA-256 `bbdb9f0969a6772e1e5986db9c3b48624770be8bac6331fcf1e2b986b4f7d171`. Draining each batch reduced the measured Metal peak by 78%. CPU finished sooner on these historical single runs. For the current implementation see the [repeated comparison](Benchmarks.md#large-partitioned-metal-bakes). CPU remains the default.

The extended Release tests also compared partitioned CPU and Metal output bytes on 48 seeded mesh scenes through depth ten. All 48 matched single-pass Metal as well. The tests covered 16 edited or solid scenes, a boundary case with 19,068 blocks and 360 batches, and CLI exports above the two-million-cell limit. Across 36 CPU refinement scenes, 2,031,348 references matched the single-pass index. A separate 80,362,791-candidate scene exceeded the single-pass limit and built 204,637 indexed leaves.

The two files in the first row were identical. Most of the 151 MB in the last row is the validator's two per-node and per-leaf flag arrays. Mapped file pages raised the resident set to 411 MB. The single-pass default is unchanged. `bench --gate cpu` records `voxel.aqueduct5mm.partitioned` in milliseconds and `voxel.aqueduct5mm.partitioned_mismatch`, which must stay zero.

## Import a Voxel Scan

Use **File → Import Capture…** for the `.voxelscan` package from Voxel Scan. Save a new `.svoproject` beside the capture or in an enclosing folder. The app opens the new document after verification. The Mac app and CLI share the Swift package's capture validator. Xcode builds it as `VoxelOctreeBakerCompanionFormat` so several editors can share a workspace.

If the iPhone camera stops with an error after recording mesh triangles and at least one keyframe, choose **Review partial scan**.
Check the turntable for gaps or grey surfaces, then choose **Export** before leaving Review. **Send** shares the saved package.

Drag **Turn** to inspect the scan from another side. Review draws a smaller image while you drag and doubles its resolution when you release the slider. VoiceOver reports the angle of the displayed view. Turning the view leaves the scan coordinates and exported colours unchanged.
The camera session ends on failure. Recovery uses only frames still in memory, so closing the scan or quitting the app loses an unsaved room.

To try another cell size after saving, open **Voxel Scan → Library → Review → Voxelise on iPhone**.
Review checks the selected revision and reloads the saved surface with its original triangle colours.
Changing the voxel size creates a new preview and leaves the capture intact. Use **Save to Files** to keep
an octree. Surface filters and the count of triangles unseen by the camera are available only during the
original session. Reopening supports the Voxel Scan v1 palette writer, including older palette-only scans.

```sh
svo-bake import-scan Room.voxelscan --out Room.svoproject
svo-bake bake Room.svoproject --partitioned --out Room.svo
svo-bake compare Room.svoproject --partitioned --view axes --json
```

The importer checks the bundle type and version, payload sizes and SHA-256 digests, mesh metadata and the glTF surface. The project embeds the exact bytes of `scene.gltf`. Its `suite.references` entry has kind `capture`, role `scan`, a relative bundle path and the SHA-256 of the original `manifest.json`. The pin checks the manifest on subsequent opens. Reimport to verify every payload again. The mesh stays available if the capture moves. A project can contain private room geometry, so review it before sharing.

### Original scan colours

A new scan compares each retained triangle’s sampled RGB with its palette entry after surface filtering and mesh simplification. If all samples match, the writer keeps the original palette-only layout. Otherwise Review shows the original colours and identifies the swatches and colour error as fallback information. A merged surface keeps the sample of its surviving face. The bundle contains no source photographs. It cannot restore missing observations, texture detail inside a triangle or colours discarded by a previous version.

For other editors, run `svo-bake scan-gltf Room.voxelscan --out Room.gltf`. Choose a new path outside the bundle. The command verifies the capture and writes one unindexed triangle mesh. Each corner has a Float32 position and linear RGB `COLOR_0` with a neutral white material, roughness 0.72 and metalness 0. This preserves colour boundaries between adjacent faces. The export omits class labels, camera transforms, device details and capture notes. It still contains the scanned geometry and colours. Keep the original capture for provenance and class information.

The on-disk capture stays at version 1. Older readers continue to see a standard palette scene. When needed, the sole glTF mesh carries `extras.voxelScanFaceColours` with integer `version` 1, `bufferView` and `count`. The referenced view is the final contiguous region of the single embedded buffer. Each triangle contributes three RGB8 bytes in primitive order, matching the order of `classes.u8`. The payload costs three bytes per triangle before base64 encoding, with no extra files. A recognised but invalid table stops import. The table replaces the palette RGB and retains the material finish. The writer does not combine the table with vertex or texture tints. See the [glTF specification on application data](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#reference-extras).

### Scan grid

Default cell size follows `suggestedCellCm`. Pass `--cell-cm` to choose 0.5–100 cm or `--partitioned` for a larger bake. Import starts as a surface. Add `--solid` only for a closed capture. The importer checks the actual solid bake before publishing. A failed import leaves no project and never replaces an existing file.

The synthetic room replay imported at 2 cm, baked 165,645 occupied cells into 1,797,560 bytes and matched 6,333 triangle samples without a miss at 128 × 128. The six-colour [block fixture](../Examples/Block.voxelscan) is closed and supports both modes. The tests cover altered files, invalid sizes, directory links, a moved capture and a second import to an occupied destination. A real LiDAR room remains unverified.

## Direct terrain columns

Choose **Import** and select a `.terrain` folder. Choose the area and voxel size, then click **Import Region** to open the octree viewer. You can change the voxel size in the inspector. Enter integer X and Z sample coordinates and a positive depth in centimetres, then choose **Dig**. The inspector shows cumulative removed ground in litres and the corresponding removed voxel count. **Remove Last Point** removes one column cut. Use **Edit → Undo** to reverse a whole brush stroke. Save a project to embed the source rasters and dig sequence. Export writes a read-only SVOB snapshot with [terrain provenance](SVO_FORMAT.md#optional-terrain-provenance). Importing `scene.gltf` still uses the existing triangle pipeline.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
"$cli" recipe Examples/Crater.terrain --cell-cm 5 --dig 3,2,100 --out crater.svoproject
"$cli" bake crater.svoproject --out crater.svo
"$cli" compare crater.svoproject --json
"$cli" inspect crater.svo --json
./script/test_terrain.sh
```

`bake`, `recipe` and `compare` accept a bundle or a saved project. Repeat `--dig x,z,cm` for up to 512 cuts. The encoder stops above eight million leaves. Add [`--partitioned`](#partitioned-terrain-columns-and-distance-bricks) for larger terrains. Terrain comparison walks the serialized octree and checks occupancy, per-depth material codes and maximum height error against the source columns. The original positive-Z triangle comparison remains available for mesh inputs.

### Excavate an area

Choose **Excavate Area…** on a Terrain 1.0–1.2 height map. Place the centre by clicking or dragging, or type X and Z in original map coordinates. Choose **Zoom to brush** on a large selection to see a 35 × 35 m detail. The preview highlights the affected one-metre columns from yellow for a shallow cut to orange for the requested depth. It shows the actual depth range and separate counts for protected, empty and out-of-region samples. The ring marks the brush. Only highlighted cells will change.

Choose **Even depth** to lower every eligible column by the same amount or **Bowl** for a depression deepest at the centre. Dig depth is measured from the current ground at each sample. **Apply Dig** saves the entire area as one undoable change. Digs remain individual points inside the existing project format so the CLI, older readers and the game host can replay them. The source bundle stays unchanged.

```sh
svo-bake recipe Examples/Crater.terrain --cell-cm 25 --excavate 1,1,2,100,bowl --out bowl.svoproject
svo-bake digs bowl.svoproject --json
svo-bake compare bowl.svoproject --json
svo-bake digs bowl.svoproject --tick 4
```

Here the disc contains 13 sample centres. Two fall outside the map, one is protected and one is already empty. The nine cuts remove 1,800 L of sediment, 2,100 L of soil and 1,900 L of bedrock. Rounding the heights at a 25 cm edge removes 352 cells or 5,500 L. The exact ground volume is 5,800 L. Small changes to ground can leave the voxel count unchanged.

Use `--excavate x,z,radius,cm,flat|bowl` on `bake`, `recipe`, `compare`, `stream` or `digs`. The centre must lie inside the selected region. Use a whole radius of 1–12 m and depth of 1–65,535 cm. At squared distance d² ≤ r², bowl depth in centimetres is the nearest integer to `cm × (r² + 1 − d²) / (r² + 1)`, rounded upward on a tie and at least 1 cm. The cut stops at the base of the column. The preview and CLI visit rows in increasing Z and columns in increasing X. Each successive `--dig` or `--excavate` sees all earlier cuts. A point dig on protected ground fails. An area skips protected ground and must remove some material. A brush that would exceed 512 saved digs is rejected in full.

**Replay in Terrain Studio.** Set **Terrain tick** and choose **Copy Terrain Digs** to copy the complete list as arguments to `terrain-studio simulate`. The equivalent `svo-bake digs` prints one `--dig tick,x,z,cm` pair per line. The default tick comes from the source water snapshot, falling back to zero. Pass `--tick 0` through `--tick 120` to change the replay time. The tick specifies when the host receives the commands. It does not run a water simulation. Use the matching Terrain project and saved session to reproduce the same starting ground and water. Replaying on a different state can produce different volumes. The JSON form gives the source manifest SHA-256, region origin, each requested depth, before and after heights, strata removed, voxel count and drainage when known.

The [handoff test](#reproduce-the-handoff) resumes the example valley at tick 4 and applies a 6 m bowl, one point dig and a 4 m even-depth cut. Both programs measured 96,960 L excavated and 2,124 L drained across 163 operations on 129 distinct columns. The 64 × 64 m region retained 69,101 L of water. The C++ reader compared all 1,511,584 occupied voxels with the replayed strata at a 50 cm edge. The largest height discrepancy was 25 cm. Reimporting the replayed bundle produced an identical octree payload from byte 128 onward. The two headers refer to different source manifests.

### Review terrain routes

In the terrain inspector, choose **Review Routes…**. Click the map to move A, then B, or enter their original X and Z coordinates. Use **Fit route** to frame the paths and **Full map** to choose a distant endpoint. Hover over a cell to inspect elevation in centimetres, steepest grade and water depth. Changing these limits leaves the terrain and its edits untouched.

The three views use the same one-metre grid. **Source** uses the imported heights and water. **After digs** lowers each affected column and drains its initial water on the first positive cut. **Voxel surface** uses the top of the actual quantised solid column, with the same post-cut water snapshot. A zero-height ground sample can pass the source checks. A column with no occupied voxel has no support on the voxel surface. No water raster means the depth check is omitted and the report sets `waterSnapshot` to false.

At each sample the largest absolute difference from any available north, east, south or west neighbour must fit **Max grade**. A 35% limit permits a 35 cm step over 1 m. The default water limit is 450 mm. The limits are inclusive, with accepted ranges of 0–1,000% and 0–65,535 mm. Cropped regions use only neighbours inside the selection. Their edges can therefore differ from the same cells in a whole-map analysis. Protected samples prevent excavation and retain the usual movement rules.

The yellow line is a shortest path on the selected grid. A dashed line preserves the previous path when a cut or rounding changes it. The orange ring marks the first blocked point along that path, or the first newly available point on its replacement. **Try prior path limits** increases only the grade and depth allowances needed by that specific path. A different path may need less. Unsupported cells cannot be restored by changing those allowances. The solver always runs again, so a shorter route may appear. **Reset limits** returns to the defaults.

This is a four-neighbour grid estimate for Terrain 1.0–1.2 height columns. It does not account for agent shape, speed, diagonal steps, cave geometry, props, currents or later flow. Check the result against the game's own collision and movement systems.

~~~sh
cli=.build/release/svo-bake
work=$(mktemp -d)
"$cli" route Examples/Crater.terrain --cell-cm 50 --dig 2,0,30 --dig 2,4,30 \
    --from 0,0 --to 4,0 --out "$work/Maps" --json
"$cli" route Examples/Crater.terrain --cell-cm 10 --dig 2,0,30 --dig 2,4,30 \
    --from 0,0 --to 4,0 --max-grade-pct 35 --max-depth-mm 450
~~~

The first command cuts two shallow notches. The original four-metre path still fits after digging. At (1, 0) the 30 cm step rounds to 50 cm and closes the crossing. A 10 cm voxel edge preserves the 30 cm step and the four-metre route.

`route` accepts a saved project or the same `--region`, `--dig` and `--excavate` options as `digs`. Supply both endpoints or omit both to select a span of the largest connected source component using two breadth-first sweeps. The solver considers north, east, south, then west to resolve equal paths. A blocked endpoint and disconnected components produce distinct statuses. A zero-length path succeeds if the shared endpoint is passable.

**Export Route Maps…** and `--out` create a new folder. Existing folders are preserved. Each mask has one byte per source sample, ordered by increasing Z then X, with 255 for passable and zero for blocked.

| Member | Contents |
| --- | --- |
| `source.u8` | Original grid and initial water, if present |
| `excavated.u8` | Edited ground and immediate remaining water |
| `voxel.u8` | Quantised heights and support check |
| `route.json` | Original map identity and region, limits, mask CRC32 values, endpoint checks, paths and change explanations |

The JSON `steps` field gives one letter per metre from A. N decreases Z, E increases X, S increases Z and W decreases X. An inaccessible route omits `steps`. Both change records count gained and lost cells across the selected grid. Their optional `before` and `after` samples explain the first affected route point. `previousPathRequirements` measures the old path on the new surface, including any unsupported cells.

The cross-tool check in [check_regions.sh](../script/check_regions.sh) uses Terrain Studio's River valley project with zero simulated water ticks. The source mask matched all 66,049 bytes of `gameplay` output, including 4,683 passable cells. At 35% grade, the 32 m path from (99, 142) to (98, 123) closed when a 50 cm bake rounded the steepest step at A from 31 to 50 cm. Allowing 50% reopened the crossing and found a 20 m voxel route. The same check compares both post-edit masks with a 163-dig session replay.

On a flat 1,024 × 1,024 test map, the Release command reported 1,048,576 passable cells and a 2,046 m path on all three surfaces. One local invocation took 0.13 s and used 91.7 MB peak resident memory. This measures the command with suggested endpoints and JSON output, excluding graphical previews and file export.

### Choose a region

The terrain picker shades the original height map and tints water blue. To centre the square, click or drag on the image. Use **Start X**, **Start Z** and **Width (m)** to enter a precise area. The top left is (0, 0). X increases rightward and Z increases downward. The preview image may be reduced for display. The baker uses every original sample inside the selected square. The original map may be 2 to 4,097 samples wide.

**Voxel edge** offers whole-centimetre sizes that divide a metre and fit the horizontal extent. Before import the app counts the initial occupied voxels at that exact resolution, reports the elevation range and protected area, and enables partitioned baking above eight million cells. Vertical extent must fit 1,024 cells as well. The estimate counts leaves. The final file also needs nodes and a directory, so a very large selection can still exceed the 4 GiB file limit.

Pass `--region x,z,width` to `recipe`, `bake`, `stream`, `digs` or `compare` when the input is a Terrain 1.0–1.2 bundle. A saved project already contains the selected area. To change the footprint, import the original folder again. Digs use original sample coordinates. For example, the following takes the last 128 columns in each direction from a 2,049-sample map, then cuts 85 cm at (2000, 2000).

~~~sh
work=$(mktemp -d)
terrain-studio build --size 2049 --seed 19 --out "$work/Large.terrain"
svo-bake recipe "$work/Large.terrain" --region 1921,1921,128 --dig 2000,2000,85 --out "$work/Edge.svoproject"
svo-bake bake "$work/Edge.svoproject" --out "$work/Edge.svo"
svo-bake inspect "$work/Edge.svo" --json
svo-bake compare "$work/Edge.svoproject" --json
~~~

The source manifest digest stays the same across regions. Identify each tile by its width and origin too. The last sample of an area starting at X = 1921 with width 128 is X = 2048. Adjacent tiles start one sample past the last included coordinate. Changing the origin requires a new stream.

When a declared `water_depth.u16` is present the importer validates the full byte count and CRC before selecting the region. Its millimetre depths stay in the editable project with a local checksum. The inspector displays the initial depth and current ground height for the selected dig coordinate. A missing water raster leaves the ground-only path available, including for older projects. Comparison JSON includes the initial litres, maximum depth and initial wet column count when available. Each first positive cut drains all standing water at that sample. Later cuts there drain zero until the host advances the water. One millimetre on the square metre equals one litre. The report gives both drained and remaining litres within the selected region. Without a recorded water snapshot these values are omitted. To update water after deformation, run the simulation in Terrain Studio and import the new snapshot. Volumetric terrain uses the separate cave paths below.

#### Reproduce the handoff

With sibling Release builds of Terrain Studio and Voxel Octree Baker, run [check_regions.sh](../script/check_regions.sh). It compares the direct partitioned bake with the saved project replay, verifies the original manifest hash, rejects a previous stream from a shifted grid and checks occupancy and material at every depth with the [C++ reader test](../Tests/Runtime/terrain_region.cpp). On seed 19 the generated 2,049 map and a separate 257-sample valley gave these results.

| Region | Source columns | Voxel edge | Occupied cells | Maximum height error |
| --- | ---: | ---: | ---: | ---: |
| Outer corner after an 85 cm cut | 16,384 | 100 cm | 788,706 | 50 cm |
| Valley after a 1 m cut and four rain ticks | 4,096 | 50 cm | 1,512,372 | 25 cm |
| Crater after a 30 cm cut | 9 | 5 cm | 61,600 | 0 cm |

The complete valley water snapshot measured 8,001,930 litres in both tools. These runs check the recorded initial state. They do not simulate water in the octree.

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

The baker rebuilds the lattice the exporter sampled. Node [x, y, z] sits at that index times `cellM`. A dense brick supplies 512 stored codes and material slots, a constant brick supplies one saturated code and slot, and every other node takes the unedited ground. The baker subtracts the bilinear ground height from Y, divides by `cellM`, clamps to ±3 cells and rounds to a code. Codes at or below zero are solid.

A voxel is solid when the trilinear field at its centre is zero or negative. The voxel edge is `cellM` divided by 1, 2, 4 or 8, limited to 100 cm, so a 2 m volume bakes at 100 (default), 50 or 25 cm and a 1 m volume at 100, 50, 25 or 12.5 cm. At one voxel per cell the centres are the lattice nodes and the test is the stored sign. Finer voxels interpolate the eight surrounding codes in integer arithmetic. The grid origin is half a volume cell below zero on each axis, so node zero is the centre of the first cell. X and Z cover the map. With the default crop the first Y node is at zero.

For a larger vertical range, use `svo-bake bake Examples/Hollow.terrain --sdf --sdf-below-zero --out deep.svo`. The same flag works with `compare`, `stream` and `--partitioned`. The first Y lattice row moves to the base of the lowest brick overlapping the map. For Hollow this is row −8, giving a world Y origin of −17 m. The index is signed with floor division for negative coordinates. Missing bricks still use unedited ground at that world height. The terrain manifest and TRV1 layout stay unchanged. Start a new stream when the grid moves.

Hollow already contains a brick at [1, −1, 1]. Including that layer unconditionally would change existing exports. Only the explicit CLI option extends the range. The editable recipe format has no field for this option, so recipe creation rejects the flag. Apply it when baking the saved source. Column digs remain unavailable.

Every solid voxel becomes a leaf, as with terrain columns. Colour comes from the material slot of the voxel's own node: slot 0 ground (0.35, 0.46, 0.25), then (0.58, 0.44, 0.32), (0.29, 0.35, 0.39) and (0.72, 0.64, 0.49) repeating for layer slots, the same swatches as the bundle's mesh. A carving layer colours the cave walls it exposes. The normal is the field gradient at that node by central differences, or +Y where the field is saturated. The header carries [volume provenance](SVO_FORMAT.md#optional-terrain-provenance).

The saved project embeds the manifest, the ground raster and the three volume members, and checks their sizes and CRCs against the manifest again on every open. It does not embed the mesh, strata, water or scatter. Limits are 48 million lattice nodes, 64 million voxel samples, eight million leaves and 1024 cells per axis. [`--partitioned`](#partitioned-terrain-columns-and-distance-bricks) lifts the sample and leaf limits and writes the same bytes.

#### Carve a distance volume

Choose **New Cut…** under **Terrain cuts**. Click or drag over the top-down slice to place the white target, then adjust the Y slider or enter exact coordinates in metres. For a tunnel, switch between **Start point** and **End point** to set both positions and view their respective slices. Orange marks solid cells the cut would remove. Dark areas are already empty. The two counts distinguish the entire cut from its intersection with this slice. Choose **Apply Cut**, then save the `.svoproject`. **Edit Cut…**, **Remove Cut** and Undo operate on the saved shapes.

```sh
svo-bake recipe Examples/Hollow.terrain --sdf \
  --edit cut,40,14,24,2 --edit cut-box,49,18,30,2 \
  --edit cut-capsule,33,13,29,49,18,31,1.2 --out carved.svoproject
svo-bake bake carved.svoproject --partitioned --out carved.svo
svo-bake compare carved.svoproject --json
svo-bake inspect carved.svo --json
```

At 100 cm this example removes 295 unique solid cells (295 m³), leaving 50,960 occupied cells. The same `--edit` options work with `bake`, `compare` and `stream`. On a saved project they extend its existing cuts for that command. The source files stay unchanged.

| Operation | Parameters in world metres |
|---|---|
| `cut` | Sphere centre X, Y, Z and radius |
| `cut-box` | Axis-aligned cube centre X, Y, Z and half-extent |
| `cut-capsule` | Tunnel start X, Y, Z, end X, Y, Z and radius |

The baker samples the original signed field first. A cut removes each solid voxel whose closed cell touches the shape. Overlapping cuts count a cell only once. Existing cave air, surviving material slots, the source manifest hash and the grid origin remain intact. Newly exposed faces point towards the cavity. Where opposing faces cancel, the original field normal remains. Changing the voxel edge evaluates the same shapes on the new grid, so the removed volume can change.

Projects support 128 cuts with a combined limit of 75 million candidate cells across their clipped bounding boxes. The baker rejects a completely empty result. The editor also prevents applying a cut that touches only air. Earlier versions that read unedited volumes reject projects with these cuts. Removing the last cut restores the original bake at the same settings. Column digs, additive shapes, paint, brush bricks, edit logs, source scale, Fit and Metal remain unavailable on distance volumes. Use Terrain Studio to change the source layers.

[Hollow.terrain](../Examples/Hollow.terrain) is a 248 KB bundle written by Terrain Studio's own exporter and accepted by its `volume-check`. It comes from [Hollow.terrainproject](../Examples/Hollow.terrainproject), a 65-sample procedural terrain, and the four layers in [Hollow.json](../Examples/Hollow.json): a round outcrop, a box ledge, a tunnel and a chamber at a 2 m volume cell, stored as 15 dense bricks. Regenerate it with `terrain-studio volume Hollow.terrainproject --rules Hollow.json --out Hollow.terrain`.

| Voxel edge | Solid leaves | Tree depth | File bytes | Bake inside `compare` (ms) | `bake` user time (s) | Peak memory (MB) |
|---|---:|---:|---:|---:|---:|---:|
| 100 cm | 51,255 | 7 | 501,448 | 12.4 | 0.01 | 10 |
| 50 cm | 410,111 | 8 | 3,800,920 | 64.5 | 0.06 | 23 |
| 25 cm | 3,280,804 | 9 | 30,121,840 | 917.7 | 0.45 | 144 |

These are single Release runs on an Apple M5 with macOS 27.2.1 while other builds shared the machine, so treat the times as rough. The mesh import of the same bundle at 100 cm gives 7,762 surface voxels. The direct bake holds the 51,255 solid voxels beneath and around that surface.

`compare` walks the serialized octree and tests every leaf against a second evaluator that reads the bundle members through a brick dictionary in floating point, then counts that evaluator over the whole range. It reported zero extra and zero missing cells at all three sizes. [The tests](../Tests/KitTests/VolumeTests.swift) add a third evaluation written from the contract in metres, which agreed on every voxel and every colour at 100 and 50 cm. They also check that each of the 7,762 mesh voxels lies within two voxels of both solid and empty cells of the direct bake, that the authored chamber, tunnel, outcrop and overhang are where the rules put them, and that a hand-built 1 m volume with a constant brick reproduces an analytic ball and ground plane. The portable in-memory and file-backed C++ readers agreed on all 2,097,152 coordinates of the 100 cm bake. The direct distance field and partitioned row sampler have no Metal bake implementation. GPU display does not change that.

On the M5 at cb79c8c, Release comparison measured 3.315 ms at 100 cm (51,255 cells) and 199.556 ms at 25 cm (3,280,804 cells). Both default bakes had zero extra and zero missing cells. SHA-256 matched the pre-change files at both sizes. With the lower rows included at 100 cm, comparison took 6.940 ms for 120,951 cells with zero extra and zero missing cells. A separate metre-space evaluator checked the extended 100 and 50 cm fields, and their partitioned and single-pass files matched. These are single runs, excluding process start and disk publication.

### Inputs and unit conversion

The column importer accepts terrain major version 1 with minor 0, 1 or 2. It requires a square grid, one-metre spacing, 2–4,097 samples per side, little-endian centimetres and X-fastest row layout. Select at most 1,024 samples per side for one bake. The exact manifest bytes are hashed with SHA-256. The digest identifies the manifest only. The source format has no cryptographic hashes for the four ground arrays. Each sample must satisfy height = bedrock + soil + sediment. The protection byte must be 0 or 255. Missing, linked or incorrectly sized ground members are rejected.

The direct importer uses `height.u16`, `bedrock.u16`, `soil.u16`, `sediment.u16` and `protected.u8`. The importer validates a declared water raster when present. Scatter metadata is checked for compatibility. Instance files stay with Terrain Studio. The exported SVOB contains solid ground only. Apply matching cuts to the host’s water and instance systems using the [ordered dig arguments](#excavate-an-area). The column importer has no opening beneath overhangs and no custom material-index support. For terrain, the CPU generates occupied octants directly from a maximum-height pyramid. Metal still displays the finished octree. Triangle-only settings such as GPU surface generation, source scaling, Fit and solid shape editing are unavailable.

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

The +Z reference projects triangles in double precision for both sets of depths. The original comparison fields still report raw voxel results. The additional fields begin with `refined_`. The p95 rank is floor(0.95 × (matched count − 1)), with absolute depth errors in metres. Neither path missed a reference hit on these grids.

| Grid | Shared hits | Conservative extras | Conservative p95 | Refined extras | Refined p95 |
|---|---:|---:|---:|---:|---:|
| 128² | 539 | 24 | 23.58005 m | 0 | 0.00000832 m |
| 256² | 2,145 | 102 | 26.19878 m | 0 | 0.00000825 m |
| 512² | 8,619 | 390 | 16.00934 m | 0 | 0.00000830 m |

The C++ camera check uses a different reference. It scans all stored triangles with independent ray–triangle intersections and bypasses the octree and leaf lists. It casts 1,024 seeded oblique rays towards the scene from 10, 50, 150 and 400 m beyond the two Z boundaries. On this terrain, 661 rays hit. Conservative traversal produced 19 additional hits and 12.7594 m p95 error, with no misses. Refined traversal produced no extras or misses and maximum absolute discrepancy below 0.000000000001 m against those same stored vertices. This measures the intersection algorithm. Mesh input, grid transforms and the stored vertices still have Float32 precision.

**Storage and limits.** The 135,230-leaf SVOB remained byte-identical at 1,454,064 bytes. Its 1,031,172 triangle references plus vertex and offset tables added 14,514,236 bytes. The index is resident and uncompressed. Refinement is opt-in and CPU-only. Unsupported inputs include bare baked octrees, older terrain columns and solid edits. A conservative cut can still shift a capsule hit beyond one radial diagonal. See the [solid measurements](SVO_FORMAT.md#reference-checks). Coplanar rays do not count as surface crossings. Numerical results depend on scene scale and conditioning, and these tests do not establish performance for a production renderer.

### Incremental Mac viewport uploads

The first upload copies the header, nodes and attributes in one pass. The viewer prepares the relocation kernel when an edit can first reuse a chunk. It prepares the measurement kernel on the first pick. A change to the inspector or ruler alone does not request another rendered frame.

For a chunked solid preview the viewer caches two ranges per Morton prefix in one Metal buffer. The version, sizes, checksum and bytes must agree before reuse, including across unrelated documents with matching version numbers. A new buffer receives the resident levels and changed payloads. A compute pass copies retained ranges from the preceding buffer and relocates their global node and attribute indices. Both render and measurement kernels keep their canonical addresses. Old commands retain the old mapping until completion. Empty prefixes have no ranges in the new mapping. The control cost includes a 128-byte header and 32 bytes per relocation. The directory is CPU-only.

The cache reduces CPU payload writes. GPU-local copying still scales with live data, and two complete buffers can be resident during an update. The viewport falls back to a complete mapping on allocation or kernel failure. Benchmark and test runs surface these errors. Use the incrementalMetalUploadMatchesCanonicalPixelsAndPicks test for a retirement, restoration and repaint.
