# Prism render benchmark

The harness renders a ladder of published 3D scenes with Prism and with a reference renderer, the
Khronos glTF Sample Viewer, from the same camera, at the same size and under the same lighting
settings. It scores each Prism frame against the reference with PSNR, SSIM, NVIDIA FLIP and the
silhouette IoU, and records import, first-frame and steady-frame times. It measures where Prism
stands and whether a change moves it forward. The roadmap that this ladder measures is
std.prism.018 to std.prism.026 in [backlog/std.prism.md](../../backlog/std.prism.md).

## Corpus

`scenes.json` pins 90 scenes of the Khronos
[glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) repository to one commit,
with the SHA-256 of every file, their licences, the glTF extensions they use and require, and the
thumbnail published with each model. Scenes are grouped in tiers, from the simplest to the most
demanding:

| Tier | Contents |
| --- | --- |
| `conformance` | Core-specification test models with known correct output. |
| `assets` | Single textured PBR assets, the common yardstick of real-time viewers. |
| `animation` | Skinning, morph targets and keyframe interpolation. |
| `materials` | Clearcoat, sheen, transmission, volume, iridescence, anisotropy, specular. |
| `lighting` | Punctual lights and scenes whose look depends on lighting. |
| `showcase` | Complete production scenes: many materials, textures and draw calls. |
| `streaming` | Draco, meshopt, quantized and KTX2 BasisU variants, instancing, many nodes. |

The scenes are not part of this repository. `run.py prepare` downloads them into an external
corpus directory and checks every file against its pinned digest. Their licences, recorded per
scene, include CC0, CC BY and CC BY-NC; keep the corpus for local measurement.

## Build and run

Run these commands from the repository root with a Release Linux compiler built from the
checkout, Node.js, and Playwright with its Chromium. Keep the executable, the corpus, the
reference cache and the reports in external directories.

```sh
export SWAG_PATH="$PWD/bin"
compiler=/absolute/path/to/swc
bench=$(mktemp -d)
"$compiler" build -d "$PWD/tools/render-benchmark/src" \
  --module-file "$PWD/tools/render-benchmark/module.swg" -n prismbench -bc release \
  --out-dir "$bench/out" --work-dir "$bench/work"
python3 tools/render-benchmark/run.py prepare --corpus "$bench/corpus"
python3 tools/render-benchmark/run.py run --corpus "$bench/corpus" --cache "$bench/cache" \
  --driver "$bench/out/prismbench" --output "$bench/report"
```

Repeat `--tier name` or `--scene name` to select scenes. `--width`, `--height` and `--frames`
set the frame size and the number of steady frames measured after the first. `run` first renders
the reference images missing from the cache, then measures Prism scene by scene; without
`--cache` it only measures. `run.py reference --corpus ... --cache ...` fills the cache alone.

The output directory receives, per scene, the Prism frame (`<scene>.<variant>.png`), the
reference frame (`.reference.png`) and the FLIP error map (`.flip.png`), their thumbnails,
`results.json` and `report.html`. The report has one table per tier, sortable by any metric or
time, with the three thumbnails of each scene, the reason a scene failed (such as a required
extension Prism does not read), and a summary per tier.

Each scene of `results.json` also carries the `profile` that `prismbench` prints from
`Prism.View.frameStats` after its steady frames: the median and 95th percentile of the frame, CPU,
GPU and critical path times, of each GPU pass timed by timestamp queries, and of each CPU job of
the frame (a job of another is named `parent/job`), in milliseconds over the recent frames, and
the totals of the last frame measured, whose passes add up to no more than its GPU time. The
report shows the GPU and CPU medians with the three costliest passes and frame jobs.

To judge a change, keep the `results.json` of a run before it and compare:

```sh
python3 tools/render-benchmark/run.py compare before/results.json after/results.json
```

`compare` prints each scene that stopped rendering, whose FLIP rose by more than `--flip`
(0.01) or its covered FLIP by more than `--flip-covered` (0.02), whose SSIM, PSNR or IoU fell by more than `--ssim` (0.01), `--psnr` (0.5 dB) or `--iou`
(0.005), or whose import, first-frame or median frame time rose by more than `--time` (15 %) and
`--time-floor` (1 ms). It exits with 1 when any scene regressed; `--improvements` also lists the
scenes that improved. Compare only results from the same machine, image size and manifest; it
says so when the two runs gave Prism different options. Results without a metric, such as runs
older than the covered FLIP, are compared on the metrics both have.

The tests of the metrics run with `python3 tools/render-benchmark/test_benchimage.py`.

## Camera

The camera is part of the manifest: the top-level `camera` entry gives the default, and a scene's
own `camera` entry overrides any of its keys. `run.py` resolves it to explicit numbers, records
them in `results.json`, and gives the same numbers to both renderers.

| Key | Default | Meaning |
| --- | --- | --- |
| `fit` | `bounds` | Target the center of the world-space box of the default scene's meshes and frame the sphere through its corners. |
| `margin` | 1.1 | Distance factor of the fit, as `Prism.OrbitCamera.fit`. |
| `yaw` | -30 | Degrees around the world Y axis from the glTF front view, which looks along -Z. |
| `pitch` | 15 | Degrees above the horizon, within ±89. |
| `verticalFov` | 45 | Vertical field of view in degrees. |
| `target`, `radius` | | Replace the fit: the point looked at and the radius of what is shown. |
| `distance` | | Replaces the fitted distance. |

The box comes from the accessor bounds of the mesh positions (dequantized when normalized) and
the instances of `EXT_mesh_gpu_instancing`, under the default scene's node transforms; skins and
morph targets do not move it. The eye is `target + distance * (cos pitch sin yaw, sin pitch,
cos pitch cos yaw)` with Y up, the depth range runs from `max(distance - 2 radius, far / 1000)`
to `far = distance + 2 radius`, and the aspect ratio is the image's. `prismbench` receives
`-target x y z -distance d -radius r -yaw y -pitch p -fov f` and sets the public fields of
`Prism.OrbitCamera`; the reference receives the eye, the target and the planes.

`parity` lists scenes whose silhouette must overlay: the run checks that their IoU between the two
renderers reaches `minimumIoU` and prints `camera parity` lines. OrientationTest, whose arrows
point along each axis, is the witness.

## Reference renderer

The `reference` entry of the manifest pins the reference renderer, and every setting listed here
is part of the cache key:

| Setting | Value |
| --- | --- |
| Engine | `@khronosgroup/gltf-viewer` 1.2.0, the engine of the Khronos glTF Sample Viewer, and `gl-matrix` 3.4.4, both from registry.npmjs.org, checked against their npm integrity hashes. |
| Browser | Playwright's Chromium, headless, WebGL 2 on SwiftShader without a GPU. The version and the WebGL renderer string are recorded with each image and in the report. |
| Environment | `Cannon_Exterior.hdr` of the low-resolution branch of KhronosGroup/glTF-Sample-Environments at commit 3a030b54, SHA-256 pinned, rotated 90 degrees (the viewer's default, front face +Z), intensity 1, not drawn behind the scene. |
| BRDF table | `lut_sheen_E.png` of KhronosGroup/glTF-Sample-Renderer at tag v1.1.0, SHA-256 pinned (the npm package does not ship it). |
| Lights | Image-based lighting on; the scene's `KHR_lights_punctual` lights on; no default directional lights. |
| Tone mapping | Khronos PBR Neutral, exposure 1, then a 2.2 gamma encoding, as the viewer does. |
| Output | Floating-point main framebuffer, 4x MSAA, RGB8 read back from the canvas. |
| Animation | The animations the viewer selects (all that do not target the same property), at time 0. Prism poses the same clips at time 0. |
| Materials | Every material extension the viewer implements enabled; the default variant of `KHR_materials_variants`. |

The viewer clears to a display color and writes it unchanged where nothing covers it, so the
reference is rendered over black and over white: the frame over black is the premultiplied color,
and their difference is the coverage. One browser page renders up to 12 scenes in turn, because
its first frame prefilters the environment and compiles the shaders, which takes about a minute on
SwiftShader; the images do not depend on that order. The cache keeps both per scene under
`<cache>/images/<key>/` as soon as the scene is rendered, with a `meta.json` naming the scene, the
camera, the browser, the WebGL renderer and the rendering time. The key is the SHA-256 of the scene's name, variant and file digests, the
resolved camera, the image size, the whole `reference` entry and the sources of
`reference/page.html` and `reference/render.cjs`; changing any of them renders the scene again.

Prism renders the same scene over black, then once more over white, and its color and coverage
come from the two frames in the same way: a transmissive surface shows the background it
refracts in both renderers, and the part of the background that shows counts as uncovered. Both frames are composited over the manifest's
`background` display color, `(0.05, 0.05, 0.06)`, before scoring.

## Prism settings

`run.py` gives `prismbench` the reference's lighting, translated from the `reference` settings of
the manifest and recorded under `prism` in `results.json`:

| Option | Value |
| --- | --- |
| `-environment` | The pinned `Cannon_Exterior.hdr` from the reference cache, baked by `Prism.Renderer.setEnvironment` with the Sample Viewer's defaults (`Prism.EnvironmentOptions`). Without `--cache`, Prism lights with its own studio. |
| `-environment-intensity` | `iblIntensity`. |
| `-environment-rotation` | The opposite of `environmentRotation`, -90 degrees. The Sample Viewer turns the lookup direction by its angle; Prism turns the environment. Measured on MetalRoughSpheres and DamagedHelmet with the reference rendered at 0 and at 90 degrees: Prism at 0 and -90 scores FLIP 0.008 to 0.009, every other quarter turn 0.027 or worse. |
| `-exposure`, `-tone-mapper` | `exposure` and `toneMap` (`PbrNeutral`, `Aces` or `Clamp`). |
| `-headlight` | 0: no camera-following light. |
| `-shadows` | `false`: the Sample Viewer draws no shadows. The scene's `KHR_lights_punctual` lights shade in both. |
| `-animation` | `FirstFrame`: the clips the viewer selects (each that drives no node property an earlier selected clip drives), at time 0; `Rest` draws the nodes as the file places them. |

`--prism-option=-shadows --prism-option=true` appends driver options after these, for an
experiment; the report names them. `--validation` runs Prism under the Khronos validation layer
(`SWAG_PRISM_VALIDATION=1`): a scene whose frames raised any validation message fails. Validation
costs time, so keep it for a correctness pass and measure times without it.

`prismbench` prints, besides the times `run.py` compares, `device_us` (opening the device and the
renderer), `environment_us` (decoding and baking the panorama, in a frame of its own before the
scene), and the scene's light, animation and posed clip counts.

## Metrics

`benchimage.py` implements the metrics with numpy only, on display (sRGB) values in [0, 1]:

- **FLIP**, the mean of the LDR FLIP error map of Andersson et al. (2020), for a 0.7 m wide 4K
  monitor seen from 0.7 m (67 pixels per degree). Lower is better; 0 means identical, 1 is the
  difference between pure green and pure blue. The tests check it against values computed by
  NVIDIA's `flip-evaluator` 1.6.0.1.
- **SSIM**, the mean structural similarity of Wang et al. (2004) on BT.601 luma, with an 11x11
  Gaussian window of sigma 1.5.
- **PSNR** in dB over the three channels, capped at 99 for identical images.
- **Covered FLIP**, the mean of the same map over the pixels either frame covers at all: the
  whole-frame mean counts the background both frames share, so it shrinks with the scene's size
  on screen, and this one does not.
- **IoU**, the intersection over union of the pixels at least half covered in each frame. A low
  IoU points at geometry, camera, skinning or culling; a high IoU with a high FLIP points at
  shading.

Without a GPU, Prism's Vulkan runs on lavapipe and WebGL on SwiftShader: such times rank changes
on the same machine and say nothing about real hardware. Each frame time includes reading the
image back to the CPU.
