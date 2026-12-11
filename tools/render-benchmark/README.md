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
