# December baseline

## Follow-up on the starting source

The later reconstruction compared all 328 files with a231e20. The Release CLI built from that source and the seven portable checks for world queries, streams, terrain, history, Studio Link, solids and edit timings all exited successfully. The last two used temporary copies of the scripts with the free-space threshold approved for that earlier run. The tracked scripts still require 40 GiB. Local records are in `build/finish/reconstruct.log`, `build/finish/original.tsv` and `build/finish/original-cleanup.log`. The full native Mac checks on the starting source remain incomplete. See the [December verification](2026-12-final.md) for later revisions.

## Original preflight and filtered checks

Source a231e206cb519f1e7a25ef0a6b5b03fe7da5bb80 on main. Mac17,2, Apple M5, 24 GiB, macOS 27.3 (26C62). The working tree was clean with one worktree, no stash, all seven expected commits after 0b4dc1b, no other baker build or test and no local AGENTS.md. All named products, files, scripts, commands and schemes were found. The companion schemes are VoxelScan and VoxelView. The three Mac schemes match the brief. All four shared manifests verified.

Free space was 20,040,000 KiB at preflight, below the 41,943,040 KiB floor for large jobs. Existing validation evidence used 207,264 KiB. The solids and timing scripts each reserve up to 512 MiB and enforce that floor. The shared GPU directory lock was occupied. There was a graphical login. No other process or previous evidence was removed. No full build was started. These are small checks using the existing Release binaries, whose exact build revisions are unverified. Script counts refer to exit status, one check each. The times below are elapsed seconds. Blank counts indicate no run.

| Command at a231e20 | Pass | Fail | Skip | Time | Scope |
| --- | ---: | ---: | ---: | ---: | --- |
| swift test | | | | | Full run deferred, space and GPU |
| swift test -c release --disable-automatic-resolution --skip-build --no-parallel --filter 'StreamTests\|SolidTests\|EditLogTests\|CompanionFormatTests\|ScanCoreTests\|SVOReaderTests' --skip 'Metal\|GPU\|metal\|gpu' | 89 | 0 | 0 | 11.481 | Kit 24, Reader 28, CompanionFormat 22, ScanCore 15. Filtered cases are outside these totals |
| ./script/verify_xcode.sh | | | | | Space and GPU |
| ./script/test.sh | | | | | Space and GPU |
| ./script/test_stream.sh .build/release/svo-bake | 1 | 0 | 0 | 23.582 | Includes portable CRC, leaves and paged readers |
| ./script/test_solids.sh | | | | | Space |
| ./script/test_terrain.sh .build/release/svo-bake | 1 | 0 | 0 | 6.190 | Crater and Hollow |
| ./script/test_history.sh .build/release/svo-bake | 1 | 0 | 0 | 0.659 | Offline |
| ./script/check_link.sh .build/release/svo-bake | 1 | 0 | 0 | 0.795 | Offline C99 inspection |
| python3 script/measure_edits.py | | | | | Space |
| ./Tests/Runtime/check_world.sh .build/release/svo-bake | 1 | 0 | 0 | 6.512 | CPU |
| xcodebuild -project iOS/VoxelCompanion.xcodeproj -scheme VoxelScan -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO test | | | | | Space, destination unverified |
| Same with -scheme VoxelView | | | | | Space and GPU |

Local logs are in build/baseline-a231e20. SwiftPM initially lacked access to its module cache. The filtered command succeeded with cache access. No test failure was observed. Full acceptance remains open.
