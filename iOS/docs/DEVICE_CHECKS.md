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
| 23a | A terminal camera error ends a room scan with triangles and keyframes | **Review partial scan** opens the captured surfaces. Export before leaving, transfer the package to the Mac and import it at the suggested cell size. A temporary tracking interruption alone does not end the scan. | Unverified |
| 23b | While Review is open, replace the saved folder with another valid scan of the same name in Files | Send reports a change and keeps the replacement. Reopen Library and check the new entry before sending it | Unverified |
| 23c | Add a private file to a scan in Files while a delete confirmation is open | Confirmation keeps the whole folder and reports the change. Refreshing Library flags the folder and disables Send and Delete until the extra file is moved out | Unverified |
| 23d | Send from Library, change the source while the share sheet is open, then transfer to the Mac. Repeat and cancel | The Mac gets the reviewed copy with its original manifest and payloads. The private staging folder goes away after completion or cancellation | Unverified |

## Voxel View

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 24 | Open the Aqueduct demo on a phone | The aqueduct turns over the tiled floor; the stats strip shows 1,799 cells. Record the backend, render size and frame times | Unverified |
| 25 | Open CubeLive.gen2 | Generation 2 and 8,532 cells; the cube has a box cut from one corner | Unverified |
| 26 | AirDrop an `.svo` baked on the Mac to the phone, or use Add | It opens in Voxel View and appears under On this iPhone | Unverified |
| 27 | Add a file that is not an octree renamed to `.svo` | A message says why it was not added; nothing is added | Unverified |
| 27a | Replace a selected octree in Files before confirming deletion. Repeat with a folder of the same name. | The replacement and all files in the folder survive. Review the updated list before deleting. | Unverified |
| 27b | Open a large octree from a Files provider and edit the original after opening. | The Add screen stays responsive. The open view continues using the checked revision. A second import keeps both copies. | Unverified |
| 27c | Pause the CPU replay, wait, toggle Wall and change scale, then resume. | Idle frame count stays fixed. Each edit updates the held pose. The walk resumes from the next pose. | Unverified |
| 28 | Play the Aqueduct in Metal for 10 seconds at each render scale, then pause and change scale | The image stays sharp at the chosen resolution. Size remains 3∶4 and stable over time. Changing from 50% to 100% doubles both pixel dimensions, allowing for rounding. | Unverified |

## Voxel Scan photo reconstruction and on-device baking

| # | Check | Expected | Result |
| --- | --- | --- | --- |
| 29 | Open Object from photos on an unsupported phone | The app explains the limitation and points to the sample room | Unverified |
| 30 | Select one photo, then 20–60 overlapping HEIC or JPEG views of a textured object from two heights | A single view leaves Build disabled. A supported iPhone can reconstruct the set and review the coloured mesh | Unverified |
| 31 | Enter a measured longest side of 30 cm and compare the review dimensions and colours with the object | The longest extent is 0.30 m. Check the diffuse texture on top and bottom, its alignment and the colour of each face | Unverified |
| 32 | Cancel during photo import and during reconstruction. Retry with a different object | No old model appears. Check the app container for leftover temporary photos and USDZ files after the job stops | Unverified |
| 33 | Export a photo object, then inspect the saved scan | Library shows an Object bundle with a palette glTF. No source images or photo metadata are included | Unverified |
| 34 | On a LiDAR phone, scan a room and choose Voxelise on iPhone. Switch between Inside and Outside, then try omitting the ceiling in Review | Only filtering changes cell counts. Record bake time, peak memory and thermal state | Unverified |
| 35 | Voxelise a photo object at 10 mm then 5 mm. Change size rapidly and leave mid-bake | The latest selection wins. Going back stops work. Oversized bakes offer a coarser size | Unverified |
| 36 | Save to Files, cancel once, then save and share an octree from each source | Both .svo files open in Voxel View with matching cell counts, scale and colours. Check the Mac reader too | Unverified |
| 37 | Repeat with local originals in Airplane Mode | Photo reconstruction, LiDAR review, voxelisation and local save work without a Mac or network | Unverified |

## Not built yet

Live AR placement, camera compositing, real-world and people occlusion, live generations over the link and area
capture remain open. Synthetic placement and occlusion do not establish any of these results.

## Session records

None yet.


## Original triangle colours

On a LiDAR iPhone, capture a room with more than 256 sampled colours. Check a surface with several strong colour boundaries. Compare Review, the saved thumbnail and a phone bake before and after class filtering. Reopen Library, send the capture to a Mac and compare a baked sample at the same cell size. Check the portable glTF in a separate editor. Repeat with an older palette-only scan. Record iPhone model, OS build and any differences. These camera and physical-device checks remain unverified.
