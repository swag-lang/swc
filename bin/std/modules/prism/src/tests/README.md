# Prism test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# Prism fixture sources and licences

The fixtures at the top of this directory are generated for this repository and use its license.
The fixtures in `khronos/` are unmodified sample models published by the Khronos Group; their
sources and licenses follow.

## Repository-generated fixtures

`cube.gltf`, `cube.glb`, `nodes.gltf` with `nodes.bin`, `badaccessor.gltf`, `shortbuffer.gltf`
and `triangle.tri` were written for the importer tests: a cube as JSON and as GLB with a 2x2 PNG,
a three-level node hierarchy, two malformed documents, and the four-byte `TRI!` file of the
test importer registered by `cases/functional/importer.swg`.

`materialmaps.gltf` is one 2x2 quad in the XY plane facing +Z, with positions, normals,
tangents `(1, 0, 0, 1)`, texture coordinates whose rows run down the image, and one material
that uses every map the renderer reads. Its buffer and its five 2x2 PNG images are embedded as
base64 data URIs. A Python 3 script kept outside the repository writes it with the standard
`json`, `struct` and `zlib` modules only; each image is one RGB color, stored as 8-bit RGB
without interlacing:

| Image | Slot | RGB | Meaning |
| --- | --- | --- | --- |
| 0 | `baseColorTexture` | 200, 200, 200 | sRGB light gray |
| 1 | `metallicRoughnessTexture` | 0, 128, 0 | Roughness 0.5, metalness 0 |
| 2 | `normalTexture`, scale 0.8 | 179, 77, 232 | Normal tilted toward +U and down the image |
| 3 | `occlusionTexture`, strength 0.9 | 64, 64, 64 | Occlusion 0.25 |
| 4 | `emissiveTexture` | 0, 160, 0 | sRGB green, times an emissive factor of 0.5 |

The base color and metallic and roughness factors keep their glTF defaults of one.

## Khronos glTF sample models

The files in `khronos/` are unmodified `glTF-Binary` variants from the Khronos
[glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) repository. Each is a
reference scene that other glTF viewers load too, which makes them a common yardstick for the
importer and the renderer. Only models that use the core specification and no extension were
taken.

- Source: `Models/<name>/glTF-Binary/<name>.glb` at commit
  [`e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea`](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models).
- Retrieved: 2026-12-11.

| File | Tests | Author, owner | License | SHA-256 |
| --- | --- | --- | --- | --- |
| `khronos/box-interleaved.glb` | Interleaved vertex attributes | Cesium | CC BY 4.0 | `b2ae631f118f1d13f829cdf9d9dc0fe7cb582de20b8c51d17f81f77a1cbf290c` |
| `khronos/metal-rough-spheres-no-textures.glb` | Metalness and roughness factors | Krill Gavrilov; CAD model generated with Open CASCADE Technology | CC0 1.0 | `5e677f260ec0f366967a6e9545de2f3dab2a160e307b9bcb9d050cd2028f63f8` |
| `khronos/negative-scale-test.glb` | Mirroring by negative scale | Ed Mackey, Analytical Graphics, Inc. | CC BY 4.0 | `ea8c41fd0630f03adcf7a5c06bf86d7b850fa510b6f07cc51eb1fccc205a50f2` |
| `khronos/normal-tangent-mirror-test.glb` | Normal maps on mirrored texture coordinates | Ed Mackey, Analytical Graphics, Inc. | CC BY 4.0 | `31ce5f3c873fc55531a17ccacf001e3d1d482a508695aa826fa79cc196e0ce78` |
| `khronos/orientation-test.glb` | Node rotations | Khronos | CC BY 4.0 | `a91cf448f37de06ab61bc615e123692dd29ac185e6c69e1fdbf1cf53e41045b2` |
| `khronos/texture-coordinate-test.glb` | Texture coordinate origin | Ed Mackey, Analytical Graphics, Inc. | CC0 1.0 | `fe75a63a0423c9a682bf46c3045b6328ae9c55abefc9a50adf3ec1d6dc6ea3b9` |
| `khronos/texture-settings-test.glb` | Sampler wrap modes and double-sided materials | Ed Mackey, Analytical Graphics, Inc. | CC BY 4.0 | `44013a0602cbbdcaf703905ed47cc6b6fb49f067d7de0e1a0a568a5bbfa9d769` |

Licenses: [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/)
and [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/). Each model's
`metadata.json` and `LICENSE.md` in the source repository state the same terms.

## Khronos meshopt sample model

`gltf/khronos/meshopt-cube-test.gltf`, `bin/khronos/meshopt-cube-test.bin` and
`bin/khronos/meshopt-cube-test-fallback.bin` are the unmodified `glTF` variant of
`Models/MeshoptCubeTest` from the same repository and commit, renamed to the fixture naming: the
document still names its buffers `MeshoptCubeTest.bin` and `MeshoptCubeTestFallback.bin` and its
images `col0.png` to `col3.png`, which are not included. `cases/functional/meshopt.swg` reads the
buffer views of the document and decodes each `KHR_meshopt_compression` view of the first buffer
against the uncompressed copy in the fallback buffer. The model covers both attribute bitstream
versions, the triangle and index codecs at both index sizes, and every filter.

| File | Author, owner | License | SHA-256 |
| --- | --- | --- | --- |
| `gltf/khronos/meshopt-cube-test.gltf` | Arseny Kapoulkine | CC0 1.0 | `8721150e3409425acf83aa21986e55880360ab084c17e96409c25fac53477f72` |
| `bin/khronos/meshopt-cube-test.bin` | Arseny Kapoulkine | CC0 1.0 | `6578c1d82c5cc2b228e9513e37f348ca89cdb24b5985aa0567efef8d3c014360` |
| `bin/khronos/meshopt-cube-test-fallback.bin` | Arseny Kapoulkine | CC0 1.0 | `8d3d779653780e85a75eda988110ab235ea85cd3d174361ffb318c6b657dee07` |
