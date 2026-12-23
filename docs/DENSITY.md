# Effect density, version 1

Run `svo-bake density solid.svo --factor 4 --out scene.svodensity`. Input is a solid SVOB 2 stream. The [common header](OCCLUDERS.md#common-engine-export-header) has magic SDEN and version 1. A power-of-two factor from 1 through the grid side is the number of source voxels along each sample edge. The default is four or the grid side if smaller. With N = side / factor there are N³ samples, X fastest, then Y then Z. The sample centre on each axis is origin + (index + 0.5) × factor × source cell edge.

Stride 4 stores finite signed Float32 distances in metres, negative inside, positive outside, zero on the boundary. Domain 0 measures the boundary of the occupied cell union, including exposed outer grid faces. Add `--source` with a matching unedited solid mesh recipe or unscaled original mesh for domain 1. This measures distances to the supplied triangles, with inside determined by solid fill at the sample locations. Use a single closed shell for this mode. Coarse sampling can lose thin features. Interpolation between centres introduces additional error. The voxel snapshot alone cannot identify the original triangles.

With `--occupancy`, stride 0 denotes one bit per sample in domain 0. A bit is set if any source cell in the corresponding block is occupied. Bit i is (byte[i / 8] >> (i mod 8)) & 1. Unused high bits in the last byte must be zero. The payload has exactly ceil(N³ / 8) bytes. This option cannot be combined with a triangle source.

Validate both CRCs and require all twelve reserved bytes zero. Reject more than 16,777,216 float samples or 134,217,728 occupancy samples. Increasing the factor reduces memory use.

## Checks and limits

The Mac sheet calculates N, spacing and total file bytes from the loaded bake before any sampling. It disables Save when the selected grid or triangle count exceeds a limit. For meshes with several shells the sheet offers voxel distances and occupancy. The CLI rejects an explicit triangle distance request on those meshes.

The voxel evaluator marks completely filled nodes with one bit per node. It searches mixed octants nearest child first and skips a box if its lower distance bound cannot improve the result. Sample positions and squared distances use integer half-cell units until the final conversion to metres. Even a fully occupied root has an outside boundary. Occupancy visits each occupied prefix at the requested level just once.

On the 5 cm cube the check visits all 32³ signed samples and all 512 factor-four occupancy bits. On two 8³ fixtures the check compares every float bit pattern to an exhaustive search at factors 1, 2, 4 and 8. This includes a full root, an internal cut, an isolated addition and sample centres exactly on cell boundaries.

Triangle mode tests each sample against each face and charges a maximum of 250 million face tests. It uses the bake's half-open column scan for signs. For the 2 cm unit cube on the M5, trilinear samples at 100,000 seeded positions near its six faces differed from the analytic triangle solid by at most 6.723 mm (half a source voxel is 10 mm). The full grid had zero wrong signs beyond the one-voxel band. This measures that fixture at factor 1. Coarser output and different geometry require their own checks.
