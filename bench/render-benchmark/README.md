# Prism render benchmark

For the archived comparison of Prism, a reference engine and Cycles with fixed cameras and inputs,
see the [quality replay protocol](reports/quality-replay.md).

See [hairstyle motion and optical references](groom/README.md) for animated USD grooms and path-traced hair comparisons.

The harness renders a ladder of published 3D scenes with Prism and with a reference renderer, the
Khronos glTF Sample Viewer, from the same camera, at the same size and under the same lighting
settings. It scores each Prism frame against the reference with PSNR, SSIM, NVIDIA FLIP and the
silhouette IoU, and records import, first-frame and steady-frame times. It measures where Prism
stands and whether a change moves it forward. The benchmark roadmap covers reference
scenes, image comparisons and renderer validation.
[Prism validation backlog](../../backlog/std.prism.validation.md#stdprismvalidation001--measure-prism-against-a-ladder-of-reference-scenes-and-other-engines)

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

### External scenes

- **Amazon Lumberyard Bistro exterior (CC BY 4.0).** Trillion3D publishes a self-contained
  Blender conversion with 405 embedded textures at their source resolution (1,100,856,892 bytes).
  [Download the GLB](https://github.com/pasquelin/Trillion3D-site/releases/download/scenes-orca-1/bistro-exterior.glb) ·
  [Release and licence](https://github.com/pasquelin/Trillion3D-site/releases/tag/scenes-orca-1)
- **Original Amazon Lumberyard scene.** NVIDIA's `Bistro_v5_2.zip` contains
  `Bistro_v5_2/BistroExterior.fbx` and its source textures for a new GLB export.
  [NVIDIA ORCA catalog](https://developer.nvidia.com/orca/amazon-lumberyard-bistro) ·
  [Download the source ZIP](https://developer.nvidia.com/bistro)

The public Bistro renders below use different cameras, lighting, and asset conversions.

- Bevy Solari, daylight at the Le Petit Coin corner.
  [Render](https://raw.githubusercontent.com/bevyengine/bevy-website/55d698a34d6f325885f5998667b3402d93acd55f/content/news/2026-06-19-bevy-0.19/solari.jpg) ·
  [Bevy 0.19 release notes](https://bevy.org/news/bevy-0-19/#solari-improvements)
- Harfang 3D, looking out from the shaded arcade.
  [Render](https://raw.githubusercontent.com/harfang3d/image-storage/main/portfolio/3.1.1/cafe_exterior_aaa_2.png) ·
  [Harfang 3D showcase](https://github.com/harfang3d/harfang3d/blob/abc8fc5de961bb2e33cb26d96ad571d177fef0d6/readme.md)
- MSU Graphics Group, street-level view of Le Petit Coin with illuminated lamps.
  [Render](https://raw.githubusercontent.com/msu-graphics-group/scenes/1cf3157bbc6c19cff8bd9cec1bebe320e21559f3/04_orca/screenshots/bistro_exterior.jpeg) ·
  [Scene catalog](https://github.com/msu-graphics-group/scenes/tree/1cf3157bbc6c19cff8bd9cec1bebe320e21559f3)
- Trillion3D, street-level camera and daylight setup for the published conversion.
  [Example source with camera and lighting](https://github.com/pasquelin/Trillion3D-site/blob/13c027fc5bf041c5d0cd91fe75b1a8af865eb627/site/examples/a-walk-down-the-bistro-street.html)

Use the Solari Bistro image as a quality target for real-time ray-traced direct and indirect
lighting. A matched comparison needs the same conversion, camera, environment, and sun. Solari
also ships an offline reference mode for validation, and its official demo makes selected glass
materials opaque. Use a separate material comparison for glass and layered transparency.
[Bevy 0.19 Solari demo](https://github.com/bevyengine/bevy/blob/v0.19.0/examples/3d/solari.rs)

The pinned Trillion3D GLB assigns full-strength occlusion textures to 131 materials, all with
a zero red channel. This makes the original file a useful test of whether traced indirect light
can reach a material whose occlusion map blocks the environment fallback.
It also gives 125 of its 132 materials the same spatially constant roughness of about 0.741.
Use the material references below when judging more varied glossy and fabric responses.
[glTF occlusion semantics](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#additional-textures-occlusion)

The 986 MB measurement used the workstation's `amazon-lumberyard-bistro-exterior.glb`.
To reuse that input, transfer it to a directory outside the Cloud checkout and set `scene`
to its absolute path.
[Prism shadow backlog](../../backlog/std.prism.shadows.md#stdprismshadows006--make-the-cost-of-the-virtual-shadow-pages-follow-what-moves)

The FBX2glTF exterior stores the foliage cutouts in the base color alpha channel but marks
the leaf cards opaque. For visual comparisons, produce a separate copy and load that same
copy in each renderer. Keep the original for performance comparisons because masked,
double-sided geometry changes the rendering workload.

```sh
python3 bench/render-benchmark/bistro_foliage.py "$scene" "$bench/bistro-foliage.glb"
```

The tool expects the six named foliage materials from this export. It sets their alpha mode
to `MASK` with a cutoff of 0.5 and enables both sides. It preserves the binary payload and
refuses to overwrite a file. For a new run with the Trillion3D export, download it into the
external benchmark directory and verify its digest.

```sh
scene="$bench/bistro-exterior.glb"
curl --fail --location --remove-on-error \
  --output "$scene" \
  https://github.com/pasquelin/Trillion3D-site/releases/download/scenes-orca-1/bistro-exterior.glb &&
printf '%s  %s\n' cd520e4a2f963d7b4c1fe6313e106d012080c166ee5817c924159c5e829218d2 "$scene" |
  sha256sum --check
```

With `prismbench` built as shown in [Build and run](#build-and-run), pass the selected file
directly to Prism. Record the input's SHA-256 with any results you plan to compare.

```sh
"$bench/out/prismbench" "$scene" "$bench/bistro-exterior.png" 960 540 48
```

For a fixed street-level comparison with diffuse GI, give the loading measure a linear RGB sky,
a sun direction and RGB irradiance, and the same camera for each run. Keep the streamed texture
budget fixed and use `-settle-frames` to accumulate GI after full detail. These extra frames are
reported separately from `frames_to_full`.

```sh
"$bench/out/prismbench" "$scene" "$bench/bistro-daylight.png" 768 432 0 \
  -load Streamed -samples 1 -shadows true \
  -target 0 2.2 0 -distance 20.00225 -radius 110 -yaw 0 -pitch -0.85937 -fov 40 \
  -sky 0.32 0.46 0.73 -sun -0.608761429 0.745467204 0.271375111 6.54 5.90 4.86 \
  -gi true -gi-cascades 4 -gi-budget 131072 -probe-ray-queries true -settle-frames 48
```

`-probe-ray-queries true` requests GPU ray queries for the probes on supported devices.
For a panorama, pass `-environment /absolute/path/to/sky.hdr` in place of `-sky`.
With `-screen-space true`, use `-screen-diffuse false` or `-screen-reflections false` to
remove one contribution at a time while keeping temporal anti-aliasing and the probe setup.
`-traced-reflections` independently selects the reflections traced through scene geometry.
`-traced-shadows true` traces the brightest sun's shadow in frames that trace the scene, with
`-traced-shadow-rays` rays per pixel and `-traced-shadow-half true` for half resolution. The
direct frames of `gi-run` turn screen-space lighting off; `-direct-screen-shadows true` keeps
its shadow passes there so traced or contact shadows reach the direct score. `-fog true` adds
the volumetric fog to a rig's full frames, which brings back the cascades of a traced sun.

`-scene-lights false` turns off the lights of the scene's file, so that the rig of the command line
is the only one. Pass it when the reference renderer drops them too.

`-motion Turn`, `Travel` or `Clip` measures a moving camera after the settled frames: the GPU time
of each pass while it moves and once it stops. `-motion-frames`, `-motion-yaw` and `-motion-travel`
set its path, and `-clip` the animation clip a `Clip` follows.

Run the [GI camera motion campaign](motion.md) to compare a candidate with a reference
across the fixtures, including motion error, flicker, recovery, local bands and GPU time.
The same runner accepts the external comparison inputs and optional local scenes.

For coverage beyond the terrace, keep the same lights and radius and substitute either camera
below. The oblique view includes the storefront windows and the side street. The elevated view
shows the roofs, sunlit façades and shadowed streets.

| View | `-target` | `-distance` | `-yaw` | `-pitch` | `-fov` |
|---|---|---:|---:|---:|---:|
| Oblique street | `0 3 -5` | `17.822458` | `-51.842773` | `-2.572711` | `46` |
| Elevated overview | `12 5 -2` | `92.563492` | `-41.877870` | `32.695197` | `50` |

## Modern material references

These self-contained GLBs from the Khronos sample collection exercise material effects that are
easy to miss in a large scene. Keep the downloads in the external benchmark directory. The public
images show each effect under its authors' lighting and camera. Use a matched camera and rig when
measuring errors against a path tracer.

For a real-time material comparison, render the same GLB in Babylon.js with the same camera,
sky radiance, directional lighting, and output tone curve. Use the chess set for tinted volumes,
the lamp for anisotropy and clearcoat, and the sofa for sheen. Compare transmitted radiance and
the position of refracted edges on isolated fixtures before judging a full scene. A software
WebGL capture exercises the renderer's material path. Measure frame rate on a GPU.

| Asset | What to compare | Links |
| --- | --- | --- |
| A Beautiful Game | Colored transmission through thick glass and reflections on the chess pieces and board | [GLB][game-glb] · [Babylon.js render][game-image] · [Asset notes and attribution][game-notes] |
| Anisotropy Barn Lamp | Brushing direction on the metal, clearcoat and the bulb's glass | [GLB][lamp-glb] · [Khronos Sample Viewer render][lamp-image] · [Asset notes and attribution][lamp-notes] |
| Glam Velvet Sofa | Grazing-angle sheen, fabric normals and the effect of the authored lights | [GLB][sofa-glb] · [Babylon.js render][sofa-image] · [Asset notes and attribution][sofa-notes] |
| Chronograph Watch | Fine dial markings and polished hands under a thin glass cover | [GLB][watch-glb] · [Public render][watch-image] · [Asset notes and attribution][watch-notes] |
| Dispersion Test | Lateral color separation at several indices of refraction and dispersion strengths | [GLB][dispersion-glb] · [Asset notes][dispersion-notes] |
| Dragon Dispersion | Dispersion through a tinted volume with a thickness map | [GLB][dragon-dispersion-glb] · [Asset notes][dragon-dispersion-notes] |

[game-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ABeautifulGame/glTF-Binary/ABeautifulGame.glb
[game-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ABeautifulGame/screenshot/screenshot-babylonjs.jpg
[game-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ABeautifulGame
[lamp-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/AnisotropyBarnLamp/glTF-Binary/AnisotropyBarnLamp.glb
[lamp-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/AnisotropyBarnLamp/screenshot/screenshot_Large.jpg
[lamp-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/AnisotropyBarnLamp
[sofa-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlamVelvetSofa/glTF-Binary/GlamVelvetSofa.glb
[sofa-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlamVelvetSofa/screenshot/screenshot_large.jpg
[sofa-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlamVelvetSofa
[watch-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ChronographWatch/glTF-Binary/ChronographWatch.glb
[watch-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ChronographWatch/screenshot/screenshot.jpg
[watch-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ChronographWatch
[dispersion-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/DispersionTest/glTF-Binary/DispersionTest.glb
[dispersion-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/DispersionTest
[dragon-dispersion-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/DragonDispersion/glTF-Binary/DragonDispersion.glb
[dragon-dispersion-notes]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/DragonDispersion

## Forward transparency

[Vitrine](../../../filesamples/samples/scene3d/Prism/ComparisonInputs/ImportedScenes/transparency-vitrine.glb)
assembles five public models behind overlapping clear and tinted glass, translucent film
and a reflective metal frame. Three orbit views exercise intersections between independently
placed props and windows. The table below credits the original models.

| Model in Vitrine | Source and reference |
| --- | --- |
| A Beautiful Game | [GLB][game-glb] · [Babylon.js render][game-image] |
| Commercial Refrigerator | [GLB][fridge-glb] · [Khronos render][fridge-image] |
| Stained Glass Lamp | [glTF and textures][stained-source] · [Babylon.js render][stained-image] · [Photograph and render][stained-photo] |
| Glass Vase Flowers | [GLB][vase-glb] · [Reference render][vase-image] |
| Glass Hurricane Candle Holder | [GLB][candle-glb] · [Reference render][candle-image] |

[fridge-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/CommercialRefrigerator/glTF-Binary/CommercialRefrigerator.glb
[fridge-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/CommercialRefrigerator/screenshot/screenshot_Large.jpg
[stained-source]: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/StainedGlassLamp/glTF
[stained-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/StainedGlassLamp/screenshot/screenshot_large.jpg
[stained-photo]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/StainedGlassLamp/screenshot/photo_and_screenshot.jpg
[vase-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassVaseFlowers/glTF-Binary/GlassVaseFlowers.glb
[vase-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassVaseFlowers/screenshot/screenshot_large.jpg
[candle-glb]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassHurricaneCandleHolder/glTF-Binary/GlassHurricaneCandleHolder.glb
[candle-image]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Assets/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassHurricaneCandleHolder/screenshot/screenshot_large.jpg

The [lavapipe report](reports/lavapipe-clusters.md) keeps an earlier measure of mesh clusters,
GPU culling and the visibility buffer on this scene.

Run the fixture, which the `filesamples` folder beside the repository holds, from the repository root. Set `prismbench` to the Release
driver built below and `sky` to [Cannon_Exterior.hdr][vitrine-sky]. The GLB provides the
display enclosure, including the floor and rear wall. The panorama lights that enclosure
and fills the exposed background, as in the Cycles view.

~~~sh
bench=$(mktemp -d)
fixture=../filesamples/samples/scene3d/Prism/ComparisonInputs/ImportedScenes/transparency-vitrine.glb
for yaw in -28 0 28; do
  "$prismbench" "$fixture" "$bench/vitrine-$yaw.png" 768 480 28 \
    -target 0 1.05 0 -distance 3.8 -radius 3.1 -yaw "$yaw" -pitch 8 -fov 46 \
    -environment "$sky" -environment-rotation 0 -background-mode Environment -samples 1 \
    -screen-space true -screen-diffuse false -traced-reflections true \
    -gi true -gi-budget 32768 -gi-cascades 2
done
~~~

Use the probe-lit views for daylight comparisons, including the floor under the table.
Compare that patch to the nearby exposed floor using the same camera and sky. Repeat with
`-gi false` to see how much of the shadow screen-space occlusion can reproduce. Its horizon
search samples the camera's depth buffer and mainly adds contact shading. The probes trace the
scene geometry and account for the sky blocked by the tabletop, including when that floor is
seen through a pane. The raised-table test in
[`probeocclusion.swg`](../../std/modules/prism/tests/cases/integration/probeocclusion.swg)
checks this with a uniform sky and a tinted pane.
Set `-gi false` when measuring the transparency passes without the probe workload and
record that setting with the captures.

For Babylon.js use its glTF loader, a right-handed scene, vertical FOV, clip planes at
0.01 and 32, and PBR Neutral tone mapping at exposure 1. Babylon.js needs a quarter turn
on the HDR cube to match the panorama orientation in Prism and Cycles.

~~~js
const environment = new HDRCubeTexture(sky, scene, 128, false, true, false, true);
environment.rotationY = Math.PI / 2;
const skybox = scene.createDefaultSkybox(environment, true, 16, 0);
skybox.ignoreCameraMaxZ = false;
skybox.material.reflectionTexture.rotationY = environment.rotationY;
~~~

For Cycles use the HDR as the world environment at zero mapping rotation and convert
the camera from glTF coordinates `(x, y, z)` to Blender coordinates `(x, -z, y)`.
The Vitrine panes are single surfaces with glTF thickness values. The Blender importer
attaches volume absorption to those open meshes. In a Cycles control, closed shells at
the declared thicknesses of 12 and 18 mm transmit much more of the display. Use the
original Vitrine for transparency ordering and A Beautiful Game for attenuation through
closed glass.

Check the films behind the frontage, the lamp through both panes, the refrigerator door,
and the vase from each angle. The orbit checks whether the composition follows the
per-pixel order of surfaces from different objects.

[vitrine-sky]: https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Environments/3a030b54c2e4f0f4d469eec2f98f47398c9a2a30/Cannon_Exterior.hdr

## Build and run

Run these commands from the repository root with the Release compiler, Python 3.12 with NumPy,
Node.js, and Playwright with its Chromium. Keep the executable, the corpus, the reference cache
and the reports in external directories.

```sh
export SWAG_PATH="$PWD"
compiler="$PWD/tools/compiler/swc/.output/release/swc"
bench=$(mktemp -d)
"$compiler" build -d "$PWD/bench/render-benchmark/src" \
  --module-file "$PWD/bench/render-benchmark/module.swg" -n prismbench -bc release \
  --out-dir "$bench/out" --work-dir "$bench/work"
python3 bench/render-benchmark/run.py prepare --corpus "$bench/corpus"
python3 bench/render-benchmark/run.py run --corpus "$bench/corpus" --cache "$bench/cache" \
  --driver "$bench/out/prismbench" --output "$bench/report"
```

On Windows, use the checkout's Release compiler from PowerShell. Use absolute paths throughout
and leave the reference render cache available for subsequent captures.

```powershell
$root = (Get-Location).Path
$bench = Join-Path $env:TEMP ("prism-hardware-" + [guid]::NewGuid())
New-Item $bench -ItemType Directory | Out-Null
$env:SWAG_PATH = $root
$env:PLAYWRIGHT_BROWSERS_PATH = Join-Path $bench 'chromium'
npm.cmd install --prefix $bench playwright
$env:NODE_PATH = Join-Path $bench 'node_modules'
node (Join-Path $env:NODE_PATH 'playwright/cli.js') install chromium
& "$root/tools/compiler/swc/.output/release/swc.exe" build -d "$root/bench/render-benchmark/src" `
  --module-file "$root/bench/render-benchmark/module.swg" -n prismbench -bc release `
  --out-dir "$bench/out" --work-dir "$bench/work"
py -3.12 "$root/bench/render-benchmark/run.py" prepare --corpus "$bench/corpus"
py -3.12 "$root/bench/render-benchmark/run.py" run --corpus "$bench/corpus" `
  --cache "$bench/cache" --driver "$bench/out/prismbench.exe" --output "$bench/report" --frames 150
```

### Streamed jungle fixture

The [Prism jungle fixture](jungle/README.md) cooks a dense grove with full-geometry plants and
rocks, then crosses and revisits streamed world cells. It records
frame and pass timings, cell readiness, page turnover and residency, with an optional capture replay.

### Dense mesh scattering

`prismscatter` treats each mesh of a glTF or GLB as a prototype. It shares the file-backed geometry
across a field of deterministic placements, then optionally renders a path and saves the last image.
Use a file containing dense tree, rock and ground-cover meshes for a production-scale comparison.
The bench varies terrain height, density, yaw and scale. The render uses fixed resolution and disables
shadows and GI to focus on placement, culling and geometry cost.

```sh
export SWAG_PATH="$PWD"
"$compiler" build -d "$PWD/bench/render-benchmark/scatter" \
  --module-file "$PWD/bench/render-benchmark/module.swg" -n prismscatter -bc release \
  --out-dir "$bench/out" --work-dir "$bench/scatter-work"
"$bench/out/prismscatter" "$mesh_file" "$bench/native.png" -instances 1000000
"$bench/out/prismscatter" "$mesh_file" "$bench/gpu.png" \
  -instances 1000000 -gpu true -frames 120
```

With zero frames, the benchmark measures placement and extraction without writing an image.
The preparation record gives the requested count, cap, emitted count and throughput, along with
separate CPU timers for planning, device setup, submission, waits, mapping readbacks and building
transforms. With `-gpu true`, it also reports `sample_ns` from the device and the bytes transferred.
Use `-cell true` with zero frames to time cell conversion and hash the resulting records.
Set `-side` and `-density` to vary density at a fixed area. The placement hash checks that both
paths produce the same transforms. Compare runs with the same seed, file, driver and cache state.
The optional final image readback runs after all timed frames. Use `-capture false` for an
image-free timing run. The reported resident cluster count shows whether the dense meshes reached
the paged path. Frame timings from software Vulkan describe the software backend.

The local Crytek Sponza comparison input runs from the sibling filesamples corpus. From the
repository root, render its first authored camera after 48 steady frames:

```sh
"$bench/out/prismbench" "$PWD/../filesamples/samples/scene3d/crytek-sponza.glb" \
  "$bench/sponza-atrium.png" 800 450 48 -camera-index 0 -gi true -environment-intensity 0 -screen-space true
```

Use camera index 1 for the upper gallery. A zero environment intensity leaves the fixture's
sun and point lights as the sources of both direct and indirect light.

Use `-emissive-lights true` to run the ReSTIR pass on an emissive scene. Its timing appears as
`emissive lighting` in the profile. On a device that supports Vulkan ray queries, the renderer
builds the acceleration structures when it uploads the scene. The full rig capture includes
emissive lighting when requested, and the direct rig capture excludes its contribution.

For a quality sweep, repeat the same command with `-quality Low`, `-quality Medium`,
`-quality High` and `-quality UltraHigh`; `-quality Reference` renders the direct light with no
history. The benchmark starts from `Reference`, so `Custom` keeps the individual options as before. The preset applies after the individual quality options
and controls the render budgets, including probe rays, shadows and screen-space work. Omit
`-quality` (or use `-quality Custom`) to keep the individual options as written. Keep the camera,
resolution, lighting and frame count fixed when comparing times; compare each preset's image with
its own full-rate frame when evaluating a shading optimization.

For authored-scene and loading runs, `-render-scale 0.67` lowers the render size at a fixed
output size, subject to the preset's pixel budget. `-solar-hour 12` selects the procedural noon
sky, `-fog true` enables the preset's volumetric fog, and `-local-strength 0` disables the local
part of metered exposure. These controls apply after `-quality`.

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
report shows the GPU and CPU median and p95, with an expandable list of all passes and jobs.
Use at least 150 frames for steady comparisons so early shader compilation falls outside the
120-frame profiling window.

Use `-pipeline-statistics true` in `prismbench`, or
`--prism-option=-pipeline-statistics --prism-option=true` in `run.py run`, to record primitive and
shader invocation counts for each GPU pass of the last measured frame. The profile includes
`pipeline_statistics` when the device supplies these counters. The HTML report lists the same
counters by pass and queue for the last measured frame. The queries can affect pass times,
so leave them off for timing comparisons. Where the driver exposes a calibrated clock, the profile
also records `gpu_start_ns` on the CPU monotonic clock and `gpu_clock_deviation_ns`.

To judge a change, keep the `results.json` of a run before it and compare:

```sh
python3 bench/render-benchmark/run.py compare before/results.json after/results.json --passes
```

`compare` prints each scene that stopped rendering, whose FLIP rose by more than `--flip`
(0.01) or its covered FLIP by more than `--flip-covered` (0.02), whose SSIM, PSNR or IoU fell by more than `--ssim` (0.01), `--psnr` (0.5 dB) or `--iou`
(0.005), or whose import, first-frame or median frame time rose by more than `--time` (15 %) and
`--time-floor` (1 ms). It exits with 1 when any scene regressed; `--improvements` also lists the
scenes that improved. `--passes` applies the same time thresholds to the median and p95 of total
GPU time and each named pass present in both captures. For sub-millisecond passes, lower
`--time-floor` to match the run-to-run noise. Compare only results from the same machine, image
size and manifest. The comparison notes when the two runs gave Prism different options. Results without a metric, such as runs
older than the covered FLIP, are compared on the metrics both have. The image metrics of a scene
flagged with a reference defect (below) print as `flagged` lines, which neither regress nor improve;
`--include-reference-defects` judges them as any other. Its times are compared as usual.

The tests of the metrics run with `python3 bench/render-benchmark/test_benchimage.py`.

## Punctual-light cutoff

The scale driver can measure the CPU cluster list against an exhaustive sum of incident
illuminance. This isolates the cutoff from shading, tone mapping and exposure metering. The view
uses 1280 × 720 pixels and a vertical field of view of 90°, with a depth interval of 64.5–70 m.
The receiver lies on the axis at 65 m. The 1 cd lamps are either coincident at the eye or spread
over a 16 m square in its plane.

```sh
bench_root="$(pwd)"
bench_output=/path/to/benchmark-output
SWAG_PATH="$bench_root" "$bench_root/tools/compiler/swc/.output/release/swc" run \
  -d "$bench_root/bench/render-benchmark/scale" \
  --module-file "$bench_root/bench/render-benchmark/module.swg" -n prismscale -bc release \
  --work-dir "$bench_output/work" --out-dir "$bench_output/out" \
  --engine native --run-arg cutoff --run-arg 41
```

The last argument gives the number of exposure samples from 1 to 1.04. Each CSV row reports
the number of candidates in the receiver's cluster and the incident lux before exposure. The
reference includes inverse-square falloff and the receiver's incidence cosine.

With the old per-light cutoff, the largest step occurred between exposures 1.029
and 1.030 for both layouts. The cluster box can admit a lamp before its computed reach covers
the receiver's exact depth.

| Lamps | Coincident step (lux) | Spread step (lux) | Spread at exposure 1.04 (lux) | Spread reference (lux) |
|---:|---:|---:|---:|---:|
| 1 | 0.000237 | 0.000237 | 0.000237 | 0.000237 |
| 100 | 0.023669 | 0.014009 | 0.021013 | 0.023320 |
| 1,000 | 0.236686 | 0.130271 | 0.211094 | 0.233232 |
| 10,000 | 2.366864 | 1.351861 | 2.124122 | 2.331636 |

With an authored range of 64 m, all counts yield zero incident light at the receiver throughout
the sweep. The old per-light threshold missed 0.208 lux at exposure 1.04 for the spread of
10,000 lamps.

Dividing the exposed cutoff among unbounded sources leaves the single-lamp result unchanged.
For 100, 1,000 and 10,000 unbounded lamps, both layouts now match the exhaustive sum to all
eight printed decimals at every exposure. This requires shading all the lamps in the receiver's
cluster. The full view shares one list in these cases, so 10,000 lamps take 40,000 bytes for the
indices across the view. The authored-range control still gives zero throughout.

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

### Reference defects

A scene whose reference image is wrong through a known defect of the pinned reference names it
in its `referenceDefect` entry: a key of the manifest's top-level `referenceDefects`, which gives
the defective `package`, the `versions` that have the defect and a `description`. The defect
applies only while the `reference` entry pins one of those versions, so pinning a release that
fixes it scores the scene again with no other change. The scene still renders and scores, and its
result carries `reference_defect` (name and description); `run` prints `reference-defect=<name>`
on its line, the report shows the description beside the scene, and the tier means of the image
metrics leave the flagged scenes out (the summary's Flagged column counts them). Prism is never
changed to match a flagged reference. The entries live outside `reference`, so flagging a scene
does not change the cache key of any reference image.

| Defect | Scenes | Description |
| --- | --- | --- |
| `skinned-normals` | RiggedFigure, BrainStem (glTF-Binary and glTF-Meshopt), CesiumMan | `@khronosgroup/gltf-viewer` 1.2.0 skips the model matrix for a skinned position, as glTF requires, but still multiplies the skinned normal by the mesh node's normal matrix, so normals turn twice under a rotated parent of the skinned mesh. With skin and animation stripped, RiggedFigure scores FLIP 0.0039 against 0.022 skinned. |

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
scene), and the scene's light, animation and posed clip counts. The renderer keeps what it bakes
and cooks in its cook cache (`swag-prism/cache` under the temporary directory, see
`Prism.CookOptions`), under keys that hash the content of the sources: after the first run,
`environment_us` and `device_us` measure reading the panorama's cubes and the BRDF table back.
Delete that directory to measure a bake; a loading measure or a rig
can name another one with `-cache-directory`. With
`-load Streamed`, PNG and JPEG textures are cooked into it on the first run
(`prism-texture-*.swagpack`) and streamed by level from it afterwards. With `-defer-meshes` as
well, each streamed primitive is cooked there into levels of detail (`prism-mesh-*.swagpack`) on
the first run and streamed coarsest first afterwards. `-shared-cache` adds a shared tier, such as
a directory on a network share, searched after the local one and published to; `-cook-on-demand
false` uses the sources as they are when no tier holds their cook. The loading line counts the
cache's `cook_local_hits`, `cook_shared_hits`, `cook_misses` and the `sources_hashed` and
`source_bytes_hashed` a warm start avoids. `-farFactor` places the camera that many times farther
and `-meshLevelError` sets the pixels a drawn level's error may
cover, and the result line counts `drawn_triangles` and `mesh_resident_bytes`.
Prism automatically uses regional streaming for eligible dense primitives when the camera can
save enough triangles. The loading line reports `mesh_regions`, `mesh_resident_regions`, and
`mesh_drawn_regions`, the regional draws at full detail.

Measure the Sponza atrium with `-load Streamed -defer-meshes true -camera-index 0` to cover
the classic path across many small primitives. For regional draws on Vitrine, use the same
loading and mesh options with `-target -0.11 0.8 0.36 -distance 0.28 -radius 3 -pitch 72 -yaw 15
-mesh-level-error 0`. Use a fresh cook directory for a cold sample and reuse it for the warm
sample. Warm the shader cache separately for both cameras before timing.
With `-gi` as well, each streamed primitive is traced by the probes through its proxy level, whose
error `-gi-proxy-error` sets as a fraction of the finest probe spacing; the line reports `proxies`,
`proxy_bytes`, `traced_triangles`, `traced_bytes`, the batched `traced_updates` with their CPU time
`traced_update_us`, and `proxies_traced_us`, when the probes traced every primitive.
With `-defer-material-pipelines true`, the loading measure also prepares camera material
pipelines in the background, as `View` does. The device permits shader fallbacks in both modes.
The measure still uses synchronous `Renderer.render`, not `View`'s request and publication path.
`full_detail_us` describes image and mesh residency; it does not prove that every surface has its
final material. At that frame, `full_frame_pending_material_pipelines` counts material pipeline
jobs not yet published; `full_frame_prepared_pipelines` and `full_frame_adopted_pipelines` are
cumulative counts. The pending count excludes separately prepared native pipelines. After that
point the capture waits for prepared pipelines and redraws until two consecutive frames end with
no material jobs and add no prepared pipelines, so the second consumes the first frame's
publication. This extra work is part of `shaders_cooked_us`,
not `full_detail_us`. `capture_readback_us` measures from import until the saved image has been
read back, including any requested settle frames; missing or failed resources and visual coverage
still need to be checked separately.

Set `SWAG_PRISM_LOADING_TRACE=1` to print the mesh, region, loader, image and pipeline counters
for each loading frame. `stream_admission_blocked` samples whether the device can accept another
transfer at that point; it does not count saturation between samples. The `profile_frame`, CPU,
wait, GPU and streaming times come from the latest completed profiler frame, which can lag the
loading frame; `gpu_timed` says whether the GPU time is available. Printing changes the workload;
use this trace to diagnose convergence, not to compare timings.

For a cold texture comparison, use `-load Streamed` and a fresh `-cache-directory` for every
run. Reuse a warmed `-shader-cache` to separate texture cooking from shader compilation.
Prism selects the cooked format from material use. Opaque color-only textures can use BC1
when their mips meet the error limit. Normal-only textures use BC5 and a BC4 plane for Z when
the device samples both formats. Compare `full_detail_us`, `resident` and `peak_resident` for
time and resident texture payload bytes, including both normal planes. The loading line
reports `resident_bc1`, `resident_bc5` and `resident_bc7` as counts of streamed images.
Check that the run had no cook hits or shader compiles before using its timing.

A run on a machine with a GPU encodes the BC7 base level of an opaque texture on it when the measured
durations show it to be faster than the CPU. An existing CPU pack is reused first, and GPU results have a
separate cache key.
`-mesh-memory-budget` sets the MiB the streamed geometry may hold and the line reports
`mesh_peak_resident` over the orbit with `mesh_evicted` and `mesh_released`; `-mesh-fade`
(seconds, or frames with `-mesh-fade-frames true`) sets the crossfade between levels;
`-mesh-shadow-level-error` sets the shadow texels a caster level may cover, and `-sun` adds the
sun of a rig, so that `shadow_triangles` counts its casters. `-pop-factor` multiplies the level
error once full detail is reached, the camera still, and reports `pop_max_pixel` (largest change
of a pixel between two frames) and `pop_max_block` (of the mean of an 8x8 block) until the
levels settle. A `profile` line gives the frame and pass timings.

A loading measure opens the Vulkan device with the shader tiers it is given: `-shader-cache`
names its cache directory, whose `shaders` directory is the local tier of cooked shaders,
`-baked-shaders` the baked set (`tools/std/prism/shaders/bake-shaders.swgs` makes one), and
`-compile-shaders false` compiles nothing. Pointing `-baked-shaders` at an empty directory and
`-shader-cache` at a new one measures a cold start, the same cache again a warm start. After full
detail it draws frames until every pipeline drawn with its fallback has swapped its cooked shaders
in, so the saved frame is exact, and the result line adds `vulkan_device_us` (the device alone
within `device_us`), the `shader_compiles`, `blocking_compiles` (compiled while a frame waited),
`shaders_found`, `fallback_pipelines`, `swapped_pipelines` and `failed_cooks` of the run, the
same counters after the first frame (`first_frame_*`), and `shaders_cooked_us`, how long the
swaps still took after full detail. The scene and rig measures draw no fallback: their frames
are scored.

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

## Terrain fixtures

The [terrain fixtures](terrain/README.md) render a streamed alpine basin and an incised plateau
from wide and close cameras. The driver cooks the four regions of each landscape locally and
checks terrain, texture and traced-proxy residency before capture.

## Global-illumination fixtures

The Sample Viewer lights with an environment map and nothing else: it has no shadows of the sky and
no bounced light, so it cannot judge global illumination. The `gi` entry of the manifest adds
fixtures that can: a scene of the corpus, a lighting rig the manifest owns, pinned cameras, and an
offline path tracer as the reference. `sponza` reuses the pinned Sponza files
of the `showcase` tier: a court open to the sky between two floors of arcades, where most of what a
camera sees under the arcades is light that bounced off the sunlit floor.

Four generated fixtures exercise GI in isolation. They have matte surfaces and no textures.
The benchmark writes their small GLBs into the external corpus automatically for `prepare`,
`gi-reference` and `gi-run`.

- `color-bleed` measures light reflected from red and green walls onto neutral receivers.
  The paired rigs move the light across the room to measure the change in indirect light.
- `thin-divider` measures light leaking across an opaque sheet into an isolated room. The
  reference for the isolated camera is black. When the mean reference falls below the smallest
  radiance step of a Prism exposure bracket, the report gives absolute error and leaves the
  energy ratio blank.
- `sky-aperture` measures diffuse daylight admitted by a skylight. Paired rigs use the same
  sky, first alone and then with a directional sun, to measure how the sunlit floor lights
  the rest of the room.
- `sky-sealed` closes that skylight under the same sky and camera. Its dark reference measures
  leakage from the environment, independent of any punctual light.

### Rigs and cameras

A rig is a `sun` (`azimuth` around +Y from +Z toward +X and `elevation` above the horizon, in
degrees, toward the sun; `illuminance` in lux; a linear `color`; `angularDiameter`), a `sky` of
constant radiance in candela per square meter, optional `points` (position, intensity in candela,
color) and an `exposure` given as `ev100`, the scale of `Prism.Exposure.fromEv100`. The sky is
constant because both renderers then express it exactly: Prism bakes the constant image into its
environment with no prefiltering error, and the path tracer uses a constant emitter. The sun is
punctual (`angularDiameter` 0), as Prism's directional light is; `run.py` refuses another value.

| Rig | Light |
| --- | --- |
| `noon` | Sun at 72 degrees along the court, 100000 lux; sky (3000, 3800, 5200); EV100 14. The floor strip is lit and bounces into both arcades. |
| `afternoon` | Sun at 55 degrees across the court, 100000 lux; same sky. The upper -Z wall and the +Z gallery floor are lit, the court floor is in shadow. |
| `lamp` | Night: one 2000 cd warm point light above the court floor, a faint sky; EV100 7. Local light and its bounces. |

A camera gives its `eye`, `target` and `verticalFov`; `run.py` turns them into the orbit camera of
the parity rules above (`target`, `distance`, `yaw`, `pitch`), with the fixture's `radius` placing
the depth range, and `exposureCompensation` brightens it by that many stops. `arcade` (the -Z
ground-floor aisle) and `gallery` (the +Z upper gallery) see mostly indirect light, `atrium` and
`floor` both, and `court` mostly direct light. `responses` lists pairs of rigs whose difference is
scored: moving the sun must change the bounced light as the reference does.

### Reference path tracer

`gireference.py` renders the reference with [Mitsuba 3](https://www.mitsuba-renderer.org/) from
PyPI, pinned by the `gi.renderer` entry. Every setting of that entry is part of the cache key:

| Setting | Value |
| --- | --- |
| Engine | `mitsuba` 3.6.4, variant `llvm_ad_rgb` (CPU, LLVM), the `volpath` integrator with null-surface shadow rays, 12 path vertices, Russian roulette from the fifth. |
| Samples | 1024 per pixel, in passes of 8 with seeds derived from 1; a box pixel filter. |
| Geometry | The meshes of the default scene under their node transforms, with their normals and first texture coordinates; a mirroring node reverses the winding. |
| Materials | A BSDF that implements Prism's `shadeLight`: Lambert diffuse and height-correlated GGX with alpha the square of the roughness, mixed by Schlick Fresnel with F0 0.04 for the dielectric and the base color for the metal. Base color, metallic-roughness and normal textures with their factors; color textures decoded from sRGB, bilinear and repeating. Masked alpha is a Mitsuba `mask` of the thresholded alpha. A back face is shaded with the reversed normal frame, as Prism shades a double-sided material. Emission is converted when a material has a constant one. |
| Lights | The rig's sun as a `directional` emitter, its points as `point` emitters, its sky as a `constant` emitter, in the same units as Prism. |
| Camera | A pinhole at the resolved eye, looking at the target with Y up, the vertical field of view and the near and far planes of the manifest camera. |
| Output | Linear radiance times the exposure, as PFM: `full`, every emitter and bounce; `direct`, the sun and point lights alone with one bounce, which is what Prism computes analytically with its shadow maps. The tone-mapped images are written beside them with the PBR Neutral curve and sRGB encoding of Prism's output pass. The means of the even and of the odd passes are kept to measure the noise. |

Two differences remain from Prism, both small on Sponza: normal maps use the tangent of the
triangle's texture mapping rather than the glTF `TANGENT` attribute (it agrees in sign on 99.97 %
of Sponza's triangles and in direction to within 6 degrees for half of them), and textures are not
mip-mapped, which the many samples per pixel average instead.

The cache keeps each view under `<cache>/gi/<key>/`: `full.pfm`, `direct.pfm`, their halves, their
tone-mapped PNG and `meta.json` with the view, the rig, the exposure, the time and the noise. The
key is the SHA-256 of the scene's files, the resolved rig and camera, the exposure, the image size,
the samples per pixel, the `gi.renderer` entry and the source of `gireference.py`.

### Prism side

`prismbench -sky r g b` renders a rig instead of the default lighting. It draws through
`Prism.Renderer` rather than `Prism.View`, which has no way to set an environment: the constant sky
becomes the renderer's environment, drawn behind the scene (`BackgroundMode.Environment`); the sun
and point lights are added to the `RenderWorld` with `addLight`; the headlight is off; the exposure
is `-exposure`. It saves the frame mapped with PBR Neutral, then, for each stop of `gi.brackets`,
the frame exposed that many stops brighter with the `Clamp` tone mapper, from which `run.py`
rebuilds the linear radiance; then the same frames with the environment, the probe volume and the
screen-space lighting turned off, which is Prism's direct light.

### Running

The path tracer needs the pinned wheel in its own environment, outside the checkout:

```sh
python3 -m venv "$bench/venv"
"$bench/venv/bin/pip" install mitsuba==3.6.4 numpy
python3 bench/render-benchmark/run.py gi-run --corpus "$bench/corpus" --cache "$bench/cache" \
  --driver "$bench/out/prismbench" --output "$bench/gi-report" --python "$bench/venv/bin/python" \
  --fixture color-bleed --fixture thin-divider --fixture sky-aperture --fixture sky-sealed \
  --width 256 --height 144 --frames 64 \
  --prism-option=-gi --prism-option=true --prism-option=-gi-cascades --prism-option=1 \
  --prism-option=-gi-budget --prism-option=65536 --prism-option=-samples --prism-option=1
```

Run `prepare --corpus "$bench/corpus" --fixture sponza` to fetch the architecture fixture.

`gi-reference` renders the views missing from the cache; `gi-run` renders them too when it is given
`--python`, then runs `prismbench` once per view, scores it and writes `results.json` and
`report.html` to `--output`. `--fixture`, `--rig` and `--camera` select views; `--width`,
`--height` and `--spp` override the image size and the pinned sample count for a quick local run,
and are part of the cache key. `--prism-option=-screen-space --prism-option=true` runs the views
with Prism's screen-space occlusion, reflections and diffuse light (std.prism.gi.001), which the
direct frames leave out, and `--prism-option=-traced-reflections --prism-option=true` adds the
reflections traced through the scene to them; `--prism-option=-gi --prism-option=true` runs
them with Prism's probe volume, which the direct frames leave out too. `-samples n` sets the
samples per pixel of the scene color (4 by default), and `-anti-aliasing true` resolves a
jittered frame with Prism's temporal anti-aliasing, with `-screen-space`. The volume converges over
frames: give it `--frames 120`, as the probes of Sponza's three default cascades update in turn.
The prismbench options `-before-sun x y z` and `-before-frames n` first render `n` frames with the
sun toward `x y z`, so that the measured frames show how the bounced light follows a move of the
sun; `-gi-hysteresis` and `-gi-budget` override the volume's hysteresis (per frame) and ray
budget. Use `--prism-option=-gi-spacing --prism-option=0.5` to test half-meter spacing with
the same camera, lights and ray budget. The number of probes stays fixed, so the volume covers
half the distance along each axis. `compare` reads GI results too, with `--relative` (0.02) bounding
the rise of the relative errors and of the response error. `-probe-ray-queries true` builds
acceleration structures at upload for the GI probe rays, then disables traced reflections before
rendering; compare it with the same run without the option to isolate software BVH traversal
from ray queries on a capable device.

On four shared cores, 640x360 at 256 samples per pixel takes three to nine minutes per view for the
full and direct images; the pinned 1280x720 at 1024 samples takes sixteen times as long, about an
hour and a half per view, fifteen views for Sponza. Prism on lavapipe takes about ten seconds per
view, most of it importing the scene and rendering the brackets.

### Scores

Each view is scored on the tone-mapped frames with FLIP, SSIM and PSNR, and on linear radiance
averaged over blocks of 4x4 pixels, so that the path tracer's noise and texture aliasing weigh
less than the light:

- **Rel. error**, the mean absolute luminance error over the mean reference luminance;
- **Log RMSE**, the root mean square difference of log2 luminance, in stops;
- **Energy**, the ratio of the mean luminances, above one when Prism is too bright;
- **Direct FLIP** and **Direct rel.**, the same on the direct light alone, which checks the
  conversion, the camera, the shadows and the BRDF rather than the global illumination. The
  direct error is divided by the mean luminance of the full reference, since a view can have no
  direct light at all;
- **Indirect rel.** and **Indirect energy**, on the full light minus the direct light: the sky and
  every bounce, what a real-time global illumination must supply;
- **Response**, per pair of `responses` and camera, the relative error of the change of indirect
  light per unit exposure from one rig to the other. A renderer whose indirect light ignores the
  sun scores one.

The report shows, per view, both frames, the FLIP map and both indirect images, and the reference
noise: half the relative difference of the even and odd passes, the share of the scores that is
the path tracer's own error. For dark references below the exposure bracket's radiance step, the
noise is reported as an absolute difference too.

The tests of the camera and rig math, the glTF conversion and the radiance scores run with
`python3 bench/render-benchmark/test_gi.py`; they need neither Mitsuba nor a GPU.
