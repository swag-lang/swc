# Prism test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# Prism fixture sources and licences

The fixtures at the top of this directory are generated for this repository and use its license.
The fixtures in `khronos/` are unmodified sample models published by the Khronos Group; their
sources and licenses follow, with those of the converted model in `mcguire/`.

The six small transparency GLBs below are standalone, repository-owned test scenes. Each contains the
geometry and glTF materials for one transparency case; none is assembled by test code.

| Fixture | Case |
| --- | --- |
| `transparency-layering.glb` | Three overlapping alpha-blended surfaces at increasing depth |
| `transparency-intersection.glb` | Two transparent planes that intersect at different angles |
| `transparency-depth.glb` | A transparent surface behind an opaque depth occluder |
| `transparency-mask.glb` | An embedded checker-alpha texture used as a masked cutout |
| `transparency-overdraw.glb` | Sixteen overlapping transparent layers |
| `transparency-lighting.glb` | A physically based transparent surface lit by two point lights |

`cases/functional/transparency.fixtures.swg` checks the imported materials, textures, and lights.
`cases/integration/transparency.swg` renders each GLB through Vulkan and saves six diagnostic
captures named `prism-transparency-<case>.png` in the host's temporary directory. Transmission and
volume keep their own scene and assertions in `cases/integration/transmission.swg`.

## Vitrine transparency scene

[transparency-vitrine.glb](fixtures/glb/transparency-vitrine.glb) places five public models
on and behind a display table with independently placed glass panes and translucent films.
The assembly combines the source geometry, textures and materials, positions and scales each
model, and adds the room, display table, panes and films. Its SHA-256 is
`3fb47ccc335e931bd120be3de5c292cb1edcd7b37076a770adf910ffdbb8d026`.

The model sources below are pinned to glTF-Sample-Assets commit
[e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models).

| Source model | Attribution | License |
| --- | --- | --- |
| [A Beautiful Game](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/ABeautifulGame) | ASWF (2020), Ed Mackey (2022) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Commercial Refrigerator](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/CommercialRefrigerator) | Darmstadt Graphics Group GmbH and Sean Thomas (2025) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Stained Glass Lamp](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/StainedGlassLamp) | Wayfair (2021) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| [Glass Vase with Flowers](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassVaseFlowers) | Public (2023) | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) |
| [Glass Hurricane Candle Holder](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/GlassHurricaneCandleHolder) | Wayfair, LLC (2021) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) · [Khronos marks](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/LICENSES/LicenseRef-LegalMark-Khronos.txt) |

The [forward transparency benchmark](../../../../../../tools/benchmarks/render-benchmark/README.md#forward-transparency)
lists the camera, lighting and public reference images.

## Rendering comparisons

Open the GLB or glTF directly. Keep each shared BIN beside its glTF files. The five tests in
[`gltf.rendering.swg`](cases/functional/gltf.rendering.swg) check the scene variants on import.

The following scenes in [glb](fixtures/glb) were generated under the repository license.
Camera coordinates are in metres with Y up. Angles are vertical fields of view in degrees.

| Scene | Camera or control |
| --- | --- |
| `gi-open`, `gi-sealed` | (0, 1.4, 0.85) toward (0, 0.52, -0.58), 54° |
| `gi-bleed` | (0, 1.05, 3.8) toward (0, 0.95, -0.35), 40° |
| `gi-divider` | (1.45, 1.05, 0.78) toward (0.58, 0.85, -0.5), 43° |
| `macro-maquette` | Small-scale probe coverage |
| `salon-panels`, `salon-cove`, `salon-ribbons` | Identical lounge with ceiling panels, concealed uplights or vertical strips. Turn off the environment and headlight to isolate emission and diffuse bounces. |
| `forge-mirror`, `forge-satin`, `forge-matte` | Three twisted stacks below a skylight. Compare polished and rough metal against a diffuse control with the same camera and exterior HDRI. |
| `courtyard-atrium`, `courtyard-porch`, `courtyard-patio` | Walk out of a dark vestibule, under a slatted pergola and into a courtyard. Check light under the side arcades as the visible depth changes. |
| `studio-open`, `studio-shutters`, `studio-slit` | Original Prism workshop lit through a single side window. Compare diffuse bounces on the workbenches as the opening narrows from 5 m to 2 m and then 0.45 m. Use only environment lighting. |
| `workshop-tungsten`, `workshop-bounce`, `workshop-wall` | Original Prism display room with a single 36 cd point light in the open, above a suspended panel or behind a partition. Disable the environment and headlight to isolate the reflected light. |
| `periscope-silver`, `periscope-copper`, `periscope-black` | Original Prism gallery with a 45° reflector below a skylight. Use only environment lighting and compare the color of the ceiling bounce with the dark dielectric control. |
| `canopy-amberfirst`, `canopy-cyanfirst`, `canopy-single` | Original Prism hall under two tinted sheets, reversed in the second scene. Both use unit IOR so their transmission should commute. The third scene retains just the amber sheet. Use an HDRI without local lights. |
| `shade-warm`, `shade-cool`, `shade-black` | Original Prism hall with four enclosed luminous panels behind warm, cool or opaque diffusers. Disable the environment and headlight. |
| `relay-silver`, `relay-gold`, `relay-dark` | Original Prism gallery with two concealed emissive strips facing matte ceiling coves above inclined panels. Disable the environment and headlight. |
| `uplink-silver`, `uplink-gold`, `uplink-dark` | Original Prism gallery with ten 12 cd uplights. The inclined side panels reflect light from a red and a blue ceiling strip. Disable the environment and headlight. |
| `duo-amber`, `duo-blue`, `duo-split` | Original Prism skylight with two 8 cm absorbing panes in opposite orders and a partial overlap. One 4 lux directional light. Disable the environment and headlight. |
| `dye-honey`, `dye-ocean`, `dye-dense` | Original Prism gallery under absorbing glass. A unit cube scaled to 8 or 24 cm filters a 4 lux directional light. Unit IOR and 8 cm attenuation distance. Disable the environment and headlight. |
| `sun-court`, `sun-louver`, `sun-blind` | Original Prism gallery under a single 4 lux directional light. Twelve roof slats leave openings of 54.5, 26 or 4 cm. Disable the environment and headlight. |
| `exhibit-wide`, `exhibit-tight`, `exhibit-grazing` | Original Prism relief gallery with three 26 cd track lights, varying the outer cone and distance from the wall. Disable the environment and headlight. |
| `hall-broad`, `hall-small`, `hall-pin` | Original Prism sculpture hall with four ceiling panels. Widths of 96, 24 and 6 cm keep the same exposed radiant flux. Disable the environment and headlight. |
| `arcade-glow`, `arcade-gold`, `arcade-dark` | Original Prism gallery with two hidden emissive strips and tilted silver, gold or black panels. Disable the environment and headlight. |
| `pendant-ruby`, `pendant-blue`, `pendant-white` | Original Prism gallery under a 26 cd point light. Only the tint of the closed 4 cm filter changes. Unit IOR keeps rays straight. Disable the environment and headlight. |
| `depot-model`, `depot`, `depot-hangar` | The same side-lit storage hall at 0.1×, 1× and 10× scale. Each camera keeps the same framing at 58°. Use an HDR environment without local lights to compare indirect lighting across scales. |
| `light-well-oculus`, `light-well-colonnade`, `light-well-blackout` | Same gallery under an open, slatted or sealed roof. The camera looks down -Z from (0, 1.45, 3.55) at 58°. Use only environment lighting to check for leaks at the ceiling. |
| `probe-vestibule`, `probe-gallery`, `probe-terrace` | Same geometry, looking down -Z from (0, 1.45, z) at 58°. Move z from 3 through -5 to -13 in one scene to test temporal adaptation. |
| `paper-screen`, `paper-lanterns`, `paper-lattice` | Backlit panel with diffuse transmission factors 1, 0.72 and 0 respectively |

The [GLB](fixtures/glb/rendering) and [glTF](fixtures/gltf/rendering) comparison scenes below
adapt Khronos samples. Each adds a camera. The upstream licenses apply to the source assets.

- `chess-floor` adds a 20 m floor to [A Beautiful Game](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/ABeautifulGame)
  by Moeen Sayed and Mujtaba Sayed for SideFX, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- `chair-window` places [SheenChair](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/SheenChair)
  in a side-lit room, [CC0](https://creativecommons.org/publicdomain/zero/1.0/).
- `leather-window` places [SheenWoodLeatherSofa](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/SheenWoodLeatherSofa)
  in the room. © 2024 Darmstadt Graphics Group GmbH, changes by Eric Chadwick,
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Original by Fran Calvente, Poly Haven, CC0.
- `silk-window` and `silk-dark` place [SpecularSilkPouf](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/SpecularSilkPouf)
  in the room with the opening exposed or sealed. Both use `silk.bin`. © 2023 Wayfair,
  material by Eric Chadwick, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- `teacup`, `-high` and `-side` frame [DiffuseTransmissionTeacup](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/DiffuseTransmissionTeacup)
  from three angles. The controls remove the extension (`-opaque`), halve its factor (`-half`),
  remove the factor map (`-constant`) or use a black transmission tint (`-black`). All use
  `teacup.bin`. Poly Haven tea_set_01, edited by Eric Chadwick, [CC0](https://creativecommons.org/publicdomain/zero/1.0/).

The following [glass scenes](fixtures/glb/rendering) add comparison cameras. They are licensed
under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), excluding logos and associated
[Khronos trademarks](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/main/LICENSES/LicenseRef-LegalMark-Khronos.txt).

- `glass-candle` uses [Glass Hurricane Candle Holder](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/GlassHurricaneCandleHolder)
  by Eric Chadwick, © 2021 and 2023 Wayfair LLC.
- `sunglasses` uses [Sunglasses Khronos](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/SunglassesKhronos)
  by Eric Chadwick, Darmstadt Graphics Group GmbH, 2024. The logos on these two models belong
  to the Khronos Group.
- `mosquito-amber` uses [Mosquito in Amber](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/MosquitoInAmber)
  by Loic Norgeot, refraction by Sketchfab, © 2018 and 2019 Sketchfab.
- `usd-shader-ball` uses [USD Shader Ball for glTF](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/USDShaderBallForGltf)
  by Chris Rydalch, André Mazzone and Thomas Anagnostou, converted by Eric Chadwick.
- `olive-dish` adds three views to [Iridescent Dish with Olives](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/IridescentDishWithOlives),
  © 2021 Wayfair LLC. Camera zero is the original view.
- `foliage-back`, `foliage-side` and `foliage-day` share `foliage.bin` from
  [Diffuse Transmission Plant](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/DiffuseTransmissionPlant),
  © 2024 Darmstadt Graphics Group GmbH, changes by Eric Chadwick under CC BY 4.0,
  original by Rico Cilliers for Poly Haven under CC0. The static plant omits the fireflies
  and emission. The comparison adds a slatted wall and a camera. Use the embedded point
  light without an environment for the first two views and an HDRI for the third.

## Repository-generated fixtures

`cube.gltf`, `cube.glb`, `nodes.gltf` with `nodes.bin`, `badaccessor.gltf`, `shortbuffer.gltf`
and `triangle.tri` were written for the importer tests: a cube as JSON and as GLB with a 2x2 PNG,
a three-level node hierarchy, two malformed documents, and the four-byte `TRI!` file of the
test importer registered by `cases/functional/importer.swg`.

`skin-eight-influences.gltf` is a unit cube skinned by eight root joints, each vertex taking
weight 1/8 from joints 0 to 3 in `JOINTS_0` and `WEIGHTS_0` and from joints 4 to 7 in `JOINTS_1`
and `WEIGHTS_1`. Joints 0 to 3 stand at the origin and 4 to 7 at `(3, 1, 0)`, so the skinned cube
sits at `(1.5, 0.5, 0)` only when every set counts. There are no inverse bind matrices (identity)
and one red material. A Python 3 script kept outside the repository writes it with the standard
`json`, `struct` and `base64` modules, its buffer as a base64 data URI.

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

`glb/pbr-material-gallery.glb` is a repository-owned rendering scene: six UV spheres in a 3 by 2
gallery, each with its own 512x512 base-color, metallic-roughness, tangent-space normal and
occlusion maps. The maps are tileable procedural textures generated with Python, NumPy and Pillow;
they are embedded in the GLB and use the repository license. Every surface is dielectric, with
roughness between 0.48 and 1, so the scene shows grain, pores, weave, and relief
under Prism's studio environment instead of relying on bright metal highlights.

| Material | Surface detail |
| --- | --- |
| Dune Sand | Fine grains and low wind ripples |
| Loam Soil | Uneven clods and embedded dark pebbles |
| Aged Leather | Small pores and shallow creases |
| Weathered Stone | Clouded mineral color and fine veins |
| Oak Wood | Long, warped grain |
| Woven Linen | Crossed fibers and a raised weave |

To render the gallery after building `prismbench` as described in
[`tools/benchmarks/render-benchmark/README.md`](../../../../../../tools/benchmarks/render-benchmark/README.md):

```sh
"$bench/out/prismbench" "$PWD/bin/std/modules/prism/tests/fixtures/glb/pbr-material-gallery.glb" \
  "$bench/pbr-material-gallery.png" 1280 720 4 -quality High
```

## Khronos glTF sample models

The files in `khronos/` are unmodified `glTF-Binary` variants from the Khronos
[glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) repository. Each is a
reference scene that other glTF viewers load too, which makes them a common yardstick for the
importer and the renderer. Each was chosen as the smallest published model that exercises its
feature; the extensions a model uses are named in its row.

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
| `khronos/attenuation-test.glb` | `KHR_materials_transmission`, `KHR_materials_volume` | Ed Mackey, Analytical Graphics, Inc. | CC BY 4.0 | `7ca161b7f8a9e4b2ac1f7f75816b5848bb31f3b4c226c4cb731b487c8809b756` |
| `khronos/clear-coat-car-paint.glb` | `KHR_materials_clearcoat`, `KHR_texture_transform` | Eric Chadwick | CC0 1.0 | `4d4b32f2ef6d341191f6b6d6834f2b192762c878cd25d44e6b4b14514cd4be93` |
| `khronos/emissive-strength-test.glb` | `KHR_materials_emissive_strength` | Ed Mackey, AGI | CC BY 4.0 | `074898ec4c3636230faffe0cacac7403c3f6135db61f943da28ffaa88ca2a39f` |
| `khronos/light-visibility.glb` | `KHR_lights_punctual` spot lights, `KHR_node_visibility`, an unread `KHR_animation_pointer` | Aaron Franke, Khronos Group | CC0 1.0 | `0295dadb5467f4b24d2ebe255c2957446e83c1eea5510e23f22fcedc96330267` |
| `khronos/point-light-intensity-test.glb` | `KHR_lights_punctual` point lights, `KHR_materials_unlit` | Ed Mackey | CC0 1.0 | `025ea8e44840a88ded75fe0665f693a14558d345c2955b054aec4edbaa23a341` |
| `khronos/simple-instancing.glb` | `EXT_mesh_gpu_instancing` | Marco Hutter | CC0 1.0 | `1c9425627481346a8c226118f7000db7cd7f80198e9f54331f8b664d16726f3f` |
| `khronos/vertex-color-test.glb` | `COLOR_0` vertex colors | Ed Mackey, Analytical Graphics, Inc. | CC BY 4.0 | `58006bdcff8084339da0f6e24400160890638c16dbcb83c362ccaf150e8c6e10` |
| `khronos/animated-morph-cube.glb` | Morph targets with position, normal and tangent offsets; a weights animation | Microsoft | CC0 1.0 | `214ee56160a50dbf22543a1d66dbf860986e87f0efac3d89feac1359d0e6aeab` |
| `khronos/interpolation-test.glb` | `STEP`, `LINEAR` and `CUBICSPLINE` samplers of translation, rotation and scale | Khronos | CC0 1.0 | `a86eb331b4a083715e75fe19a1f747eac5692d5b9ff120f1eaa457c23ba72bca` |
| `khronos/rigged-figure.glb` | A skin of 19 joints with inverse bind matrices, `JOINTS_0` and `WEIGHTS_0` | Cesium | CC BY 4.0 | `d6be85417d3e256861ee733eea6916093a7af7c79c16366181fd8abcaeb38cf5` |
| `khronos/fox.glb` | Three named clips over one 24-joint skin | Model PixelMannen (CC0 1.0); rigging and animation tomkranis; glTF conversion @AsoboStudio and @scurest | CC0 1.0 and CC BY 4.0 | `d97044e701822bac5a62696459b27d7b375aada5de8574ed4362edbba94771f7` |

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

## Draco streams from Khronos sample models

`drc/draco-<name>.drc` are the `KHR_draco_mesh_compression` buffer views of one primitive of a
`glTF-Draco` sample model, copied byte for byte out of its buffer. `bin/draco-<name>.bin` is the
uncompressed reference of the same primitive, taken from the plain `glTF` variant of the model:
`u32` vertex count, `u32` index count, `u32` attribute mask (1 normals, 2 texture coordinates),
then `f32` positions, normals and texture coordinates when present, then `u32` indices, all
little-endian. A Python 3 script kept outside the repository extracts both with the standard
`json` and `struct` modules. `cases/functional/draco.swg` decodes each stream and requires the
reference triangles within quantization.

- Source: `Models/<model>/glTF-Draco/` and `Models/<model>/glTF/` at commit
  [`e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea`](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models).
- Retrieved: 2026-12-11.

| File | Model, primitive | Covers | Author, owner | License | SHA-256 |
| --- | --- | --- | --- | --- | --- |
| `drc/draco-box.drc` | `Box`, mesh 0 | Edgebreaker, standard traversal | Cesium | CC BY 4.0 | `1d5e57c8179d5768bcfcf3fc53da7c1833386b071146236d59eec568a99a9831` |
| `bin/draco-box.bin` | `Box`, mesh 0 | Reference | Cesium | CC BY 4.0 | `ff906ed3615e97c2e98e50d61f3c932591c6797a1afbe3297e318530e8420546` |
| `drc/draco-avocado.drc` | `Avocado`, mesh 0 | Normals, texture coordinates and their seams | Microsoft | CC0 1.0 | `21dfb8f305c178834bc4d860388bfffe6bc26fc66847a476306e4127c38179f5` |
| `bin/draco-avocado.bin` | `Avocado`, mesh 0 | Reference | Microsoft | CC0 1.0 | `1127a4c93b57d84929c6c7c0cee24d487bc53836917d249dcd002f5b55da3180` |
| `drc/draco-morph-primitives.drc` | `MorphPrimitivesTest`, mesh 0 | Sequential connectivity | ft-lab; Draco compression by Frank Galligan | CC BY 4.0 | `06426ccdeba6ce7f9e19ec149020f8b965a98817115d4bab943ed87191ae359b` |
| `bin/draco-morph-primitives.bin` | `MorphPrimitivesTest`, mesh 0 | Reference | ft-lab | CC BY 4.0 | `a0a5a129ff68f37c13fe4ed9a979c1122b5abf39a189a2d17be8a0af622db83d` |
| `drc/draco-rigged-simple.drc` | `RiggedSimple`, mesh 0 | Skinning attributes | Cesium | CC BY 4.0 | `3dad7c143c796f9085c9a78c92cb90fe925e02b0cce17602dd86b9768e2f0964` |
| `bin/draco-rigged-simple.bin` | `RiggedSimple`, mesh 0 | Reference | Cesium | CC BY 4.0 | `3f4f33419be327d35f7df42957d9cc86b6b36e38391b6fabc5b689a0d71f7906` |
| `drc/draco-sunglasses-khronos.drc` | `SunglassesKhronos`, mesh 6 (`LensesInterior`) | Valence traversal, constrained multi-parallelogram | Eric Chadwick, Darmstadt Graphics Group GmbH | CC BY 4.0 | `7f9087b1487158ad91ec0a863af171c6a096aee61126a5e24f3befd48c6f4450` |
| `bin/draco-sunglasses-khronos.bin` | `SunglassesKhronos`, mesh 6 (`LensesInterior`) | Reference | Eric Chadwick, Darmstadt Graphics Group GmbH | CC BY 4.0 | `1ddd42c651b9a85e3a4d4f93a088e7bbafd979bb4f037f636a0a532a064d799f` |

The SunglassesKhronos mesh carries no logo; the Khronos marks of that model are in its textures,
which are not included.

## McGuire's Crytek Sponza

`glb/mcguire/crytek-sponza.glb` (63,950,716 bytes) combines the Crytek Sponza geometry from
Morgan McGuire's Computer Graphics Archive with the PBR materials below in one GLB built by
`tools/std/prism/convert-sponza.py`. It has 381 mesh nodes, three light nodes and two perspective cameras.
The 393 primitives use 25 materials and 64 embedded images (21 JPEG, 43 PNG), with 262,267
triangles and 184,406 vertices spanning (-19.21, -1.26, -11.83) to (18.00, 14.29, 11.05)
meters, +Y up.

The first camera looks down the atrium and the second looks across the upper gallery.
A directional sun enters through the roof and two point lights illuminate the arcades.
The lights are authored for unit exposure and a black lighting environment.

`cases/functional/gltf.sponza.swg` checks the import, including both camera poses.
`cases/integration/sponza.swg` uses the embedded lights and cameras on Vulkan at 192×108.
It renders the direct light and then accumulates 240 frames of probe updates for each camera. It checks
average display luminance in patches of the sunlit floor, the lamp-lit arch, the shaded arcade
and the gallery floor. Both gallery readings use two extra stops of fixed exposure so the
indirect signal spans several display codes. Both runs use a black environment and disable
screen-space diffuse light to isolate the probe contribution.

The motion case uses the High preset and a 960×540 target. The atrium camera orbits in six
small steps and then travels 1.83 m while turning. It compares frames at the same pose at rest and after movement, with the shadow
cascades, probes and temporal anti-aliasing enabled. It measures smooth surface interiors
to distinguish lighting flashes from subpixel coverage changes at high-contrast edges.

```powershell
python tools/tool.py std test prism -bc release --test-file tests/cases/integration/sponza.swg --test-tag integration.renderer.vulkan --run-timeout 240
```

- Source: <https://casual-effects.com/g3d/data10/common/model/crytek_sponza/sponza.zip>, listed
  on the archive's index <https://casual-effects.com/data> as "Crytek Sponza", updated 2016-06-28.
- Source SHA-256: `da005cbee0be2df2abc8513f3ceb61bcb6f69aac112babcd9c00169a27c2770c`
  (80,113,441 bytes).
- Retrieved: 2026-12-12.
- Author: Frank Meinl, Crytek (2010), after Marko Dabrovic's original Sponza (2002); corrections,
  masks and bump maps by Morgan McGuire.
- Licence: [Creative Commons Attribution 3.0](https://creativecommons.org/licenses/by/3.0/), as
  the archive's entry states: "License: CC BY 3.0", "&copy; 2010 Frank Meinl, Crytek". The
  zip's `copyright.txt` adds that the model "is donated to the public for radiosity".
- Attribution: Crytek Sponza by Frank Meinl, Crytek, from Morgan McGuire's Computer Graphics
  Archive, <https://casual-effects.com/data>. Modified: converted to glTF, rescaled to meters,
  surface maps replaced, textures packed and re-encoded, lights and cameras authored.
- Alexandre Pestana's PBR texture pack supplies albedo, normal, roughness and metalness maps
  for the architecture, fixtures, foliage and banners. The author permits reuse of his texture
  work and credits the underlying Crytek and McGuire assets. The download on the author's page
  is `SponzaPBR_textures.zip` (SHA-256 `ceeec5405bc8d9cb798833d102d3b32ed08ea07694397ba13814c610b6b3b241`).
  [Material source and attribution](https://www.alexandre-pestana.com/pbr-textures-sponza/)
- Rob Tuytel's Floor Tiles 02 supplies the 1k diffuse, OpenGL normal and combined
  occlusion/roughness/metalness PNGs for the paving, released under CC0.
  Its four-meter repeat matches the floor UVs. [Poly Haven material](https://polyhaven.com/a/floor_tiles_02)
- GLB SHA-256: `f899d1eb9ff0694f8912534a3dded9555431c9d63d3a53ff9b3ff5d2412c8016`.

The conversion keeps every triangle and texture coordinate of the OBJ. Positions are scaled by
0.01 (centimeters to meters), with the OBJ's +Y up kept. Each of the 24 textured materials
has tangent-space normals and spatially varying roughness. The metalness maps distinguish
the metal thread, chains and decorative fittings from their dielectric surroundings. Six
woven fabrics also use `KHR_materials_sheen`. Three cutouts (`leaf`, `Material__57` and
`chain`) retain the archive's alpha masks with a cutoff of 0.5 and render on both faces.
`Material__47` keeps its untextured `Kd`. Identical encoded maps share a glTF texture.

The materials are then calibrated against a photograph of a sunlit stone courtyard, judged in
Swag Scope under the solar sky. Thirteen masonry, paving and vase materials carry an occlusion
map in the red channel of their metallic-roughness texture, integrated from their normal map,
multiplied into the paving's own occlusion. The stone's base colors are brightened toward
limestone, the vaults and arches desaturated from orange to cream, their joints darkened by the
same map, and their normals deepened. The six fabrics take a sheen tinted by their own base
color and a base color factor of 0.62. Texture sizes are unchanged.
The file was converted with Python 3.10.11, numpy 2.2.6 and Pillow 12.3.0
(SHA-256 `993168051526ab792082dde821ce1d38efdb4a1adb01ebc83526cc75e09d3b7f`, 55,370,924 bytes),
then calibrated with `--refine` under Python 3.13.18, numpy 2.5.3 and Pillow 13.0.0. A conversion
from the sources with `--pbr-source` applies the same calibration.

```sh
curl -LO https://casual-effects.com/g3d/data10/common/model/crytek_sponza/sponza.zip
unzip sponza.zip -d sponza
# Download SponzaPBR_textures.zip from the author's page linked above.
unzip SponzaPBR_textures.zip
mkdir -p tiles
for channel in diff nor_gl arm; do
    curl -fL "https://dl.polyhaven.org/file/ph-assets/Textures/png/1k/floor_tiles_02/floor_tiles_02_${channel}_1k.png" \
        -o "tiles/floor_tiles_02_${channel}_1k.png"
done
python3 tools/std/prism/convert-sponza.py --source sponza --pbr-source SponzaPBR_textures \
    --floor-tiles tiles --normal-size 1024 --output crytek-sponza.glb
```

To calibrate a GLB converted before the calibration step, without the sources:

```sh
python3 tools/std/prism/convert-sponza.py --refine converted.glb --output crytek-sponza.glb
```

## FlightHelmet BasisLZ texture

`ktx2/flighthelmet-lenses-basecolor.ktx2` is a copy of the Pixel test fixture of the same name:
the 64x64-and-smaller mip levels of the ETC1S base color texture of the lenses material of the
Khronos [FlightHelmet glTF-KTX-BasisU](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/FlightHelmet/glTF-KTX-BasisU)
sample, level data and BasisLZ codebooks copied byte for byte, with the KTX2 header, level index
and image descriptors rewritten for the levels kept. FlightHelmet is CC0-1.0 (Gary Hsu, 2018).
