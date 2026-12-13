# Solid authoring format

The first solid authoring preview keeps [SVOB version 1](Engine.md) as a read-only occupancy snapshot. A solid contributes ordinary occupied leaves. Readers cannot infer whether they came from a filled mesh or from a surface. The binary has no new flags or offsets. Import the original OBJ, embedded glTF or saved source project for editing.

An editable `.svoproject` stores an optional Boolean `solid` and up to 128 ordered `edits`. Each edit stores `operation`, `center` (three numbers in scaled world metres) and `radius` in metres (half-extent for boxes). A capsule uses `center` and `end` for the centres of its two caps. For additions and colour paint, an optional `material` selects amber, slate or chalk. Absent material keeps the original amber default. Leaving `solid` and `edits` out reproduces the original project bytes. Disabled solid mode retains edits but does not apply them. Keep the source project for later edits. Older tools ignore these optional fields and would re-export a shell.

Optional [SVOE v1 logs](#binary-edit-logs) carry ordered operations separately from the recipe. SVOB v2 flags, interior tables and copy-on-write chunk versions remain future work. The editor can reuse the current ray preview for appended attribute strokes. Export rebuilds the full tree from the source and ordered operations before writing the completed snapshot atomically.

## Reproduce a bake

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 2 \
  --edit cut,0.5,0.5,0.5,0.2 --out cavity.svoproject
"$cli" compare cavity.svoproject --width 128 --json
"$cli" bake cavity.svoproject --out cavity.svo
"$cli" inspect cavity.svo --json
```

The `recipe` command saves a normal source project with embedded mesh bytes. Append more edits by passing the saved project as input and a new project as output. The same `--solid` and repeatable `--edit` options work with `bake`, `demo` and `compare`. An edit enables solid mode. Each argument has the form `operation,x,y,z,radius`. For additions or colour painting you can append `,amber`, `,slate` or `,chalk`. Comparison uses the original triangles as its depth reference. A deliberate opening can produce missed triangle hits. The report separates surface cells, cells filled before edits, counts removed, added and painted across operations, and final occupancy.

## Capsule and attribute brushes

Choose **Solid interiors** in the inspector and select a brush. Coordinates use the scaled world space of the baked scene, in metres. For a capsule supply both endpoints and the radius. Identical endpoints give a sphere. Use the **Roughness** ray display to inspect the byte channel directly. Dark means smooth and light means rough. Switch back to **Shaded** for colours. Roughness is a diagnostic channel here. The preview does not simulate a physical surface finish.

| Action | Sphere | Cube | Capsule | Last argument |
|---|---|---|---|---|
| Remove occupancy | `cut` | `cut-box` | `cut-capsule` | None |
| Add occupancy | `add` | `add-box` | `add-capsule` | Optional material |
| Change RGB | `paint` | `paint-box` | `paint-capsule` | Optional material |
| Change roughness | `roughness` | `roughness-box` | `roughness-capsule` | Required byte from 0 to 255 |

```sh
cli=.build/release/svo-bake
mkdir -p build
work=$(mktemp -d "$PWD/build/stroke.XXXXXXXX")
"$cli" recipe Examples/Cube.obj --solid --cell-cm 1.5 \
    --edit cut-capsule,0.42,0.44,0.5,0.58,0.56,0.5,0.2 --out "$work/Base.svoproject"
"$cli" repaint "$work/Base.svoproject" \
    --edit paint-capsule,0.2,0.5,0.02,0.8,0.5,0.02,0.04,chalk \
    --edit roughness-capsule,0.2,0.5,0.02,0.8,0.5,0.02,0.04,32 \
    --json --out "$work/Painted.svo"
```

Use `recipe` with the same edits and a fresh `.svoproject` path to keep editing. `repaint` accepts only colour and roughness edits on a solid `.svoproject` or `.svobake`. It refuses baked input and existing destinations. The CLI first builds the source once. The local phase tests only the brush bounds, resolves occupied Morton keys through the existing nodes and writes only the requested attribute bytes in a detached copy of the contiguous snapshot. An empty brush has no effect. Nodes, occupancy, unrelated attributes and the chunk directory remain byte-identical. The previous snapshot stays valid.

The app uses this path when edits extend the same ray-view recipe with paint alone. Undo, a changed mesh, modified grid controls, cuts and additions still rebuild from the source. The mesh preview uses a coarser grid. For both paths the capsule test minimises segment-to-cell-box squared distance on the intervals between the six box planes. This covers oblique crossings and tangencies. Exposed cut faces point toward the nearest point on the segment.

`written_chunks` counts distinct leaf chunks receiving changes. `leaf_writes` counts changed leaves per stroke, so two channels on the same leaf may count twice. The directory has one root chunk for trees up to depth six. Deeper trees group leaves under depth-five prefixes. The patch path still copies the whole byte buffer and the viewer uploads a whole buffer. It provides no mutable file or versioned streaming protocol.

## Portable scene recipes

A `.svobake` is a small, external-scene recipe for the CLI. Keep it alongside its OBJ or embedded glTF 2.0 scene, or put the scene in a subfolder and move the full tree together. The [sample recipe](../Examples/Cube.svobake) uses [Cube.obj](../Examples/Cube.obj) at 5 cm, cuts a sphere, adds a slate box and paints a chalk inset. It produces 8,475 occupied cells.

Use `resolve` to make a self-contained `.svoproject` for the native editor. The recipe keeps a stable UUID and the SHA-256 of exactly one scene. Its own format version is independent of SVOB and SVOE. The recipe has no undo journal. Resolution creates a new editor document, without the recipe envelope. Existing `.svoproject` files can still be baked directly.

### Reproduce the sample

Run these commands from the checkout root.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
work="$(mktemp -d "$PWD/build/portable.XXXXXXXX")"
cp Examples/Cube.obj Examples/Cube.svobake "$work/"
"$cli" inspect "$work/Cube.svobake" --json
"$cli" bake "$work/Cube.svobake" --out "$work/Recipe.svo"
"$cli" resolve "$work/Cube.svobake" --out "$work/Edited.svoproject"
"$cli" bake "$work/Edited.svoproject" --out "$work/Embedded.svo"
"$cli" bake "$work/Cube.obj" --cell-cm 5 --solid \
  --edit cut,0.5,0.5,0.95,0.33 --edit add-box,0.5,0.5,0.745,0.14,slate \
  --edit paint,0.5,0.5,0.89,0.07,chalk --out "$work/Direct.svo"
cmp "$work/Recipe.svo" "$work/Embedded.svo"
cmp "$work/Recipe.svo" "$work/Direct.svo"
```

Both comparisons should be silent. The three outputs have SHA-256 `f2a350a51c28697123d260f9a0b979cae20def11067109967e852499f50fc05a` on the supplied CPU fixture.

### Pack, inspect and relink

Use the same working folder to make a clean solid recipe, apply the example's ordered operations through SVOE, then convert the self-contained editor document back to an external recipe.

```sh
"$cli" pack "$work/Cube.obj" --cell-cm 5 --scale 1 --solid --out "$work/Base.svobake"
"$cli" edit-log "$work/Cube.svobake" --out "$work/Changes.svoedits"
"$cli" replay "$work/Base.svobake" "$work/Changes.svoedits" --expect-count 3 --out "$work/Replay.svo"
cmp "$work/Direct.svo" "$work/Replay.svo"
"$cli" pack "$work/Edited.svoproject" --scene "$work/Cube.obj" --out "$work/Converted.svobake"
cp "$work/Cube.obj" "$work/Replacement.obj"
"$cli" relink "$work/Converted.svobake" --scene "$work/Replacement.obj" --out "$work/Relinked.svobake"
"$cli" inspect "$work/Relinked.svobake" --json
```

`pack` creates a new identity. For an existing editor project the named source must match its embedded mesh byte for byte. Packing an OBJ or glTF directly also accepts `--fit`, `--cpu` or `--gpu`, and repeated `--edit` arguments. The `recipe` command also selects this format when its output ends in `.svobake`. A recipe can be used as input to `compare`, `edit-log`, `append` and `replay`.

`inspect` reports `current`, `changed`, `missing` or `unsafe`. Even a comment changes the source hash. A stale, missing or unsafe scene blocks resolution and baking. After reviewing a new scene, run `relink` with the file to accept, even if its name stayed the same. Relinking validates the replacement using the saved options, preserves the UUID, requires the same scene kind and writes a new recipe. Keep the previous recipe until its replacement is checked. Portable outputs require fresh paths.

### JSON layout and limits

| Field | Meaning |
| --- | --- |
| `format`, `version` | `io.github.theisegoria.voxeloctreebaker.recipe`, integer 1 |
| `suite` | `studio.project` schema 1, UUID `projectId`, tool `svo-bake`, `toolFormatVersion` 1, `createdWith` version and one reference |
| `suite.references[0]` | Role `scene`, kind `obj` or `gltf`, relative path and lowercase SHA-256 of the source bytes |
| `options` | `cellCM` in 0.5–100, `sourceScale` in 0.001–4, Boolean `fit` and `solid`, `surface` set to `cpu` or `metal` and up to 128 ordered `edits` with the editor's operation and material semantics |

Recipes are limited to 512 KiB and scenes to 256 MiB. Use local regular files. Absolute stored paths, parent traversal, links, hidden files and credential paths are rejected. Only the selected mesh is referenced. Embedded glTF buffers are required. OBJ sidecars, terrain folders, procedural demos and baked SVOB files cannot act as portable scene sources. Viewer settings are omitted. Choosing a Metal surface still leaves solid filling and edits on the CPU.

## Binary edit logs

**Inspector → Solid interiors → Save Log** writes the current edits to a new `.svoedits` file. Keep the original solid `.svoproject`. **Replay Log** validates the source and the resulting occupancy before changing the document. Undo restores the previous list. Replay accepts a clean source or a source whose existing edits are a matching prefix. It replaces that prefix with the full list exactly once. Conflicting edits are rejected.

The CLI also supports appending to an existing log. Try this in a new folder under the checkout.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/svo-bake"
mkdir -p build
work="$(mktemp -d "$PWD/build/svoe.XXXXXXXX")"
base="$work/base.svoproject"
log="$work/changes.svoedits"
"$cli" recipe Examples/Cube.obj --solid --cell-cm 10 --out "$base"
"$cli" edit-log "$base" --edit cut,0.5,0.5,0.5,0.16 --out "$log"
"$cli" append "$base" "$log" --expect-count 1 \
  --edit add-box,0.5,0.5,0.5,0.05,slate --edit paint,0.5,0.5,0.5,0.04,chalk
"$cli" inspect "$log" --json
"$cli" replay "$base" "$log" --expect-count 3 --out "$work/replayed.svo"
"$cli" replay "$base" "$log" --expect-count 3 --out "$work/edited.svoproject"
"$cli" bake "$base" --edit cut,0.5,0.5,0.5,0.16 \
  --edit add-box,0.5,0.5,0.5,0.05,slate --edit paint,0.5,0.5,0.5,0.04,chalk \
  --out "$work/direct.svo"
cmp "$work/direct.svo" "$work/replayed.svo"
```

`edit-log` includes the source project's edits before any additional `--edit` options. At least one operation is required. The three-operation example produces a 192-byte log. A receiver needs the source mesh and bake settings to reconstruct a new snapshot. The original baked file stays immutable. Opening a v1 `.svo` directly, choosing a surface recipe or selecting a terrain bundle cannot start a solid replay.

`append` locks the file, validates all previous records, verifies the unedited base and checks the proposed final occupancy before appending and syncing the new records. It rejects symbolic links and multiple hard links. The optional `--expect-count` compares the count before append or replay. Use it whenever the caller knows which revision to expect. An incomplete last record fails validation. A log cut at a complete record boundary is itself a valid earlier revision, so only an external expected count can detect that loss. Recheck the count after a storage error. A batch can end on a complete prefix. Creating a log and replaying to disk both publish to a new destination without replacing existing files.

### SVOE v1 wire format

Integers are unsigned little-endian. All CRCs use CRC-32/ISO-HDLC as in zlib. The target is the **entire canonical unedited solid SVOB file**, including header, cells and directory. Every record uses the same immutable target. The 24-byte header has no mutable count.

| Header offset | Contents |
| ---: | --- |
| 0 | Four ASCII bytes SVOE |
| 4 | UInt32 version 1 |
| 8 | UInt32 target CRC |
| 12 | UInt64 target byte count |
| 20 | UInt32 CRC of header bytes 0 through 19 |

The header is followed by up to 128 logical edits. Each occupies one 56-byte record, or two for a capsule. The largest extended file is 14,360 bytes. Existing single-record operations retain their original encoding. Older readers must reject unknown operation codes.

| Record offset | Contents |
| ---: | --- |
| 0 | UInt64 sequence, starting at 1 and increasing by exactly 1 |
| 8 | UInt16 operation, 1 cut, 2 add, 3 paint, 4 cut-box, 5 add-box, 6 paint-box, 7 cut-capsule, 8 add-capsule, 9 paint-capsule, 10 roughness, 11 roughness-box, 12 roughness-capsule, 13 endpoint |
| 10 | UInt16 payload, 0 for cuts and endpoint records, 1 amber, 2 slate or 3 chalk for additions and colour, 0…255 for roughness |
| 12 | UInt32 target CRC matching the header |
| 16, 24, 32 | Three little-endian IEEE 754 Float64 centre coordinates in scaled world metres |
| 40 | Float64 radius or cube half-extent in metres |
| 48 | UInt32 previous record CRC, or the header CRC for the first record |
| 52 | UInt32 CRC of this record's bytes 0 through 51 |

A capsule record stores its first endpoint in the centre fields and requires a following type 13 record containing the second endpoint at offsets 16, 24 and 32. It repeats the radius bit for bit. The two records have consecutive physical sequence numbers and independent chained checksums. An isolated endpoint or an incomplete capsule is invalid. The CLI reports logical edit counts, including for `--expect-count`. Appending a capsule never rewrites the existing prefix.

The editable JSON adds optional `end` (three world coordinates) only for capsule operations and `roughness` (integer 0…255) only for roughness operations. A roughness edit replaces byte 3 of existing leaf attributes. Colour paint replaces bytes 0…2. Neither alters the other channels or occupancy. SVOB snapshot layout and read-only semantics are unchanged.

Centres are finite and limited to ±4 × 10¹² metres per axis. Size must be positive, finite and at most 4 × 10¹² metres. Palette RGB values before quantisation are amber (0.88, 0.43, 0.17), slate (0.27, 0.42, 0.52) and chalk (0.85, 0.82, 0.74).

`Engine.validateEditLog(_:)` checks the structure and returns the logical edit count. A Swift host with the original SVOB can use `Engine.validateEditLog(_:against:expectedCount:)` to verify the target and count before accepting a transfer. CRCs detect accidental damage and mismatches. They provide no authentication. `Engine.replayEditLog(_:onto:expected:)` builds a checked project from the source and ordered edits. [Regression tests](../Tests/KitTests/EditLogTests.swift) cover byte-identical replay, unsupported fields with recomputed checksums, missing records, conflicting recipes, concurrent writers and unchanged files on validation failure.

## Rules and limits

- Use a triangulated, watertight mesh with exactly two incident triangles per undirected edge. Vertex positions are welded by exact coordinate equality after import. Open, non-manifold and degenerate inputs fail explicit solid requests. Disable **Solid interiors** to bake a surface. Edge pairing alone cannot detect every self-intersection or a non-manifold vertex.
- A positive-Z scan through XY cell centres pairs crossings within each edge-connected shell. Half-open projected triangle edges assign a shared diagonal to one face. Independent shells combine by union. A separate nested shell will not create a cavity. Original surface attributes win. Interiors take 62% of the entry face’s base colour and a placeholder negative-Z normal. Cut faces use the shape’s inward normal.
- Sphere, capsule and axis-aligned cube operations touch cells whose boxes overlap the primitive, including tangencies. Cuts only remove occupied cells, additions populate empty cells with the selected material, and painting affects only existing cells. Operations outside the power-of-two root have no effect. The preview uses its own coarser grid, so inspect the full ray view before export. An entirely empty result is rejected.
- The baker limits total occupancy to two million leaves, projected crossings to four million per component and combined fill spans and edit candidates to 75 million. It still applies the original triangle test budget. Raise cell size or split large scenes. GPU fill, signed distance brick edits, custom material definitions, dynamic host updates and incremental topology rebuilds remain open.

## Reference checks

`script/test_solids.sh` compares a saved project replay against direct export, then tests the portable C++ reader on the one-metre cube with 2 cm cells. The 20 cm cavity removed 5,233 of 132,651 cells. All 100,000 directions from its centre reached solid material. The maximum absolute hit error was 3.1941 cm, below the 3.4641 cm voxel diagonal. These results cover this particular cavity.

The same test casts 100,000 directions from the middle of a tilted capsule with a 20 cm radius and a 20 cm segment. The analytic reference independently intersects the cylindrical side or the forward hemisphere. No ray escaped. Mean absolute radial error was 16.032 mm and maximum was 34.723 mm. One oblique ray exceeded the 34.641 mm diagonal by 0.082 mm. All rays met the geometric bound for a conservative cut, between the original shape and that shape expanded by one diagonal. Expansion is measured normal to the surface and can give a longer distance along an oblique ray.

A separate 1.5 cm cube fixture painted chalk and roughness 32 into 1,263 of 314,432 leaves across 47 of 4,914 chunks. The C++ reader confirmed RGB and roughness changes and unchanged normal, metalness and emission bytes. A full rebake, local repaint and appended-log replay produced identical files. The Swift test also checks every unaffected chunk, immutable source data and invalidation after a topology or cell-size change.

### Edit timings

Build the Release CLI, then run `python3 script/measure_edits.py`. Set `SVO_METAL_SURFACE=1` to repeat the cut with the Metal triangle path and compare output bytes. Each number below is the median of three Apple M5 runs in milliseconds. Each sphere sat at the centre of a closed 5 × 0.2 × 5 m slab at the default 2 cm cell size. All radii cross the slab faces.

| Radius | Local roughness | Source bake | Full roughness command | CPU cut command | Metal surface cut command |
|---|---:|---:|---:|---:|---:|
| 0.5 m | 1.782 | 198.258 | 214.710 | 209.450 | 224.121 |
| 1 m | 8.066 | 194.852 | 220.339 | 215.213 | 223.284 |
| 2 m | 45.776 | 196.306 | 289.747 | 332.501 | 276.189 |

The first two columns time separate phases inside `repaint` and exclude file publication. The last three include process startup, geometry construction, editing, encoding and disk output. Metal accelerates the initial triangle pass only. Solid fill and all brush operations run on CPU. CPU and Metal-assisted cuts matched byte for byte in these trials. The local phase is relevant to a cached editor preview. It cannot predict display refresh or total command time.

The 2 cm aqueduct had 16,198 surface and 12,356 interior cells. The 48 × 48 comparison missed zero source hits. With solid mode off the aqueduct export and sample project matched their pre-change bytes. The Swift tests also cover add-back occupancy, paint, open and non-manifold failures, invalid edits, masked edits and read-only imports.

## Optional terrain provenance

Direct terrain bakes preserve the SVOB v1 header size, node, leaf and directory layout. ASCII `TRN1` at byte 60 introduces terrain-only provenance in the former reserved area. Bytes 64–95 store the 32-byte SHA-256 digest of the exact source manifest. The next six little-endian UInt32 values at offsets 96, 100, 104, 108, 112 and 116 are the original square sample width, subdivisions per metre, source minor version, removed centimetres summed across samples, removed voxel count and operation count. The remaining eight bytes stay zero. The source triangle count is zero. Readers that only traverse the tree may ignore this block.

The first voxel starts at (−0.5, 0, −0.5) m. A terrain sample owns the square metre centred on its integer X,Z coordinates. One metre is divided into an integral number of voxel edges. The highest occupied boundary rounds the remaining ground height to the nearest voxel edge, ties upward. At a material boundary the lower stratum owns a voxel whose centre is exactly on that boundary.

## Optional triangle refinement (SVOR 1)

The CPU surface baker can emit `Scene.svorefine` beside `Scene.svo`. The snapshot keeps its normal SVOB 1 encoding, occupancy, attributes and traversal semantics. A reader with the extra data can ask a different question. Which triangle does the ray actually intersect first? Keep both files together and rebuild the pair after changing the mesh or its grid settings. A bare snapshot loses triangle membership and cannot reconstruct it.

All integers are unsigned 32-bit little-endian. The header is 32 bytes.

| Offset | Field |
|---:|---|
| 0 | Four ASCII bytes `SVOR` |
| 4 | Version 1 |
| 8 | Matched SVOB byte count |
| 12 | CRC-32 of the complete SVOB |
| 16 | Source triangle count T, 1–1,000,000 |
| 20 | Leaf attribute count L, 1–2,000,000 |
| 24 | Triangle reference count R, L–8,000,000 |
| 28 | CRC-32 of the bytes after this header |

The payload is exactly three contiguous arrays in the following order.

1. L + 1 offsets into the reference array. Offset zero is 0. Each successive offset increases strictly, ending at R. A leaf's index is its zero-based SVOB **attribute index**.
2. R triangle IDs. The half-open range for each leaf lists all overlapping source triangles once, in increasing order. IDs are zero-based in source order.
3. T records of nine little-endian binary32 values. Each unindexed triangle is A.xyz, B.xyz, C.xyz in grid coordinates after the bake's scale and origin transform. Degenerate faces keep their place in this array but get no references.

CRC-32 uses the same IEEE convention as SVOE. Checksums identify accidental corruption or mismatched pairs. They cannot establish provenance or prove that a malicious producer listed every triangle. The companion file contains recoverable geometry. Consider that when sharing it.
