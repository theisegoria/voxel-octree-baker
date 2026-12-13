# Voxel Octree Baker architecture and roadmap

See the [0.2 plan](Version-0.2.md) for proposed features, migration and acceptance tests.

The document window and `svo-bake` share StudioKit. The front end owns selection, camera and playback. The kit owns project decoding, the processing pipeline, preview geometry and export. The game-facing reader lives in `Runtime`. The app does not need a game checkout.

A `.svoproject` project is a versioned JSON document with the tool identifier, a name, numerical controls and optional embedded input. Imports may contain private data. Inspect a project before sharing it. `.svo` is the runtime export. The [engine guide](Engine.md) covers the format and supported inputs.

## Validation and development priorities

These are targets for continued development. A passing demo covers only the included fixture.

1. Expand the [triangle comparison](Engine.md) beyond the current orthographic positive-Z view.
2. Done: the multi-subtree cache `svo::paged_tree` is measured against the single-subtree reader in the [engine guide](Engine.md#file-backed-runtime). It helps coherent rays, slab scans and surface walks; uniform random lookups gain only once the budget holds most of the scene. Next: a table-driven CRC for version 2 chunk loads, which are 2–8 times slower on miss-heavy patterns.
3. Evaluate compressed leaves and irradiance import.
