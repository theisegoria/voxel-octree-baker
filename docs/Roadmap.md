# Voxel Octree Baker architecture and roadmap

See the [0.2 plan](Version-0.2.md) for proposed features, migration and acceptance tests.

The document window and `svo-bake` share StudioKit. The front end owns selection, camera and playback. The kit owns project decoding, the processing pipeline, preview geometry and export. The game-facing reader lives in `Runtime`. The app does not need a game checkout.

A `.svoproject` project is a versioned JSON document with the tool identifier, a name, numerical controls and optional embedded input. Imports may contain private data. Inspect a project before sharing it. `.svo` is the runtime export. The [engine guide](Engine.md) covers the format and supported inputs.

## December engine outputs

The Mac inspector and standalone CLI can export [interior boxes and inspection geometry](OCCLUDERS.md), [signed distances and occupancy](DENSITY.md) and [coarse node boxes](FARFIELD.md). The [status table](../README.md#feature-status) covers the verified scope. The [Studio Link pin](STUDIOLINK.md#voxel-snapshots-and-edit-logs) transports both versions of voxel streams and edit logs with ticket schema 1.

## Validation and development priorities

These are targets for continued development. A passing demo covers only the included fixture.

1. Done. The [triangle comparison](Engine.md#other-views) supports six axes, custom orthographic directions and perspective cameras, including partitioned meshes with CPU refinement.
2. Done: the multi-subtree cache `svo::paged_tree` is measured against the single-subtree reader in the [engine guide](Engine.md#file-backed-runtime). It helps coherent rays, slab scans and surface walks; uniform random lookups gain only once the budget holds most of the scene. The table-driven CRC preserves the version 2 checksum. End-to-end timings on miss-heavy patterns remain to be repeated.
3. Compare the [leaf compression experiments](Benchmarks.md#leaf-attributes-and-checksums) against a real scene. [Irradiance export](Irradiance.md) supports a static field. The [traced comparison](Irradiance.md#shared-scene-results) covers two shared static scenes and two gain pairs. Validate animated states separately.
