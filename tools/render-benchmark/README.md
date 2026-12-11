# Prism render benchmark

The harness renders a ladder of published 3D scenes with Prism and puts each frame next to the
reference image published with the scene. It records import, first-frame and steady-frame times.
It measures where Prism stands against other renderers and whether a change moves it forward. The
roadmap that this ladder measures is std.prism.018 to std.prism.026 in
[backlog/std.prism.md](../../backlog/std.prism.md).

## Corpus

`scenes.json` pins 90 scenes of the Khronos
[glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) repository to one commit,
with the SHA-256 of every file, their licences, the glTF extensions they use and require, and the
reference image of each model. Scenes are grouped in tiers, from the simplest to the most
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
checkout. Keep the executable, the corpus and the reports in an external directory.

```sh
export SWAG_PATH="$PWD/bin"
compiler=/absolute/path/to/swc
bench=$(mktemp -d)
"$compiler" build -d "$PWD/tools/render-benchmark/src" \
  --module-file "$PWD/tools/render-benchmark/module.swg" -n prismbench -bc release \
  --out-dir "$bench/out" --work-dir "$bench/work"
python3 tools/render-benchmark/run.py prepare --corpus "$bench/corpus"
python3 tools/render-benchmark/run.py run --corpus "$bench/corpus" \
  --driver "$bench/out/prismbench" --output "$bench/report"
```

Repeat `--tier name` or `--scene name` to select scenes. `--width`, `--height` and `--frames`
set the frame size and the number of steady frames measured after the first. The output
directory receives one PNG per scene, `results.json` and `report.html`.

The driver opens a `Prism.View`, frames the scene with an orbit camera, renders once to upload
it, then renders the steady frames. Each frame time includes reading the image back to the CPU.
Without a GPU, OpenGL runs on llvmpipe: such times rank changes on the same machine and say
nothing about real hardware. Compare reports only from the same machine, driver and settings.

A scene that requires an extension Prism does not read fails at import, and the report says
which one: those failures are part of the measure.

`run.py reference --corpus ... --cache ...` renders every selected scene with the reference renderer below, from the camera of the manifest, into an external cache, and skips the scenes already cached. It needs Node.js and Playwright with its Chromium.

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
| Animation | The animations the viewer selects (all that do not target the same property), at time 0. Prism does not animate yet, so its frame shows the rest pose. |
| Materials | Every material extension the viewer implements enabled; the default variant of `KHR_materials_variants`. |

The viewer clears to a display color and writes it unchanged where nothing covers it, so the
reference is rendered over black and over white: the frame over black is the premultiplied color,
and their difference is the coverage. The cache keeps both per scene under
`<cache>/images/<key>/`, with a `meta.json` naming the scene, the camera, the browser and the
WebGL renderer. The key is the SHA-256 of the scene's name, variant and file digests, the
resolved camera, the image size, the whole `reference` entry and the sources of
`reference/page.html` and `reference/render.cjs`; changing any of them renders the scene again.

Prism renders the same scene with its clear color at zero alpha, so its frame is also a
premultiplied color with its coverage. Both frames are composited over the manifest's
`background` display color, `(0.05, 0.05, 0.06)`, before scoring.

Prism's lighting does not match the reference yet: it lights with one directional key light
that follows the camera and a sky and ground hemisphere, and maps tones with `x / (1 + x)` and a
2.2 gamma. The reference settings are the target of std.prism.019: image-based lighting from the
pinned environment and the Khronos PBR Neutral tone mapper.

