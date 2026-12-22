# Prism test fixtures

`fixtures/` contains only checked-in data generated for Prism's tests. Keep each file immutable;
tests resolve paths relative to their own module test tree.

## Importer inputs

- `cube.gltf` and `cube.glb` exercise JSON and binary glTF loading.
- `nodes.gltf` and `nodes.bin` exercise external buffers and node hierarchy import.
- `materialmaps.gltf` is a generated quad with five embedded 2x2 material maps.
- `badaccessor.gltf` and `shortbuffer.gltf` cover malformed documents.
- `triangle.tri` is the input for the test importer registered in `importer.swg`.

## USD layers

- `usda/constructs.usda` and `usda/types.usda` cover the text grammar and every value type.
- `usdc/alltypes.usdc` holds every value type of the binary encoding; `usdc/legacy.usdc` and
  `usdc/compressed05.usdc` use the older layouts a reader must still accept.

## Skinning and compressed geometry

- `skin-eight-influences.gltf` exercises two influence sets over an eight-joint skin.
- `skin-eight-influences-animated.gltf` adds one generated joint translation clip for importer,
  renderer, viewer, and stress coverage.
- `drc/draco-cube.drc` and `bin/draco-cube.bin` are a locally authored pyramid encoded with
  Draco and its uncompressed reference stream.
- `gltf/meshopt-cube.gltf` plus the two `bin/meshopt-cube-*.bin` buffers contain a locally
  authored triangle encoded with meshopt. They cover attribute codec versions 0 and 1, triangle
  and index modes, and 16-bit and 32-bit indices.

The compressed fixtures are versioned test inputs. They were authored from small coordinate
arrays using DracoPy and meshoptimizer. Tests read the checked-in files directly.

## Generated scenes

The six `transparency-*.glb` files exercise blending, intersection, depth, alpha masking,
overdraw, and point-light rendering. They are small, repository-owned standalone glTF scenes.
`glb/pbr-material-gallery.glb` is generated from procedural textures and is used by renderer
cook stress cases.

The remaining scene families under `glb/` are the small authored scenes loaded by Prism's
probe-lighting and reflection integration tests. They cover light wells, panes, reflectors,
concealed emitters, and emissive panels; all are generated for this repository.

`glb/courtyard-porch.glb` is the original procedural courtyard from the Prism comparison
archive, also distributed in FileSamples under `scene3d/Prism/Courtyard`. It contains only
boxes with constant materials and uses the repository license. The Vulkan probe test moves
the authored camera sideways into the arcade and checks indirect skylight on the far wall.

## Generated level-of-detail fixtures

`helpers/meshes.swg` builds the meshes of the level-of-detail tests in code, with no file to keep in
step: `lathePrimitive` is a closed turned piece (base, stem, collar, head, fine grooves) with a
texture seam, `writeTurnedDocument` writes a glTF of several of them, and `distanceToSurface`
measures how far a level lies from level zero. `functional/meshlevels.quality.swg` checks each cooked
level against the error it reports. `functional/renderer.levelfade.swg` drives the real level plan
and crossfades through a simulated camera and loader (`LodRig`): smooth and brusque paths, a step
back and return, a tight memory budget. `golden/cpu.lod.swg` zooms the CPU renderer onto three
turned pieces and compares each step with the finest level, so a popping or too coarse level moves
the numbers and the `goldens/cpu/lod` images. The CPU goldens compile their shaders with shaderc:
on Linux install `libshaderc1`.

## CPU image references by host

The AgX and AgX Punchy tone-mapping cases and the TAA and upscale frames numbered 5 and 30
have separate Windows references. In the native Release results, those six captures differ
between Windows and Linux by one channel value in one to ten pixels per image. Keep the
`.windows.png` variants for exact comparison on Windows and use the unsuffixed files on
Linux. The first temporal frame uses the same reference on both hosts.

All 59 Linux golden tests passed on Ubuntu 26.04 with the distribution's `libshaderc1`
2026.1 and glibc 2.43. Leave `VULKAN_SDK` unset for this CPU pass to select the system Shaderc.

## Render graph goldens

`goldens/graph/*.txt` are text goldens of what the renderer decides to do, not of what it draws.
They need no GPU and no compiled shader: a frame renders on the `RecordingDevice`, and
`helpers/graphdump.swg` serializes the render graph of its last frame: the declared resources
(kind, size, format, imported, transient or history), every live pass with its queue, the usage
it makes of each resource, its barriers, and what its commands did (begins with their clears,
draws, instances, triangles, indirect draws, dispatches, push constants, copies, queries), the
pipelines it used, and the passes the graph dropped. A summary of the live resources of the device
follows in the goldens that list it. `cases/golden/graph.*.swg` render the catalogue: the quality
levels, one effect at a time (`graph.effects.swg`), the culling and visibility paths, and
transparency; `graph.frustum.swg` and `graph.lod.swg` count what the CPU frustum culling keeps along
a camera path and what the cluster cut and its streaming read.

The format is chosen for stability: one fact per line, ASCII, floats with four decimals, no handle,
address, timing or shader hash. A pipeline is named `P1`, `P2`... by its first use in the dump and
described by the state it was created with; a pipeline that differs only by its shader reads the
same, so a shader edit does not move these goldens (`GraphDumpOptions.shaders` adds the FNV-1a hash
of the fragment source when a test wants it). A resource is named by the name the graph gives it.
`functional/graph.dump.swg` proves the dump is deterministic in one process and moves with each
setting. The dump tests run in the Release and DevMode configurations against the same files;
Release records and promotes, the others only compare (`assertGraph`).

Cooked cluster sizes follow the program configuration, so the LOD golden leaves bytes out.

## Vulkan fixtures

Vulkan's fixtures follow the same `fixtures/<extension>/` layout, with lowercase kebab case file
names; every one was written for this repository and uses its license.

- `comp/fill.comp` writes `index * scale + bias` into a storage buffer. It uses a 12-byte
  push-constant block and a 64-wide workgroup.
- `frag/resources.frag` declares sampler and image resources, uniform and storage buffers, a
  runtime-sized array of sampled images, and a push-constant block at byte 16.
- `spv/fill.spv` and `spv/resources.spv` are Vulkan 1.3 binaries used by the compute, shader
  reflection and remap tests. Regenerate them after changing the corresponding source:

  ```sh
  cd bin/std/modules/prism/tests/fixtures
  glslangValidator -V --target-env vulkan1.3 -o spv/fill.spv comp/fill.comp
  glslangValidator -V --target-env vulkan1.3 -o spv/resources.spv frag/resources.frag
  ```

`cases/functional/vulkan/layout.swg` is generated with the bindings by `tools/std/vulkan/generate-bindings.py`: it
checks the size, alignment and field offsets of every structure against the C rules.

The integration cases carry the tag `integration.renderer.vulkan` and run only when selected:

```sh
python3 tools/tool.py linux-tests std --compiler <swc> --build-cfg release --module vulkan \
    --test-tag integration.renderer.vulkan --output-dir <new directory>
```

They need a Vulkan 1.3 loader and driver, the Khronos validation layer
(`vulkan-validationlayers`), whose errors fail the test, and shaderc (`libshaderc1`) for the
triangle compiled at run time. `tools/linux-tests.py` selects the Mesa CPU driver, lavapipe,
through `VK_DRIVER_FILES` when the caller sets neither `VK_DRIVER_FILES` nor
`VK_ICD_FILENAMES`.

The `integration.shader.compiler` cases in `cases/integration/shader.compiler.swg` need
shaderc and can run without a Vulkan driver or validation layer.

## SoftGpu fixtures

The GLSL and SPIR-V fixtures of the software GPU are under `fixtures/spirv/`, documented in
`fixtures/spirv/README.md`. The compressed-block textures under `fixtures/dds/`, `fixtures/ktx/` and
`fixtures/astc/` are described in `fixtures/compressedblocks.md`.
