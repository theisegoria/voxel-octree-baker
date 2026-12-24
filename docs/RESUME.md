# Voxel project status · 25 December 2026

## glTF import

The [mirrored-instance corrections](receipts/2026-12-final.md#mirrored-gltf-on-25-december) in `650065c` and
`46a6a74` passed focused host checks for both CPU bakers. The [embedded glTF timing](Benchmarks.md#embedded-gltf-import) covers
decoding and instantiation only. The [native Xcode rerun](receipts/2026-12-final.md#native-release-after-the-gltf-changes)
passed all 240 tests, app resource and signature checks and command parity on `1090df4`. The full SwiftPM rerun remains open.

## Partitioned Metal and Voxel Scan

The Metal optimisation is `1bd0c77` on `main`, based on `4b8a0e0`. The [native Release check](receipts/2026-12-final.md#native-release-and-scan-review-on-25-december)
ran on clean `cf560c6` before the follow-up iPhone changes.

- The 14 focused tests and all 307 extended Release package tests passed. The Mac launch check verified CLI parity, mesh rendering, 16,628 changed ray pixels after orbit and a clean exit.
- All 16 [large bakes](Benchmarks.md#large-partitioned-metal-bakes) matched. Metal went from 6.120 to 2.895 seconds by median. Updated CPU took 4.425 seconds. The local logs are in `build/validation/metal.PUQqSOmS/` and `build/validation/partitioned.H6jcIsxw/`. The large octrees were removed. The timing table, reference digest, inputs and cleanup records remain.
- All 237 native Xcode tests passed. The app resources, local signature, standalone and embedded commands, 80 public staging inputs and 26 shared checksums passed.
- Voxel Scan `601df1e` keeps the previous mesh when a filter would hide the last usable surface and stops the frame source on failure or dismissal. Host probes and iOS SDK type-checks passed. Both companion Simulator runs and the [device checks](../iOS/docs/DEVICE_CHECKS.md) remain open on this revision.
- Repeat the portable and cross-tool checks, large geometry, edit and startup measurements and benchmark comparison on the new Metal path. Use the [verification record](receipts/2026-12-final.md) for coverage and commands. Check disk, memory and the shared queue first and keep jobs serial.

## Earlier checks before the Metal optimisation

The baker now validates chunk ownership, shares validated octrees across the viewer and exporter, and preserves imported stream bytes during snapshot saves. A window can cancel, resume or retry a preview. The app waits for the latest recipe before enabling measurements and exports. The [benchmarks](Benchmarks.md#opening-saved-octrees-on-24-december-2026) cover both supported versions and the cost of saving an existing ray preview.

The [verification record](receipts/2026-12-final.md) covers 306 SwiftPM tests, 236 overlapping native Xcode tests and the Mac sample launch. Both previously interrupted or deferred Mac checks passed. The extended edit, geometry, stream, terrain, solid, history, Studio Link and cross-tool checks passed. CPU and Metal produced the same 96,132,060-cell file. Keep large runs serial, check the validation budget and use the shared machine queue. The December disk exception has expired.

All 19 iOS Simulator tests passed using the updated shared code and the companion sources from `67c8c3e`. The separate iPhone feature work is outside this result. The English export sheet was reviewed offscreen in both appearances. Interactive polish and Japanese copy remain open. No physical capture or distribution checks are included here.

## Historical notes from 15 December 2026

## What landed on main on 14 December

| Commit | What |
|---|---|
| `bc02593` | Direct reading of Terrain distance bricks (`--sdf`) and SDF brick brushes (SVOE version 2 logs) |
| `7a9460a` | Partitioned solid fill, edit logs, terrain columns and distance bricks, byte-identical to the single pass; the inspector allows partitioned solids |
| `38b1947` | Runtime `svo::paged_tree` multi-subtree cache, direct version 2 reads, empty-space lookup skipping |
| `d5b4a67` | iPhone companions: `iOS/` project with Voxel Scan and Voxel View, `SVOReader`, `CompanionFormat`, `ScanCore` |

Gates at those commits: Kit tests including Metal, `script/test.sh` with the app launch, the stream, solid, terrain,
history, link and release-input scripts, and the three companion suites on macOS. The iPhone simulator tests (17) were
run by the agent that wrote them, not re-run by the main session.

## Partitioned baking and runtime follow-up

The three drafts from `83a7b24` have been integrated and tested on main. The [engine guide](Engine.md) covers
multi-view comparisons, mapped bakes, partitioned refinement and the CPU/Metal comparison on 96,132,060 cells.
The [runtime experiments](Benchmarks.md#leaf-attributes-and-checksums) preserve both file formats.

The extended Release run passed all 114 Kit tests and 56 companion tests on macOS. Native Release ran 112 Kit tests and
skipped the two opt-in refinement cases covered by the extended run. The portable stream, solid, terrain, history,
offline link and release-input scripts passed. No iPhone or controller hardware was exercised.

## Mac capture import

Voxel Scan P0-4 is available through [File → Import Capture… and the CLI](Engine.md#import-a-voxel-scan). Xcode
builds the same companion sources as SwiftPM with a workspace-specific module name. The Mac exports the
`.svo` identifier used by Voxel View. The copy of `CaptureBundle.swift` shared with Terrain Studio is pinned in
`script/capture-bundle-1.0.sha256`. The synthetic room passed. Physical capture, screen review and notarization remain open.

The inspector can [compare six axes and the current camera](Engine.md#other-views), save a JSON report and export a
portable mesh recipe. File → Import Portable Recipe opens a new editable project with a verified source. Partitioned
recipes preserve their bake path across import, export and relinking.

## Voxel View replay · 15 December

The Mac and iOS consumers share the validated `SVOReader` decoder. Baking, stream publication and editing remain in
StudioKit. The viewer uploads canonical v1 bytes once per file and uses the portable Metal caster. The
[replay checks](../iOS/docs/FIXTURES.md#software-placement-and-depth) cover placement, scale, rotation and metric depth.
The CPU fallback uses uniform traversal. A simulated foreground wall can exercise the compositor without a camera.

The CPU reader, geometry, stream tests and portable stream script passed. The simulator shader compiled and the
iOS app and test sources type-checked. The offscreen GPU test initially reported 174 wrong cell IDs on CubeShell.
The shader now returns the first occupied cell directly from the traversal, preserving the original colour/depth
entry point. Reconstructing the cell from the rounded entry distance was unreliable on a thin shell.
All 49,152 rays across four fixtures and three cameras then matched CPU hit, cell and colour. Maximum absolute
projected depth error was 1.20e-7 or less, and the synthetic wall hid exactly half the cube. Both portable Mac
shader checks passed. Runtime timings, a fresh app link and simulator UI checks remain open.
No device checks were performed.

## Priorities recorded on 15 December

1. Run the offscreen GPU parity test and the Voxel View and Voxel Scan simulator schemes.
2. Record matched replay timings and inspect the aqueduct and both cube generations at the same render size.
3. Keep live tracking, real camera imagery and measured depth separate from the simulated placement results.
4. Investigate two light specks in the aqueduct render (ray slipping between cells in the skipping traversal, or light
   cells in the model).
5. App polish checked on screen: the distance-brick import alert, volume controls, Load Brick…, partitioned solid
   controls. Japanese strings added since 13 December are marked `needs_review`.
6. Integrate the pinned `CompanionLink` copy from Face Animation Studio for View P1-5 and Scan P1-3.

Briefs: `voxel-ar-viewer.md` and `voxel-scan.md` (owner's, not in this repository) and the shared companion spec.
Device checks: `iOS/docs/DEVICE_CHECKS.md`, all Unverified.

## Session rules that applied

Work on `main`; agents inherit the session's model and effort; Serena with codebase-memory for code; no GPU work in
agents, one GPU job at a time in the main session; commit with explicit paths and scan before every push.

### Aqueduct replay comparison

With exclusive GPU access, set `SVO_VIEW_METAL=1` and `SVO_REPLAY_IMAGES` to a new empty directory and run
`swift test -c release --filter offscreenViewerMatchesThePortableReader`. The 15 December check uses three 64 × 64
cameras. It now saves paired PPM images, suppressing the procedural room on both sides. The separate per-pixel
checks retain the hit mask, leaf number, colour and projected depth. Inspect the surrounding cells before
attributing a bright pixel to a material. The shared GPU lock prevented a new comparison at the baseline.

The later run at e06af99 used the original shaders and reader from a231e20. All three CPU and Metal PPM pairs matched byte for byte with 753, 627 and 778 hits respectively. Hit, leaf and colour mismatches were zero over 12,288 aqueduct rays. Maximum projected depth error was 1.193e-7 or less. No Metal-only speck reproduced on those views. The original two pixel coordinates were not recorded, so this does not identify their historical cause. See build/aqueduct-gate1 and build/replay-gate1.log locally. The full four-fixture replay passed 49,152 rays.
