# Far-field boxes, version 1

Run `svo-bake farfield scene.svo --level 4 --out scene.svofar`. A validated SVOB 1 or 2 snapshot, including a surface, suffices. Level 0 is the root and the finest level equals source depth. Default level is the smaller of 5 and the source depth. Each occupied node at the selected level contributes one aligned box. Optional `--merge` joins only complete neighbouring blocks, in X, Y, Z order. The boxes form an outer proxy, unsuitable for conservative occlusion.

The [common header and box records](OCCLUDERS.md#common-engine-export-header) apply with magic SFAR, version 1, domain 0, stride 24 and a power-of-two factor equal to 2 raised to (source depth minus level). The factor must divide the side. Box endpoints are expressed in source cell units and divisible by the factor. Check the two CRCs, twelve zero bytes and all coordinate bounds. Reject trailing bytes. The report includes source triangle and emitted primitive counts. Depth comparisons use the bands [0,50), [50,200) and [200,∞) metres and impose no accuracy threshold.

## Selecting a level

The Mac sheet reads the box count from the validated level table. For separate boxes the exact file size is 64 + 24 × count bytes. With merging enabled the sheet shows the count before merging. The two-million-box limit applies to the final count.

The writer stops at the selected level and skips finer descendants. It orders nodes by Z, then Y, then X for stable output. Coarse box and occupancy tests compare every level against an independent reduction of the finest cells. The reader also rejects unaligned, empty and out-of-range boxes with otherwise valid checksums.

## Depth study

A generated one-metre cube subdivided into 75 × 75 squares per face has 67,500 triangles. The 2.5 cm surface bake yields 602 level-four boxes, or six after merging. The test compares the nearest proxy entry against all original triangles on 64 seeded oblique rays aimed at the front face in each band. Both proxies produced the same depths.

| Band (m) | Camera Z (m) | Shared hits | Mean absolute error (mm) | Maximum (mm) |
| --- | ---: | ---: | ---: | ---: |
| 0 to 50 | −25 | 64 | 12.528 | 12.580 |
| 50 to 200 | −125 | 64 | 12.501 | 12.503 |
| 200 and beyond | −350 | 64 | 12.500 | 12.500 |

A flat wall at this grid alignment is particularly easy to merge. These measurements do not bound silhouette errors or thin and oblique surfaces in other scenes.
