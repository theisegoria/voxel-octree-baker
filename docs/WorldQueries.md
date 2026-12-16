# Bounded world-space voxel queries

Use a metre-space ray to find the first occupied voxel under a character, pick an editable cell or check a short camera obstruction. The query reads the stored grid origin and cell size. A cropped Terrain Studio region therefore keeps its original map coordinates.

## C++20 game host

Include [svo_world.hpp](../Runtime/svo_world.hpp). A mapped version 1 `svo::tree` can use it directly. Add [svo_stream.hpp](../Runtime/svo_stream.hpp) to work with `disk_tree` (v1), `chunk_stream` (v2) or `paged_tree` (both). The latter two can read streams without flattening. Keep a separate file-backed reader per thread.

Save this example as `probe.cpp` in the project root. It reads the ground under map sample (3, 2) and prints the exact grid cell, hit height and surface roughness byte.

```cpp
#include "Runtime/svo_stream.hpp"
#include "Runtime/svo_world.hpp"
#include <iostream>

int main(int argc, char** argv) try {
    if (argc != 2) return 2;
    svo::paged_tree terrain(argv[1]);
    auto ground = svo::cast_world(terrain, {3, 8, 2}, {0, -1, 0}, 10);
    if (!ground) return 1;
    const auto [x, y, z] = ground->cell;
    std::cout << x << ' ' << y << ' ' << z << " at " << ground->position_m[1]
              << " m, roughness " << unsigned(ground->attribute[3]) << '\n';
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 2;
}
```

```sh
mkdir -p build
svo-bake bake Examples/Crater.terrain --region 2,1,3 --dig 3,2,30 --cell-cm 5 --out build/ground.svo
svo-bake stream build/ground.svo --out build/ground-v2.svo
c++ -std=c++20 -O2 probe.cpp -o build/probe
build/probe build/ground.svo
build/probe build/ground-v2.svo
```

The query copies all eight [attribute bytes](Engine.md#svob-version-1). The hit remains valid after a cache eviction. The mapped reader still needs a live immutable mapping while querying. A corrupt stream or an insufficient cache budget can throw. Handle reader errors separately from a miss.

## Swift game host

The source package’s `SVOReader` product exposes the same query on an immutable `OctreeFile`. This reader checks and flattens a stream when opening it.

```swift
import Foundation
import SVOReader

func groundHeight(in file: OctreeFile, x: Double, z: Double) -> Double? {
    file.castWorld(origin: SIMD3(x, 8, z), direction: SIMD3(0, -1, 0), maxDistance: 10)?.position.y
}
```

An `OctreeWorldHit` contains `cell` and `entryFaces` as `SIMD3<Int32>`, `position` in metres as `SIMD3<Double>`, `distance` in metres and an owned `OctreeAttribute`. The C++ names for the last four fields are `entry_faces`, `position_m`, `distance_m` and `attribute`.

## Boundaries and precision

- Supply a finite origin, a finite nonzero direction and a finite nonnegative range. Direction magnitude has no effect on distance. Invalid requests return no hit. Range includes both endpoints.
- A ray starting strictly inside an occupied cell returns zero distance and no entry faces. On a moving axis, an exact grid plane belongs to the cell ahead. A parallel axis includes its lower plane and excludes its upper plane.
- Crossing several planes simultaneously advances all tied axes. A fall onto horizontal ground returns (0, 1, 0). Crossing an edge may return (1, 0, −1). These signed components describe the entered faces. The material’s encoded normal describes the shaded surface.
- The walk compares plane crossings in double precision. Return the recorded cell directly to your editor. Reconstructing the cell from a rounded hit position can select a neighbour. Use a local coordinate frame when the spacing between representable world positions approaches the voxel size. The source header still stores Float32 scale and origin.
- This measures occupied cells. A thin triangle can overlap a voxel while missing the ray. Use [triangle refinement](Engine.md#precise-ray-hits) for precise mesh selection. A point ray alone cannot validate room for a whole character or resolve a collision.

## Reproduce the checks

Run [check_world.sh](../Tests/Runtime/check_world.sh) with a built `svo-bake` path or directly from the expanded Mac release. The test uses the CPU and compiles the [independent checker](../Tests/Runtime/world.cpp) with C++20.

```sh
./Tests/Runtime/check_world.sh /path/to/svo-bake
```

The reference enumerates the v1 node lists and intersects every occupied box independently. Each ray is compared with the mapped reader with and without empty-space skipping, one-subtree v1 and v2 readers and both paged readers. The test checks presence, exact cell, entry faces, every material byte, position and distance. The distance tolerance in metres is 10⁻¹¹ times the larger of 1 and the measured distance. A second check shortens each positive hit by one representable distance and requires a miss.

Seven bundled scenes supply 14,336 seeded rays across grazing sheets, a shell, solid and cut cubes, a cropped excavated map and a cave volume. All agreed in a local Apple silicon run. From inside the box cut, all 1,024 short probes missed and all 1,024 longer probes hit the interior wall. On the depth-ten sheets, 1,024 half-metre probes avoided reading a back sheet six metres away. Each paged reader loaded zero additional payload bytes after open, versus 43,648 bytes for the unbounded grid cast. The bounded rays visited 52,224 cells versus 615,424. These are traversal and I/O counts. Elapsed time depends on the host.

For a complex matching v1/v2 pair, run the checker with `--stress`. It splits occupied boxes by the median of the longest axis to accelerate independent reference intersections, then cross-checks the first twelve rays exhaustively. The 32,768 probes per scene include cameras 400 m away, rays nearly parallel to a face, starts beside occupied cells and short crossings of isolated thin sheets where available. The bundled script runs this mode on the cube shell.

```sh
c++ -std=c++20 -O2 -ffp-contract=off Tests/Runtime/world.cpp -o build/world
build/world scene.svo scene-v2.svo --stress
```

### Additional local geometry

The following local snapshots predate the [surface precision update](Benchmarks.md#complex-surface-coverage). Their occupied counts identify the exact inputs to this query study. The S-11 tests used rest geometry by [FaceNinja](https://faceninja.net/) under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), scaled 10× with skinning, textures and blend shapes omitted.

| Mesh | Cell edge (cm) | Occupied boxes | Hits | Isolated thin probes |
|---|---:|---:|---:|---:|
| S-11 | 1 | 365,549 | 31,717 | 8,182 |
| S-11, partitioned | 0.5 | 1,472,023 | 31,730 | 8,180 |
| Trefoil | 1 | 907,611 | 31,711 | 8,146 |
| Paired tubular knots | 1 | 2,094,384 | 31,724 | 7,316 |
| Closely layered sheets | 1 | 1,381,536 | 31,732 | 72 |
| Needles | 6.25 | 607,814 | 31,417 | 8,192 |
| Three interwoven knots | 1 | 2,764,324 | 31,728 | 8,154 |

All 229,376 probes agreed with the box reference. In 213,884 of them the legacy grid cast also selected the same occupied leaf. On that subset, a host that took the floor of the grid hit position reconstructed the wrong cell 89,096 times. Advancing by 0.0001 cells before flooring still missed 55,024 times. The sample deliberately includes grazing and distant probes. Those frequencies should not be extrapolated to ordinary cameras. These checks cover the CPU readers and the occupancy in exported files. Triangle coverage, Metal display and device performance need separate measurements.
