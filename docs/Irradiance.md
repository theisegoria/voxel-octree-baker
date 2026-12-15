# Bake light from Neural Light Studio

A lit export combines a tree with an independent light sample for each covered cell. A game can use the samples for diffuse lighting while retaining its original material colours, normals, occupancy and collision data.

Use a scene in metres with the same origin, axes and scale in both tools. The sampler queries the centre of every occupied cell with its stored surface normal. A field inside a two-metre room does not automatically scale to a larger level. If no centre is inside the field, check the units and placement.

## In the Mac app

1. Open a mesh, terrain project or baked octree. In **Inspector**, choose **Sample Light Field…**.
2. Select **Choose Field…** and open a `.nlight` export. The preview displays incoming light. Diagonal stripes show cells outside the field. A completely dark in-bounds cell is still a valid sample.
3. Select a layer, change its gain from 0 to 3 and click **Resample**. Each gain starts at 1. The count, peak channel and preview update together.
4. Choose **Save Lit Octree…** and enter a new folder name. Existing destinations stay intact.

The preview compresses each linear channel with `x / (1 + x)` and displays the result in sRGB. The runtime receives uncompressed linear RGB. For solid fills, the baker also samples interior cells using the material normals stored in the tree. This query does not retrace the lighting after a geometry edit. Train a matching field when the lighting or geometry changes.

## At the command line

Install the CLIs for this project and [Neural Light Studio](https://github.com/theisegoria/neural-light-studio). From the Voxel Octree Baker checkout with the two repositories side by side, try the example room and cube.

~~~sh
work=$(mktemp -d)
neural-light train "../Neural Light Studio/Examples/Sample.nlightproject" --out "$work/Room.nlight"
svo-bake bake Examples/Cube.obj --cell-cm 5 --out "$work/Cube.svo"
svo-bake irradiance "$work/Cube.svo" --field "$work/Room.nlight" --out "$work/Day" --json
svo-bake irradiance "$work/Cube.svo" --field "$work/Room.nlight" --gains 0.1,1 --out "$work/Night"
~~~

The room and cube illustrate coordinate alignment and file compatibility. They do not form a matched lighting reference. The command also accepts an editable `.svoproject`. A version 2 streaming input is flattened to a version 1 snapshot. Use the snapshot in the export folder when looking up light.

The reader uses the [Neural Light decoder](../Sources/CNeuralLight/nlight_decoder.h) for NLGT versions 1 and 2 and the base geometry in version 3. It accepts up to 32 layers, with one gain per layer in file order. It does not apply geometry variants, correction files or animated gain curves. The in-memory pass is limited to 16,777,216 cells, up to 256 MiB of samples plus the tree, field and working data.

## Host integration

Keep both byte buffers alive and immutable. Include [svo_irradiance.hpp](../Runtime/svo_irradiance.hpp) and pass the two byte spans from the same folder.

~~~cpp
svo::tree world(sceneBytes);
svo::irradiance light(sceneBytes, lightBytes);
if (auto hit = world.cast(originInCells, unitDirection)) {
    if (auto rgb = light.lookup(hit->attribute)) {
        // Use this linear RGB sample with the material at hit->attribute.
    }
}
~~~

Missing samples return an empty optional. The constructor rejects mismatched scene checksums, invalid record counts, negative or non-finite channels and unknown flags. CRC-32 detects accidental corruption and file mix-ups. It does not authenticate content.

## File layout

`Scene.svo` is an ordinary SVOB version 1 snapshot. `Lighting.json` gives the field version, gains, coverage, maximum channel and arithmetic mean RGB over covered cells. It contains no paths. `Scene.svolight` begins with a 64-byte header. All words are little-endian UInt32.

| Offset | Value |
| ---: | --- |
| 0 | ASCII SVLI |
| 4 | Version 1 |
| 8, 12 | Header size 64 and record size 16 |
| 16, 20 | Total leaves and number covered |
| 24, 28 | NLGT version and layer count |
| 32, 36 | CRC-32 of the exact tree and original field |
| 40 | CRC-32 of the sample records |
| 44–59 | Four zero words |
| 60 | CRC-32 of the first 60 bytes |

Record `i` starts at `64 + 16*i` for attribute index `i` in `Scene.svo`. It contains three little-endian Float32 channels followed by a UInt32 presence flag. A valid sample has flag 1. A missing sample is sixteen zero bytes. The file ends after the last record.

## Check the result

On the example above, an independent C++ walk found all 2,402 occupied cells inside the field. The largest absolute difference from direct C decoding was 0.000000179 per channel. This checks the transfer, including the quantised normals. It says nothing about the underlying model’s accuracy against a path tracer.

~~~sh
clang++ -std=c++23 -O2 -ffp-contract=off -Wall -Wextra -Werror Tests/Runtime/irradiance.cpp -o "$work/check"
"$work/check" "$work/Day" "$work/Room.nlight"
"$work/check" "$work/Night" "$work/Room.nlight" 0.1 1
~~~

The checker walks the full grid independently and is restricted to trees up to 128 cells per axis. It also tests rejection of altered files, including invalid records with recomputed checksums.
