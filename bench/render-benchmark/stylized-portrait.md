# Woodland portrait

Two original busts exercise skin scattering, eyelid occlusion, corneal
refraction, an amber mustache, dark brows, matte fabric and a metal pin. A
warm spherical key and rim light face a cooler sky. The distant woodland is a
mesh with diffuse vertex colors, so both renderers see the same background
without depending on their depth-of-field settings.

The generator writes a self-contained OpenUSD scene with the portrait camera.
It builds the same meshes, normals, poses and strand centerlines into the
Mitsuba scene. The skin uses Prism's subsurface profile and a homogeneous
medium with a dielectric boundary in Mitsuba. The textile and metal models
also differ. The image scores measure the resulting renderers and do not
isolate any one shader. The portrait crop includes parts of the background.

Use the benchmark's Python environment, which already needs NumPy and
Mitsuba 3.7.1. Install the meshing dependency, then run the comparison with
the Release `prismbench` executable.

```sh
"$bench/organic-venv/bin/pip" install scikit-image==0.26.0
"$bench/organic-venv/bin/python" bench/render-benchmark/stylized_portrait.py \
  --output "$bench/portrait" --reference --driver "$bench/out/prismbench"
```

Omit `--reference` and `--driver` to generate the USD alone. The comparison
writes `prism.png`, `mitsuba.png`, Mitsuba's independent sample halves, and
`comparison.json` with the image scores and Prism pass timings. `materials.png`
marks the first surface hit at pixel centers with red for skin, green for
strands, and blue for cornea. `--masks` generates this image without tracing
paths again, for an existing reference of the same size. The mask on the
cornea includes the iris and pupil seen through it.

To distribute the compact binary form, export the generated layer with
OpenUSD's `usdcat`.

```sh
usdcat "$bench/portrait/WoodlandPortrait.usda" -o "$bench/portrait/WoodlandPortrait.usdc"
```

## Measured scene

The binary stage is 1.8 MiB. Prism imports 209,632 triangles including the
expanded groom. Both its GLSL and Swag Vulkan paths rendered the fixture with
validation enabled on Mesa lavapipe, LLVM 19.1.7. The Swag smoke used the
binary stage and its authored camera.

At 640 × 424 with two lavapipe rasterizer threads, the frame median was
918 ms with one sample and 1,493 ms with four samples. The 4× run's forward
pass accounted for 1,190 ms of its pass medians and the shadow pass for 152 ms.
The reference used 384 samples per pixel in Mitsuba 3.7.1.

| Comparison | Full RGB MAE | Portrait RGB MAE | Full SSIM |
| --- | ---: | ---: | ---: |
| Prism 1× vs Mitsuba | 0.0865 | 0.0994 | 0.693 |
| Prism 4× vs Mitsuba | 0.0860 | 0.0986 | 0.705 |
| Independent Mitsuba sample halves | 0.0267 | 0.0373 | 0.694 |

Prism's near shadows have sharper transitions on the cheeks and around the
eyelids. Turning off shadows smooths those transitions and raises portrait
RGB error to 0.1553. A separate 4× check with a 2.8-texel filter radius,
28-texel maximum penumbra and 0.8-texel normal offset gives a portrait error
of 0.0995. The benchmark keeps the default shadow settings.


Overlap with the 640 × 424 reference, four Prism samples per pixel:

| First surface | Pixels | RGB MAE | Reference halves MAE |
| --- | ---: | ---: | ---: |
| Skin | 62,512 | 0.1127 | 0.0739 |
| Fibers | 9,539 | 0.0590 | 0.0195 |
| Cornea | 2,130 | 0.1001 | 0.0530 |
