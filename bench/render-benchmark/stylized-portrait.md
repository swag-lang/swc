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
`comparison.json` with the image scores and Prism pass timings.

To distribute the compact binary form, export the generated layer with
OpenUSD's `usdcat`.

```sh
usdcat "$bench/portrait/WoodlandPortrait.usda" -o "$bench/portrait/WoodlandPortrait.usdc"
```
