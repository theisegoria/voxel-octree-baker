# Bake light from Neural Light Studio

A lit export combines a tree with an independent light sample for each covered cell. A game can use the samples for diffuse lighting while retaining its original material colours, normals, occupancy and collision data.

Use a scene in metres with the same origin, axes and scale in both tools. The sampler queries the centre of every occupied cell with its stored surface normal. A field inside a two-metre room does not automatically scale to a larger level. If no centre is inside the field, check the units and placement.

The sampler subtracts the two stored origins in double precision before adding each cell offset. It rounds the normalised result once for the Float32 decoder. The field includes both faces at that precision. A negative local offset is rejected before narrowing. This matters for small cells far from the origin. At 350,000 metres, adjacent Float32 world positions are 3.125 cm apart, enough to move a 1 cm cell across a field boundary.

This calculation preserves the coordinate detail still present in the files. It cannot recover detail already lost in a source mesh, either stored origin or a trained field. For the finest detail, use the same nearby origin in both authoring tools. Regenerating lighting can change coverage flags, RGB values and checksums. The snapshot and lighting formats are unchanged.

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

## Compare a bake with traced surfaces

Import the same static glTF into both tools. Train the field and trace the reference from the same lighting project. In **Sample Light Field**, click **Compare Samples…** and choose the full `.f32` file. The panel shows how many validation receivers found light and the root mean square RGB distance for each method. Resampling clears the comparison. Save the lit octree to include the results in `Lighting.json`. The export contains neither the reference file nor its path.

~~~sh
work=$(mktemp -d)
mesh="../Neural Light Studio/Examples/Gallery.gltf"
neural-light import "$mesh" --out "$work/Gallery.nlightproject"
neural-light train "$work/Gallery.nlightproject" --out "$work/Gallery.nlight"
neural-light sample "$work/Gallery.nlightproject" --cpu --out "$work/Gallery.f32"
svo-bake bake "$mesh" --cell-cm 5 --cpu --out "$work/Gallery.svo"
svo-bake irradiance "$work/Gallery.svo" --field "$work/Gallery.nlight" \
    --reference "$work/Gallery.f32" --out "$work/Checked" --json
~~~

Each raw little-endian Float32 row contains normalised XYZ, a unit normal and one linear RGB triplet per lamp. Use all rows in the original order. The file has no scene ID. The reader checks the shape and numerical ranges and records a CRC-32 for reproducibility. It cannot identify a different scene with the same layout. The limit is 65,536 rows. This comparison supports static NLGT v1 and v2 fields. Geometry-state fields train on stationary surfaces with different row numbering.

The test selects zero-based indices 3, 10, 17 and so on, matching the training exclusion. It decodes each receiver directly at the original normalised position. To find its half-open grid cell, the test adds the receiver offset to the difference between the field and grid origins in double precision. A receiver on an internal boundary belongs to the cell on the positive side. Missing or empty cells and occupied cells outside the field are counted separately. Neither contributes a black sample. A comparison with no matches fails before export.

Both methods use the same matched receivers and lamp gains. **Field** decodes at the original surface position and normal. **Voxel** looks up the actual stored RGB for that leaf. The report includes peak and RMS Euclidean RGB distances, plus total squared residual divided by total squared reference energy when that energy exceeds 10⁻¹². It also measures distance to cell centres and counts normals with dot product below 0.95. Errors combine position, normal and shading effects. Subtracting the two errors does not isolate a single cause.

### Shared scene results

With the two Release CLIs, run [check_irradiance.sh](../script/check_irradiance.sh) from this checkout. It imports the static Screen and Gallery meshes from Neural Light Studio, trains two fields, runs the double-precision CPU tracer and checks the Swift reports with an independent C++ traversal and C decoder. The two gain pairs are (1, 1) and (0.1, 2). All twelve runs matched every held-out receiver. Counts agreed exactly and relative MSE agreed within 0.0000001. The table shows unit gains, 32 rays, two layers and six training epochs with [Neural Light Studio 187bba5](https://github.com/theisegoria/neural-light-studio/commit/187bba546e43f3cb0d33371586884696ab47012c).

| Scene | Cell | Matched | Normal disagreements | Field relative MSE | Voxel relative MSE |
| --- | ---: | ---: | ---: | ---: | ---: |
| Screen | 10 cm | 616 | 21 | 0.004666 | 0.009262 |
| Screen | 5 cm | 616 | 0 | 0.004666 | 0.005091 |
| Screen | 2.5 cm | 616 | 1 | 0.004666 | 0.004773 |
| Gallery | 10 cm | 952 | 125 | 0.013441 | 0.056757 |
| Gallery | 5 cm | 952 | 27 | 0.013441 | 0.021272 |
| Gallery | 2.5 cm | 952 | 0 | 0.013441 | 0.013618 |

Gallery benefits most from smaller cells. Going from 10 cm to 2.5 cm raised its occupied count from 5,260 to 82,977. Check the memory cost before choosing the finer bake. These measurements cover two fixture meshes and a single diffuse bounce.

### Reproduce a lighting export across builds

Pass a second Voxel CLI as the fourth argument to compare Debug and Release. Each pair reads the same tree, trained field, traced samples and gains. The script checks every byte of the tree, sidecar, report and JSON output for all twelve cases. It exits at the first difference.

~~~sh
swift build -c debug --product svo-bake
swift build -c release --product svo-bake
root="../Neural Light Studio"
swift build --package-path "$root" -c release --product neural-light
./script/check_irradiance.sh .build/release/svo-bake "$root" \
    "$root/.build/release/neural-light" .build/debug/svo-bake
~~~

On Apple silicon, compiler optimisation could change the rounding of multiply-adds and the evaluation of the sine and cosine features. The [embedded decoder](../Sources/CNeuralLight/nlight_decoder.h) now keeps multiplication and addition separate in those calculations and always evaluates each angular pair together.

With the same Screen and Gallery inputs, 277,741 of 323,064 RGB records differed between the original Debug and Release builds. The updated builds produced identical files for all twelve cases. The largest absolute channel change from the previous Release build was 0.000000716 or less. Existing files remain readable. Regenerating them can change their checksums. This test covers exports from fixed inputs on one Mac. Training on different devices and decoding with other math libraries can introduce their own rounding differences.
