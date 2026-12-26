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
