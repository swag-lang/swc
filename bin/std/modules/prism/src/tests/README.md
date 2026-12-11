# Prism test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# Prism fixture sources and licences

Every fixture in this directory is generated for this repository and contains no third-party
asset. They use the same license as this repository.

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
