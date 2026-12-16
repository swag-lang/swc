# Prism test fixtures

`fixtures/` contains only checked-in data generated for Prism's tests. Keep each file immutable;
tests resolve paths relative to their own module test tree.

## Importer inputs

- `cube.gltf` and `cube.glb` exercise JSON and binary glTF loading.
- `nodes.gltf` and `nodes.bin` exercise external buffers and node hierarchy import.
- `materialmaps.gltf` is a generated quad with five embedded 2x2 material maps.
- `badaccessor.gltf` and `shortbuffer.gltf` cover malformed documents.
- `triangle.tri` is the input for the test importer registered in `importer.swg`.

## Skinning and compressed geometry

- `skin-eight-influences.gltf` exercises two influence sets over an eight-joint skin.
- `skin-eight-influences-animated.gltf` adds one generated joint translation clip for importer,
  renderer, viewer, and stress coverage.
- `drc/draco-cube.drc` and `bin/draco-cube.bin` are a locally authored pyramid encoded with
  Draco and its uncompressed reference stream.
- `gltf/meshopt-cube.gltf` plus the two `bin/meshopt-cube-*.bin` buffers contain a locally
  authored triangle encoded with meshopt. They cover attribute codec versions 0 and 1, triangle
  and index modes, and 16-bit and 32-bit indices.

Regenerate the compressed fixtures with `python tools/std/prism/generate-test-fixtures.py`.
The checked-in output is generated locally from small coordinate arrays; Prism tests use only the
resulting files. Regeneration requires Python 3, NumPy, DracoPy 2.2.0, and meshoptimizer 0.2.30a0.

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
