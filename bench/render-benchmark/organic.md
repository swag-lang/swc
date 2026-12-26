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

## Fur highlights and the rim-light timing

The fiber shader now projects the emitter's angular size onto the cross section
and widens the transmitted and internally reflected lobes. Roughness adds the
azimuthal variance above the fit at roughness 0.5. Scaling the peak by the inverse
width approximately preserves each lobe's energy. Each lobe still uses one
exponential.

The full Mitsuba reference and camera are the same as above. The lamp-only
comparison uses Prism's `.direct.pam` and a Mitsuba render with `sky`, `skin`,
`hair` and `hair_base` removed from `reference_scene`. It keeps the fur, its
support and scattering between them. The 135 × 148 crop starts at (306, 43)
in both engines, with 512 samples per pixel in Mitsuba. The table gives the
fur scores before and after the azimuth change.

| Lighting | Lamp-only RGB MAE | Lamp-only SSIM | Full RGB MAE | Full SSIM |
| --- | ---: | ---: | ---: | ---: |
| Front | 0.0580 → 0.0495 | 0.615 → 0.734 | 0.0791 → 0.0786 | 0.818 → 0.843 |
| Rim | 0.0192 → 0.0159 | 0.795 → 0.835 | 0.0724 → 0.0710 | 0.851 → 0.856 |

Front lamp-only median display luma moves from 0.056 to 0.108, against 0.121
in Mitsuba. The 95th percentile stays at 0.405 against 0.283. A render that
marks the support with emissive green puts 98% of the brightest 5% of pixels
on that support. With forced local shadow tiles of 512, 1024 and 2048 texels,
the front lamp-only 95th percentile is 0.405, 0.413 and 0.412 respectively.
A zero normal offset at the original resolution gives 0.400. Removing the
strands in both engines still leaves the 95th percentile of the identified
support pixels at 0.467 in Prism and 0.315 in Mitsuba. Switching the isolated
Mitsuba support from rough plastic to Lambertian diffuse gives 0.431 at the
same base color. The comparison is sensitive to the support's scattering
model. The full fur retains a positive RGB bias. Skin scores match the previous
render. Hair's full RGB MAE moves from 0.0446 to 0.0436 in front and from
0.0430 to 0.0441 at the rim.

The previous rim-light slowdown did not repeat on lavapipe. At 480 × 225,
the same two executables as above ran for 36 timed frames in ABBA/BAAB order
with two rasterizer threads. The median of four run medians goes from 334 to
322 ms for the frame and from 105 to 101 ms for forward shading. The corrected
`-shadows false` toggle removes the shadow pass. In a separate ABBA comparison
with 30 timed frames per run, the rim frame median moves from 371 to 232 ms
with shadows disabled. The shadow pass alone accounts for 160 ms with shadows.

The azimuth change ran in a separate ABBA comparison with 30 timed frames per
run. Each value is the median of two run medians on the same lavapipe setup.

| Lighting | Frame before → after | Forward before → after | Shadow before → after |
| --- | ---: | ---: | ---: |
| Front | 286 → 265 ms | 102 → 97 ms | 102 → 94 ms |
| Rim | 360 → 323 ms | 111 → 94 ms | 162 → 148 ms |

The unchanged shadow pass and, at the rim, the depth pass also run faster in
this sample. Another interleaved comparison at the rim with shadows off used
24 timed frames per run. Its frame median goes from 199 to 232 ms, forward from
107 to 125 ms and depth from 81 to 94 ms. The unchanged passes vary along with
forward shading. These software rasterizer runs do not establish a speed change
from the azimuth correction. GLSL and Swag frames differ by at most 1/255 per
RGB channel on these two rigs.

## Small anatomical fixtures

The same benchmark driver also renders two compact inspection scenes. The fox
keeps the original textured mesh in its rest pose and adds 2,500 tapered strands
whose colors come from the texture. The MakeHuman head isolates the neutral
face and neck with millimeter-scale scattering lengths. These scenes exercise
the shape and material together. The controlled path-traced scores above use
the synthetic sphere and grooms.
The default fox expands to 110,576 triangles. The full head uses 33,432
triangles. Its generated layer is 365 KiB in USD crate form.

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
## Corneal refraction

The head fixture uses a curved transmissive cornea, a matte pupil, a colored
iris and a sclera joined around the limbus. The detailed globe, iris, pupil
and cornea use 9,696 triangles per eye. The [mounted face comparison](face-contact.md)
adds lashes and lower tear menisci to the existing MakeHuman eyelids.
`prism:refractionPlane` places the receiving plane at the iris in the cornea's
local coordinates. The renderer reuses the scene color it already captures for
transmission. The plane changes the refracted path length in the shader.

The original `eye_reference.py` fixture isolated one eye from the compact
head. The fixed path and the planar path used the same scene, material
properties and renderer. Mitsuba
3.7.1 traces a curved rough dielectric boundary over the iris and pupil. The
scores cover the complete image for SSIM and the projected cornea for mean
absolute RGB error. Both cameras render 224 × 224 with 512 samples per pixel in the
reference.

| View | Cornea RGB MAE, fixed → plane | Full SSIM, fixed → plane |
| --- | ---: | ---: |
| Front | 0.0853 → 0.0644 | 0.873 → 0.903 |
| Oblique, 30° | 0.0786 → 0.0626 | 0.909 → 0.931 |

The full GLSL and Swag frames differ by at most one 8-bit level per RGB channel
on lavapipe. With the sky disabled, the oblique image reaches a two-level
maximum in three color channels.

On lavapipe with LLVM 19.1.7 and two rasterizer threads, each mode ran four
times in ABBA/BAAB order at 48 timed frames per run. The same Release executable
used GLSL with the same render passes in both modes. These are medians of the
run medians in milliseconds.

| View | Frame, fixed → plane | Transparency, fixed → plane |
| --- | ---: | ---: |
| Front | 32.47 → 29.45 | 7.42 → 6.99 |
| Oblique, 30° | 29.28 → 31.01 | 6.53 → 6.80 |

The opaque pass varies in the same direction in each view. These software
runs do not isolate the cost of the plane intersection on GPU hardware.

```sh
"$bench/organic-venv/bin/python" bench/render-benchmark/eye_reference.py \
  --output "$bench/eyes" --driver "$bench/out/prismbench" --mode fixed --label fixed
"$bench/organic-venv/bin/python" bench/render-benchmark/eye_reference.py \
  --output "$bench/eyes" --driver "$bench/out/prismbench" --mode planar --label planar
```

The [magnified eye benchmark](eye-rendering.md) uses more detailed geometry,
reports the residual at the limbus, and relates Prism's optics to the
rendering paths used in production.

## Front and rim timing check

Two repeated GLSL runs used the 480 × 225 scene with one sample per pixel,
41 frames per view and two lavapipe rasterizer threads. The values in
milliseconds average the medians of both runs.

| View | GPU timeline | Shadow pass | Forward pass |
| --- | ---: | ---: | ---: |
| Front | 300.1 | 102.2 | 114.0 |
| Rim | 359.3 | 158.1 | 118.0 |

The shadow pass accounts for most of the additional time in this rim view.
In the front view the fur has a positive display bias of 0.0399 vs Mitsuba,
with a 0.0786 mean error. A trial that increased fiber absorption for
oblique TT and TRT paths changed the hair and fur errors by at most 0.0002.
It was discarded. These are software Vulkan timings.

## Detail of static fiber splines

The USD importer budgets longitudinal steps from the curvature of an open
uniform cubic B-spline when its fiber material and constant strand width
allow it. It keeps the tube cross section and every strand selected by the
existing density budget. The maximum second derivative along a span bounds
the centerline error, with one eighth of the authored radius as the target
when fewer samples are used. Animated curves and curves with authored
varying widths, ribbon normals or texture coordinates keep fixed sampling.

On the synthetic groom, the imported scene drops from 1,046,960 to 508,880
triangles. At 480 × 225 on Swag Vulkan llvmpipe with two rasterizer threads,
the two Release builds use the same camera and light and alternate in
ABBA/BAAB order. Each cell is the median of four 20-frame run medians.

| Lighting | GPU timeline | Shadow pass | Forward pass |
| --- | ---: | ---: | ---: |
| Front | 496.16 → 276.69 ms | 160.99 → 88.73 ms | 191.78 → 115.74 ms |
| Rim | 433.35 → 247.54 ms | 186.78 → 102.97 ms | 141.46 → 92.62 ms |

Against the same 512-sample Mitsuba reference the hair and fur RGB errors
move by less than 0.0001 in both views. The 2,500-strand fox uses linear
curves and stays at 110,576 triangles. Its images match byte for byte.

A separate direct-light comparison uses the same camera and emitter positions,
with black, non-reflecting support spheres in both engines and no sky.
The 1,024-sample Mitsuba run separates the highlight from the support
material. Front-lit fur still reaches 0.223 display luma at the 95th
percentile of the common groom mask, against 0.168 in Mitsuba. Its mean RGB
bias is +0.0141, with 0.0080 mean RGB difference between independent halves
of the reference. Rim-lit fur reaches 0.166 against 0.159. Front-lit hair
reaches 0.109 against 0.134. The mask requires both engines to exceed 0.02 in
at least one display RGB channel within each groom crop. The front fur
highlight differs even with the support's reflection removed.

## Skin shadow edge

`skin_shadow.py` generates two tiny scenes with identical skin, lighting and
camera. One adds a small caster between the sphere and the lamp. The
comparison divides the scene-linear blocked radiance by the unblocked
radiance after two binomial smoothing passes. This suppresses Monte Carlo
outliers and avoids mixing the shadows with tone mapping and unrelated color
differences. The mask excludes the sphere silhouette and visible caster.
Mitsuba writes two independent sample halves to measure reference variance.

```sh
python3 bench/render-benchmark/skin_shadow.py --output "$bench/skin-shadow" \
  --driver "$bench/out/prismbench" --size 192 --spp 2048 --label prism
```

Over 3,172 penumbra pixels, Prism's RGB ratio MAE is 0.1965, 0.1850 and
0.1771. The reference halves differ by 0.0384, 0.0369 and 0.0432. A trial that
widened the shadow filter with a material-dependent footprint moved each
channel's error by less than 0.0002. The shader change was discarded. The
shadow test exposes a larger transport deficit than that trial can correct.

## Stylized portrait

The [woodland portrait](stylized-portrait.md) puts the skin, fibers and eye
materials on two original stylized busts under the same rig in Prism and
Mitsuba.
