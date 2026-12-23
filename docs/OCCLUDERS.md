# Interior boxes, version 1

Run `svo-bake occluders solid.svo --out scene.svoocc`. Use a solid SVOB 2 stream. An ordinary v1 snapshot has no solid declaration. Rebake the watertight source with `stream --solid` first. The companion scene.gltf draws the boxes for inspection with a shared unit mesh. Both output paths must be new.

All three engine exports support up to eight million occupied source cells. The CLI checks the declared count in the first 128 bytes before mapping the file. It validates the full input and checks the count again before using the tree. The Mac sheet uses the current validated bake. It keeps Save disabled until a cancelled export finishes.

## What a box covers

The default is an inner cover of the **voxel solid**. Reject cells on its six exposed faces before merging. Every point inside a box lies in an occupied source cell. A conservative surface bake can bridge a gap between triangles. Do not use a voxel-only cover to cull the original mesh.

For triangle culling add `--source scene.svoproject` or a matching unscaled OBJ or embedded glTF. Verify the closed source against the complete canonical snapshot. Remove every conservative surface cell from the original fill. Only unedited interiors qualify. This mode refuses an edited recipe, a source mismatch or a surface-only stream. A ray from outside a watertight source must cross its surface before entering a retained box. This assumes a valid solid without self-intersections and the same transforms as the bake.

Scan by Z, then Y, then X. Starting at the first remaining cell, extend complete slabs in X, then Y, then Z and consume the rectangle. Limit each axis to tiles anchored at the grid origin, 16 m rounded down to a whole number of cells. Once a tile reaches its cap (default 256, option `--cap`), omit the remaining cells. Report the covered fraction of all occupied voxels, the number of boxes and the domain. Missing boxes reduce the opportunity to cull.

## Common engine export header

All three sidecars use a 64-byte header. All integers are unsigned 32-bit little-endian, floats are IEEE binary32 little-endian. Coordinates are in metres with +Y up. CRC-32 is the IEEE reflected checksum used by SVOE. Every reader checks magic, version, reserved bytes, dimensions, finite coordinates, record count, exact length and both checksums before use.

| Byte offset | Field |
| ---: | --- |
| 0 | Four ASCII bytes, SOCC here |
| 4 | Version 1 |
| 8, 12 | Record count and stride in bytes |
| 16, 20, 24 | Float grid origin X, Y and Z |
| 28 | Positive finite float source cell edge |
| 32 | Source grid side in cells, a power of two from 2 through 1024 |
| 36 | Sampling factor, 1 for SOCC |
| 40 | CRC-32 of all payload bytes |
| 44 | Domain, 0 voxel, 1 verified triangle source |
| 48–59 | Twelve reserved zero bytes |
| 60 | CRC-32 of bytes 0 through 59 |

Box stride is 24. Each record contains minimum X, Y, Z followed by exclusive maximum X, Y, Z in source grid units. On each axis require 0 ≤ minimum < maximum ≤ side. World coordinate equals origin plus cell edge times grid coordinate. There are no gaps, padding or additional bytes. Up to two million boxes are accepted. Zero boxes mean no culling. Use [density](DENSITY.md) for sampled distances and [far field](FARFIELD.md) for an outer proxy.

## Triangle checks

On the Apple M5 Release build, 10,000 seeded exterior rays per scene were tested against an independent double-precision intersection with every source triangle. The check uses the earliest box exit on each ray. The 5 cm cube produced one box covering 6,859 of 9,261 cells. It blocked 5,082 rays with zero false occlusions. The 2 cm aqueduct produced 51 boxes covering 12,356 of 28,554 cells. It blocked 3,740 rays with zero false occlusions. These figures use the triangle-source mode. The tests also read back the embedded glTF and verify deterministic output hashes.
