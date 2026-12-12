# Voxel Octree Baker

The bundled scene is an aqueduct assembled from 3D blocks. Start with the 2 cm bake and compare a cutaway of the preview with a CPU render of the saved octree.

```sh
swift run svo-bake demo --out aqueduct.svo
swift run svo-bake inspect aqueduct.svo --json
swift run -c release svo-bake render aqueduct.svo --width 512 --out aqueduct.ppm
swift run -c release svo-bake bake scene.gltf --cell-cm 10 --out scene.svo
```

Choose **Raycast** in the app to bake the full-resolution tree and inspect it directly with the Metal compute renderer. Drag to orbit, zoom with the slider and double-click to reset. You can also import an existing `.svo` file as a read-only view. Exporting that file copies the original validated bytes. To change its voxel size, import the source mesh again.

Use a self-contained glTF 2.0 file or a UTF-8 Wavefront OBJ. The glTF reader applies scene hierarchy transforms and reads indexed or unindexed triangle primitives, dense float positions and material base colors. Supply embedded base64 buffers. Skins, required extensions, textures, external resources and GLB containers are outside this importer. OBJ polygons are triangulated as fans, so triangulate concave faces before importing them.

Coordinates are in metres with Y up. The four mesh diagnostic modes cap their preview at 40 cells per axis and displays the effective cell size. Shaded shows surface color, Normals shows the original triangle normal, Morton colors spatial prefixes, and Depth shows the Z coordinate. Cutaway and cell separation affect the preview only. Export uses the requested resolution. Fit allows a larger effective step for scenes exceeding 1024 cells per axis. A single bake is bounded to two million occupied cells and 75 million candidate box tests. For terrain from Terrain Studio, try 100 cm cells on a 65 × 65 or 257 × 257 map.

## Pipeline

1. Transform static triangles, discard degeneracies and compute a grid around the scene with a half-cell margin. For each candidate cell, test overlap against the triangle normal, nine edge cross products and the three box axes. This produces a conservative surface shell. Overlaps use the last triangle in source order.
2. Interleave X, Y and Z bits into Morton keys. Sort them and partition the ranges recursively by successive three-bit prefixes. Allocate siblings consecutively, starting with six resident node levels. Group deeper subtrees by their five-digit parent prefix.
3. Validate reachability, child ranges, uniform leaf depth, unique ownership of every node and attribute, and section bounds before writing. The reader currently loads the entire file. The directory describes ranges for future on-demand streaming.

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

`Runtime/svo_cast.metal` takes the validated SVOB bytes, two float4 values per ray (origin and direction), a float4 output buffer and a u32 ray count at indices 0 through 3. RGB is normalized sRGB. A negative W marks a miss, otherwise W is the ray parameter. The Raycast view uses the same traversal in a separate compute kernel. The other four diagnostics use a Metal triangle viewport.

```sh
swift test
clang++ -std=c++23 -O2 Tests/Runtime/check.cpp -o /tmp/svo-check
/tmp/svo-check aqueduct.svo
```

Tests cover Morton round trips, an unbroken single-sheet surface, invalid file rejection, transformed glTF, and CPU versus Metal depth and color for 4,096 rays when a GPU is available. The C++ check exhaustively scans fixtures up to 256 cells per axis and compares ray hits to occupied cells.
