# Third-party notices

## Neural Light Studio

The embedded [C field decoder](Sources/CNeuralLight/nlight_decoder.h) is adapted from [Neural Light Studio at f06392e](https://github.com/theisegoria/neural-light-studio/blob/f06392ebb95f90ac08cb9972ef88be5b5be78d1e/Runtime/nlight_decoder.h). The original file has SHA-256 4ee82ce5a5f7d090591ff864770f50491972afcdf22c73108c5096693166695a.

Voxel Octree Baker disables Clang floating-point contraction in the interpolation, feature and dense layers of the base decoder. It evaluates each sine and cosine pair together on Apple platforms. These local changes keep Debug and Release lighting exports reproducible.

Copyright 2026 Benjamin Haire. Licensed under the Apache License, Version 2.0 (see [LICENSE](LICENSE)).

## Platform

The starter uses the Apple platform SDK and system libraries supplied with macOS. No external model weights, training datasets or proprietary game assets are bundled. Artwork provenance is recorded in [IconArtwork](Resources/IconArtwork/README.md).
