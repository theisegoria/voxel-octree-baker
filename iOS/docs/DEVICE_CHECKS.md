# Voxel Scan and Voxel View device checks

Everything these apps do with real sensors is untested until someone runs it on a phone. The simulator has no camera
tracking and no LiDAR, so the automated tests cover only the replayed fixtures (see `FIXTURES.md`). This list is what has
to be checked by hand.

Result is one of **Pass**, **Fail** or **Unverified**. Every row starts as Unverified. Change a row only after doing the
check on a device, and record the details below the table.

For each session, record: the phone model, the iOS build, the date and time, and the battery level at the start and the
end.

## Install and first run (both apps)

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 1 | Build and install both apps on an iPhone with your own signing team set in Xcode (the project ships with none) | Both install and launch | Unverified |
| 2 | Voxel Scan first-run note | Says a room scan is personal data, that scans stay on the iPhone until shared, and that no pictures or location are in a scan | Unverified |
| 3 | Voxel View first-run note | Says files stay on the iPhone and that this version does not use the camera | Unverified |

## Voxel Scan: room capture (LiDAR iPhone)

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 4 | Open Room for the first time | iOS asks for the camera with the app's reason text; refusing leaves a clear message, not a blank screen | Unverified |
| 5 | Mode screen on a LiDAR iPhone | Room describes walking the space; it starts the camera, not the sample replay | Unverified |
| 6 | Mode screen on an iPhone without LiDAR | Room says the phone needs a LiDAR scanner and plays the sample room | Unverified |
| 7 | Scan screen while walking | The camera shows with ARKit's mesh drawn over it; triangles and keyframes count up; the coverage map fills in and shows the path walked | Unverified |
| 8 | Move the phone fast, or point it at a blank wall | A tracking note appears in words, and clears when tracking recovers | Unverified |
| 9 | Pause, wait ten seconds, Resume | Counting stops and starts again; the mesh from before the pause is kept | Unverified |
| 10 | Scan one room, then Finish | Review shows the room in its colours on the turntable. Record: phone model, iOS build, scan time, triangle count, palette size, colour error (mean and 95%), battery used, any thermal warning | Unverified |
| 11 | Colour on real surfaces | Walls, floor and furniture have their own colours; no large grey patches (grey means no keyframe saw the triangle) | Unverified |
| 12 | Class filter | Turning Ceiling off removes the ceiling from the turntable and lowers the triangle count | Unverified |
| 13 | Scan until the phone is warm | A heat warning appears; at the critical level the scan pauses itself | Unverified |
| 14 | Scan a large space past 1,000,000 triangles | The screen says the scan will be thinned; Review shows "Before thinning"; the export has at most 1,000,000 triangles | Unverified |
| 15 | Time from Finish to Review on a real room | Record the time. It runs on the CPU and has not been measured on a phone | Unverified |
| 16 | Memory during a three-minute scan | The app is not ended by iOS. Up to 240 keyframes are held in memory | Unverified |

## Voxel Scan: export and hand-off

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 17 | Export | "Saved as Room date time"; the scan appears in Library with its triangle count | Unverified |
| 18 | Send by AirDrop to the Mac | A `.voxelscan` folder arrives whole: `manifest.json`, `scene.gltf`, `classes.u8`, `preview.heic` | Unverified |
| 19 | `preview.heic` on a phone | The bundle has a preview picture (the simulator may have no HEIC encoder, and the bundle is valid without one) | Unverified |
| 20 | Open `scene.gltf` from the bundle in the Mac app | The baker reads it and bakes the room at the suggested cell size | Unverified |
| 21 | Lock the phone, then read the app's Documents over USB | The scan files cannot be read while the phone is locked (complete file protection) | Unverified |
| 22 | Files app | Scans show under On My iPhone, Voxel Scan, as `.voxelscan` packages | Unverified |
| 23 | Delete a scan in Library | It asks first, then the bundle is gone from Files as well | Unverified |

## Voxel View

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 24 | Open the Aqueduct demo on a phone | The aqueduct turns over the tiled floor; the stats strip shows 1,799 cells. Record the frame time: drawing is on the CPU in this version | Unverified |
| 25 | Open CubeLive.gen2 | Generation 2 and 8,532 cells; the cube has a box cut from one corner | Unverified |
| 26 | AirDrop an `.svo` baked on the Mac to the phone, or use Add | It opens in Voxel View and appears under On this iPhone | Unverified |
| 27 | Add a file that is not an octree renamed to `.svo` | A message says why it was not added; nothing is added | Unverified |
| 28 | Render scale menu | The picture gets sharper or coarser and the Size figure changes | Unverified |

## Not built yet

These need the phone too, and have no rows because the code does not exist yet: AR placement and compositing over the
camera, the Metal ray caster, real-world and people occlusion, live generations over the link, object and area capture,
and the Mac's Import Capture command.

## Session records

None yet.
