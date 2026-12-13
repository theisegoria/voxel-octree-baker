# Solid authoring format

The first solid authoring preview keeps [SVOB version 1](Engine.md) as a read-only occupancy snapshot. A solid contributes ordinary occupied leaves. Readers cannot infer whether they came from a filled mesh or from a surface. The binary has no new flags or offsets. Import the original OBJ, embedded glTF or saved source project for editing.

An editable `.svoproject` stores an optional Boolean `solid` and up to 128 ordered `edits`. Each edit stores `operation` (cut, add, paint, cut-box or add-box), `center` (three numbers in scaled world metres) and `radius` in metres (half-extent for boxes). Leaving both fields out reproduces the original project bytes. Disabled solid mode retains edits but does not apply them. Keep the source project for later edits. Older tools ignore these optional fields and would re-export a shell.

SVOB v2 flags, interior tables, copy-on-write chunk versions and an independently replayable SVOE stream remain future work. The current editor rebuilds the full tree from the source and ordered operations before writing the completed snapshot atomically.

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

The `recipe` command saves a normal source project with embedded mesh bytes. Append more edits by passing the saved project as input and a new project as output. The same `--solid` and repeatable `--edit` options work with `bake`, `demo` and `compare`. An edit enables solid mode. Each argument has the form `operation,x,y,z,radius`. Comparison uses the original triangles as its depth reference. A deliberate opening can produce missed triangle hits. The report separates surface cells, cells filled before edits, counts removed, added and painted across operations, and final occupancy.

## Rules and limits

- Use a triangulated, watertight mesh with exactly two incident triangles per undirected edge. Vertex positions are welded by exact coordinate equality after import. Open, non-manifold and degenerate inputs fail explicit solid requests. Disable **Solid interiors** to bake a surface. Edge pairing alone cannot detect every self-intersection or a non-manifold vertex.
- A positive-Z scan through XY cell centres pairs crossings within each edge-connected shell. Half-open projected triangle edges assign a shared diagonal to one face. Independent shells combine by union. A separate nested shell will not create a cavity. Original surface attributes win. Interiors take 62% of the entry face’s base colour and a placeholder negative-Z normal. Cut faces use the shape’s inward normal.
- Sphere and axis-aligned cube operations touch cells whose boxes overlap the primitive, including tangencies. Cuts only remove occupied cells, additions populate empty cells with amber, and sphere painting recolours existing cells. Operations outside the power-of-two root have no effect. The preview uses its own coarser grid, so inspect the full ray view before export. An entirely empty result is rejected.
- The baker limits total occupancy to two million leaves, projected crossings to four million per component and combined fill spans and edit candidates to 75 million. It still applies the original triangle test budget. Raise cell size or split large scenes. This preview has no GPU fill, capsules, distance bricks, material palette, dynamic host updates or incremental chunk rebuild.

## Reference checks

`script/test_solids.sh` compares a saved project replay against direct export, then tests the portable C++ reader on the one-metre cube with 2 cm cells. The 20 cm cavity removed 5,233 of 132,651 cells. All 100,000 directions from its centre reached solid material. The maximum absolute hit error was 3.1941 cm, below the 3.4641 cm voxel diagonal. These results cover this particular cavity.

The 2 cm aqueduct had 16,198 surface and 12,356 interior cells. The 48 × 48 comparison missed zero source hits. With solid mode off the aqueduct export and sample project matched their pre-change bytes. The Swift tests also cover add-back occupancy, paint, open and non-manifold failures, invalid edits, masked edits and read-only imports.

## Optional terrain provenance

Direct terrain bakes preserve the SVOB v1 header size, node, leaf and directory layout. ASCII `TRN1` at byte 60 introduces terrain-only provenance in the former reserved area. Bytes 64–95 store the 32-byte SHA-256 digest of the exact source manifest. The next six little-endian UInt32 values at offsets 96, 100, 104, 108, 112 and 116 are the original square sample width, subdivisions per metre, source minor version, removed centimetres summed across samples, removed voxel count and operation count. The remaining eight bytes stay zero. The source triangle count is zero. Readers that only traverse the tree may ignore this block.

The first voxel starts at (−0.5, 0, −0.5) m. A terrain sample owns the square metre centred on its integer X,Z coordinates. One metre is divided into an integral number of voxel edges. The highest occupied boundary rounds the remaining ground height to the nearest voxel edge, ties upward. At a material boundary the lower stratum owns a voxel whose centre is exactly on that boundary.
