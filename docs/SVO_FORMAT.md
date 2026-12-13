# Solid authoring format

The first solid authoring preview keeps [SVOB version 1](Engine.md) as a read-only occupancy snapshot. A solid contributes ordinary occupied leaves. Readers cannot infer whether they came from a filled mesh or from a surface. The binary has no new flags or offsets. Import the original OBJ, embedded glTF or saved source project for editing.

An editable `.svoproject` stores an optional Boolean `solid` and up to 128 ordered `edits`. Each edit stores `operation` (cut, add, paint, cut-box or add-box), `center` (three numbers in scaled world metres) and `radius` in metres (half-extent for boxes). For additions and paint, an optional `material` selects amber, slate or chalk. Absent material keeps the original amber default. Leaving `solid` and `edits` out reproduces the original project bytes. Disabled solid mode retains edits but does not apply them. Keep the source project for later edits. Older tools ignore these optional fields and would re-export a shell.

Optional [SVOE v1 logs](#binary-edit-logs) carry ordered operations separately from the recipe. SVOB v2 flags, interior tables and copy-on-write chunk versions remain future work. The current editor rebuilds the full tree from the source and ordered operations before writing the completed snapshot atomically.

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

The `recipe` command saves a normal source project with embedded mesh bytes. Append more edits by passing the saved project as input and a new project as output. The same `--solid` and repeatable `--edit` options work with `bake`, `demo` and `compare`. An edit enables solid mode. Each argument has the form `operation,x,y,z,radius`. For add, add-box or paint you can append `,amber`, `,slate` or `,chalk`. Comparison uses the original triangles as its depth reference. A deliberate opening can produce missed triangle hits. The report separates surface cells, cells filled before edits, counts removed, added and painted across operations, and final occupancy.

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

One to 128 records immediately follow, each exactly 56 bytes. The maximum file size is 7,192 bytes.

| Record offset | Contents |
| ---: | --- |
| 0 | UInt64 sequence, starting at 1 and increasing by exactly 1 |
| 8 | UInt16 operation, 1 cut, 2 add, 3 paint, 4 cut-box or 5 add-box |
| 10 | UInt16 material, 0 for either cut, 1 amber, 2 slate or 3 chalk for additions and paint |
| 12 | UInt32 target CRC matching the header |
| 16, 24, 32 | Three little-endian IEEE 754 Float64 centre coordinates in scaled world metres |
| 40 | Float64 radius or cube half-extent in metres |
| 48 | UInt32 previous record CRC, or the header CRC for the first record |
| 52 | UInt32 CRC of this record's bytes 0 through 51 |

Centres are finite and limited to ±4 × 10¹² metres per axis. Size must be positive, finite and at most 4 × 10¹² metres. Palette RGB values before quantisation are amber (0.88, 0.43, 0.17), slate (0.27, 0.42, 0.52) and chalk (0.85, 0.82, 0.74).

`Engine.validateEditLog(_:)` checks the structure and returns the record count. A Swift host with the original SVOB can use `Engine.validateEditLog(_:against:expectedCount:)` to verify the target and count before accepting a transfer. CRCs detect accidental damage and mismatches. They provide no authentication. `Engine.replayEditLog(_:onto:expected:)` builds a checked project from the source and ordered edits. [Regression tests](../Tests/KitTests/EditLogTests.swift) cover byte-identical replay, unsupported fields with recomputed checksums, missing records, conflicting recipes, concurrent writers and unchanged files on validation failure.

## Rules and limits

- Use a triangulated, watertight mesh with exactly two incident triangles per undirected edge. Vertex positions are welded by exact coordinate equality after import. Open, non-manifold and degenerate inputs fail explicit solid requests. Disable **Solid interiors** to bake a surface. Edge pairing alone cannot detect every self-intersection or a non-manifold vertex.
- A positive-Z scan through XY cell centres pairs crossings within each edge-connected shell. Half-open projected triangle edges assign a shared diagonal to one face. Independent shells combine by union. A separate nested shell will not create a cavity. Original surface attributes win. Interiors take 62% of the entry face’s base colour and a placeholder negative-Z normal. Cut faces use the shape’s inward normal.
- Sphere and axis-aligned cube operations touch cells whose boxes overlap the primitive, including tangencies. Cuts only remove occupied cells, additions populate empty cells with the selected material, and sphere painting recolours existing cells. Operations outside the power-of-two root have no effect. The preview uses its own coarser grid, so inspect the full ray view before export. An entirely empty result is rejected.
- The baker limits total occupancy to two million leaves, projected crossings to four million per component and combined fill spans and edit candidates to 75 million. It still applies the original triangle test budget. Raise cell size or split large scenes. This preview has no GPU fill, capsules, distance bricks, custom material definitions, dynamic host updates or incremental chunk rebuild.

## Reference checks

`script/test_solids.sh` compares a saved project replay against direct export, then tests the portable C++ reader on the one-metre cube with 2 cm cells. The 20 cm cavity removed 5,233 of 132,651 cells. All 100,000 directions from its centre reached solid material. The maximum absolute hit error was 3.1941 cm, below the 3.4641 cm voxel diagonal. These results cover this particular cavity.

The 2 cm aqueduct had 16,198 surface and 12,356 interior cells. The 48 × 48 comparison missed zero source hits. With solid mode off the aqueduct export and sample project matched their pre-change bytes. The Swift tests also cover add-back occupancy, paint, open and non-manifold failures, invalid edits, masked edits and read-only imports.

## Optional terrain provenance

Direct terrain bakes preserve the SVOB v1 header size, node, leaf and directory layout. ASCII `TRN1` at byte 60 introduces terrain-only provenance in the former reserved area. Bytes 64–95 store the 32-byte SHA-256 digest of the exact source manifest. The next six little-endian UInt32 values at offsets 96, 100, 104, 108, 112 and 116 are the original square sample width, subdivisions per metre, source minor version, removed centimetres summed across samples, removed voxel count and operation count. The remaining eight bytes stay zero. The source triangle count is zero. Readers that only traverse the tree may ignore this block.

The first voxel starts at (−0.5, 0, −0.5) m. A terrain sample owns the square metre centred on its integer X,Z coordinates. One metre is divided into an integral number of voxel edges. The highest occupied boundary rounds the remaining ground height to the nearest voxel edge, ties upward. At a material boundary the lower stratum owns a voxel whose centre is exactly on that boundary.
