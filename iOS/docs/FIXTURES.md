# Fixtures for Voxel View and Voxel Scan

Hosted tests and launches with `--reset-state`, `--replay` or `--replay-speed` use
temporary libraries and separate first-run and render-scale keys. Voxel Scan uses
the recorded room even on a LiDAR phone. Voxel View ignores files sent to it
automatically during these runs. **Add** still imports a selected octree into
the temporary library. Ordinary launches keep their usual Documents folders,
preferences and Files handling. The renderer option `--cpu` alone keeps those settings.

For a relaunch test, pass `--replay-session <UUID>` on both launches using one fresh UUID
per test. The sample room UI test reopens its saved scan this way. A missing, invalid
or repeated session ID, or an explicit `--reset-state`, selects a fresh temporary
library without deleting any earlier session. iOS can reclaim temporary data.

Voxel View checks Files when the app becomes active or you pull to refresh. It reads
headers off the main thread, reuses unchanged rows, and checks the actual file
revision again when opening or deleting it. A failed import on launch still
loads the demos and library. Replacing a newly added file during the refresh
leaves the replacement in the list for review without opening it automatically.

The files in `iOS/Fixtures` are test data. Both apps carry the folder in their bundle, the simulator tests read it there,
and the macOS tests read it from the checkout. Every file is under 2 MiB.

| File | Bytes | SHA-256 | What it is |
| --- | ---: | --- | --- |
| `Aqueduct.svo` | 18,240 | `d99a5c0b45dc28c89a9c9da16ef4e112dff5e3271e60b3d8c4c7d39b1dcc030d` | The baker's demo aqueduct at 5 cm. SVOB version 1, depth 5, 462 nodes, 1,799 cells. |
| `CubeLive.gen1.svo` | 86,952 | `2b2217d4567c6d363a316c3c283ac1ed6d8ffb8e085551e87f4f6d0beb444ead` | A one-metre solid cube at 5 cm as a version 2 stream, generation 1. 9,261 cells. |
| `CubeLive.gen2.svo` | 80,600 | `880d38c0f4e8436fe655790e987980e4942f7750e2cc0fcd1225429dd1a52b04` | The same cube after `--edit cut-box,0.5,0.5,0.5,0.2`, generation 2. 8,532 cells. |
| `CubeShell.svo` | 486,616 | `844baa707fd2546e50eea654c8e73514710782d68975ef174ddae80f6fa44b54` | The cube's surface at 1.25 cm as a version 2 stream: depth 7, 2,403 chunks, 38,402 cells. It gives the reader many chunks to check. |
| `Room.scanrec` | 1,327,984 | `6d3b32db1df50d17860209bbf8afd841c8a92ef3b1f1866f0345234a5fe74119` | The synthetic room recording that Voxel Scan replays. |

## Photo reconstruction output

The Voxel Scan unit test bundle also contains `Tests/VoxelScanTests/PhotoSurface.usdz` (1,794 bytes).
Its two triangles make a unit square. A parent transform doubles its width. The embedded 2 × 2 texture
is red and green across the top, blue and yellow across the bottom. The test imports this model at
20 cm, then checks the dimensions and the red and yellow cells after baking. The archive contains
readable USDA and the four test pixels. To rebuild it, extract them and run

    usdzip PhotoSurface.usdz PhotoSurface.usda colours.png
    usdchecker PhotoSurface.usdz

This checks the Model I/O path on the simulator. Matching real photos still needs an iPhone.

## The octrees

`iOS/script/make-fixtures.sh` makes the four `.svo` files with the repository's own `svo-bake`:

```sh
iOS/script/make-fixtures.sh                       # builds svo-bake in release, then bakes
SVO_BAKE=.build/release/svo-bake iOS/script/make-fixtures.sh   # uses a binary you already have
```

The script fails if a file reaches 2 MiB, and prints each SHA-256. For the three streams it also prints the SHA-256 of
`svo-bake flatten`'s output; `SVOReaderTests` checks that the Swift reader flattens each stream to the same bytes:

| Stream | SHA-256 of the flattened version 1 file |
| --- | --- |
| `CubeLive.gen1.svo` | `fd9ac741ce7418c07ec3af5a418d70610d69304c7dc54763416a76382331cc03` |
| `CubeLive.gen2.svo` | `7ecad7ae3aadfc4d6339d50ec8b7bfe6abeb46da93e19244cddea37090a606ba` |
| `CubeShell.svo` | `ec1f00fedaa7a2943591031c048df6970248653814416fe6ff06d5cfdaf6d957` |

If the baker changes what it writes for these inputs, run the script again, then update the hashes here and the cell
counts in the tests.

## The replay camera path (Voxel View)

Voxel View has no recorded file for its camera. `CameraPath.walk` in `iOS/VoxelView/CameraPath.swift` makes the path from
the octree's occupied bounds: one walk around the model in 12 seconds at 30 poses a second, at eye height above the model,
with a slight bob at each step, always looking at the middle. `CameraPath` is `Codable`, so a path recorded on a phone can
replace it later. The 360th sample is at 11.9667 seconds and the next loop begins at exactly 12 seconds.
The final interval follows the previous sample spacing. Playback uses elapsed time to select the newest
pose after a delay. Pause and scene inactivity freeze the replay clock. Returning to the viewer keeps
a manual pause in effect.

The picture behind the octree is also made up. `SyntheticBackground.frame` draws a tiled floor at the model's base and a
plain wall above the horizon from the camera pose alone, so the background moves with the camera as a real room would.

## Software placement and depth

The default camera follows the synthetic path. Pause to place a model accurately. Tap below the horizon to set
its bottom centre on the horizontal plane, pinch to scale and twist to rotate about Y. **1:1** restores the
original size. **Fit to table** makes the longest occupied side 50 cm. **Reset** restores position, rotation
and scale. The wall control adds a depth map with a foreground surface 5 cm in front of the camera on the left
and unknown depth on the right. Zero, negative or nonfinite depth samples leave the model unobstructed.

The viewer starts at half render scale and honours a saved scale. Metal draws directly to a display texture.
The statistics report the backend, raster size and the median and 95th percentile of the last 120 frame times.
Use the launch argument `--cpu` for a reference replay. CPU rendering uses a fixed 144 × 192 base size.
The CPU walk retains each cell crossing and skips redundant tree searches inside known empty octants.
Metal uses the viewport in pixels. Compare timings only when the displayed raster sizes agree.
No replay requests camera access or writes a device result.

From the repository root, the following checks are independent. Run the last command alone on a free GPU.

```sh
swift test --filter 'ReplaySceneTests|OctreeFileTests|OctreeRejectionTests|RayCasterTests|RendererAndCameraTests'
./script/test_stream.sh
SVO_VIEW_METAL=1 swift test --filter ReplayMetalTests
```

The offscreen test casts 4,096 rays per camera across three perspectives for each of the four octrees.
Every hit, miss, leaf index and RGB triplet must match the portable C++ reader. Projected depth must agree
within 0.000001. A symmetric cube must lose exactly half its visible pixels when the synthetic wall is enabled.
Without the environment variable, the GPU test is skipped. Run the Voxel View and Voxel Scan simulator schemes
separately to check app integration.

## The synthetic room (Voxel Scan)

`Tests/ScanFixtures/SyntheticRoom.swift` builds the room in code. `Room.scanrec` is exactly
`SyntheticRoom.build().recording.encoded()`; `ScanCoreTests` fails if the file and the generator disagree. To write the
file again after changing the generator:

```sh
VOXEL_WRITE_FIXTURES=1 swift test --filter ScanCoreTests
```

What it holds:

- **The room:** a box 4 m by 2.5 m by 3 m (X, Y up, Z) with a table 1 m by 1 m and 0.75 m high standing in the middle of
  the floor. Seven flat colours in sRGB: floor (150, 120, 90), ceiling (235, 235, 228), wall X=0 (200, 60, 50), wall X=4
  (60, 160, 80), wall Z=0 (60, 90, 200), wall Z=3 (220, 190, 60), table (110, 70, 45). There is no floor under the table.
- **The mesh:** every surface cut into 25 cm squares of two triangles, 1,984 triangles in all. Four mesh anchors, one for
  each 2 m block of the floor plan, each also holding every triangle within 25 cm of its edge, so neighbouring anchors
  repeat the triangles along their seams. Each anchor has its own transform (a turn about Y and an offset) and stores its
  vertices in its own space. Every vertex is moved by up to 1 cm in a random direction. Each anchor arrives twice, an
  early version and a final one with different noise, as ARKit refines an anchor. Faces carry `ARMeshClassification` raw
  values: wall 1, floor 2, ceiling 3, table 4.
- **The keyframes:** 30, at 96 by 72 colour pixels and 64 by 48 depth pixels, confidence high everywhere. Sixteen look at
  the walls from two places each at two heights, four look down at the floor and four up at the ceiling, four look at the
  table's sides, and two look across the room.
- **How the keyframes are drawn:** each pixel centre is traced from the camera to the first surface it meets, which is
  exact for a room made of rectangles, so no rasterizer edge rules are involved. The colour is the surface's known
  colour and the depth is the distance along the camera axis.
- **Randomness:** a SplitMix64 generator with fixed seeds. The generator uses only additions, multiplications, divisions
  and square roots, so the bytes do not depend on a maths library.

`Room.scanrec` is a `ScanRecording` (`Sources/ScanCore/ScanRecording.swift`): little-endian, the bytes `SCNR`, version 1,
the anchor versions and the keyframes, each with its time. It contains no real camera picture and no real place.

### Recovering a partial room

`RoomReplayTests.aCameraFailureKeepsTheCapturedRoomForReviewAndExport` stops the fixture at eight seconds.
It sends a terminal camera failure followed by a late mesh removal and end event. Review must retain the
same geometry, classes and studio metadata as a normal finish at that point. Export must produce a valid
library entry. A failure before the first usable frames still shows the error without offering recovery.

In a 25 December 2026 Mac host replay, both an active scan and a paused scan retained 2,456 triangles and
15 keyframes. The Mac CLI imported the recovered package and baked a partitioned surface at 2 cm. Six
128 × 128 axis views yielded 37,430 matched hits, no missed triangle hits and 170 extra voxel hits.
This check used synthetic input and host storage. Real camera failures, iPhone file protection and AirDrop
remain [device checks](DEVICE_CHECKS.md).

### Library changes during review

`RoomReplayTests` exports the synthetic room twice, puts the second scan under the first name and attempts
to send and delete the old selection. Both actions must leave the replacement intact. The first transfer,
prepared before that swap, must still pass `VoxelScan.read` after deleting the replacement. Other checks
insert a hidden note and a linked payload, then change a damaged payload a second time without changing its
size. Only the freshly reviewed damage can be removed. Use disposable copies for [device checks](DEVICE_CHECKS.md).

### Checking surface filters in Review

The four final anchors contain 2,456 triangles including the overlapping seams. Turn off Walls, Floor and Ceiling
in that order. The count should fall to 1,176, 732 and then 228. Tables is now the only visible type and its switch
stays on. Export this view, turn Ceiling back on, then turn Tables off. The new view should contain 504 triangles.
The saved table should still open with 228. Restoring all four types should restore the full room.

`RoomReplayTests` also replaces the anchors in memory with one valid triangle and one with a repeated corner.
Hiding the valid surface must keep the previous mesh available and allow a different choice. The recording on disk
is unchanged.
