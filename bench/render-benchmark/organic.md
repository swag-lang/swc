# Skin, hair and fur reference

`organic.py` generates a skin sphere, a groom of 360 long fibers and a coat of 1,100
short fibers. The two views share a camera and sky. A finite spherical lamp moves
from the front to the rim so that internal paths can reach the same emitter in
the path tracer and in Prism.

The Mitsuba 3.7.1 reference uses `llvm_ad_rgb`, `volpathmis`, a rough dielectric
boundary and a homogeneous scattering medium for skin. RGB extinction follows the
supplied diffusion lengths and the fitted relationship between diffuse and
single-scattering albedo. Hair and fur use Mitsuba's Chiang hair BSDF and cubic
B-spline curves. Prism imports USD curves built from the same control points and
radii. It uses its tessellated representation of the groom. The skin models differ
in their multiple scattering and in how they map the authored albedo to transport.

The report scores each crop in display RGB after PBR Neutral tone mapping. Mean
absolute error and signed bias cover the common foreground. SSIM covers the whole
crop, and foreground IoU reports how much of the silhouette the engines share.
Two independent sample halves give the reference's noise floor. The timing comes
from `prismbench` at the same resolution and frame count for each scene.

Build `prismbench` with the Release compiler as in the
[render benchmark](README.md#build-and-run). Use the same compiler, device,
driver and frame count for the two Prism executables you compare.

```sh
python3 -m venv "$bench/organic-venv"
"$bench/organic-venv/bin/pip" install mitsuba==3.7.1 numpy
"$bench/organic-venv/bin/python" bench/render-benchmark/organic.py \
  --output "$bench/organic" --driver "$bench/before/prismbench" --label before
"$bench/organic-venv/bin/python" bench/render-benchmark/organic.py \
  --output "$bench/organic" --driver "$bench/after/prismbench" --label after
```

The runner writes the generated USD, linear references, display images, per-rig
logs and JSON scores in a directory identified by size, sample count and script
revision. It reuses the reference images within that directory.

## Measured comparison

At 480 × 225 and 512 path-traced samples per pixel, the two-rig mean foreground
RGB error falls by 63% for skin, 32% for hair and 14% for fur. The values below
are mean absolute errors on a scale from zero to one.

| Material | Front before | Front after | Rim before | Rim after |
| --- | ---: | ---: | ---: | ---: |
| Skin | 0.1238 | 0.0511 | 0.0799 | 0.0253 |
| Hair | 0.0644 | 0.0446 | 0.0642 | 0.0430 |
| Fur | 0.0869 | 0.0791 | 0.0892 | 0.0724 |

Color and brightness move closer in all six crops. Fur under the front lamp still
has a different highlight pattern. Its SSIM falls from 0.860 to 0.818 while the
rim SSIM improves from 0.792 to 0.851. The skin reference remains noisy, especially
under front illumination, where its independent half renders differ by 0.073
in mean foreground RGB.

Each build used the same Release compiler and the GLSL shaders on Mesa lavapipe
with LLVM 19.1.7 and four software rasterizer threads. The baseline uses the
renderer at `0527867e93` and the candidate adds `5e6291fb29`. Both render
1,046,960 triangles. Each of the two runs per rig renders 150 frames, and the
profile covers its last 120. Times are the median of the two run medians.

| Lighting | Frame before | Frame after | Forward before | Forward after |
| --- | ---: | ---: | ---: | ---: |
| Front | 324.8 ms | 268.0 ms | 116.4 ms | 95.3 ms |
| Rim | 322.9 ms | 398.7 ms | 97.1 ms | 115.2 ms |

The depth and shadow timings move with the forward timings even though their
shaders and geometry are held fixed. This software run cannot isolate an absolute
speedup on a physical GPU. The fiber shader combines the longitudinal and azimuthal
exponents so each transmitted lobe uses one exponential.

## Small anatomical fixtures

The same benchmark driver also renders two compact inspection scenes. The fox
keeps the original textured mesh in its rest pose and adds 2,500 tapered strands
whose colors come from the texture. The MakeHuman head isolates the neutral
face and neck with millimeter-scale scattering lengths. These scenes exercise
the shape and material together. The controlled path-traced scores above use
the synthetic sphere and grooms.
The default fox expands to 110,576 triangles and the head, including the eyes,
uses 13,912. Their generated USD files are under 600 KiB each.

The pinned source models stay outside the checkout. The fox model is by
PixelMannen (CC0), with rigging and animation by tomkranis and glTF conversion
by AsoboStudio and scurest (CC BY 4.0).
[Fox attribution](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/Fox)

The head is cropped from the MakeHuman neutral base mesh (CC0).
[MakeHuman asset license](https://github.com/makehumancommunity/makehuman/blob/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/LICENSE.ASSETS.md)

```sh
python3 bench/render-benchmark/run.py prepare --corpus "$bench/corpus" --scene Fox
"$bench/organic-venv/bin/pip" install Pillow
"$bench/organic-venv/bin/python" bench/render-benchmark/foxgroom.py \
  --source "$bench/corpus/Fox/glTF-Binary/Fox.glb" --output "$bench/fox"

curl --fail --location --output "$bench/MakeHuman-base.obj" \
  https://raw.githubusercontent.com/makehumancommunity/makehuman/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/3dobjs/base.obj
"$bench/organic-venv/bin/python" bench/render-benchmark/humanhead.py \
  --source "$bench/MakeHuman-base.obj" --output "$bench/human/HumanHead.usda"

"$bench/after/prismbench" "$bench/fox/FoxGroom.usda" "$bench/fox.png" 640 400 2 \
  -target 0 0 0 -distance 2.45 -radius 1 -yaw 57 -pitch 15 -fov 38 \
  -sky 0.18 0.23 0.32 -sun 0.53 0.73 0.43 3.2 2.9 2.55 -samples 4
"$bench/after/prismbench" "$bench/human/HumanHead.usda" "$bench/head.png" 480 500 2 \
  -target 0 0 0 -distance 0.55 -radius 0.16 -yaw 18 -pitch 7 -fov 32 \
  -sky 0.18 0.23 0.32 -sun -0.57 0.58 0.57 3.2 2.9 2.55 -samples 4
```
