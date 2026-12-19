# Effect density, version 1

Run `svo-bake density solid.svo --factor 4 --out scene.svodensity`. Input is a solid SVOB 2 stream. The [common header](OCCLUDERS.md#common-engine-export-header) has magic SDEN and version 1. A power-of-two factor from 1 through the grid side is the number of source voxels along each sample edge. The default is four or the grid side if smaller. With N = side / factor there are N³ samples, X fastest, then Y then Z. The sample centre on each axis is origin + (index + 0.5) × factor × source cell edge.

Stride 4 stores finite signed Float32 distances in metres, negative inside, positive outside, zero on the boundary. Domain 0 measures the boundary of the occupied cell union, including exposed outer grid faces. Add `--source` with a matching unedited solid mesh recipe or unscaled original mesh for domain 1. This measures distances to the supplied triangles, with inside determined by solid fill at the sample locations. Use a single closed shell for this mode. Coarse sampling can lose thin features. Interpolation between centres introduces additional error. The voxel snapshot alone cannot identify the original triangles.

With `--occupancy`, stride 0 denotes one bit per sample in domain 0. A bit is set if any source cell in the corresponding block is occupied. Bit i is (byte[i / 8] >> (i mod 8)) & 1. Unused high bits in the last byte must be zero. The payload has exactly ceil(N³ / 8) bytes. This option cannot be combined with a triangle source.

Validate both CRCs and require all twelve reserved bytes zero. Reject more than 16,777,216 float samples or 134,217,728 occupancy samples. Increasing the factor reduces memory use.

## Checks and limits

The voxel evaluator searches mixed octants and uses distance to a clamped box on uniform nodes. A fully occupied root still has an outside boundary. On the 5 cm cube the check visits all 32³ signed samples and all 512 factor-four occupancy bits.

Triangle mode tests each sample against each face and charges a maximum of 250 million face tests. It uses the bake's half-open column scan for signs. For the 2 cm unit cube on the M5, trilinear samples at 100,000 seeded positions near its six faces differed from the analytic triangle solid by at most 6.723 mm (half a source voxel is 10 mm). The full grid had zero wrong signs beyond the one-voxel band. This measures that fixture at factor 1. Coarser output and different geometry require their own checks.
