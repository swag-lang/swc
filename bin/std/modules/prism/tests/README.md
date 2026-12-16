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
