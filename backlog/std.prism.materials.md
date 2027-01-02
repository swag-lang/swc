# Prism materials and transparency

PBR material models, decals, water, vegetation, transparent passes, refraction and scene-specific material comparisons.

[Prism backlog](std.prism.md)

### std.prism.materials.001 — Shade like the reference glTF renderers

- Tags: #feature #conformance #rendering #3d
- Evidence: the forward shader lit a surface with one key light and a sky and ground hemisphere, and
  the Compare* conformance scenes looked flat next to their reference images. The image-based
  lighting it needs exists in `src/lighting/`: `Prism.EnvironmentBaker` turns an equirectangular
  radiance image into a `Prism.Environment` through the device contract, with no compute shader: a
  radiance cube with its mips, a GGX-prefiltered specular cube (the Sample Viewer's 256 texels and
  16-texel last level), and the split-sum BRDF table. `lighting/shaders/ibl.swg` holds the
  Sample Viewer's `getDiffuseLight`, `getIBLRadianceGGX` and `getIBLGGXFresnel` with Fdez-Aguera
  multiple-scattering compensation.
- Decision: diffuse light is nine spherical-harmonic coefficients (bands 0 to 2, convolved with
  the clamped cosine over pi) in a 9 by 1 float texture, not the Sample Viewer's Lambertian cube.
  Irradiance is low-frequency, so L2 harmonics keep its average error near one percent
  (Ramamoorthi and Hanrahan 2001, also Filament's choice); 27 floats per probe let a grid of
  thousands of lighting probes (std.prism.gi.001) share the representation and its GPU projection,
  where a cube per probe would not fit. Very directional environments (an unclipped sun) can ring
  negative; the shader clamps at zero.
- Decision: with no environment given, the renderer bakes a procedural neutral studio
  (`Prism.Environment.studioImage`: a gray cyclorama brighter toward the zenith over a darker
  floor, a key, a fill and a top soft box), so materials read correctly without an HDR file and
  without shipping one. `Prism.Renderer.setEnvironment` bakes a caller's HDR instead; the last
  few baked environments stay cached, keyed by a hash of the image and the options, so switching
  back bakes nothing. `Prism.RenderSettings` adds the environment's intensity and rotation, an
  optional headlight, and `background`, which draws the environment's radiance behind the scene
  instead of the clear color.
- Progress: frames render in linear HDR. The forward pass writes pre-exposed radiance into a
  multisampled RGBA16F scene color; the output pass resolves it, applies the tone mapper of
  `Prism.RenderSettings` (the Khronos PBR Neutral reference by default, the Sample Viewer's ACES
  Hill fit, or a plain clamp), encodes sRGB exactly, and composites over the display background
  by coverage. `Prism.Exposure` derives its scale from EV100 or from aperture, shutter time and
  ISO. Surfaces are lit by the bound environment through the material functions of
  `src/renderer/shaders/material.swg` (std.prism.materials.002), times occlusion; the hemisphere is gone.
  An OpenGL white furnace test checks that a white dielectric and a smooth white metal under a
  uniform environment reflect what an unlit white surface shows. Side by side with the reference
  screenshots, `DamagedHelmet`, `FlightHelmet`, `MetalRoughSpheres` and the Compare* scenes read
  as the same materials; remaining differences come from the reference environment, which is not
  in the corpus, and from the camera framing of the benchmark.
- Cost: on llvmpipe at 1280 by 720, interleaved with the previous build on a loaded sandbox
  (best of three frames), DamagedHelmet takes about 2.5 times the hemisphere shader (220 to 285
  against 88 to 109 ms); 16x anisotropic filtering is most of the gap on a CPU rasterizer (1.8
  times without it), and the rest is the image-based lighting and the depth prepass. Sponza moved
  within the noise (283 against 266 ms in the quieter run). On a GPU anisotropy is close to
  free; the numbers are recorded to compare later changes, not to tune for llvmpipe.
- Progress: direct and image-based light take three terms beyond the Sample Viewer: specular
  antialiasing widens roughness by the screen-space variance of the normal (Tokuyoshi and
  Kaplanyan 2021) for the base and clearcoat lobes, direct GGX light is compensated for
  multiple scattering with the directional albedo of the split-sum table (Fdez-Aguera 2019, as
  the environment already is), and specular occlusion follows Lagarde's approximation from the
  ambient occlusion. A stage that defines `PRISM_AMBIENT_OCCLUSION` and
  `ambientOcclusion(Surface)` hands in a bent normal and visibility (the hook for a later GTAO
  pass); without it the material's occlusion texture is the visibility and the normal the bent
  normal.
- Evidence: benchmark of 2026-12-11 under the reference's lighting (std.prism.validation.001): the
  conformance tier scores a mean FLIP of 0.0091 (covered 0.066) and the assets tier 0.0077
  (covered 0.086); the Compare* scenes score 0.0046 to 0.0136. Primitives without normals were
  shaded with smoothed vertex normals where glTF requires flat ones: RecursiveSkeletons went from
  FLIP 0.0639 to 0.0164 once the forward shader took the triangle's normal from the derivatives of
  the world position (`ShaderKey.FlatNormalBit`, tested in `tests/cases/integration/materials.swg`).
  Remaining, by scene: MultiUVTest 0.0190 and VertexColorTest 0.0126 show a uniform shift of 1 to
  3 codes on flat diffuse faces, the L2 harmonics against the viewer's Lambertian cube;
  NodePerformanceTest 0.0137 (IoU 0.84) is sub-pixel geometry, measured while a box resolve of
  HDR samples weighed bright samples more than the reference's resolve of display values (now
  tone-mapped weights, below; not yet scored again).
- Decision: the specular cube is prefiltered by filtered importance sampling (Colbert and
  Krivanek) whose samples read the radiance mip one level finer than their footprint, with 256
  samples per texel on the sharpest filtered level and twice as many on each rougher one (the
  studio takes 128). Reading the mip of the full footprint, as the Sample Viewer does with 1024
  samples on every level, blurs the lobe by a bias that only falls as 1 / samples. Against the
  converged integral (16384 samples), RMS error per level from roughness 0.25 to 1 on
  Cannon_Exterior: 0.56/0.78/1.24/1.96% before, 0.54/0.42/0.36/0.33% now; studio
  1.25/1.73/2.79/4.67/8.48% before, 1.20/0.96/0.79/0.68/0.61% now. Two levels finer is better
  still on smooth panoramas (0.45% to 0.18% with 128 samples) but lets a small bright sun alias
  between samples (8% to 37% on a synthetic 1.8-degree sun of radiance 2000, against 2% to 32%
  before and 3% to 9% at one level finer). DamagedHelmet renders within 1/255 of the previous
  bake under Cannon_Exterior and 6/255 under the studio (mean FLIP 0.0003 and 0.001).
- Cost: baking on lavapipe (4 shared cores), each step submitted and waited for: Cannon_Exterior
  (1024 by 512, 256-texel cubes) loads in 5 ms, uploads and draws its radiance cube with mips in
  35 ms, prefilters its specular cube in 1.1 s (2.5 to 2.75 s with the former 1024 samples), its
  sheen cube in 55 ms and its harmonics in 3 ms; the BRDF table (256 texels, 512 samples) takes
  about 200 ms and the studio 0.26 s. On a GPU each of these is a few milliseconds; the numbers
  order the work, not its absolute cost.
- Decision: baked environments and the BRDF table are cached on disk
  (`Prism.EnvironmentBakerOptions.cacheDirectory`, `src/lighting/environmentcache.swg`), one
  versioned file per result: a header (magic, version, kind, key, payload size and xxHash64), then
  the radiance, specular and sheen cubes in their format (16-bit floats by default) and the
  harmonics. The key hashes the image, the options, the device identity
  (`Prism.DeviceFeatures.identity`: vendor, device, driver version) and the filter shader sources,
  so another driver or shader never reads a stale result; a file of another version or key, or a
  damaged one, is baked again and replaced through a temporary file renamed over it. A cached
  environment costs a file read and an upload on the renderer's thread, bit-identical to the bake
  (Vulkan tests compare every texel). The renderer puts cooked content in `cache` under
  Prism's default cache root, beside the device's SPIR-V and pipeline caches. Windows uses
  `%LOCALAPPDATA%/Swag/Prism`; when local application data is unavailable, the root is
  `swag-prism` under the temporary directory. Tests use no implicit cooked-content cache.
  The renderer bakes the studio at the
  first frame without an environment, not in `Renderer.create`. Measured on lavapipe with
  DamagedHelmet at 640 by 360 under Cannon_Exterior (`prismbench -environment`, quiet machine,
  three runs each): device open and renderer 0.25 s, environment 1.05 to 1.3 s before; 0.23 to
  0.27 s and 0.87 to 1.09 s on a cold cache; 0.11 s and 0.05 s once cached. `Renderer.create`
  alone: about 125 ms before (the BRDF table and the studio submitted, not waited for), 115 ms
  cold, 3.5 ms cached; a first frame lit by the studio 0.28 s cold (the bake, then reading it
  back for the file) and 34 ms cached. A cold bake now waits for the GPU to read the result back:
  the cost the old path hid behind other work.
- Decision: the sheen filter draws half vectors from the Charlie lobe truncated at 45 degrees,
  the only ones that reflect the normal above the horizon (sampled whole, all but 2% of the
  samples were wasted at a sheen roughness of a third), and reads the radiance one level finer
  than the footprint. Against the converged integral for a 7-degree sun of radiance 40 (levels 1
  to 3 of a 32-texel cube): 8192 samples err by 26/4.9/2.8% before and 0.47/0.28/0.23% now; the
  default 64 samples by 59/40/36% before and 24/26/26% now, the noise of the samples on the sun
  (16% with 128, 9% with 256). CompareSheen goes from FLIP 0.0149 to 0.0145 against the Sample
  Viewer; SheenChair, SheenWoodLeatherSofa and ToyCar move within 0.0002.
- Progress: `Prism.ToneMapper.Agx` adds AgX (Sobotka's base transform, Wrensch's polynomial fit
  of its sigmoid, default look), with a Vulkan test that a gray ramp from -8 to +3 stops maps
  monotonically and that colors match a CPU reference. `Prism.RenderSettings.autoExposure`
  meters the scene: a compute pass builds a 64-bin histogram of log2 luminance over a half-size
  copy of the scene color, a one-thread pass averages it between the 10th and 90th percentiles
  (Unreal's histogram exposure), clamps the result to an EV100 range, applies the compensation
  and adapts toward it exponentially in time; the output pass reads the exposure from a buffer,
  so nothing goes back to the CPU. Off by default: manual exposure stays the reference. A Vulkan
  test checks the stored EV100 against a CPU meter of the same histogram for a uniform and a
  split image, within 0.001 EV.
- Progress: the environment cache is bounded and its write leaves the renderer's thread. Its
  files live in the local tier of the cook cache, which keeps `CookOptions.localBudget` (4 GiB by
  default) by evicting the least recently written or read files, those of keys no longer
  computed included; the first write of a process also removes the `.prismibl` files of the
  format before the cook cache, which no key reads and the cook cache never evicted.
  `IDevice.readTextureBytes` reads a level back as the texture stores it, so the cubes reach the
  payload without a round trip through 32-bit images, and `EnvironmentCache.write` hands the
  payload to a `Swag.Work` of the shared pool, which packs, compresses and publishes it through a
  temporary file renamed over the final one. A read of a result still being written waits for
  it; the renderer, the baker and the cache wait for pending writes before the cook cache goes.
  Headless tests cover eviction order, the budget at open and after a write, recency on read,
  old keys, the legacy files, a reader polling a file while it is written, and a drop with a
  write in flight. The bake still waits for the GPU to read the cubes back.
- Decision: the multisampled scene color resolves with tone-mapped weights (Karis): each covered
  sample weighs `alpha / (alpha + luma)` of its premultiplied radiance, which averages
  `c / (1 + luma(c))` and inverts it, while the coverage in alpha stays the plain average the
  output pass composites with (`src/renderer/shaders/sceneresolve.frag`). The device contract
  gained a custom resolve (`TargetDesc.resolve`): the Vulkan device leaves color image zero out
  of the attachment resolve and, once the last part of each pass over the target ends, draws the
  pipeline into it with the multisampled image on unit zero, so every reader of the resolved image
  (output pass, TAA and upscalers, screen-space copies, transmission copy, readbacks) sees the
  weighted value. A single-sample target, or a device that cannot sample that sample count,
  ignores it. Tested by `tests/cases/integration/sceneresolve.swg` (lavapipe: every pixel of a
  bright edge over a dark opaque background equals the analytic weighted value for the covered
  samples the box resolve counts; over uncovered samples the coverage stays the box share) and by
  the recorded wiring in `tests/cases/functional/renderer.swg`.
- Cost: on lavapipe (4 shared cores) a cleared pass over a 1280 by 720 target of four RGBA16F
  samples takes 14 to 15 ms with the attachment resolve and 20 to 25 ms with the tone-mapped one;
  a pbr-material-gallery frame at 1280 by 720 (screen-space effects off, read back) moved within
  the noise, 211 to 218 ms best and 252 to 256 ms median against 211 to 212 and 258 to 268 ms.
  The resolve runs after every pass over the scene color, the depth prepass included, whose
  result the forward pass replaces: as the attachment resolve did.
- Next: raise the sheen samples, or spend them by level as the specular filter does, once
  measured on fabric scenes (64 samples still err by a quarter on a small sun). Resolve the scene
  color only after the passes whose result a reader takes (not after the depth prepass), and score
  NodePerformanceTest again with the tone-mapped resolve. Extract the sun of an HDR environment into a directional light instead of clamping
  radiance beyond the 16-bit float range (which would also remove the sun aliasing above), and
  dering the harmonics. Score the Compare* and assets tiers against the Sample Viewer under its own
  environment once std.prism.validation.001 can render it.
- Next: Use the [Arc corpus](../bench/render-benchmark/reports/intel-arc-corpus.md) as a
  historical control. The materials tier averages 0.01229 FLIP, 0.99009 SSIM and 0.97471
  silhouette IoU at 640 × 360. Recheck object masks and edge crops at higher resolutions before
  tuning lobes. Retain the exclusions for defective reference normals until corrected.
- Done when: the Compare* scenes and the assets tier match the glTF Sample Viewer under the same
  environment within an agreed FLIP score.
- Related: std.prism.validation.001, std.prism.materials.002, std.prism.gi.001, std.prism.materials.003

### std.prism.materials.002 — Support every ratified glTF material extension

- Tags: #feature #conformance #gpu #rendering #3d
- Evidence: `Prism.Material` carries the parameters and textures of every ratified material
  extension and the importer fills them, with `KHR_texture_transform` and
  `KHR_materials_variants`; `Material.features()` and `Material.textureMask()` give the bits a
  shader permutation is built from. Verify the combinations across passes in std.prism.validation.033.
- Decision: share surface evaluation across opaque, transparent and visibility paths.
  Compare the `SurfaceCore` returned by `core` in `src/renderer/shaders/material.swg`
  before testing the lighting and layer order against the glTF Sample Viewer.
  Material parameters occupy one table record per material
  (`MaterialConstants` in `src/renderer/shaders/material.swg`), indexed per draw, with each texture's
  coordinate set and transform rows; it is laid out to become a storage buffer read by index when
  the Vulkan backend arrives. Blocks and samplers carry explicit set and binding numbers in a GLSL
  4.50 form (`src/renderer/shaders/prelude.glsl`) that a 3.30 prelude maps to names.
- Progress: the forward shaders read texture coordinate sets 0 to 3 with `KHR_texture_transform`,
  `COLOR_0`, the three alpha modes, double-sided lighting, emissive strength and unlit, then
  clearcoat, specular, IOR, sheen (the Charlie sheen albedo in the BRDF table's alpha channel
  and a Charlie-prefiltered sheen cube baked by `Prism.EnvironmentBaker`), iridescence,
  anisotropy, transmission, volume, diffuse transmission and dispersion, each a shader feature bit
  (std.prism.021). Transmission samples a copy of the opaque scene color with its mip chain,
  made by a declared render graph pass after the opaque passes, at a level chosen from roughness
  and IOR; transmissive surfaces draw in the transparent pass after it. Side by side with the
  reference screenshots, `CompareClearcoat`, `CompareSheen`, `CompareIridescence`,
  `CompareAnisotropy`, `CompareTransmission`, `CompareVolume`, `TransmissionTest`,
  `DragonAttenuation`, `SheenChair`, `ClearCoatCarPaint`, `IridescenceLamp`,
  `DiffuseTransmissionPlant`, `EmissiveStrengthTest`, `MultiUVTest` and `TextureSettingsTest`
  show each effect. An OpenGL test checks a texture transform and a second coordinate set.
- Progress: punctual, sun and area lights go through the same `shadeLight` with every layer.
  For area lights the base and clearcoat specular lobes are LTC integrals, diffuse the cosine
  integral of the shape; sheen, transmission, diffuse transmission and iridescence use the
  direction toward the light's center with its integrated irradiance, and anisotropic lobes the
  isotropic LTC of the geometric mean roughness. These approximations are documented in
  `material.glsl` (std.prism.shadows.001).
- Evidence: benchmark of 2026-12-11 (std.prism.validation.001), materials tier mean FLIP 0.0096 (covered
  0.091), every scene rendered. Defects seen side by side with the reference, by scene and FLIP
  (covered FLIP): sheen is too saturated and too dark at the rim, the reference's fabric whiter and
  duller: SheenChair 0.0233 (0.266), ToyCar's cloth 0.0128 (0.175), SheenWoodLeatherSofa 0.0127
  (0.105), CompareSheen 0.0122 (0.117); suspect the sheen albedo scaling (the viewer reads
  `lut_sheen_E.png`) and the Charlie environment term. Anisotropic reflections differ at grazing
  angles on CompareAnisotropy's second sphere, 0.0135 (0.134). Transmission: the dial under
  ChronographWatch's glass is brighter and crisper than in the reference, 0.0115 (0.086); the
  bottles behind CommercialRefrigerator's door are blurred and offset differently, 0.0209 (0.124);
  the roughest column of TransmissionRoughnessTest is darker, 0.0118.
- Evidence: what transmission owes in those scenes, measured on copies of the scenes with the
  glass removed or changed, rendered by both renderers (1280x720, against one build). Most of the
  error is not in the glass: CommercialRefrigerator scores FLIP 0.0213 with its door glass and
  0.0197 without it, ChronographWatch 0.0149 with its cover glass and 0.0139 without it; the rest
  is the opaque interior, its lighting and the aliasing of thin bottles and dial marks. The glass
  part comes from how the Sample Viewer builds its transmission source: a 1024 by 1024 RGBA8
  texture of linear radiance, so values above one are clipped (the watch hands' highlights read
  darker through its glass), magnified without filtering at level 0 (its smooth glass shows the
  dial resampled, Prism's shows it sharp), mipmapped by a box filter and read at level
  `10 r`, a lobe that covers `2^(10 r) / 1024` of the width and of the height: wider than high on
  a wide view, where a refrigerator door of uniform roughness 0.4 shows horizontal streaks in the
  reference and round blur in Prism. Prism keeps the HDR copy at the view's resolution and a
  round lobe; these differences stay.
- Progress: rough transmission blurs over the same share of the view at every resolution. Prism
  read its copy at level `log2(max(width, height)) r`, a lobe of `max(width, height)^(r - 1)` of
  the view, which shrinks as the resolution grows (at r = 0.5, 1/36 of a 1280-pixel view and 1/62
  of a 3840-pixel one). The lobe now covers `(2^(10 r) - 1) / 2^10` of the view's mean extent
  `sqrt(width height)` beyond one texel (`transmissionFootprint` in `material.glsl`): the area of
  the Sample Viewer's lobe, round, and no blur for a smooth surface at any size. Vulkan tests
  (`tests/cases/integration/transmission.swg`) show it: behind a slab of roughness 0.7 a step
  rises over 0.102 of a 128-pixel view and 0.100 of a 512-pixel one (0.188 and 0.150 before);
  smooth surfaces and an index of 1 do not blur it; a volume turned 35 degrees shifts it to where
  the refracted ray leaves the thickness, given in node units (7.8 pixels predicted, 8.1
  measured, the same with half the thickness under a node scaled twice). Benchmark against the
  same build without the change: TransmissionRoughnessTest FLIP 0.0120 to 0.0116,
  CommercialRefrigerator 0.0213 and ChronographWatch 0.0149 unchanged, DragonAttenuation 0.0090
  to 0.0088, GlassHurricaneCandleHolder 0.0131 to 0.0137, CompareTransmission, CompareVolume,
  TransmissionTest, AttenuationTest, MosquitoInAmber, GlassVaseFlowers and USDShaderBallForGltf
  within 0.0001.
- Progress: the levels of the transmission copy keep the mean of the scene. The copy has the
  size of the view, whose levels are rarely halves of each other (720 rows give 45, 22, 11, 5, 2),
  and the linear blits of `generateMipmaps` read a fixed two by two neighborhood: five texels down
  to two read four of them and skip the middle one, and coarser levels compound it. On
  TransmissionRoughnessTest's frame the 1x1 level read 0.032 where the scene's mean is 0.040, the
  middle of the view, where the object is, lost; on a 200x120 view a white square in the middle
  read 0.36 instead of 0.017. A compute dispatch per level (`shaders/downsample.comp`, through
  storage images) now averages the exact area each texel covers, the box filter the Sample
  Viewer's power-of-two source gets from `generateMipmap`; a device without storage textures
  keeps the blits. A Vulkan test puts the roughest glass in front of a white square on black and
  in front of a white wall, at 200x120 and 160x90: it transmits the square's share of the view
  (0.045), where the blits gave 0.49. Benchmark against the build of the previous step:
  TransmissionRoughnessTest 0.0116 to 0.0112 (its two roughest columns from 47 and 40 codes to 53
  and 46 against the reference's 59 and 50, middle row), CommercialRefrigerator 0.0213 to 0.0211,
  the other transmission scenes within 0.0001. The Vulkan device bound a storage texture given
  to a texture unit with the read-only layout although it keeps storage images in `GENERAL`;
  the unit now takes the image's layout.
- Remaining for transmission, by scene, against the build before these two steps:
  TransmissionRoughnessTest 0.0120 to 0.0112, CommercialRefrigerator 0.0213 to 0.0211,
  ChronographWatch 0.0149 and IridescenceLamp 0.0155 unchanged (their error is outside the
  glass: the lamp's shade and the watch's metal), GlassHurricaneCandleHolder 0.0131 to 0.0137
  (its thick glass rim, attenuated to near black, reads slightly less blurred). The gaps that stay
  are the differences of the Sample Viewer's source listed above, chiefly its lobe stretched with
  the aspect of the view. A physically based blur would grow with the distance from the surface
  to what it refracts, read from the scene depth, as the volume thickness of the next step would.
- Evidence: on AnisotropyBarnLamp with the same camera and constant sky, the clear bulb nearly
  disappears in Prism. It has a dark silhouette in Babylon.js and a visible glass outline in
  Cycles. The bulb has no ambient occlusion texture, and the node is unscaled. A bounded
  ray-query grid restores a smooth pane's reflection of an off-screen panel, but does not
  change the bulb. On the isolated bulb mask, the Cycles transmission pass supplies about
  90% of the luminance. A two-interface prototype on the same camera lowers the bulb crop's
  mean absolute display error from 13.94 to 12.65 codes even at full resolution, with much
  of the outline still missing. The raster path uses the prefiltered environment for projected
  exits outside the opaque scene copy. Separate the exit Fresnel and subsequent internal paths
  in the bulb reference before adding rays to the real-time path.
- Evidence: the amber beads of the intact Stained Glass Lamp are lit mainly by transmission.
  With the aligned Cannon Exterior panorama at 640x400, yaw -30, pitch 15 and vertical FOV
  45, the Cycles light passes attribute 82 percent of the linear luminance on the 1,118-pixel
  bead mask to transmission and 10 percent to glossy reflection. PBR Neutral display-linear
  mean luminance is 0.047 in Prism and 0.100 in Cycles. Reducing the Cycles transmission-bounce
  limit to one, two or four leaves 82, 86 or 98 percent of the reference luminance, respectively.
- A geometric trace of those pixel centers on the original asset finds 387 rays that leave the
  beads for the sky directly and 71 that do so after one internal reflection. For the direct
  exits, sampling the HDR along the exit direction yields mean linear luminance 0.124 after
  tint and both Fresnel terms. Sampling along the camera direction with the same weights
  gives 0.029, and Cycles gives 0.130 for the same pixels. The rest hit other geometry after
  exiting or need another intersection test. The bead draw's projected world bounds cover
  11,842 pixels in this view. The mirror grid's quarter-rate footprint has even one eligible
  sky-exit neighbor for only 245 of the 458 sky-exit pixels, before depth rejection.
  Prototype full-resolution exit queries within a fixed budget for small visible volumes.
  Compare two interfaces and one internal reflection against the same probe-lit scenes.
- The single-sample traced view now gives smooth volumes a full-resolution sky exit pass.
  Fewer than 40,960 dispatch pixels are admitted, including padding. The pass finds the entry and
  exit of the same instance and may follow one total internal reflection. Outgoing rays that
  hit geometry retain the layered scene copy, including when that geometry uses alpha blend.
  The nearest pane depth restricts the primary query where that depth is already available.
  The integration control checks the filtered sky, opaque and blended blockers, and the budget.
  Under the aligned panorama the amber mask mean rises from 0.047 to 0.082 in display-linear
  units (Cycles 0.100). Submission reversal matches at yaw -60, -30 and 0, and a camera orbit
  runs 18 frames. Vitrine, Commercial Refrigerator and A Beautiful Game match the previous
  pixels in three views each. The new pass takes a median 13.6 ms across three 640x400
  software Vulkan runs, down from 22.2 ms in the initial prototype before seeding the entry
  ray with the pane depth. Measure the pass on a hardware GPU and examine radiance from
  scene hits and longer internal paths on the remaining dark parts of the beads.
- Sky exit queries reject candidates behind the opaque G-buffer before tracing. With a
  nearest-pane depth image, that depth locates the candidate. A view without one uses the
  nearest depth of the projected volume bounds as a conservative lower bound. Deformed draws
  disable the bounds-based rejection. Views without opaque draws skip the extra depth read.
  A cropped volume-only depth pass preserved pixels, but the raster cost offset the ray
  savings on the lamp and increased the combined time on the sphere arrays. Reusing the
  existing depths preserves all twelve public-scene views and the lamp's reversed submission.
  At 640x400 on software Vulkan, the median of three pass medians drops from 13.53 to
  10.70 ms on the lamp, and from 7.35 to 6.50 ms on a sphere array partially hidden by
  an opaque panel. Both image pairs are pixel-identical.
- Progress: the glass reflection pass stores and dispatches only the workgroups covered by
  the projected glass bounds. It keeps the same camera rays and forward filter, including at the
  viewport edge. The mirror panel, the panel moved to the edge of the view and AnisotropyBarnLamp
  give identical pixels at 640x400. Software Vulkan pass medians in those views fall from
  0.83, 0.70 and 0.77 ms to 0.57, 0.45 and 0.54 ms; hardware timings are still needed.
- The glass reflection pass shades its reflected hits with the same direct-light evaluation as
  the opaque reflection tracer. It traces shadows for the directional lights already selected
  by the raster light grid, up to four, on the bounded mirror grid. The native regression uses
  a red panel outside the camera and a blocker on its light path. The lit panel and its shadow
  appear in Prism and Cycles. The Babylon.js test without world-space rays shows no panel.
  The reversed submission matches all pixels at yaw -12, 0 and 12 degrees. On software
  Vulkan at 384x384 with one directional light, the median of three glass pass medians is
  0.70 ms before and 0.75 ms after. Vitrine, Commercial Refrigerator, A Beautiful Game and
  Stained Glass Lamp under the shared panorama keep their previous pixels at three angles.
- The glass reflection pass finds point and spot lights in a world-space hierarchy over their
  positions. Bounding each branch's incident irradiance lets the traversal skip it once two
  stronger candidates have been found. The pass visits up to 24 nodes and traces up to two local
  shadows per reflected hit. It rebuilds the hierarchy when the local light records change.
  In the off-screen panel control, the mean red channel rises from 0 to 114 display codes.
  Cycles gives 126 and Babylon.js stays near zero in the same patch. A blocker darkens the
  panel in both Prism and Cycles. The captures match with 128 remote lights added, and 18
  orbit frames match after reversing submission. At 800x500 on software Vulkan, the median
  glass pass goes from 1.11 to 1.17 ms with one light and from 1.14 to 1.99 ms with 128 remote
  lights added. With 129 nearby lights the new pass takes 2.40–3.36 ms across three runs and
  matches across reversed submission. A dense group of nearby lights still needs a way to
  estimate contributions beyond the two selected lights.
- The hierarchy also bounds the range of each branch. The traversal skips the branch when
  every light center is farther from the hit than the longest light range. An unlimited
  member keeps the branch eligible. At 800x500 on software Vulkan, the median glass pass
  drops from 1.87 to 1.40 ms with 128 remote lights added. The single-light pass takes
  1.25 ms in both versions, and a compact group of 129 off-screen lights goes from 2.23 to
  2.27 ms. The two versions produce identical pixels in the four paired workloads.
- The foremost glass now traces a GGX sample above roughness 0.1 within its existing ray grid.
  Four neighboring cells cover different strata, which rotate when the view accumulates frames.
  The forward resolve uses a depth-aware tent for the glossy samples and fades to the probe or
  environment reflection between roughness 0.25 and 0.30 at the default limit. A missed ray
  leaves its share to that fallback. The smooth glass keeps its four-tap resolve. The rear pane
  uses its probe and environment fallback because the grid represents the nearest pane.
- The direct transmission lobe now requires light behind the glass and beyond the refraction
  exit. The two placements of the punctual control isolate that lobe from specular reflection.
  In the off-screen panel view at roughness 0.18, the mean red signal above green and blue in
  the central patch rises from 0 to 81 display codes. Cycles gives 84 with the same camera and
  lamp. Reprojecting reflections through the virtual hit reduces the mean frame-to-frame
  change at the reflected panel's edges from 7.1 to 2.3 display codes in an 18-frame orbit.
  History is rejected when placements move, so an animated reflection needs the reflected
  target's previous position to get the same benefit.
- At 800x500 on software Vulkan, the median sum of the glass passes for the roughness 0.18
  control is 11.20 ms before and 13.62 ms after. For the 32-pane control at 384x384 the sum is
  220.37 and 208.33 ms. The refrigerator's opaque forward medians are 35.08 and 35.10 ms.
- Progress: with the G-buffer available, transmission reads its opaque depth at the projected
  exit. A sample in front of the glass falls back to the unobstructed view at the entry pixel.
  The Vulkan regression moves a red card from in front of a clear pane to behind its exit point.
  The card's screen-space duplicate disappears in the first position and its refracted image is
  visible in the second. The existing G-buffer supplies depth without another pass or ray.
  The lookup also checks the four contributing texels of the bilinear footprint. A foreground
  tap uses the view through the entry point, with the existing clamped G-buffer sampler.
  The native control removes a 13-code fringe at the silhouette, while the card moved behind
  the pane stays visible. Reversing submission gives identical images at yaw -12, 0 and
  12 degrees. At 512x512 on software Vulkan, three median transparent pass samples range
  from 4.94 to 5.16 ms before the fix and from 4.89 to 5.19 ms after it. In the three views
  each of Commercial Refrigerator, A Beautiful Game, Stained Glass Lamp and Vitrine, at most
  0.34 percent of pixels change by more than two display codes.
- Traced reflections carry light through a smooth, fully transmitting thin pane along the original
  ray. The traversal retains the nearest eligible pane before the shaded hit and applies its base
  color and dielectric Fresnel without another ray. A Vulkan regression compares a green pane with
  an opaque pane in the same position. On ChronographWatch, the mean displayed luma of the dial
  rises from 17.9 to 34.5 codes out of 255 (42.2 in the Sample Viewer); the original GLB's hands and
  gold numerals are visible under the glass in the hybrid path. At 640x400, whole-frame FLIP falls
  from 0.0495 to 0.0449 on the plain GLB and from 0.0495 to 0.0456 on the KTX-BasisU variant. The
  vase, hurricane candle holder and commercial refrigerator have the same scores.
  [ChronographWatch GLB and reference image](../bench/render-benchmark/README.md#modern-material-references)
- The forward glass reflection accumulates the tint and Fresnel transmission of up to two
  thin sheets on the reflected leg. The off-screen panel control retains 79 percent of its
  green radiance through one sheet against 83 percent in Cycles, and 44 percent through two
  against 60 percent in Cycles. Paths with three or more sheets before the hit and paths through
  rough or thick glass still use the forward fallback. Keep those cases distinct when comparing
  multiple panes with a fixed ray budget.
- The shadow ray from a hit in a forward glass reflection to a punctual or directional light
  transmits through up to two smooth thin sheets. It stops at an opaque hit or a third sheet,
  using the same query. Transmission on the reflected and light paths multiplies independently.
  The Vulkan control covers clear and blocked light, one and two light filters, overflow, and
  a different sheet on each path. On the lit off-screen panel, the mean absolute linear RGB
  error against Cycles goes from 0.076 to 0.021 for one light filter and from 0.043 to 0.016 for
  two. The Babylon.js 9.39 OIT capture shows the punctual highlight without the off-screen
  panel's reflection. At 800x500 on software Vulkan, the median glass reflection pass goes
  from 3.00 to 3.13 ms with one filter and from 7.72 to 7.97 ms with 32 filters. The Sponza
  control schedules no glass reflection pass and its images match.
- Alpha blend films encountered on that shadow ray multiply their uncovered fractions. The
  off-screen panel with 12 films at 16 percent opacity retains 9.5 percent of the unobstructed
  signal in Prism and Cycles with 32 transparent bounces. With a green pane plus a 50 percent
  opacity film, Prism retains 44 percent of the green-pane signal and Cycles retains 21 percent.
  Isolate the film's effect on Cycles shadow caustics before using the mixed result to tune
  Prism's transmission.
- The reflected ray composites the nearest two unlit blend films in depth order. A thin
  sheet filters the film radiance behind it. Lit films and the tail beyond the two retained
  films still sample coverage. Blender's glTF importer exposes unlit materials only to camera
  rays. The mirror comparison also exposes those films to singular reflection rays while
  keeping the authored colors and opacity.
- On Mesa lavapipe 25.0.7 the watch clasp's anisotropic base-color fetch returns a non-finite
  value over 1,078 pixels. Those pixels render white even with the environment intensity at zero.
  The same executable and GLB on lavapipe 26.1.6 give black at zero intensity and a finite silver
  reflection with the benchmark environment. Babylon.js 9.39 shows a silver clasp and reads
  the same baked occlusion there. The Khronos Sample Viewer shows a darker clasp. Use the
  updated driver for these comparisons.
- Evidence: a depth-scaled Snell/GGX cone makes a near and a far stripe pattern distinguishable
  through the same frosted pane. The far pattern's display contrast is 49 codes with one filtered
  sample and 56 with two GGX quantiles, against 58 in Cycles and 26 with Prism's current fixed
  footprint. Babylon.js gives 174 at both distances. The prototype makes the refrigerator's
  bottles too sharp: its FLIP against the Sample Viewer rises from 0.0375 to 0.0411, and its mean
  luma error in the door region against Cycles rises from 25.4 to 29.6 codes. Keep the existing
  filter until the cone accounts for more than the nearest depth at its center.
- Evidence: generated tangents are not the cause of CompareAnisotropy's cap. The importer now
  generates missing tangents with MikkTSpace (`Primitive.generateTangents`, `src/scene/geometry/mikktspace.swg`)
  instead of the renderer's per-vertex average. In devmode its corners match the Sample Viewer's
  MikkTSpace build to 6e-7 on the 18 corpus scenes that need generated tangents, except one
  SheenWoodLeatherSofa corner that a double-precision port of the C code also gets differently.
  Release, which contracts into fused multiply-adds, also flips 51 of PlaysetLightTest's 367,383
  corners and one of DamagedHelmet's, on near-degenerate faces. Rendered before and after, 15 of
  those scenes and three with stored tangents keep the same FLIP to 0.0001; CompareAnisotropy
  stays at 0.0149 (covered 0.148) with at most 5 codes changed. In a
  close-up, the reference's spiral cap still shows bright radial wedges and Prism's weaker wedges
  under concentric rings. The generation adds about 130 ms to ToyCar's import (108,936
  triangles, 42 to 175 ms) and 115 ms to PlaysetLightTest's (129,693 triangles).
- Progress: emissive strengths above the display range glow through
  `Prism.RenderSettings.bloom`: the downsample chain of Jimenez 2014 (13 taps, the Karis average
  left out so the chain keeps the mean) and a tent upsample, in compute over storage buffers,
  mixed into the scene color as `color * (1 - k) + bloom * k`, which conserves energy. A Vulkan
  test lights an 8 by 8 square in a 64 by 64 frame and checks that the chain keeps its mean
  within 0.1 percent over four levels and that the displayed total stays within 2 percent.
  Emissive surfaces also light the scene as area lights (std.prism.gi.002).
- Decision: the sheen is one lobe everywhere, Charlie with the visibility of Estevez and Kulla.
  The prefiltered sheen light is scaled by that lobe's directional albedo, the same value the
  layers under the sheen lose (`iblSheenAlbedo`), clamped to one where the visibility fit
  overshoots at low roughness and grazing angles. Before, the light was scaled by the albedo of
  a Charlie lobe with Ashikhmin's visibility, as the Sample Viewer does, which differs from the
  share removed by up to a quarter of the light: under a uniform environment a white sheen over a
  white layer reflected 1.17 of the light at sheen roughness 0.3 seen at cosine 0.2, and 0.93 at
  roughness 1 and cosine 0.5. `tests/cases/integration/environment.swg` checks that white
  furnace and the table against an independent integration of the lobe.
- Evidence: the sheen differences with the reference come from the reference. Decoded, the Sample
  Viewer's `lut_sheen_E.png` holds the sRGB encoding of this directional albedo (to three
  decimals for sheen roughness 0.4 to 1, with the roughness clamped near 0.26 below), and the
  viewer reads it as linear: at roughness 0.5 seen at cosine 0.5 the base layer loses 0.47 of its
  light instead of 0.19, hence the whiter, duller fabric. Its Charlie table (`u_CharlieLUT`, baked
  in `ibl_filtering.frag`) draws half vectors from the Charlie distribution without dividing by
  their density, and evaluates the distribution with the perceptual roughness where the samples
  use its square, so its sheen light is 10 to 40 percent above the integral of its own lobe (1.65
  against 1.19 at roughness 0.1, cosine 0.05). Neither is reproduced. The consistent lobe moves
  the four sheen scenes further from the reference (2026-12-11, FLIP and covered FLIP, before ->
  after): SheenChair 0.0233 (0.266) -> 0.0260 (0.297), SheenWoodLeatherSofa 0.0132 (0.108) ->
  0.0145 (0.119), ToyCar 0.0132 (0.181) -> 0.0166 (0.228), CompareSheen 0.0123 (0.117) -> 0.0149
  (0.141); no other scene of the corpus has a sheen, and the GGX channels of the table are
  unchanged. These scenes cannot pass the image score against this reference without copying its
  defects; they need a reference that integrates the lobe.
- Evidence: the anisotropic GGX (distribution, height-correlated visibility, `alphaT = mix(alpha,
  1, strength^2)`, `alphaB = alpha`), the direction from the texture and rotation, and the bent
  normal of the image-based term are the Sample Viewer's formulas. CompareAnisotropy's second
  sphere still differs: on its spiral cap the reference shows bright radial wedges, Prism a darker
  cap with concentric rings. Suspect the tangent frame on the cap, where the texture coordinates
  converge: Prism averages face tangents per welded vertex (`computeTangents` in
  `src/renderer/renderer.swg`), the viewer unwelds the mesh and runs MikkTSpace.
- Next: on CompareAnisotropy's spiral cap, compare the anisotropy direction and strength Prism
  reads from the anisotropy texture with the Sample Viewer's, then the normal map's ring grooves
  under its sampling; the tangent frame already matches. Add
  `KHR_materials_variants` switching from the viewer; volume thickness from the scene's depth
  instead of the authored factor alone.
  For mixed reflections, extend the ordered path to lit alpha layers using the existing
  material, probe and light evaluation. Measure how to share the shadow-ray budget between
  layers. Test colored lighting and film composition with a moving camera, a moving film and
  a moving reflected object. Reduce the remaining noise beyond the two retained films.
  Compare the mixed film and tinted-glass shadow with and without Cycles shadow caustics.
  Measure reflected detail and history rejection on the watch's dial, hands, numerals and clasp,
  and at the edges of glossy panes. Use the intact Commercial Refrigerator to check rough
  refraction at several depths and the rejection of foreground samples. Use the closed glass
  in A Beautiful Game to check exit distance and chromatic attenuation. On the Stained Glass
  Lamp, separate radiance after the exit from the contribution of subsequent internal paths,
  then test the missing bead energy under the existing ray budget. Measure the effect of more
  than two thin sheets, rough sheets and closed volumes in reflection and light paths before
  changing the current fallbacks.
- Evidence: `transmissionSample` tests the four opaque depths at level zero before sampling
  the color at the roughness-dependent LOD. A foreground card outside those four depths can
  still contribute to the coarse color mip that the glass reads. Add a rough pane over a
  blue backdrop and move a red opaque card through the outer part of its refraction footprint.
- Done when: every scene of the materials tier passes the image score of std.prism.validation.001.
- Related: std.prism.013, std.prism.materials.001, std.prism.021, std.prism.materials.003

### std.prism.materials.003 — Render opaque and transparent surfaces through separate paths

- Tags: #feature #optim #gpu #rendering #3d
- The forward transparency benchmark includes Vitrine, an assembly of five public models behind
  independently placed glass panes and translucent films. At 640x400, 46,411 pixels from the front
  orbit see transparent fragments from at least two of the nine object groups. A pixel sees up to
  five groups and nine fragments. Babylon.js shows both films through the front pane. The
  original Prism capture missed them in this layout. The [checked-in fixture and reference
  views](../bench/render-benchmark/README.md#forward-transparency) cover three orbit angles
  with the same daylight panorama and display enclosure in Prism, Babylon.js and Cycles.
- Measured at one sample per pixel, the original Bistro has up to 223 alpha fragments in the
  oblique street view and 234 in the front view at 640x360. The Stained Glass Lamp has up to six
  refractive fragments at 640x400. A bounded compositor needs an overflow strategy for the dense
  cases. In a separate two-plane alpha test, reversing the roots changes 14,020 pixels at
  256x256 in the center-sorted path. The physical front surface switches at the crossing.
- One primary query keeps up to two lit blend receivers in front of opaque geometry. A
  single receiver gets both short visibility rays. When
  a third receiver is visible, the primary query retains coverage sampling for the stack.
  The spatial filter follows a placement across slot changes. In the 128-film control,
  keeping only the nearest films lifted the mean of the central patch from 94 to 122 sRGB
  codes. Coverage sampling retains 94, compared with 89 in Cycles. The Prism pictures
  match across reversed submission in both the dense control and the two-film orbit.
- At 800x500, three paired runs on software Vulkan put the sum of the median pass times at
  2.04 to 2.25 ms for the crossed films and 19.96 to 20.77 ms for the 128-film control.
  The grid still caps dispatch at 320 by 180 with at most three
  queries per active cell. Its extra sample and filtered result use at most 1.10 MiB.
  In the 18-frame two-film orbit with TAA, the mean frame-to-frame luminance step near the
  blocker drops from 6.73 to 3.30 display codes.
- Two receivers share the short rays according to their alpha compositing weights. Two
  comparable contributors get a ray each. A weaker one keeps a fraction of the second ray
  across a spatial group, with unsampled cells reconstructed by placement and depth. In the
  18-frame orbit with a 4% foreground film, the mean frame-to-frame luminance step at the rear
  contact drops from 5.81 to 3.73 display codes with TAA. Reversing submission gives the same
  frames. All frames of the separate orbit with a 50% foreground film match the previous
  allocation. The contact remains softer than in Cycles with the same HDR and camera.
- The contact patch on the 4% foreground control retains 0.89 of its open-side luminance in
  Prism under a uniform sky and 0.88 under the HDR. Cycles gives 0.76 and 0.65 respectively
  with the same camera. These are ratios of decoded display luminance. Using the first moment
  of the blocked rays to steer the probe's diffuse lookup brings the HDR ratio to 0.66 with
  two rays, but raises the mean 18-frame luminance step at the contact from 3.73 to 8.04
  display codes with TAA. Fixed spatial sample directions recover the motion stability and
  give a ratio of 0.84, with more visible spatial noise in the contact.
- Accumulating the directional moment before forward shading gives a contact ratio of 0.78
  with uniform light and 0.71 under the HDR. After 48 settling frames, the mean frame-to-frame
  luminance step at the rear contact in the HDR orbit drops from 4.15 to 2.48 display codes.
  The two coverage slots share history by placement, transform, side and reprojected depth.
  Clamping accumulated visibility to the current footprint brings the vacated contact up
  from 0.70 to 0.93 of its open-side luminance on the first frame after moving the blocker.
  The ray budget remains two short samples per active cell. Its history textures use at most
  2.64 MiB per view at the capped grid size.
- At 800x500 with TAA, three paired runs on software Vulkan put the summed median visibility
  pass times at 2.38 to 2.68 ms on the crossed films. The 128-film control gives 21.19 to
  20.69 ms and retains its previous mean within one sRGB code.
- Fully metallic alpha-blended surfaces use their short visibility rays for the visible GGX
  lobe. The grid keeps diffuse and reflected visibility separate across both depth slots and
  through history. On the dark-blocker control under HDR, the polished film's reflected
  luminance relative to the same patch with the blocker removed goes from 0.96 to 0.12.
  Cycles gives 0.15 and Babylon.js OIT gives 1.00. The rough film goes from 0.96 to 0.36
  compared with 0.34 in Cycles. Both films give identical 18-frame orbits after their scene
  roots are reversed. The visibility attenuates the environment portion of the reflected
  light and retains the local radiance from probes or traced reflections.
- At 800x500 under HDR, three paired Vulkan software runs give 3.08 to 3.09 ms for the
  two visibility passes on the polished film, with the same two short rays per grid cell.
  The crossed-film visibility passes take 2.68 to 2.78 ms, and the opaque forward pass
  takes 10.70 ms in both versions.
- The short GGX rays on two metallic films now return emission from their first covered hit
  in an emissive scene. In the HDR control, subtracting the dark-panel view gives reflected
  luminance gains of 0.33 and 0.43 after the change, up from 0.03 and 0.02. Cycles gives 0.39
  and 0.46 with the same camera. The two films keep identical images over an 18-frame orbit
  after reversing their submission. Moving the emitter out of the reflection clears the
  bright image on the first frame. The filter keeps emission and its coverage in the
  existing reflection samples and limits history to emission present in the current footprint.
- At 800x500 under HDR, the two visibility passes on the emitter control take 2.52 to 2.78 ms
  over three paired runs on software Vulkan. A 128-film metallic stack with an emissive
  background takes 14.63 to 14.37 ms in two paired runs at 640x400. The near-field pass uses
  the two short rays it already casts and the same history textures.
- Ordered metallic films trace emitters beyond the near field when the reflected lobe is
  narrow enough, with a reach capped at four times the probe contact radius. Dense stacks
  keep the short reach. With the emitter 1.15 m from the rear film, the reflected luminance
  gain under HDR is 0.33, up from 0.04. Cycles gives 0.36. An opaque card between the film and
  emitter brings the gain down to 0.04 in Prism and zero in Cycles. The orbit matches across
  reversed submission. On software Vulkan, the two visibility passes rise from 2.63 to
  2.98 ms at 800x500 on the emitter control and from 14.10 to 15.08 ms at 640x400 on the
  128-film metallic stack, whose pixels are identical.
- Newly sampled emission enters the history in proportion to its spatial coverage. In the
  18-frame HDR orbit, aligning the crops to the projected mirror image gives a mean frame
  step outside the bright stripe of 2.5 display codes, down from 8.5. The stripe retains a
  decoded luminance gain of 0.33, compared with 0.36 in Cycles. Moving the emitter reduces the
  old patch's gain to 0.033 on the first frame. The orbit matches across reversed submission.
  Finer reflected edges still fluctuate. Check reflection hit-distance reprojection within
  the two-ray budget before raising the sample count.
- The two alpha films in Vitrine cover 31,963 pixels at 640x400. Of those, 5,528 see both
  films and none see a third alpha fragment. In Bistro, more than two alpha fragments reach
  13,100 of 20,901 covered pixels from the front and 7,864 of 16,546 from the oblique view.
  Allocating more exact layers to every pixel is a poor match for both scenes.

- Evidence: blending needs the surfaces behind a fragment to be drawn first, so transparent
  surfaces cannot share the opaque path. The glTF material extensions (clearcoat, sheen,
  iridescence, anisotropy, transmission, volume) carry too many parameters for a G-buffer, and
  a G-buffer rules out MSAA at a sane cost. The micro-polygon goal makes per-triangle overdraw
  and material cost the limit at scale.
- Decision for opaque and alpha-masked surfaces: no classic G-buffer deferred path. The target
  is a visibility buffer, as Nanite and the meshlet renderers use. Geometry rasterizes instance
  and triangle identifiers, then a compute resolve shades each pixel once per material. Shading
  cost then no longer depends on triangle count or overdraw, which is the step toward meshlets
  and virtualized geometry. The clustered forward path uses a depth prepass and shares the
  same material functions and cluster light lists (std.prism.shadows.001). Alpha masking
  uses alpha-to-coverage with MSAA.
- Decision for transparent surfaces: a separate forward pass after the opaque passes, shaded
  with the same material functions and cluster lights. Draws are sorted back to front, which is
  what the glTF reference does. Sorting and compositing are separate steps, so order-independent
  modes can replace the sort while keeping the shading. Keep the nearest layers exact and
  accumulate deeper alpha fragments with weighted color and multiplicative transmittance.
- A Vulkan prototype uses two 64-bit atomic minima per pixel. Each minimum stores a packed
  depth and HDR sample. An insertion passes the displaced sample to the second slot and then
  to the weighted accumulation. Reversed submissions give identical slots at yaw angles of
  0 and ±15 degrees in the two-plane test. Its sampled linear red and blue agree with Cycles
  within 0.001, and Babylon.js depth peeling puts the same surface in front at each pixel.
  On llvmpipe with Bistro's measured fragment counts reproduced at 640x360, the HDR capture
  and weighted accumulation took 36.6–38.9 ms front and 18.1–19.9 ms oblique, versus 27.7 and
  9.9 ms for the sorted draw. Those timings cover synthetic geometry with constant material
  inputs and exclude the final resolve.
- Decision for transmission and volume: they do not blend. A graph pass copies the opaque scene
  color into a mip chain, and transmissive surfaces sample it with roughness-based level of
  detail in the transparent pass, as the glTF Sample Viewer does. The copy keeps the view's
  resolution and HDR range, where the Sample Viewer's is a 1024-texel square of clipped 8-bit
  values; its levels are exact box means of the level above, built by compute, so that views of
  any size keep their mean; and a lobe covers a share of the view that does not depend on the
  resolution, round, with the area of the Sample Viewer's (std.prism.materials.002).
- The copy includes the prefix of sorted alpha draws whose depth bounds are entirely behind
  all the transmissive surfaces. Prism draws that prefix before its existing copy and resolves
  the remaining draws in their existing order. The extra pass is present only in views with
  such a prefix. It shades each draw once and uses the existing copy, mip chain and ray budget.
  This covers separated layers.
- In a single-sample view with overlapping alpha draws and depth-writing glass, one depth
  image locates the nearest pane at each pixel. Alpha behind it enters the existing color
  copy. Alpha in front, or outside the coverage of the panes, is composed after the glass.
  The two alpha passes shade disjoint fragments and share the original mip chain. The Vulkan
  test checks a crossing on both sides, reversed draw order, and a masked-out pane. Multiple
  refractive layers, alpha against alpha, and multisampled mixed coverage still need a layered
  technique.
- The Vitrine stand uses two single-surface panes with glTF volume thickness. Blender's
  import binds color absorption to the volume of each mesh. A control render in Cycles
  at the same camera and daylight closed the panes at their declared 12 and 18 mm
  thicknesses. A patch through the side pane went from RGB (14, 51, 55) to (83, 106, 116)
  after PBR Neutral tone mapping. Closed-volume attenuation should be compared on A Beautiful
  Game while the Vitrine keeps its original geometry for ordering.
- Transmission reads the captured HDR color at the view's exposure and converts it back to
  scene radiance before shading the glass. With exposure set to 0.5, a half-opacity red card
  behind a pane transmitting half its red gives the expected display value 99; the green card
  in front stays at 137. On the untinted bench, Prism and Cycles both give RGB 186, 56, 75 on
  the red card behind the glass. Babylon.js gives 184, 59, 76 at the same point.
- Evidence: benchmark of 2026-12-11 (std.prism.validation.001). Prism's coverage now comes, like the
  reference's, from a frame over black and one over white, so the background seen through
  transmissive surfaces counts as uncovered in both: GlassHurricaneCandleHolder went from FLIP
  0.0140 and IoU 0.714 to 0.0100 and 0.982, IridescenceLamp from 0.0156 and 0.862 to 0.0135 and
  0.996, CompareTransmission's IoU from 0.962 to 0.997. GlassVaseFlowers keeps an IoU of 0.62
  with FLIP 0.0113: its glass covers about half of each pixel, where the half-coverage threshold of
  the IoU is unstable. TransmissionRoughnessTest's roughest column is darker than the reference
  (std.prism.materials.002).
- Single-sample Vulkan views containing only alpha-blended transparent draws use two ordered
  layers per pixel. The existing material shader runs once per covered fragment. Early opaque
  depth testing excludes hidden fragments before insertion. The exact layer buffer is capped at
  32 MiB per view, plus tail attachments using 10 or 18 bytes per pixel. Views exceeding the
  budget and devices without the required fragment atomics and blend support draw sorted alpha.
  The integration test checks the crossing, a coplanar tie, the weighted tail and opaque depth.
  The crossing images are unchanged when reversing scene submission at 0 and ±15 degrees.
- The intact Bistro at 640x360 on software Vulkan took 215 to 232 ms for the alpha work in
  the front view and 77 to 89 ms in the oblique direct-light view. With the daylight HDR, the
  oblique alpha work took 55 to 61 ms. These timings include clear, shading, accumulation and
  resolve. Commercial Refrigerator, A Beautiful Game, Stained Glass Lamp and the three Vitrine
  orbit angles gave identical images in the existing mixed path.
- Mixed single-sample views reuse the same alpha storage before and after the nearest pane.
  The rear resolve feeds the transmission mip chain. Wholly rearward draws join the rear
  ordered layers and also fill the source outside the pane silhouettes. The front resolve
  composites over the glass. Empty pixels skip the resolve and the tail is read only after
  both ordered layers are occupied. Integration tests check intersecting pairs on both sides,
  pane cutouts, and a ray sampling a rear card just outside the pane silhouette.
- The synthetic crossing with two panes changed up to 15,422 pixels of 65,536 on reversed
  submission before ordered alpha, and zero after at 0 and ±15 degrees. On a separate
  one-pane emissive crossing, the central patch at 0 degrees has mean absolute linear RGB
  error 0.021 against Cycles, down from 0.075. Babylon.js 9.39 with four OIT peel passes shows
  the front crossing while the rear cards are weaker through the pane.
- At 768x480 in Vitrine under the shared HDR, the sum of the median alpha pass times goes
  from 3.3–3.8 ms to 7.2–8.5 ms on software Vulkan. At the front angle, opaque forward
  shading goes from 112.70 to 112.76 ms and the G-buffer goes from 119.20 to 120.05 ms.
  Changes are localized to the overlapping films. Commercial Refrigerator, A Beautiful
  Game and Stained Glass Lamp have identical pixels to their previous captures.
- A geometry count at 640x400 finds two visible refractive depths in 9,346, 34,604 and
  44,727 Vitrine pixels at yaw -28, 0 and 28 degrees. At 16x16, those pixels occupy 70,
  176 and 215 of 1,000 tiles. With the public assets in their authored poses, Stained Glass
  Lamp has 12–16 such tiles, and Commercial Refrigerator and A Beautiful Game have zero
  from the three sampled views. The count tests against opaque triangles and omits alpha masks.
- The daylight comparison under the Vitrine table uses the floor below the glass frame.
  At 768x480 with screen reflections disabled, the mean display luminance of the patch
  relative to the open floor is 0.87 with screen-space occlusion and 0.20 with probe GI.
  The Cycles view gives 0.20. Both ratios use decoded sRGB after PBR Neutral tone mapping.
  A 2 m screen-space radius with four slices and ten steps gives 0.17 and adds about 12 ms
  to the horizon search on software Vulkan. The shared daylight recipe uses probe GI and
  the standard occlusion settings.
- A separate check isolates the floor directly under the Vitrine tabletop. With the same
  HDR and the front camera at 768x480, the ratio to open floor is 0.52 with Prism screen AO,
  0.057 with Prism probe GI, 0.079 in Cycles and 0.78 with Babylon.js SSAO2. The two floor
  patches have `(x, z)` ranges `[-0.11, 0.45] × [0.05, 0.38]` and
  `[1.76, 1.98] × [0.12, 0.43]` in the fixture. The lateral views show the same loss of
  skylight below the tabletop with probe GI.
- A single-sample view of depth-writing panes can compose two refractive layers. The nearest
  pane depth clips the rear pass, where the scene depth keeps the nearest layer behind that
  pane. Prism refreshes the same transmission mip chain before shading the nearest pane.
  Rear alpha draws that sit wholly behind the panes enter the first copy. Views with alpha
  draws crossing the panes use the existing split around the nearest pane.
- The rear pass needs overlapping projected bounds and a budget of 32,768 pane triangles and
  2,097,152 view pixels. The extra pane depth is at most 8 MiB. The native test checks the
  combined tint, reversed submission and an opaque card between the panes. At 256x256 in
  the flat two-pane control, the overlap transmits both tints at yaw -15, 0 and 15 degrees.
  The reversed submissions match all pixels. Cycles also transmits both tints and Babylon.js
  9.39 shows the front tint alone in this control.
- On software Vulkan at 640x400, the sum of median transmission pass times goes from 7.8 ms
  to 16.7 ms on the Stained Glass Lamp. Commercial Refrigerator and A Beautiful Game keep
  their previous pixels and schedule no rear pass. The three probe-lit Vitrine views match
  their previous pixels through the mixed alpha path.
- Mixed views with two panes peel a second depth image and use it to classify alpha behind,
  between and in front of the panes. The rear copy uses the rear alpha resolve. The foreground
  copy contains the shaded rear pane and the alpha between the panes. All three resolves reuse
  one alpha buffer and the glass reuses one mip chain. The two depth images together stay
  within 8 MiB, and the pane triangles and overlapping blend triangles share a 65,536-triangle
  budget. Views outside that budget use the split around the nearest pane.
- The analytic card test checks all three depth intervals and a pixel covered by one pane.
  Reversed submission matches all pixels on the emissive crossing at 0 and ±15 degrees.
  At 768x480 with probe GI, the sum of median transparency passes in Vitrine goes from
  64 to 92 ms from the front and from 51 to 82 ms from the right on software Vulkan.
- The second color copy refreshes only the union of projected pane bounds and the texels of
  each transmission mip that depend on that region. Unknown bounds use the full copy.
  Native testing compares the cropped and full copies pixel for pixel at 131x127 with a rough
  front pane. The Vitrine views at yaw -28, 0 and 28 degrees and the three public glass
  scenes keep their previous pixels. On software Vulkan, the median second copy in Vitrine
  at 768x480 goes from 2.29 to 1.51 ms from the front. The 257x259 crossing control goes
  from 1.29 to 0.70 ms and matches with reversed submission.
- Evidence: Intel Arc crossed the 32 MiB alpha-layer and 8 MiB mixed-depth budgets and used
  the expected fallback passes under MSAA. The three-pane control matched after reversing
  submission. [Transparency measurements](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#transparency-budget-boundaries)
- Evidence: projected bounds restrict the clear and resolve of each exact-alpha stage. At
  1080p on Intel Arc, the AlphaBlendModeTest GPU median fell from 1.32 to 0.58 ms. The two-pane
  mixed control fell from 1.90 to 0.97 ms and the full-view control kept its timing. Every
  before/after pair produced identical pixels.
- Outcome (visibility buffer prototype): `RenderSettings.visibilityBuffer` (off by default,
  Vulkan, needs the new `DeviceFeatures.primitiveIds`, which is the `geometryShader` feature)
  replaces the depth prepass of a single-sampled scene with a `visibility` pass
  (`src/renderer/visibility/visibilitybuffer.swg`). Every opaque and masked draw writes its depth and an
  `Rg32Uint` texel: its position among the frame's opaque draws plus one over the bit of the
  face seen, then `gl_PrimitiveID`; masked draws test their alpha there as in the prepass. A
  depth copy hands the depth to the scene color. Inside the forward pass, one full-screen
  triangle per resolve permutation (an uber resolve per permutation, not per-material binning)
  fetches the indices and vertices of its pixel's triangle from storage views of the existing
  vertex buffers, rebuilds the barycentrics and their screen derivatives analytically, and
  shades through the same `evaluateMaterial`, cluster lights, probes and environment as forward,
  writing HDR color. Texture lookups use `textureGrad` with the interpolated gradients; the
  specular anti-aliasing and the light footprint take their derivatives from the same analytic
  values, plus, under a normal map, one more lookup a pixel away in the direction the pixel
  quad would difference. Deformed (skinned or morphed) draws, mesh levels and their crossfades,
  cluster draws (std.prism.geometry.001) and transparent draws keep their forward shading, tested against
  the visibility depth; MSAA frames keep the depth prepass (GPU culling: see the outcome
  below). With screen-space effects on, the G-buffer still draws its own
  geometry and the visibility pass draws it again, so the flag only pays without them. The
  baked shader set (std.prism.030) does not include the two new passes.
  `tests/cases/integration/visibilitybuffer.swg` renders forward then through the buffer at
  160x120 on lavapipe under the validation layer (zero messages) and checks the graph (no
  prepass, one depth copy, the forward pass samples the buffer): the textured cube, the masked
  fixture and the skinned rigged figure match bit for bit; NormalTangentMirrorTest differs by a
  mean of 1.30 codes, at most 31, 34 of 2,547 pixels beyond 8 codes, on the rims of its bumps,
  from the level of detail of quad versus analytic gradients.
- Evidence (visibility buffer, lavapipe, 640x480, one sample, screen space off, two
  alternating 20-frame runs per mode on 4 shared cores, GPU timestamps, forward then
  visibility): cube 17.8 to 30.4 ms against 24.3 to 42.8 ms (the pass and the depth copy add
  about 3 to 6 ms to a scene of 12 triangles); NormalTangentMirrorTest 18.0 to 22.3 ms against
  18.0 to 21.1 ms; MetalRoughSpheresNoTextures 548 to 680 ms against 402 to 577 ms, where the
  forward pass falls from 219 to 274 ms to 16 to 28 ms but the visibility pass takes 246 to
  347 ms against 162 to 199 ms for the depth prepass; ClearCoatCarPaint 39.0 to 40.9 ms against
  42.2 to 44.8 ms. Lavapipe numbers only, noisy under load; no GPU measurement yet.
- Evidence: on a streamed scene the resolve of the visibility buffer takes only draws without
  levels (`level == NoLevel`, `renderer.draws.swg`), so the Bistro exterior draws its levels and
  cluster pages three times, in the G-buffer, the visibility pass and the forward pass, which
  shades them again (15.6 ms of forward, 5.2 of visibility). Counting the draws left to the forward
  pass decides between turning the visibility buffer off for such scenes and resolving them.
- Next: use the Vitrine overlap and dense Bistro views to limit depth, shading and storage
  to occupied tiles where useful. Exercise near-coplanar layers, opaque blockers and occlusion
  at the glass silhouette. Check what happens when
  the compositor exceeds its layer, triangle or memory budget. Keep stable depth ordering
  for independent objects and verify rendered pixels after reversing submission.
  Compare fixed and adaptive layer budgets on dense foliage and layered cards before
  increasing capacity. Track the cost of the glass reflection pass with many nearly clear
  films, including cases where accumulated opacity leaves most rays alive. Track opaque
  forward and G-buffer costs in the same runs with an opaque-only scene.
  Keep camera orbits, moving casters and disocclusions in the regression suite. Measure
  temporal stability of contact shading on blended surfaces and of small reflected highlights,
  including layers with different motion. Coordinate motion and history changes with
  std.prism.postprocess.002 and reserve a bounded path for the effects in std.prism.materials.006.
- Outcome (visibility buffer, software rasterization): `RenderSettings.softwareRaster` (off by
  default; needs the visibility buffer, compute, indirect draws and 64-bit buffer atomics)
  rasterizes small triangles in compute (`src/renderer/visibility/visibilityraster.swg`,
  `shaders/visibilityraster.comp`). Each pixel of a 64-bit buffer holds the window depth bits
  in its high word and a payload in its low word (a 25-bit chunk of 64 triangles of one draw,
  the 6-bit triangle in the chunk and the face seen), and `atomicMin` keeps the nearest, the
  first draw on a depth tie as the hardware `Less` test does. The compute pass takes the
  triangles of undeformed, unmasked draws the resolve shades, culls those outside one plane
  of the frustum and the back faces of single-sided ones, and rasterizes the triangles whose
  box of pixel centers holds at most 32 of them (`VisibilityRaster.smallPixels`) with 8
  subpixel bits and the top-left rule, with the depth the hardware writes in clip-control
  [-1, 1]. Triangles that cross a plane of the frustum or are larger are appended to a tail
  that one indirect draw adds to the `visibility` pass, beside the masked and other draws it
  keeps; a merge folds that pass into the 64-bit buffer, a depth copy writes its depth into
  the scene color, and the resolve reads the 64-bit buffer.
  `tests/cases/integration/visibilityraster.swg` renders each fixture forward, through the
  hardware visibility buffer and through software rasterization at thresholds of 0, 32 and
  2^20 pixel centers, at 160x120 on lavapipe under the validation layer (zero messages): the
  textured cube, NormalTangentMirrorTest, the masked fixture, the negative-scale fixture, the
  rigged figure and a dense scene of 298,114 triangles (a faceted sphere of 147,456 triangles
  with one color per triangle, a double-sided sphere, a mirrored copy and a wall) match the
  hardware visibility buffer bit for bit at every threshold; at 32, the tail holds 64 of 5,240
  triangles of NormalTangentMirrorTest and 2 of the dense scene.
- Evidence (software rasterization, lavapipe, 640x480, 4 shared cores, two alternating runs
  of 10 frames per mode, medians of GPU timestamps, hardware against software): dense scene,
  `visibility` 116.0 and 130.8 ms against 2.1 and 2.4 ms plus 27.8 and 11.6 ms of compute
  rasterization and 1.8 and 2.4 ms of merge, whole frame 420 and 357 ms against 266 and 174
  ms; MetalRoughSpheresNoTextures, 538.9 and 548.2 ms against 3.1 and 1.9 plus 45.1 and 42.1
  plus 3.5 and 1.9 ms, frame 878 and 867 against 418 and 405 ms; NormalTangentMirrorTest, 7.7
  and 3.9 ms against 2.5 and 2.6 plus 1.1 and 1.0 plus 2.7 and 1.9 ms; Sponza, 66.5 and 78.0
  ms against 22.4 and 28.6 plus 8.9 and 11.3 plus 1.5 and 4.3 ms, frame 332 and 392 against
  333 and 430 ms, within the noise of the forward pass. Lavapipe rasterizes on the CPU, so
  these numbers say little of a GPU, where the hardware rasterizer is far faster.
- Next (visibility buffer): measure the prototype on a GPU, where the extra fixed cost of the
  `Rg32Uint` pass and depth copy should be small. Classify pixels into tiles per resolve
  permutation in compute so each pixel is read once, then resolve in compute. Let the G-buffer
  take its geometry from the visibility buffer instead of drawing it again, write motion
  vectors from it, and resolve deformed draws (from the deformed vertex buffers), mesh levels and
  streamed mesh pages (std.prism.geometry.001) so that the forward geometry pass of opaque draws goes away.
  Support MSAA by storing per-sample identifiers or by resolving edges separately. Add the two
  passes to the baked shader set. Replace `gl_PrimitiveID` where the geometry shader feature is
  missing (a per-triangle identifier from a mesh shader or a cluster index).
- Outcome (visibility buffer with GPU culling): `visibilityBuffer` and `gpuCulling` combine.
  The visibility pass draws the GPU-culled buckets after the CPU draws and the software tail;
  with `gpuOcclusion` in the forward path it takes the role of the depth prepass (first lists,
  pyramid from its depth, "visibility, second phase" drawing the second lists, then the merge
  and depth copy); in the screen-space path the G-buffer runs both phases and the visibility pass
  draws the full first lists. The `Rg32Uint` texel keeps its format: identifiers below the CPU
  draw count name CPU draws, the next ones name entries of the culled lists (first lists, then
  second lists in the same layout), so the vertex stage is unchanged. Bucket records follow the
  CPU records in `VisibilityDraw` with their first entry; the resolve binary-searches the bucket
  and reads the slot from the culled buffer. Budget (`VisibilityPass.MaxIds`): 2^31 - 1
  identifiers, triangles in their own 32-bit word; `cullFilter` keeps GPU culling off for a
  frame whose lists could exceed 2^30 entries (slots times the most eligible primitives per mesh,
  times two), and a frame whose CPU draws overflow the rest leaves the visibility buffer for the
  forward path (`leaveVisibilityBuffer`). With `softwareRaster`, buckets keep the hardware: the
  merge stores the reserved payload `VisibilityCulled` (the last chunk, so `MaxChunks` is now
  2^25 - 1) and the resolve reads the texture there; the pyramid reduces hardware depth only,
  which is conservative. On lavapipe under validation: the cube through the buffer with GPU
  culling matches forward GPU culling bit for bit (5,572 pixels); `gpuculling.swg` renders the
  crowd through the buffer with GPU and CPU culling, forward and screen-space paths, before and
  after moves, removals and additions, byte-identical with every bucket resolved;
  `gpuocclusion.swg` renders the wall camera path (12 steps, adds, removes, restart) through the
  buffer with CPU, GPU frustum and GPU two-phase culling, forward, screen-space and software
  raster with CPU-drawn cubes among the buckets: byte-identical among the three, and 6 to 26 of
  24,576 pixels off the forward frame by 1 code, as the buffer was before; with history the
  first phase drew 13 of 173 instances and the second phase 3 to 54.
- Outcome (GPU cluster cut in the visibility buffer): `CullFilter.clusters` no longer turns off
  for visibility frames. Each cut bucket (primitive, mirroring, pool chunk) gets the visibility
  pipeline and, when its chunk's buffers can be read as storage
  (`Renderer.clusterVisibilityStorage`), the resolve pipeline; it takes its capacity of
  identifiers after the CPU draws (`CullBucket.entry`), and a frame whose CPU draws and cut
  capacity overflow `VisibilityPass.MaxIds` leaves the buffer. A cluster's identifier is its
  draw in the bucket: the resolve reads the instance from the slot and the cluster's first
  index from the indirect arguments (`VisibilityDraw.commands`), then the triangle from the
  pool chunk's index and vertex buffers. The per-pixel binary search over buckets is replaced by
  a table of the bucket of the first identifier of each block of 64 (`VisibilityPass.LookupBlock`),
  from which the resolve walks the few buckets starting in the block. On lavapipe under
  validation, `clusterdraws.swg` draws the waves at two cameras after streaming settles with
  the CPU cut through the buffer, the GPU cut forward and the GPU cut through the buffer, all
  single-sampled: the three images are byte-identical, the buffer frame has one visibility pass
  and no depth prepass, and every cut bucket is resolved. `visibilitybuffer.swg`,
  `visibilityraster.swg`, `clustercut.swg`, `gpuculling.swg` and `gpuocclusion.swg` pass with the
  block lookup. Cost was not measured.
- Outcome (software rasterization of the buckets): with `softwareRaster`, the first lists of the
  buckets the resolve shades whose material is not masked leave the visibility pass for
  `visibilityraster.comp`. Each such bucket takes, after the chunks of the CPU draws, the chunks
  of the most instances or clusters its list holds (`VisibilityRaster.addBucketChunks`; a
  cluster counts `MeshPageCook.ClusterTriangles`, 192 triangles, three chunks), up to
  `MaxBucketTriangles` (2^22) per frame, the room of their tail; the other buckets keep the
  hardware. `VisibilityDraw` grew to four vectors: `live` names the word counting a bucket's
  first list and the flag `Software` marks it. The clear pass sums the chunks of the live
  instances and clusters per bucket into the tail buffer and writes the arguments of one
  `dispatchIndirect`, which follows the dispatch of the CPU chunks; each group finds its bucket by
  a binary search over those sums, reads the instance from the slot and, for a cluster, its
  first index and triangle count from its indirect arguments. A payload past the CPU chunks
  decodes, by a binary search over the buckets' first chunks, into the identifier of the
  instance or cluster and its triangle, which the resolve shades as before. The large triangles
  join the hardware tail under their identifiers, and the merge marks them `VisibilityCulled`.
  The occlusion pyramid's first level takes per pixel the nearer of the hardware depth and the
  64-bit buffer's depth (`hzb.comp`, `ScreenBindingKind.Buffer`). On lavapipe under validation:
  `visibilityraster.swg` renders the dense spheres with GPU culling: 5 of 5 buckets in compute,
  every threshold byte-identical to the hardware visibility buffer over 3,024 pixels, and the
  visibility pass draws 2 triangles at the default threshold against 298,114 through the
  hardware; `clusterdraws.swg` draws the waves' GPU cut at both cameras with 1 of 1 bucket in
  compute and 0 pixels different from the hardware buffer; `gpuocclusion.swg` passes. On the wall
  path with software raster in the forward path, the drawn and second-phase counts equal those
  of the hardware buffer at all 12 steps; with the pyramid reading the hardware depth alone,
  steps 7 to 9 drew 110 instances instead of 107 to 108. Cost was not measured.
- Outcome (second lists in compute): in the forward path with occlusion, the second lists of
  the software buckets leave the second phase of the visibility pass too. After the second phase
  culled, "visibility raster, second phase" lays out the chunks of the second lists in one
  invocation and rasterizes them through its own `dispatchIndirect` and hardware tail ("visibility
  tail, second phase"), which the second phase of the visibility pass draws after its buckets.
  The instances of a second list take chunks after those of the first list (a bucket of
  instances takes twice the chunks of its capacity) and decode to the identifiers of the second
  lists; a cluster of a second list, which the cut also appends to the first list, takes the
  chunks of its place there. `VisibilityDraw` names the capacity, the count and the list of the
  second list (flag `Second`), and the counts of both lists are clamped to the capacity, as the
  cut counts the draws a full bucket refuses. The screen-space path keeps its second lists in the
  G-buffer. On lavapipe under validation: `clusterocclusion.swg` gained a variant with software
  raster through the visibility buffer, which keeps both lists of its 1 bucket in compute,
  rejects 18 of 27 clusters in view with the sheet hidden and draws 7 of 25 by the second phase
  after the move, and matches the hardware visibility buffer byte for byte in both frames;
  `gpuocclusion.swg` requires the second raster pass in the forward software variants, and its
  drawn and second-phase counts equal those of the hardware buffer at every step. Cost was not
  measured.
- Outcome (tile classification): the resolve no longer decodes the visibility buffer. A compute
  pass, "visibility classify", runs after the visibility pass and the merge
  (`visibilitytiles.swg`, `shaders/visibilityclassify.comp`). It decodes each pixel once, through
  the 64-bit buffer's chunks, the bucket chunks' binary search and the block lookup of identifiers,
  into 16 bytes: the record of the draw or bucket, the instance's draw record, the first index of
  the triangle, and the permutation with the face. It then marks the permutation in a mask per
  tile of 8 by 8 pixels, and lists each tile once per permutation of its mask in the indirect
  draw arguments of that permutation. Each resolve permutation draws, with one `drawIndirect`,
  two triangles per tile of its list (`shaders/visibilitytiles.vert`) instead of one triangle over
  the view, and reads the decoded pixel. A pixel is thus decoded once, and read only by the
  resolves of the permutations present in its tile. The frame adds 16 bytes per pixel, a mask word
  per 32 permutations per tile, a list of every tile per permutation, and 16 bytes of arguments
  per permutation. On lavapipe under validation, `visibilitybuffer.swg`, `visibilityraster.swg`,
  `clusterocclusion.swg`, `clusterdraws.swg` and `gpuocclusion.swg` pass unchanged: their images
  stay byte-identical to the hardware visibility buffer and to the forward path where they compare
  them. The tile count per permutation was not read back, and cost was not measured.
- Next (visibility buffer with GPU culling): size the tails of the buckets by what the lists
  hold instead of their capacity. The counts are only known on the GPU after culling, so the CPU
  would need last frame's counts or a GPU-sized tail. Resolve in compute over the tile lists.
- Next (software rasterization): measure it on a GPU and pick `smallPixels` there. The exact
  match rests on lavapipe's 8 subpixel bits and depth interpolation; check other drivers,
  whose subpixel precision and depth plane evaluation may differ by one bit, and read the
  precision from `VkPhysicalDeviceLimits.subPixelPrecisionBits`. Include a triangle near a
  texel center whose left edge snaps onto the sample at four bits but stays outside at
  eight bits. Use a configured reference raster if no matching device is available.
  Rasterize deformed draws,
  mesh levels and streamed cluster pages from their deformed or paged buffers, and masked
  draws with a coverage lookup. Cull in compute against the two-phase occlusion pyramid,
  bin triangles per tile instead of one thread per triangle, and drop the merge by having the
  hardware tail write the 64-bit buffer from its fragments. Clip near-plane triangles in
  compute. Frames past 2^25 chunks fall back to the hardware pass. Within the tail, coplanar
  ties resolve in the order its triangles were appended, not in draw order.
- Next: Sweep internal dimensions in both directions across 1920 × 1080 and 1936 × 1089.
  AlphaResources limits two ordered layers to 32 MiB at 16 bytes per pixel. Charge the weighted
  tail and optical depth separately (51.42 or 67.24 MiB total at 1080p). Compare per-tile
  allocation with full storage at equal peak bytes. Check the transition using
  std.prism.validation.035 and separate mixed-pane limits in std.prism.materials.042.
- Done when: the transparency and transmission scenes of the benchmark match the reference
  within the benchmark thresholds, and the opaque pass shades each covered sample once.
- Evidence (visibility buffer on Vitrine, lavapipe, 4 shared cores, load 10 to 14, 640x360,
  48 frames, [report](../bench/render-benchmark/reports/lavapipe-clusters.md)): the visibility pass took
  237 to 340 ms plus 3 ms of depth copy against 180 to 189 ms for the depth prepass, and the
  forward pass fell from 363 to 365 ms to 75 to 108 ms. Against forward, a median frame differs
  in 87,804 of 230,400 pixels (mean 0.36 codes per channel), and the worst in 107,428 pixels,
  994 beyond 8 codes, at most 197 codes.
- Related: std.prism.materials.002, std.prism.shadows.001

### std.prism.materials.004 — Shade skin, hair and dense translucent materials

- Tags: #feature #gpu #rendering #3d
- Evidence: the [organic benchmark](../bench/render-benchmark/organic.md) compares local skin
  diffusion and the fiber lobes to Mitsuba under frontal and rim lighting. The remaining
  discrepancies include the frontal fur highlight pattern, missing indirect transport in the
  groom and the behavior of skin around cast-shadow boundaries. Software frame times vary
  with depth and shadow pass times. The head and fox provide compact inspection fixtures.
- Next: use the fuller skin and groom fixtures to judge a diffuse-only screen-space diffusion
  pass and grazing fiber highlights. Compare marble against the same random-walk reference,
  and measure the cost on a physical GPU at fixed resolution.
- Next: Reproduce the [Mitsuba comparison](../bench/render-benchmark/organic.md) with the 360
  long fibers and 1,100 short fibers. Separate support shading, tessellation coverage, primary
  highlight and inter-fiber transport. Compare frontal and rim fur crops to the 0.0786 and
  0.0710 full RGB MAE controls. Inspect cast-shadow edges on skin and thin ears under
  backlighting. Protect specular detail when diffusing the base layer.
- Done when: the skin, marble and groom scenes match offline references within the benchmark's
  image thresholds, remain stable in motion and meet the frame budget on a physical GPU.
- Related: std.prism.materials.002, std.prism.gi.002

### std.prism.materials.005 — Validate projected decals from authored scenes

- Tags: #feature #gpu #rendering #3d
- Evidence: Prism renders oriented `Scene.decals` projections with color, normal, roughness and
  metallic blending. The glTF importer populates the same scene records through `PRISM_decals`.
- Next: exercise overlapping projections with different materials and angle fades. Use the
  existing renderer to validate new imported scenes and record any authored blend modes that
  need additional material inputs.
  Compare glTF, direct Scene construction and cooked round trips for local X depth and Z/Y
  UV orientation. Align diagnostics for non-affine, non-finite, singular and ill-conditioned
  boxes and out-of-range facing. Preserve paint order across material remapping.
- Done when: a projected marking on a wall or floor has the authored size and orientation,
  preserves the expected surface response, and costs per pixel only where it lies.
- Related: app.scope.model.028, std.prism.shadows.001.

### std.prism.materials.006 — Render particles and volumetric effects lit like the scene

- Tags: #feature #gpu #rendering #3d
- Next: Use the [particle backlog](std.prism.particles.md) for simulation, emitters and scale
  tests. First verify compatibility and admission before committing the view size. Replay a
  mixed scene with CPU ribbons, GPU sprites and volumetric smoke in front of, behind and
  between two panes. Include one and two cameras, reversed submission and moving emitters.
- Evidence: The ordered path needs one sample and a bounded exact-layer buffer. The second
  mixed pane has separate pixel and geometry limits that include reserved GPU capacity.
- Done when: Compare the mixed scene against a sorted reference and a fog-only control at
  720p, 1080p and changing internal resolution. Preserve refraction, depth fade and lighting
  within stated image tolerances. Report each selected path, fallback reason and hardware
  frame budget, including the dense moving view.
- Related: std.prism.materials.003, std.prism.materials.042, std.prism.032, std.prism.particles.001,
  std.prism.particles.004, std.prism.particles.017, std.prism.particles.027, std.prism.particles.030

### std.prism.materials.007 — Remove the bright green specks on Sponza's green curtain

- Tags: #bug #investigate #rendering #3d
- Evidence: under the solar sky at noon, short vertical dashes one pixel wide, about twice as
  bright as the cloth around them, appear on the green curtain of the east arcade, on a Windows
  GPU and under lavapipe. All of them lie on parts of the curtain whose back faces the sun and
  whose shadow lookup at the final frame reports the sun hidden. Setting the curtain's diffuse
  transmission to zero removes them all, and so does dropping only the back-lit sun term of
  `shadeLight` in `material.glsl`. Turning off contact shadows, the screen-space passes or the
  sheen changes nothing. Forcing the coarsest shadow levels of detail, or turning off
  `casterOffsets`, gives the same image. Measuring the transmitted light by the interpolated
  normal instead of the mapped one leaves the specks as they are. Not flipping the shadow
  normal for light from behind moves them without removing them.
- Next: find which frames pass the shadow test at a speck pixel, for example by drawing the
  opaque and filter visibility of each tap without temporal resolve. Then check whether the sun
  crosses texel-wide gaps between the arcade's casters, or whether the self-test of the filter
  atlas lets the sheet's own back through.
- Done when: the green curtain shows no pixel brighter than its lit neighborhood at rest.

### std.prism.materials.008 — Project wave caustics onto submerged surfaces

- Tags: #feature #optim #gpu #rendering #3d
- Next: replay Tern Inlet caustics, caustic-shelf and caustic-dive with a submerged
  blocker independent of the bed, rough and emissive receivers and a moving sun.
  Compare direct irradiance at the receiver with the current gain on captured colour.
  Isolate capillary slopes, cached shallow curvature and long spectral waves.
- Evidence: [project](../std/modules/prism/src/renderer/water/shaders/watercapture.swg)
  checks the bed at mid-path and the shadow at the source. It has no FFT displacement
  input. Half-resolution projection plus capture took 13.4 ms above and 11.3 ms below
  water on lavapipe at 800 × 450 with four samples. Hardware cost remains open.
- Evidence: The half-resolution projection tests the refracted segment against visible opaque
  depth and requires a blocker within its world-space footprint. It skips samples on the
  receiver plane and uses up to four depth reads per evaluated beam, in both single-sample and
  MSAA views. The submerged beam regression checks the projected field with one and four samples.
  In an 832 by 468 Prism pool replay, mean absolute RGB error against the same view with caustics
  disabled falls from 5.11 to 0.89 display codes in the beam's shadow. Two unobstructed floor
  regions match the previous render pixel for pixel.
- Cost: Six paired single-worker Lavapipe replays at 832 by 468 time 144 warmed frames per
  version and sample count. With 1x MSAA, the caustic pass median goes from 7.21 to 10.11 ms and
  the full-frame median from 103.31 to 105.40 ms. With 4x MSAA, the medians are 8.74 to 11.65 ms
  and 225.52 to 222.31 ms respectively. The full-frame variation across pairs exceeds these
  changes. The test reuses the opaque depth texture and the existing caustic pass.
- Done when: measure integrated direct light and depth-edge leakage against a reference
  above and below water. Calm flat water produces no focusing, blockers suppress the
  affected light, emission stays unchanged and turbidity reduces contrast. Report GPU
  p95 for projection and capture separately.
- Related: std.prism.materials.020, std.prism.materials.037, std.prism.032

### std.prism.materials.009 — Render dense vegetation that moves in the wind

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: authored mesh profiles add root-anchored branch bend and leaf flutter on the GPU.
  Swag and GLSL evaluate the same deformation on classic and streamed meshes, including the
  visibility resolve, motion vectors and raster shadow passes. Wind samples are prepared in
  double precision for shared sampling in groom and cloth shaders.
  The [forest scale load test](../bench/render-benchmark/jungle/README.md#forest-scale-load-test)
  replays ground, canopy and aerial views on packs up to 16,384 cells and 2.77 million placements.
  The wide view holds 13,814 active instances. Open leaf borders limit automatically cooked
  simplification, so the forest fixture uses authored distant geometry with the same leaf and
  wind placement. Its paired lavapipe replay without shadows counted up to 7.39 million camera
  triangles and reserved 274 MiB after bounding the raster tail. Measure how this transfers
  to imported vegetation without authored distant geometry and to hardware with shadows.
  Leaf shading filters the flutter slope over wavelengths from two to four render pixels.
  Branch shading, silhouettes, motion vectors and caster placement use the existing deformation.
- Next: test independent vertex and joint weights for wood, leaves and fronds in
  [windvertex](../std/modules/prism/src/renderer/shaders/windvertex.swg). Keep branch attachments
  continuous and measure the remaining distant silhouette variance against supersampled coverage.
  Replay a level switch and origin shift with motion vectors, raster shadows and reflections from
  rest-pose rays. Measure animated shadow cost, traced proxy error and allocator pressure on hardware.
- Done when: a forest scene with dense ground cover moves in the wind without temporal smearing,
  shadows and indirect light follow the motion, and the GPU work scales with the visible cut.
- Related: std.prism.geometry.001, std.prism.025, std.prism.geometry.002, std.prism.materials.023, std.prism.validation.019

### std.prism.materials.010 — Extend materials with custom shader code

- Tags: #feature #gpu #rendering #api #3d
- Evidence: every material is a glTF material evaluated by Prism's built-in material functions,
  so an application cannot add a procedural surface, an animated effect or a custom lighting
  response without changing the module. Treatment Station’s Unreal materials connect vertex
  paint, height blends and world-aligned projections to the same PBR inputs. The importer can
  translate individual texture operations and uses a representative layer where those signals
  cannot be expressed as a texture binding.
- Progress: Scope reads constant UV rotations and parameterized channel masks. It can bake a pair
  of color textures with shared UVs and a constant blend weight. Height and vertex paint still
  determine layers at the surface and need the material evaluation path described below.
- Evidence: with the procedural grid function, parent and material instances present,
  [Action Roguelike TestLevel](https://github.com/TomLooman/ActionRoguelike/blob/42a9f05f678373fddc86346b1470e3147d14ace9/Content/ActionRoguelike/Maps/TestLevel.umap)
  produces two approximated materials. Trace the graph inputs that were replaced before extending
  the procedural subset and keep any unresolved material reference explicit.
- Progress: a scene owns Swag shader assets produced by any importer. Materials reference them
  by index. The raster pipeline links the source into the pass and cooks it through ShaderCache.
  The Unreal importer lowers connected vertex-color, constant, parameter, arithmetic and color
  blend nodes to Swag, and reports the number of shader assets in the import report. Sponza's
  Interchange materials share one shader asset with per-material Phong inputs. Following its
  diffuse pins increased the scene from 19 to 27 images. The conversion remains approximate while the Interchange function is
  unavailable and traced surfaces retain the fallback material.
- Progress: lit raster material shaders can sample two color textures and two linear data
  textures at shader-selected coordinates. Each material instance binds its own image and sampler
  through the regular texture residency path. The shader receives world and UV gradients for
  forward and visibility-resolved sampling. The cook test switches texels on a draw using one
  shader asset and verifies ordinary cache reuse.
  The real UE5.3 `MI_PrototypeGrid_Gray` instance uses its nested material function and original
  checker mask on the cube and ramp supplied with FreePalestine. The shader input carries
  the draw's origin, model axes and geometric normal so the grid follows the mesh. The native
  cube comparison shows the authored grid and subdivisions on all visible faces.
- Progress: shader-only slots retain descriptors without allocating unused UV mapping rows.
  The forward cube golden holds a 2,368-byte material buffer instead of 2,560 bytes. A
  streamed image shared across a base-color slot and a shader slot publishes both bindings.
  The second linear texture fits in the same record stride. Material shader inputs also carry
  the camera’s world position. Moving the camera in the cook test changes the color sampled
  through the same pipeline and exercises the second mask binding.
- Progress: raster material shaders can supply emission, world or tangent normals and
  the output color of an unlit material. The authored shading normal and its derivatives
  reach the shader in both forward and visibility-resolved shading. Sakura Street exercises
  the HLSL-to-Swag path with painted architecture, procedural paving and cel-shaded characters.
  Authored numeric values fit in the material record when possible, which lets differently
  colored material instances reuse a shader source.
- Next: extend Unreal translation
  to nested material functions, texture objects, masks, and overrides. Validate shader bindings
  in a streamed catalog and keep shader code available in a packaged scene.
- Next: extend the shader interface to normals, emission, opacity and deformation. Share
  evaluation with traced materials and coverage passes, and include shader source changes in
  live reload without blocking a frame.
- Next: define an importable subset for texture and constant inputs, vertex color masks,
  world-aligned projections, height blends and time-driven UVs. Translate Castle's nested slope
  blend and triplanar projection into Swag. Use a two-layer wall from Treatment Station to test
  the resulting graph at a trim edge and across placements. Use the
  same inputs for forward, deferred, shadow and traced shading.
- Next: preserve independent roughness and metallic reads when their UV sets or texture
  transforms differ. The Unreal importer packs both into one texture reference and flags
  combinations with different coordinates. Verify on a mesh with two distinct UV sets.
- Done when: a test material defined by a fragment renders identically in the raster and traced
  passes, and editing its source updates the running view without a hitch. The layered wall
  retains its authored blend and world-space mapping instead of selecting a single layer.
- Related: std.prism.materials.002, std.prism.021, std.prism.gi.001

### std.prism.materials.011 — Match the decorated porcelain under diffuse transmission

- Tags: #bug #investigate #rendering #3d
- Next: compare rear probe visibility at the rim and the decorated wall across the three
  teacup views. Check transitions between the two finest grids.
- Evidence: `render-benchmark/reports/porcelain/report.html` reconstructs the missing Cycles
  lobe with both packed alpha maps and approximate Fresnel. Reducing the rear visibility
  offset lowered object RGB mean absolute error from 34.43 to 20.80 out of 255 in the
  three-quarter view but left a bright rim and interior patches. The experiment was reverted. The
  controlled paper panels in `render-benchmark/reports/paper/report.html` use explicit Cycles
  translucent nodes. Unreal 5.9 reports that its importer ignores the extension.
- Done when: both renderers use the same transmission maps and the remaining difference in
  contrast is explained or corrected without darkening backlit paper beside a front occluder.

### std.prism.materials.012 — Recover the exit direction of curved glass

- Tags: #bug #conformance #rendering #3d
- Next: compare the second interface of the USD shader ball with the direction inside
  the volume. Check thickness-map attenuation separately from the lighting at the exit.
- Evidence: in `render-benchmark/reports/glass-exits/report.html`, lighting bent rays over
  a solid background reduces foreground RGB mean absolute error against Cycles from 15.76
  to 9.75 on amber and 36.00 to 30.87 on the candle holder. The shader ball edges brighten
  too much (40.84 to 42.56 out of 255). Sunglasses change from 36.12 to 36.20 and retain a
  separate iridescence hue discrepancy. Their coated lenses have no volume thickness.
- Clear shells: `render-benchmark/reports/olive-dish/report.html` compares the Wayfair
  dish at three angles. Passing probe rays straight through the nearest fully transmitting
  nonabsorbing shell with two Fresnel losses reduces foreground error from 41.06 to
  34.34, 26.58 to 21.00 and 41.82 to 36.02. The four glass controls were byte-identical
  before and after this change. The rim still looks uniformly gold and the lid reflection
  lacks detail. Check the masked leaf layer and the normal map separately. Probe rays
  now retain two clear layers (std.prism.materials.014) and still omit caustics.
- A closed glass placement can use another of its primitives as an exit when it shares
  the entry material and uses exact geometry. The [Vulkan test](../std/modules/prism/tests/cases/integration/transmission.swg)
  compares a sphere with split hemispheres, an independent rear placement and an opaque wall.
  At 640 × 360, the split sphere's mean RGB error against the single-primitive sphere fell
  from 28.53 to 0 codes in the interior. Two pixels differed by one code in the full frame.
  In 24 timed frames per version on lavapipe, the split shell's glass pass went from 22.62 to
  26.45 ms and the full frame from 52.80 to 55.66 ms. The single-primitive control took
  31.04 and 30.98 ms in the glass pass. The independent rear placement kept its fallback.
- Done when: both the base and silhouette of the ball approach Cycles without losing the
  amber improvement or showing sky through a wall.

### std.prism.materials.013 — Make the rear glass refresh match a complete copy on Intel Arc

- Tags: #bug #investigate #gpu #rendering #3d
- Next: capture each mip before the foreground pane draws. Compare the first modified
  level and its synchronization against a complete copy on the same frame.
- Evidence: `integration/transmission.swg` compares a 131 × 127 view of an offset rear
  pane behind rough glass. The equality check failed before the backdrop change and
  again after it. Two instrumented runs differed at 332 and 556 pixels, with green errors
  up to 108 out of 255. A full compute dispatch passed once. Expanding just the base level
  or just the mip chain did not fix the comparison. Keep the existing equality assertion.
- Check: Save the source, destination and written rectangle per mip. Run repeated full and regional
  updates with identical camera and seed, alternating odd and even extents. Check barriers and
  texel footprints at the first differing mip before changing the dispatch bounds.
- Done when: repeated runs on Intel Arc match the full copy byte for byte with the
  regional dispatch enabled on odd-sized targets.

### std.prism.materials.014 — Check the brightness of light transmitted through tinted glazing

- Tags: #validate #rendering #3d
- Next: check the corners of the filter shadow under the pendant, where direct
  and indirect light meet. Test multiple raster casters at distinct depths.
- Evidence: `render-benchmark/reports/canopy/report.html` compares the same sky through
  two sheets with unit IOR. Probe rays previously applied only the nearest tint. Keeping
  two layers reduced RGB mean absolute error from 29.11 to 15.44 with amber first and
  27.78 to 15.46 with cyan first. The single-sheet control was byte-identical. Under a
  uniform sky the Vulkan floor sample is (18, 61, 20) in both orders and (79, 66, 22)
  under amber alone. The room remains darker and more saturated than Cycles. The Lumen
  import shows no tint on the floor. Probe rays still ignore layers beyond the second
  and treat one clear volume instance as one layer, including its exit.
- Calibration: in Blender 5.3.1 an isolated Principled interface with unit IOR and
  a white world returned 0.291548 in linear blue for a glTF input of 0.085. It takes
  the square root of the tint. Squaring the input for single sheets restored 0.085
  and the two-pane product (0.06, 0.6003, 0.0816) in both orders. The calibrated
  Cycles board in `render-benchmark/reports/canopy-linear/report.html` retains the
  same Prism captures. Their errors are 4.86 and 4.71. The original board is intact.
- Direct light: `render-benchmark/reports/pendant/report.html` compares a 26 cd bulb
  behind a clear volume. Using both interface losses in the raster shadow filter
  lowered the ruby error from 16.54 to 7.40 and blue from 14.21 to 7.59. The white
  control was byte-identical. For this closed, unit-IOR filter Cycles uses a straight
  transparent shader with a square root per face. The raster map still retains only
  the nearest filtering surface and approximates the angle at the exit by the entry.
- Absorbing glass: `render-benchmark/reports/dyes/report.html` compares the
  same roof at 8 and 24 cm. Using the mesh-space ray length to scale Beer-Lambert
  absorption in the shadow filter and probes lowered mean RGB error from
  27.57 to 3.34 for amber, 23.25 to 3.24 for blue and 26.50 to 2.91 for
  thick amber. The Cycles reference uses transparent boundaries at unit IOR
  and volume absorption from the authored attenuation distance and color.
  The estimate assumes constant thickness and parallel faces. Check curved
  exits and overlapping panes separately. The unglazed slat controls are in
  `render-benchmark/reports/sunroom/report.html`.
- Overlap: `render-benchmark/reports/duo/report.html` compares two absorbing
  panes and a partial overlap. A second depth pass for views with multiple
  filter draws reduced error from 11.52 to 2.28 with amber below blue, from
  11.87 to 2.29 in the opposite order and from 4.86 to 3.43 for the partial
  overlap. The Vulkan test reads (40, 132, 35) in both orders. The two
  nearest filters each compare their depth to the receiver. A single draw
  still stores one layer, and nearly coincident faces can merge within the
  half-float tolerance. Check thin gaps at grazing angles and curved exits.
- Done when: preserve the order-independent floor tint for two raster filters
  without brightening surfaces behind opaque walls or tinting receivers in front.

### std.prism.materials.017 — Carry textured and tinted dielectric reflection into ray hits

- Tags: #bug #conformance #rendering #3d
- Evidence: Ray hits read the same specular weight and tint descriptors as raster, with their
  own UV sets and footprint. The traced receiver keeps colored F0 and its separate grazing
  weight in the existing 16-byte ReSTIR record. Colored F0 uses five bits per channel after
  square-root encoding. Neutral F0 retains half-float precision.
- Next: Film a red dielectric with a split alpha mask and transformed UV2 tint as a hit
  crosses from the image to the scene. Compare a probe hit and an offscreen mirror, including
  eviction and restoration. Quantify receiver error for low and high F0.
- Done when: both traversals preserve the mask and tint, including
  the distinction between a black F0 and zero specular weight at
  grazing incidence. A metal should remain unaffected.

### std.prism.materials.018 — Resolve the crest and foam of a plunging breaker

- Tags: #feature #gpu #rendering #3d
- Next: track the nine [breaker sections](../std/modules/prism/src/renderer/water/waterbreaker.swg)
  against calibrated beach footage. Replay breaker, spray-detail and backwash for 72
  frames at 24 Hz, with and without spray at identical forcing. Repeat Alder Run
  river-contact with a dry bank, a partly submerged step and opposing currents at
  three grid spacings. Time the solve, crest fit, injection, particles and transparency.
- Evidence: the fitted fold shares its impact line with foam and spray. The depth-averaged
  solver transports the resulting foam but cannot resolve an overturning air pocket.
- Done when: report crest speed, lip height, impact time, droplet landing and foam coverage
  through reflux against declared tolerances. Preserve depth and momentum with spray toggled.
  Verify aeration at obstacles and stagnation, clear parallel bank flow and residual wetness
  near 37% after eight seconds without renewed contact on Tern Inlet.
- Related: std.prism.materials.006, std.prism.materials.020, std.prism.materials.035,
  std.prism.geometry.103

### std.prism.materials.019 — Stabilize water reflection and refraction across the waterline

- Tags: #feature #gpu #rendering #3d
- Next: replay the waterline and waterline-split shots with a bridge behind the camera and
  foreground glass. Replay leaving the view at grazing incidence on moving waves.
  Compare hierarchical depth tracing and reprojection using surface velocity with
  disocclusion rejection. Use a planar reflection for a calm lake and a traced
  reference for steep waves. Check near-plane crossings with MSAA off and on.
- Evidence: [paintWater](../std/modules/prism/src/renderer/water/shaders/water.swg)
  uses an opaque capture, eight reflection steps with three crossing refinements and
  an environment fallback. The refracted search projects a candidate up to 4 m away.
- Evidence: The near-plane mask carries the fraction of the view ray traveled before entry.
  Perspective extinction now starts at the eye for submerged rays and at the surface for
  entries clipped by the near plane. The mask and its MSAA resolve keep their existing RGBA8
  target. At 1× and 4× MSAA, the optical probe matches Beer–Lambert transmission through a
  submerged plate with near planes at 16 cm and 32 cm on both sides of the waterline.
- Evidence: In seventeen 768 × 432 submerged pool views at 4× MSAA with reflection tracing
  disabled, the mean absolute RGB error against the same replay with a 10 cm near plane falls from
  8.23 display levels to less than 0.001. The compared renders both use a 32 cm near plane,
  identical camera positions, and identical exposure. Tern Inlet's waterline (90 frames)
  and waterline-split (32 frames) replays report zero Vulkan state mismatches in both versions.
- Cost: With reflection tracing off, six paired Lavapipe replays at 768 × 432 and 4× MSAA
  give median mask plus camera medium time of 35.29 to 34.22 ms and p95 of 54.13 to 53.13 ms
  over 276 frames per version with both passes active. The 288 warmed frames per version
  give whole-frame medians of 149.20 to 142.80 ms. Each version uses one worker on alternating
  pinned cores and skips readback; whole-frame medians by replay range from 122.57 to 175.69 ms.
- Evidence: the refracted ray now targets the estimated receiver plane and gives a
  matching depth full confidence. A camera move over a pool with a 25 cm flat bed
  shows a single refracted contour on the markings. The planar
  optics probe compares distinct markings on the two paths at 1× and 4× MSAA.
  At 960 by 540 on lavapipe, 64 moving frames per variant measured median water
  surface time of 21.08 to 20.87 ms and median frame time of 34.42 to 33.83 ms.
- Evidence: The reflection fades over a pixel-space margin based on the viewport's short side
  and surface roughness. In fifteen 832 by 468 views of painted posts leaving a flat pool's
  capture, mean RGB error in the reflected posts falls from 31.89 to 12.72 display levels
  against the center crop of a wider render with the same lens and camera. Six captures with
  reflection distance zero match byte for byte.
- Cost: Six paired single-worker Lavapipe runs, placed on alternating cores and timed over
  108 warmed frames per version, give water surface median 66.29 to 66.67 ms and p95 109.45
  to 113.57 ms. Individual medians range from 53.20 to 94.78 ms across the pairs. The march and
  refinement keep their existing sample bounds.
- Done when: bound temporal radiance error, reflected feature drift and invalid history
  at screen exits, depth edges and lens crossings against the reference. Verify continuous
  extinction through foreground glass and record cost with reflection tracing enabled and disabled.
- Related: std.prism.gi.001, std.prism.materials.003, std.prism.materials.020,
  std.prism.validation.024

### std.prism.materials.020 — Measure water quality and frame cost on matched views

- Tags: #optim #test #validate #gpu #rendering #3d
- Next: use the [water benchmark](../bench/render-benchmark/water/README.md) to compare
  animated and held-state runs without image readback in the timed frames. Replay ocean,
  beach, backwash, river contact, lake and
  immersion with matching camera, forcing, exposure and lighting in a reference renderer.
- Evidence: the logical output of HDR capture, depth and half-resolution caustics
  totals 102.83 MiB at 4K
  before reads, multisampling and the crossing mask.
- Evidence: Centering the shallow height differences at the vertex removes the half-cell bias
  in water normals. On a 900 × 506 Vulkan frame of a circular impulse in a flat basin
  (96 × 96 cells at 12.5 cm), the mean RGB difference across the vertical symmetry axis
  falls from 16.83 to 2.38 display codes. The height field and camera are held fixed.
  A shader test checks the slope at a symmetric crest and on both flanks. Alder Run's
  river-contact shot uses the same solved and displayed times on both builds. In alternating
  lavapipe runs of the held circular impulse (120 warmed frames per build, 1× MSAA), median
  water-surface time was 34.86 to 35.74 ms, p95 was 39.93 to 43.63 ms, and median full-frame GPU
  time was 57.22 to 58.86 ms.
- Done when: publish reproducible commands, adapter, driver, settings and at least three
  cold and warm runs at 1080p and 4K on integrated and discrete GPUs, MSAA 1× and 4×.
  Report CPU/GPU p50/p95/p99, frame time, waits and memory. Separate solve, packing,
  upload, FFT, capture, caustics, surface, medium and spray. Compare matching views with
  reflection, spray and caustics toggled independently. Report the water share of the
  whole-frame budget and keep software timing separate.
- Related: std.prism.materials.008, std.prism.materials.018, std.prism.materials.019,
  std.prism.materials.021, std.prism.materials.037,
  std.prism.validation.024

### std.prism.materials.021 — Scale the shoreline solve with active water

- Tags: #optim #memory #gpu #rendering #3d
- Next: profile [ShallowWater.step](../std/modules/prism/src/renderer/water/shallowwater.swg)
  on the 166 × 170 Tern Inlet grid and 512², 1,024² and 2,048² domains at 5%, 25%
  and 100% active coverage. Count CFL substeps, faces, wetness and curvature work.
  Compare compact tiles with a halo against the dense CPU baseline. Share one flux
  across each tile face and wake neighbours ahead of advancing fronts.
- Evidence: the global speed bound controls every cell. At fixed area, halving spacing
  can multiply face work by eight when the Courant limit dominates.
- Done when: measure scaling with active area and total extent separately. A pulse,
  diagonal flood and draining front cross tile corners without seams, lost water or
  stale wetness. Match the dense reference for mass, momentum, runup and downstream
  foam within recorded tolerances and report cost including activation and retirement.
- Related: std.prism.materials.018, std.prism.materials.020, std.prism.materials.030,
  std.prism.materials.039

### std.prism.materials.022 — Preserve authored optics and motion for imported water

- Tags: #feature #conformance #gpu #rendering #api #3d
- Evidence: `Scene.waterSurfaces` reaches `RenderView.waterBodies` through `Prism.View`.
  Scope opens Treatment Station with two bounded surfaces placed from the serialized Blueprint
  planes. Prism supplies their optics and waves. The Unreal material has yet to supply
  the optical coefficients or the authored motion.
- Next: check which water coefficients Unreal serializes for an editor material and define their
  mapping to `WaterSurface`, beginning with tint, extinction, ripples and flow on the two pools.
  Compare imported and explicitly authored pairs with different absorption, turbidity,
  ripple strength and current. Record units, defaults and unsupported parameters. Verify
  the captured scene and the small pair with reversed declaration order.
- Done when: the two imported surfaces retain their own recognizable optical properties and
  motion across view changes. Confirm bounds, flow direction and per-body fallbacks
  when one pool lacks an optical parameter.
- Related: app.scope.model.027, std.prism.materials.010, std.prism.materials.019,
  std.prism.gi.007, std.prism.materials.038

### std.prism.materials.023 — Preserve leaf coverage and shading across imported foliage levels

- Tags: #test #validate #gpu #rendering #3d
- Evidence: at an alpha cutoff of 0.5, the masked crown's authored KTX2 has 72.5% covered texels
  at 128×128, 62.5% at 4×4 and 100% at 2×2. The mip sweep can expose the texture contribution
  before changing the geometry simplifier.
  Eager glTF import now retains the reduced levels of authored RGBA8 KTX2 textures. The
  renderer uploads those levels alongside the decoded base image. A Vulkan regression compares
  the uploaded base and reduced levels byte for byte for color and data reads.
  In a fixed-geometry 960 × 540 dolly past a fern hedge, the eager render matches the fully
  streamed render pixel for pixel in all 12 poses. Before this change, the mip chain regenerated
  by eager upload differed by more than four RGB codes at a median of 19,188 pixels for the
  distant silhouettes authored with wider leaflets and 1,830 for the coverage-matched chain.
  In six alternating lavapipe runs per version of the wider-leaflet scene (144 warmed frames
  each), median and p95 GPU frame times went from 38.59 to 35.29 ms and 57.69 to 50.92 ms.
  The paired results vary by run. Median eager import went from 1.07 to 1.50 ms and upload from
  25.58 to 24.58 ms. Both builds use 349,524 resident texture bytes. The decoded reduced levels
  retain 87,380 additional bytes in the import result while it is held by the caller.
- Next: use `forest.py --masked-crown --no-proxies` for the alpha-tested crown alongside the
  opaque two-sided leaves. Film a slow dolly and a grazing sun with wind off, then on. Compare
  automatic levels, authored proxies and full geometry at equal projected crown area.
  Sweep mip levels independently of geometric detail.
- Done when: the replay flags regressions against recorded per-distance tolerances for
  silhouette overlap, backlit transmission, shadow coverage and temporal flicker.
  Report shaded fragments per covered pixel and GPU time for camera and shadow passes.
  Use the failing band to choose between coverage-preserving mips and geometry changes.
- Related: std.prism.materials.009, std.prism.geometry.003, std.prism.validation.019

### std.prism.materials.024 — Preserve painted terrain features across mesh levels

- Tags: #feature #test #rendering #3d #streaming
- Next: Measure the remaining blur across mixed cuts against an independent paint map. Replay
  camera transitions across oblique banks and slope-driven paint with limited residency.
- Evidence: a native cook of the flat stripe gives integrated weights of 1, 2, 4 and 8 m
  at 1, 2, 4 and 8 m spacing when its peak lies at X = 16 m. A peak at 17 m gives
  1, 0, 0 and 0 m at the same spacings. Elevation error stays zero in both cases.
  The alpine flight changes dominant layer at 606 of 4,096 sampled points between
  uniform 1 and 8 m cuts. [Terrain paint measurements](../bench/render-benchmark/reports/cooking.md#paint-at-forced-terrain-levels)
- Evidence: The cook integrates the finest paint lattice around each coarse vertex, so the two
  isolated 2 m stripes retain 1 m of integrated weight and their authored centers at 8 m spacing.
  Shared vertices in adjacent regions use the same samples. Strong resolved paint transitions
  retain their vertex values. The format and the vertex count are unchanged.
- Evidence: At 960 x 540 with the same 8 m cut and camera, mean RGB error in the stripe crop
  against the 1 m render falls from 10.84 to 4.88 codes. In a separate crop at the oblique bank it
  remains 6.87 codes. The two 1 m renders compare pixel for pixel.
- Cost: On lavapipe at 800 x 450, with 128 timed frames per version over eight alternating
  runs, the forward-pass median is 23.55 to 26.43 ms and the full GPU frame is 35.14 to
  39.53 ms (p95 45.84 to 55.79 ms) with the same coarse tile. The two restored stripes make
  more pixels mix layers. The median cook is 77.2 to 89.9 ms for the 256 m square and 264.5
  to 303.2 ms for the 512 m square, across eight cooks per version and size. Packed sizes
  of about 5.32 and 21.21 MB are retained.
- Done when: both stripe phases remain visible at 80 m depth, 1080p and 60° vertical FOV.
  Bound integrated weight loss and temporal drift against the finest reference at equal
  budgets. Check raster, traced lighting and scatter masks across page misses and rebases.
- Related: std.prism.geometry.002, std.prism.materials.025, std.prism.validation.021

### std.prism.materials.025 — Reduce the cost of triplanar terrain shading

- Tags: #optim #gpu #rendering #3d
- Next: collect active axis and layer histograms, sampled mips and GPU time per covered
  pixel in [terrainPlane](../std/modules/prism/src/renderer/shaders/material.swg). Separate
  flat ground, cliffs and four-way blends. Compare a dominant-layer path and cached
  distant materials, including cache update traffic and the cost of abrupt turns.
- Evidence: three projections, four painted layers and three bound maps allow up to 36
  texture samples per shading point. Zero weights and weak axes already skip work.
- Done when: retain only paths with a measured GPU benefit at matched coverage, normal
  variance and roughness. Verify macro variation, texture phase at negative origins,
  height blending and agreement with traced shading across mip changes.
- Related: std.prism.materials.024, std.prism.validation.020, std.prism.validation.021

### std.prism.materials.026 — Check terrain relief after late height-map arrivals

- Tags: #test #investigate #gpu #rendering #3d #streaming
- Next: fail a secondary metallic-roughness map and reload it without moving the camera.
  Repeat with a cancelled read. Compare shadow depth with a preloaded run at the same mip
  under Vulkan validation.
- Done when: fallback, coarse and fine versions converge to the preloaded surface and
  shadow depth, including cancellation and reload. The patch stops submitting detail
  work once its inputs settle.
- Related: std.prism.geometry.099, std.prism.streaming.001, std.prism.validation.021

### std.prism.materials.030 — Reduce numerical damping of shallow waves

- Tags: #optim #test #3d
- Next: compare runup, reflux and measured coastal forcing on sloped and irregular beds.
  Measure the two-stage update on dense two-dimensional grids at matched accuracy and cost.
- Evidence: the [native basin](../bench/render-benchmark/water/README.md#limited-shallow-wave-reconstruction)
  retains 99.42% of its initial mode after one period with reconstruction and SSP-RK2 at
  32 cells, versus 77.47% with the first-order flux at 64 cells. CPU times are 11.44 and
  9.82 ms, and zero-crossing errors are 0.0229% and 0.0213% of a period, respectively.
  The fully wet one-dimensional model isolates the flux and integrator. HLL on its own
  retains 56.96% at 32 cells against 56.92% with local Lax–Friedrichs. Euler time stepping
  with limited reconstruction amplifies the 64-cell mode. The opt-in native scheme checks
  for nonfinite states and negative depths and preserves the original flux at dry banks.
- Done when: reduce amplitude error at matched cost without increasing phase error,
  losing lake-at-rest balance or introducing negative depths. Verify wetting, runup,
  open-boundary fluxes and foam transport on the native suite before switching defaults.
- Related: std.prism.materials.021

### std.prism.materials.032 — Calibrate ocean spectra and preserve distant wave detail

- Tags: #feature #test #gpu #rendering #3d
- Evidence: Tern Inlet uses three 64² domains of 100, 25 and 6.25 m. The existing geometry
  fades the largest band between 44 and 104 m on a grid axis. Ocean shading restores the missing
  slope of that band while the projected footprint still resolves it. The slope fades as a pixel
  approaches half the dominant wavelength. Three displacement samples supply the correction
  only where the screen needs more slope than the mesh provides.
- Evidence: In a fixed 14° lens test, 3,264 pixels of the distant reflection change by at least
  five red display codes as the spectrum advances. The flat water control has zero such changes.
  At 832 × 468 the foreground and the unresolved upper rows match their baseline crops pixel
  for pixel across seven matched frames.
- Cost: Three paired Vulkan runs on lavapipe at 832 × 468 timed 96 warmed telephoto frames per
  variant. The water surface pass went from 30.06 to 30.94 ms median and from 36.97 to 42.90 ms
  at p95. Whole-frame median and p95 went from 48.77 to 47.92 ms and from 61.00 to 63.53 ms.
- Next: measure significant wave height, peak period, directional spread, slope variance
  and spatial autocorrelation of the [FFT bands](../std/modules/prism/src/renderer/water/shaders/waterspectrum.swg).
  Compare deep and finite-depth targets such as JONSWAP and TMA. Test the finer bands,
  unresolved slope variance in roughness and the Gerstner fallback.
- Done when: report spectral errors and repetition at fixed wind and seed. Bound highlight
  drift, shimmer and energy loss through ring changes, zoom, low grazing and aerial views
  against a dense reference. Record GPU cost per band and the effect of sharing FFTs across
  views with identical time and parameters.
- Related: std.prism.materials.020, std.prism.materials.033, std.prism.materials.035

### std.prism.materials.033 — Couple incident ocean waves to coastal flow

- Tags: #feature #test #3d
- Next: send one known wave into a constant-depth coastal strip. Record incident,
  reflected and transmitted height, discharge and phase at gauges across the overlap.
  Compare independent boundary forcing with a spectral relaxation band and an absorbing
  outlet. Repeat on a slope with a current and an irregular sea.
- Evidence: Tern Inlet combines a nominal 2.83 s deep-water period, 4.25 s analytic
  shore period and 3.65 s southern forcing. The 2.2 m visual blend imposes no flux match.
- Done when: lower spurious reflection and phase discontinuity against the independent
  baseline, close the volume balance including sources and outlets, and preserve authored
  river flow. Document the range where the depth-averaged approximation is valid.
- Related: std.prism.materials.032

### std.prism.materials.035 — Retain and advect offshore whitecaps

- Tags: #feature #memory #gpu #rendering #3d
- Next: compare instantaneous crest compression with foam history advected by current
  and surface motion per spectral band. Seed from compression, decay in physical time
  and test the transition into transported shallow foam without double injection.
- Done when: a crest leaves a drifting trail with measurable lifetime and no visible
  reset at ring snaps or rebases. Check calm decay, current reversal, camera cuts and
  independent views. Record history bytes, GPU time and coverage against matched footage.
- Related: std.prism.materials.018, std.prism.materials.032

### std.prism.materials.037 — Bound water capture and caustic work by visible bodies

- Tags: #optim #gpu #rendering #3d
- Next: sweep 1, 8, 9, 32 and 128 bounded surfaces on and off screen. Count accepted
  bodies, coverage, receiver tests and capture time. Test conservative bounds covering
  waves, folds, immersion and refracting sources outside the viewport. Compare screen
  tile lists with the full loop in lightReceivers. Skip capture when no pass needs it.
- Evidence: simulated bodies bypass initial frustum rejection. The eight inline entries
  change storage only. At 4K, 32 eligible bodies allow up to 66.36 million receiver-body
  tests before rejection at half resolution per axis.
- Done when: match the full reference through edge crossings, submerged views and overlapping
  bounds. Show zero unnecessary captures in the empty case and a GPU p95 reduction for
  sparse views. Record list construction time and peak memory.
- Related: std.prism.materials.008, std.prism.materials.020, std.prism.materials.038

### std.prism.materials.038 — Select the correct medium where water bodies overlap

- Tags: #design #test #rendering #3d
- Next: move between adjacent pools, an estuary and vertically overlapping surfaces
  with contrasting turbidity. Reverse declaration order and include equal nominal levels.
  Compare the selected camera medium, crossing mask and strongest caustic projection
  with the actual wet intervals, including at the analytic-to-simulated blend.
- Evidence: a fully simulated dry patch around the lens cannot displace a wet camera medium.
  Among eligible wet bodies the camera pass still uses nominal elevation. Caustics choose
  the largest absolute focus independently.
- Done when: document ownership at ties and intersections. Equivalent scenes give the
  same wet mask, extinction and receiver lighting in either order without double
  attenuation or a dry body hiding the correct medium.
- Related: std.prism.materials.019, std.prism.materials.022, std.prism.materials.037

### std.prism.materials.039 — Keep large shallow-water fields resident on the GPU

- Tags: #optim #memory #gpu #3d
- Next: time flux and wet-mark evolution separately inside the solver on large fields.
  Compare dirty tile uploads with a resident compute solve. Define bounded queries
  for gameplay, immersion range and breaker tracking, and preserve the CPU fallback.
- Evidence: two RGBA16F textures plus optional wetness cost 16 or 24 bytes per cell
  per full update. At 1,024² with wetness that is 24 MiB per update or 1,440 MiB/s
  at 60 Hz, excluding driver copies. The [water benchmark](../bench/render-benchmark/water/README.md)
  separates CPU interpolation, state and half packing, curvature, wetness packing and device
  writes, and records the logical upload size.
- Done when: compare end-to-end p95, transfer volume, peak memory and query latency
  against the dense CPU and active tile paths. Avoid full-field readback per frame.
  Match depth, discharge, foam and wetness within recorded numerical tolerances through
  tile changes and delayed GPU completion.
- Related: std.prism.materials.021

### std.prism.materials.040 — Reduce the fixed cost of sparse material records

- Tags: #optim #memory #gpu #rendering #3d
- Next: Measure native MaterialConstants stride, live records and bytes uploaded per frame slot.
  Compare identity transforms stored implicitly, shared immutable UV transforms and a compact
  core with optional extensions. Include the extra lookup in fragment and visibility timings.
- Evidence: Field sizes imply 1,120 bytes per raster record including 672 for mapping rows. At
  100,000 distinct records that is 106.81 MiB per copy before alignment. TracedMaterial asserts
  432 bytes.
- Done when: Publish memory and p95 against std.prism.validation.034. Sparse materials use fewer
  bytes at equal output. Mutating a shared transform, animated factor or texture binding updates
  only its owners and preserves in-flight views.
- Related: std.prism.streaming.114, std.prism.validation.034

### std.prism.materials.041 — Bound material permutations and first-use pipeline stalls

- Tags: #optim #gpu #rendering #startup #3d
- Next: Group requests by feature bits, map mask, vertex attributes, pass and sample count in
  forward/pipelinecache.swg. Identify redundant keys, compare canonicalization with predicted
  warmup and keep neutral shaders available during compilation.
- Evidence: The [shader-key timing](../bench/render-benchmark/reports/cooking.md#shader-keys)
  covers source registration alone. A first-view stall can occur after a cache hit on that step.
- Done when: Report distinct keys, queue depth, cold pipeline p95, time to first correct pixel,
  fallback frames and retained bytes after switching worlds. Value-only changes reuse compatible
  shaders. Capture cost separately for registration, compilation and pipeline creation.
- Related: std.prism.shaders.012, std.prism.validation.034

### std.prism.materials.042 — Preserve glass overlap as the pane depth budget changes

- Tags: #feature #optim #memory #gpu #rendering #3d
- Next: In renderer.transparency.swg compare paneOverlap against an uncapped depth reference.
  Move two crossing panes and a third rear pane between sparse tiles. Add a blended card or
  particles and sweep 1280 × 720 to 1376 × 774. Test both sides of the 98,304 pure and 196,608
  mixed index budgets including particle indices.
- Evidence: The 8 MiB depth policy allows 2,097,152 pixels for panes alone and 1,048,576 in
  mixed views. This can change the number of depth passes before ordered alpha runs out of
  storage.
- Check: Separate the pixel and geometry gates by keeping projected coverage and live sprite count
  fixed. Compare 720p, 1376 × 774 and 1080p with identical glass. Log the selected depth
  passes, reserved and visible counts and first rejected budget alongside std.prism.particles.003.
- Progress: Above the full-frame budget, a bounded pure-glass overlap can use its projected
  rectangle for pane depth if that rectangle fits the same 8 MiB limit. Alignment keeps
  the dither phase, and the layer lookup allows four representable depth steps for the
  difference in raster rounding between the crop and the full view.
- Evidence: In twelve matched 2160 by 1080 frames of two crossing tinted panes, mean RGB
  error against same-size full-depth layering falls from 3.965 to 0.00020 display codes.
  The median number of pixels with an error above two codes is 234,464 to 15. The
  under-budget 1920 by 960 control matches pixel for pixel.
  The native crossing-pane test allocates 482,816 depth pixels (1.84 MiB) at 2048 by
  1088 and exercises the interiors on both sides of the crossing.
- Cost: Two paired 24-frame lavapipe runs with both layers rendered measure a depth-pass
  median of 4.68 to 3.28 ms and a frame median of 619.87 to 606.78 ms from full depth
  to cropped depth. Whole-frame medians vary between pairs. Against the previous
  over-budget fallback, a separate pair measures 622.89 to 715.47 ms and recovers the
  rear glass and its color refresh.
- Progress: Mixed transparency now uses the same bounded pane rectangle for both depth images
  when the full view exceeds the mixed pixel cap. Pane shading, alpha capture and ribbon tiles
  read the same crop in full-view coordinates. The between-pane alpha pass restricts its draws,
  layer clear and resolve to the crop. Both depth images share the existing 8 MiB budget.
- Evidence: In ten matched 1536 by 768 frames of crossing glass, translucent cards and sprites,
  the median number of pixels differing from a full-depth control by more than two display
  codes drops from 118,476 to 0.5. At most two such pixels remain per frame. The 1280 by 640
  under-budget control matches its baseline pixel for pixel. A Vulkan regression also checks
  the depth textures and the three alpha intervals with both visible and hidden ribbons.
- Cost: The native 1440 by 760 mixed scene uses 1.81 MiB for both depth images. Two paired
  Lavapipe runs per comparison at 1536 by 768 time 56 warmed frames per version. The median
  GPU frame time changes from 255.58 to 305.66 ms when the previous single-pane fallback
  recovers its rear layer. With equivalent composition it goes from 316.02 to 298.47 ms
  between full-depth images and the bounded crop.
- Done when: Bound depth memory while preserving pane order and rear refraction at the
  threshold. Compare occupied-tile and whole-view paths on Vitrine, record p95, pixels missing a
  layer and differences after reversing submission. Document overflow behavior.
- Related: std.prism.materials.003, std.prism.materials.013, std.prism.validation.035,
  std.prism.particles.003

### std.prism.materials.043 — Filter specular roughness consistently across normal encodings

- Tags: #test #investigate #gpu #rendering #image #3d
- Next: Measure supplied KTX2 mips and signed normal encodings, where the DDS cook cannot supply
  filtered Z. Repeat at several normal scales and compare an alternating roughness pair against
  supersampled GGX.
- Evidence: At unit scale, roughness 0.1 and zero geometric variation, mean length 0.9 gives
  about 0.566 filtered roughness. Reconstructing Z from zero mean XY gives length 1 and
  roughness 0.1. The source encoding determines which information survives. Traced hits now
  use the raster slope-variance kernel on the same filtered normal. The CPU shader fixture
  reads roughness 0.566 for RGB and an independent Z plane, 0.401 at half normal scale, and
  0.1 for XY alone or the original unit normals. The fixture isolates channel data before
  quantization.
- Evidence: The DDS cook completes XY normals before any downsample, then stores filtered Z in
  the existing BC4 plane. It keeps an uploadable level zero XY block range verbatim and encodes
  only the companion there. In a 12-frame grazing pan over metal tiles at 768 by 432, the BC5
  replay matches the equivalent RGB source replay pixel for pixel. Mean full-frame RGB error
  against the 3× linear-resampled replay falls from 48.80 to 14.19 display levels. On a constant
  tilted normal, mean absolute change is 0.15 levels, with a maximum of three.
- Cost: Paired software Vulkan captures measured 83.71 to 83.84 ms median GPU time over 144
  warmed frames per build, with the same 294,984 resident texture bytes. A separate pinned-core
  DDS decode and cook in memory, at 1536 by 1536, goes from 18.07 to 33.27 ms median over 48
  cooks per build. The normal recipe version advances so the cached plane is regenerated.
- Done when: Measure angular error, highlight width, integrated energy and motion residual at
  each mip. Select a variance representation that limits shimmer without widening a constant
  normal. Check base, coat, visibility and traced receivers.
- Related: std.prism.streaming.164, std.prism.gi.037, std.prism.validation.030

### std.prism.materials.044 — Spend parallax and anisotropic samples where the surface resolves them

- Tags: #optim #validate #gpu #rendering #image #3d
- Next: Instrument the relief loop in material.swg on a grazing pavement. Bin iterations and
  cache misses by view angle. Compare early termination and distance fade at 4×, 8× and 16×
  anisotropy. Include a normal map on a third chart and a height map with a distinct transform.
- Evidence: The loop requests roughly 8 to 30 steps after the initial sample. It projects the
  UV0 displacement into the other charts before the height march and the surface lookups.
  Equivalent affine charts for height and albedo agree in forward and visibility fixtures.
  Linear mip sampling can request up to 16× anisotropy on supporting devices.
- Evidence: forward shading now keeps the UV footprint from before displacement,
  matching the visibility resolve. Two refinements tighten steep crossings of the
  height field. Across 16 moving 960 by 540 views of a patterned wall, mean RGB
  error on the wall against a 160-step Prism reference fell from 5.105 to 1.415
  display levels. The difference between the two shading paths fell from 1.695 to
  0.001 levels. The mapped-chart regression checks both paths. In four alternating
  lavapipe runs, median GPU frame time with parallax went from 17.68 to 18.15 ms.
  The lit control with parallax disabled measured 18.60 and 17.94 ms.
- Done when: Publish a cost and error crossover against a dense reference on integrated and
  discrete GPUs. Preserve authored nearest and base-only filters. Track edge drift and motion
  shimmer as the grazing fade or internal resolution changes.
- Related: std.prism.validation.033

### std.prism.materials.045 — Keep sparse alpha clears and resolves proportional to covered tiles

- Tags: #optim #memory #gpu #rendering #3d
- Next: Split the same projected cards into 64 and 65 draws. Compare the union rectangle,
  full view and occupied tiles with two distant clusters. Repeat with a skinned card, a near
  plane crossing and sprites. Hold fragment coverage fixed when varying the draw count.
- Evidence: alphaCaptureRegion falls back to the full view above 64 keys or for uncertain
  bounds. Restricting the region alone leaves AlphaResources allocated for the full view.
- Done when: Report CPU bounds time, clear and resolve pixels, atomic contention, allocated
  bytes and GPU p95 at 1%, 25% and full coverage. Match full clears after disjoint motion,
  repeated pane stages and tile reuse. Select the crossover from measured total cost.
- Related: std.prism.materials.003, std.prism.particles.017

### std.prism.materials.046 — Preserve pane ordering when transmission and blend share a material

- Tags: #test #validate #gpu #rendering #3d
- Next: Add one transmissive Blend draw beside two crossing opaque-mode panes, cutout
  foliage and sprites. Change only that draw's alpha mode, move it out of the overlap, then
  reverse submission. Compare sorted fallback and partitioned draws to depth peeling.
- Evidence: partitionTransmission rejects the whole partition on a transmissive Blend key.
  A pending pane-depth or capture pipeline can also change the selected stages.
- Done when: Record stage and rejection reason per view. Bound wrong-side fragments and
  radiance error in unaffected panes during cold compilation, streaming and warm replay.
  Verify the host can predict unsupported sprite combinations before submitting either view.
- Related: std.prism.materials.042, std.prism.particles.001

### std.prism.materials.047 — Allocate glass exit rays across separated visible volumes

- Tags: #optim #gpu #rendering #3d
- Evidence: At 8 × 8 group alignment, square bounds of 176, 200 and 201 pixels take
  30,976, 40,000 and 43,264 dispatch pixels. The exit mix falls from full to 11.72% to zero.
  The full-strength threshold remains 32,768 pixels and the limit remains 40,960.
- Evidence: When the enclosing rectangle would reduce exit strength, a sweep of up to
  64 projected draws looks for a gap along either axis. Two disjoint regions share the
  existing budget and fade, including dispatch padding. Each region has its own output extent.
- Evidence: At 608 × 342, two spheres whose enclosing rectangle disables exit tracing
  now match a higher-budget Prism replay pixel for pixel. At 640 × 360 the same scene is
  in the fade band after the split, and mean RGB error falls from 2.517 to 0.582 codes.
- Cost: On lavapipe at 608 x 342, the two-sphere GPU frame median is 31.22 ms with
  exit tracing disabled by the budget (48 frames), 80.59 ms with the split, and 87.32 ms
  with the higher-budget reference (112 frames each). The ray pass median is 48.52 ms
  with the split and 55.56 ms with the reference. For one sphere the render is pixel-
  identical; the ray pass median is 25.28 to 26.05 ms and the full frame 55.49 to
  61.69 ms across 112 frames per version.
- Next: Measure transient brightness during crossings and compare more than two separated
  regions against the same budget, including padding and descriptor cost.
- Done when: Record rays, rejected work, p95 GPU cost and frame-to-frame luminance jumps
  against an uncapped reference. Bound changes on a stationary volume as another enters,
  crosses the near plane or leaves. No stale exit texels after reallocation.
- Related: std.prism.materials.012, std.prism.materials.048

### std.prism.materials.048 — Validate handoff between glass exits and the scene copy

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Move a colored blocker across the screen edge behind a sphere and nested bottles.
  Sweep roughness around 0.08, dispersion, alpha mode, thickness and total internal reflection.
  Toggle reflections and MSAA separately. Capture the selected source and exit validity.
- Evidence: The exit shader follows at most two interior walls and returns surroundings on
  a clear exit. A blocked exit uses the screen approximation. Dispersion evaluates three
  screen paths before the opaque-mode traced exit lookup.
- Done when: Compare transmitted HDR, tint, silhouette error and recovery frames against
  path-traced views at fixed exposure. Separate approximation error from history leakage
  by resetting history and moving only the blocker, then only the camera.
- Related: std.prism.materials.012, std.prism.materials.013, std.prism.gi.107

### std.prism.materials.049 — Reject receivers outside the decal domain before walking border lists

- Tags: #optim #gpu #rendering #3d
- Next: Compare frame time on hardware at 0%, 1% and full projected coverage with sparse and
  coincident boxes. Compare the projected paint and subsequent wetness with the exhaustive
  path while moving the origin.
- Done when: Report the timings and confirm face inclusivity across origin changes on hardware.
- Related: std.prism.materials.005, std.prism.materials.050

### std.prism.materials.050 — Bound decal grid storage and dense candidate lists

- Tags: #optim #memory #gpu #rendering #3d
- Next: Compare local grids and screen tiles with separate oversized projectors. Sweep 100 to
  100,000 boxes along a street, on a facade and at one point.
- Evidence: The packed table fits the storage-buffer descriptor budget or reports an error
  before allocating it. A cell can still hold every projector when their bounds coincide.
- Done when: Bound the work of dense lists and verify exact paint order across pages. Report
  build time, bytes, candidate p50/p95/max, accepted fraction and GPU time at equal coverage.
- Related: std.prism.materials.049, std.prism.materials.052

### std.prism.materials.051 — Cull projected texture demand before per-view material requests

- Tags: #optim #gpu #rendering #3d
- Next: Cache projector bounds and query visible cells before measuring image demand. Compare the
  exhaustive scan at one and four cameras, including a minimap, sparse streets, fast turns and a
  moving projector.
- Evidence: measureImageDemand transforms and tests every stored projection per participating
  view. A white base-color placeholder suppresses the mark until image data arrives.
- Done when: Match visible material demand and mip selection against the exhaustive reference.
  Record CPU p95, requested bytes, missing-mask frames and time to stable normals after eviction
  and reload.
- Related: std.prism.materials.050, std.prism.frame.040

### std.prism.materials.052 — Publish sparse impact edits with stable paint order

- Tags: #feature #gpu #rendering #api #3d
- Next: Accept batched create, move and expire commands with generation, receiver, tick and paint
  sequence. Update only affected cell lists. Replay 0, 100 and 1,000 edits per second while
  cancelling uploads and reusing slots.
- Evidence: Scene upload builds one decalGrid and writes its full Vector4 array. Streaming keeps a
  separate projection list.
- Done when: A single local edit avoids a full grid upload. Four views see one consistent revision
  per tick. Failed publication preserves previous lists and texture requests. Reject stale
  generations and match a full rebuild after retry.
- Related: std.prism.materials.050, std.prism.materials.051

### std.prism.materials.053 — Restrict impacts to intended receivers and follow moving surfaces

- Tags: #feature #gpu #rendering #3d
- Next: Test a thin wall, adjacent wall, foliage and a crossing character under both facing modes.
  Compare category masks, local rigid anchors, triangle attachments and UV paint on skinning,
  morphs and LOD changes.
- Evidence: Decal stores a world transform, material and facing. A box alone cannot distinguish
  adjacent eligible receivers.
- Done when: No unrelated receiver is painted. Quantify drift and seam error against animated
  landmarks. Specify fallback on missing triangles and detach safely after receiver destruction or
  generation reuse.
- Related: std.prism.materials.005, std.prism.materials.052

### std.prism.materials.054 — Keep projected material channels consistent across render paths

- Tags: #test #validate #gpu #rendering #image #3d
- Evidence: Projected color, metallic-roughness and normal maps use their individual texture
  transforms for the sample and its mip footprint. Mirrored, offset and rotated maps are covered
  independently. RecordedNormal reuses prior normal and roughness values.
- Next: Compare strong slopes and staggered mip arrival in the recorded-normal path. Exercise
  offscreen reflected and probe hits to establish the remaining differences from raster shading.
- Done when: Verify channel isolation and exactly one application in raster shading. Measure
  angular normal error, linear color and temporal shimmer against supersampling. Document and test
  traced coverage and fallback per effect.
- Related: std.prism.materials.005, std.prism.gi.037

### std.prism.materials.055 — Persist ground marks across terrain page eviction

- Tags: #feature #memory #gpu #rendering #3d
- Next: Compare bounded recent projectors with dirty terrain pages for footprints, tire segments
  and scorch marks. Key events by world cell and simulation tick. Replay a high-speed crossing
  through LOD changes, origin shifts, eviction and save/load.
- Evidence: Projected boxes use world space. Persistent ground marks need a lifetime independent
  of both a renderer upload and the current camera.
- Done when: Match continuous painting after replay with no gaps, duplicates or border seams.
  Report dirty bytes, compaction cost, recovery latency and peak resident pages under a fixed
  budget. Define host ownership of persistence and collision changes.
- Related: std.prism.materials.052, std.prism.frame.037

### std.prism.materials.056 — Limit local interaction fields by receiver and elevation

- Tags: #optim #gpu #rendering #3d
- Next: Compare a spatial query against wetnessAt scanning 1, 16 and 256 XZ fields. Place a bridge
  above a wet road. Exercise water recession and drying, then test a local field for grass
  recovery under repeated footsteps.
- Evidence: prepareViewWetness gathers valid sources per view. wetnessAt tests every supplied
  domain and combines coverage and immersion using height.
- Done when: Match the full scan on single-level terrain, isolate stacked receivers and verify
  decay under pause and variable frame rate. Four views advance no field twice. Measure sampled
  fields per pixel and frame cost.
- Related: std.prism.materials.055, std.prism.frame.040

### std.prism.materials.057 — Evaluate material displacement on vertices and mesh clusters

- Tags: #feature #conformance #rendering #3d
- Evidence: Electric Dreams SM_KiteBody uses a Panner in MI_KiteShader_Base for both
  normal animation and World Position Offset. A cold cook now reads 12 textures and
  lowers the offset to a vertex function. Raster and mesh stages sample the resident
  level zero. The G-buffer evaluates the previous time too. Conservative bounds follow
  supported expressions through the graph. Moving casters refresh virtual shadow pages.
  A CPU fixture moves a square out of the center with an indexed texture and cooks
  vertex and mesh variants for depth, picking, shadows and the G-buffer.
- Comparison: The isolated UE 5.9 mesh uses WindSpeed 2, WindScale 0.8 and
  Displacement Depth -0.1. In 13 offscreen editor frames the upper contour stayed
  on the same pixel. The UE view looked gray and Prism showed the red logo. Prism
  showed subtle local motion in close-up. The separate Kite sequence also contains
  transform, skeletal and Control Rig tracks. Its animation was not evaluated here.
- Next: Compare both engines with synchronized playback, identical lighting and
  verified realtime clocks. Check previous normals on rotating objects and history
  during mip changes. Extend bounds analysis to more graph operations.
- Done when: Compare matched views and times with the Unreal material. Verify moving
  silhouettes, shadows and motion vectors on the kite and an independent fixture,
  including a camera cut and mip transitions. Keep the import diagnostic until
  every required input is represented.

### std.prism.materials.058 — Lower the cost of evaluating imported materials

- Tags: #performance #gpu #rendering #3d
- Evidence: DerelictCorridor, textured direct light with shadows at Medium, camera moving, Intel Arc iGPU throttled
  by its laptop. The pass `visibility surface`, which evaluates each opaque material once, is the largest of the
  frame: 13 ms of 41, before the G-buffer (6.5), the lighting (5.0), the cluster cut (3.9) and the shadows (3.2).
  The level compiles about 30 `material.Opaque` pipelines.
- Tried and not kept: an anisotropy of 2 in place of 16. The pass kept the same weight next to the lighting pass
  (1.57 against 1.58 to 1.67), in runs where the GPU was strongly throttled, so a small gain is not excluded.
- Done: an almost empty material cost about as much as a full one, so the weight was the code that all of them share.
  The statistics of the Intel driver for the fragment stage that evaluates the surface of an imported wall went from
  5628 instructions and 2560 bytes of spilled registers to 3572 and none. The wind, which was compiled for the three
  vertices of every pixel, was the largest part. The wind and the relief now have a variant of their own, a color of
  the vertices that nothing reads is not decoded, a set of coordinates is selected instead of indexed, and the
  importer reads a texture once and skips the layers of zero weight. The picture of the wall is the same to the pixel.
- Measure it by those statistics (`VK_KHR_pipeline_executable_properties`): the laptop changes the speed of its GPU
  from 5 to 40 percent between two runs, so times taken there tell nothing.
- Next: reduce the variant with wind, which vegetation uses: 4669 instructions and 1920 spilled bytes for a standard
  material, because `windBend` runs for each of the three vertices. Then take the times on a GPU of steady speed.
- Done when: the pass is measurably cheaper on the moving camera of a steady GPU, with the same picture.
