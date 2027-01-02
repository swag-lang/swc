# Prism validation and benchmarks

Reference images, benchmark scenes, software oracles, and renderer test coverage.

[Prism backlog](std.prism.md)

### std.prism.validation.001 — Measure Prism against a ladder of reference scenes and other engines

- Tags: #test #conformance #rendering #3d
- Evidence: `bench/render-benchmark` pins 90 scenes of the Khronos glTF-Sample-Assets
  repository in `scenes.json` (commit, SHA-256 of every file, licences, required extensions,
  reference image) in seven tiers: conformance, assets, animation, materials, lighting,
  showcase and streaming. `run.py prepare` fetches them into an external corpus. `run.py run`
  renders each scene with the `prismbench` driver and with the engine of the Khronos glTF Sample
  Viewer (npm `@khronosgroup/gltf-viewer` 1.2.0 in Playwright's headless Chromium, pinned
  Cannon_Exterior environment, image-based lighting, Khronos PBR Neutral tone mapping, cached per
  scene by manifest, viewer version and settings), from one explicit camera that the manifest
  owns. It scores each Prism frame with FLIP (LDR), SSIM, PSNR and the silhouette IoU, records
  import, first-frame and median frame times, and writes a sortable report per tier;
  `run.py compare old new` lists the scenes whose quality or times regressed. Camera parity holds:
  the OrientationTest silhouettes overlay with an IoU of 0.9986, and the camera `run.py` resolves
  reproduces Prism's own `OrbitCamera.fit` frame for frame.
- Evidence: first whole-corpus run, 2026-12-11, Linux sandbox without a GPU (Prism on llvmpipe,
  the reference on SwiftShader), 1280x720, 30 frames. FLIP, SSIM, PSNR and IoU are means over the
  scenes that rendered; times are medians. Both frames are composited over the dark background,
  which most of the image shows, so absolute scores flatter Prism: read them as a baseline to move.

  | Tier | Scenes | Rendered | FLIP | SSIM | PSNR dB | IoU | Import ms | First frame ms | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | conformance | 21 | 21 | 0.055 | 0.969 | 27.1 | 0.957 | 7.5 | 96 | 8.2 |
  | assets | 12 | 12 | 0.033 | 0.975 | 29.4 | 0.996 | 154.2 | 192 | 14.2 |
  | animation | 8 | 8 | 0.074 | 0.939 | 22.4 | 0.692 | 7.5 | 66 | 7.2 |
  | materials | 25 | 22 | 0.044 | 0.967 | 26.3 | 0.942 | 25.2 | 122 | 16.5 |
  | lighting | 5 | 2 | 0.060 | 0.972 | 22.2 | 0.994 | 49.8 | 132 | 17.2 |
  | showcase | 9 | 8 | 0.049 | 0.962 | 26.0 | 0.985 | 228.6 | 337 | 38.0 |
  | streaming | 10 | 1 | 0.144 | 0.854 | 12.2 | 0.006 | 0.3 | 53 | 4.6 |
  | all | 90 | 74 | 0.051 | 0.964 | 26.3 | 0.921 | 27.8 | 142 | 12.9 |

  The 16 failures are required extensions Prism does not import: KHR_lights_punctual (4),
  KHR_texture_transform (3), KHR_draco_mesh_compression (3), KHR_mesh_quantization (3),
  KHR_materials_transmission (2) and KHR_texture_basisu (1).

  The ten worst scenes by FLIP, with a hypothesis for each:

  | Scene | FLIP | IoU | Likely cause |
  | --- | --- | --- | --- |
  | RecursiveSkeletons | 0.266 | 0.115 | Skins ignored: the joints collapse to the bind pose (std.prism.025). |
  | MultiUVTest | 0.193 | 0.999 | TEXCOORD_1 ignored: textures on the second UV set did not show. |
  | SimpleInstancing | 0.144 | 0.006 | EXT_mesh_gpu_instancing ignored: one cube instead of 125. |
  | USDShaderBallForGltf | 0.085 | 0.951 | Transmission, volume and specular ignored; no IBL reflections (std.prism.materials.002, 019). |
  | PointLightIntensityTest | 0.083 | 0.995 | KHR_lights_punctual ignored: the point lights are missing (std.prism.shadows.001). |
  | TextureCoordinateTest | 0.082 | 0.998 | Tone mapping and headlight instead of PBR Neutral and IBL: shifted saturation (std.prism.materials.001). |
  | GlassHurricaneCandleHolder | 0.080 | 0.714 | Transmission and volume ignored: the glass renders opaque (std.prism.materials.002). |
  | MosquitoInAmber | 0.074 | 0.998 | Transmission and volume ignored: the amber is opaque and too bright (std.prism.materials.002). |
  | TextureSettingsTest | 0.073 | 0.999 | Sampler wrap modes ignored: the clamp and mirror rows failed. |
  | AnimatedMorphCube | 0.072 | 0.999 | Lighting and tone mapping: flat hemisphere ambient against IBL (std.prism.materials.001). |

  The animation tier's IoU of 0.69 is the rest pose against the first animation frame; the
  streaming tier fails at import for every compressed variant.
  This run predates the HDR pipeline that `Prism.RenderSettings` brought (PBR Neutral tone
  mapping by default, exposure); a run after it scores OrientationTest at FLIP 0.065 against 0.069.
- Evidence: a run measured before the Sample Viewer material model landed, once the renderer
  bound each texture's glTF sampler, read the texture coordinate set the material names and
  applied `KHR_texture_transform`. The TextureSettingsTest rows all showed green
  checks (PSNR 26.9 to 28.1 dB), and MultiUVTest went from FLIP 0.129 to 0.107 and SSIM 0.944
  to 0.982; what remains in both is lighting (std.prism.materials.001). Lantern/glTF-Quantized, whose
  texture coordinates go through texture transforms, goes from 27.3 to 35.2 dB PSNR. The render
  world places every `EXT_mesh_gpu_instancing` instance: SimpleInstancing goes from FLIP 0.144 and
  IoU 0.006 to 0.054 and 0.996. The meshopt and BasisU variants of BrainStem, FlightHelmet and
  ChronographWatch import and score within 0.001 FLIP of their uncompressed twins (FlightHelmet
  imports in 1.0 s from KTX2 against 0.66 s from PNG). With `Prism.Draco` built in, every scene
  of the corpus imports: Avocado, ABeautifulGame and CarConcept in their Draco variants score
  within 0.0015 FLIP of their plain variants, with the same triangle counts (import 175, 1055
  and 341 ms against 118, 1481 and 79 ms, the latter two with KTX2 textures).
- Evidence: whole-corpus run on Vulkan under the reference's lighting, 2026-12-11, Linux sandbox
  without a GPU (Prism on lavapipe, the reference on SwiftShader), 1280x720, 10 frames.
  `prismbench` bakes the pinned Cannon_Exterior panorama through `View.setEnvironment` with the
  Sample Viewer's defaults, intensity 1, PBR Neutral, exposure 1, no headlight, shadows off (the
  Sample Viewer draws none), the scene's KHR_lights_punctual lights, and the clips the viewer
  selects posed at time zero. Environment orientation was tested explicitly: with the reference
  rendered at 0 and 90 degrees, Prism matches at 0 and -90 (MetalRoughSpheres FLIP 0.0084 and
  0.0087, DamagedHelmet 0.0092 and 0.0089) and every other quarter turn scores 0.027 to 0.045. The
  equirectangular mappings agree; the Sample Viewer turns the lookup direction by its angle and
  Prism turns the environment, so `run.py` passes the opposite angle. Parity first held on six
  conformance scenes (FLIP 0.0055 to 0.0112, OrientationTest IoU 0.9986) before the whole run.
  The benchmark now derives Prism's coverage, like the reference's, from a frame over black and
  one over white, so glass that shows the background counts as uncovered in both
  (GlassHurricaneCandleHolder IoU 0.71 to 0.98), and adds a covered FLIP, the mean over the pixels
  either frame covers. Every scene renders; a pass under the validation layer (`--validation`)
  reported nothing. Reports, images and `results.json`, outside the repository:
  `/tmp/claude-0/s/183536819959/scratchpad/agentQ/baseline-2026-12-11/` (the validation pass
  beside it in `validation-2026-12-11/`); judge a change with `run.py compare` against its
  `results.json` on the same machine.

  | Tier | Scenes | Rendered | FLIP | Covered FLIP | SSIM | PSNR dB | IoU | Import ms | First frame ms | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | conformance | 21 | 21 | 0.0091 | 0.066 | 0.9943 | 40.4 | 0.995 | 6.7 | 191 | 31.2 |
  | assets | 12 | 12 | 0.0077 | 0.086 | 0.9934 | 42.0 | 0.996 | 139.8 | 284 | 45.8 |
  | animation | 8 | 8 | 0.0131 | 0.184 | 0.9932 | 36.5 | 0.994 | 7.9 | 136 | 25.2 |
  | materials | 25 | 25 | 0.0096 | 0.091 | 0.9945 | 40.8 | 0.981 | 20.4 | 339 | 90.5 |
  | lighting | 5 | 5 | 0.0068 | 0.064 | 0.9969 | 39.5 | 0.995 | 2.0 | 156 | 65.4 |
  | showcase | 9 | 9 | 0.0099 | 0.083 | 0.9919 | 40.5 | 0.996 | 142.5 | 1648 | 292.1 |
  | streaming | 10 | 10 | 0.0092 | 0.127 | 0.9906 | 37.3 | 0.978 | 125.6 | 807 | 297.9 |
  | all | 90 | 90 | 0.0094 | 0.094 | 0.9936 | 40.0 | 0.989 | 33.2 | 292 | 68.6 |

  Against the first run (OpenGL, studio-like key light and hemisphere, rest pose), the mean FLIP
  went from 0.051 to 0.0094 and the IoU from 0.921 to 0.989. Times include the read-back and
  come from a machine shared with other agents: the same images measured an hour apart gave a
  showcase first frame of 797 against 1648 ms, so rank times only within one run. The profile
  lines give the GPU passes: on the scenes below the forward pass is 45 to 75 % of the GPU time
  and the depth prepass 15 to 35 % (Sponza 413 and 105 ms of 561, DamagedHelmet 45 and 12 of 62,
  CommercialRefrigerator 261 and 82 of 417 plus 26 transparent and 22 transmission copy).

  The twenty worst scenes by FLIP, each looked at side by side with its FLIP map:

  | Scene | FLIP | Covered | IoU | Cause, with the owner |
  | --- | --- | --- | --- | --- |
  | RiggedFigure | 0.0237 | 0.394 | 0.995 | Reference defect: the Sample Viewer 1.2.0 skips the model matrix for skinned positions but applies the mesh node's normal matrix to skinned normals, so normals turn twice under a rotated parent (the Z_UP node). With skin and animation stripped, the reference matches Prism (FLIP 0.0039); skinned, it does not (0.022) while Prism draws both alike. |
  | SheenChair | 0.0233 | 0.266 | 0.995 | Sheen: Prism's fabric is more saturated and brighter, the reference's whiter and duller (std.prism.materials.002). |
  | CommercialRefrigerator | 0.0209 | 0.124 | 0.999 | Transmission through the door glass: the refracted bottles are blurred and offset differently (std.prism.materials.002, 028). |
  | MultiUVTest | 0.0190 | 0.085 | 0.999 | Diffuse image lighting: same image, a uniform shift of 1 to 3 codes on flat diffuse faces, SH irradiance against the viewer's Lambertian cube (std.prism.materials.001). |
  | BrainStem (and its Meshopt variant) | 0.0188 | 0.397 | 0.988 | Reference skinned-normal defect, as RiggedFigure (skinned mesh under a rotated node). |
  | CesiumMan | 0.0188 | 0.389 | 0.992 | Reference skinned-normal defect, as RiggedFigure. Fox, whose skinned mesh has no rotated parent, scores 0.0033 (covered 0.079). |
  | RecursiveSkeletons | 0.0164 | 0.053 | 0.997 | Was 0.0639: primitives without normals were shaded smooth; fixed in this run (flat normals, std.prism.materials.001). The rest is edge aliasing on thin boxes. |
  | DiffuseTransmissionPlant | 0.0139 | 0.162 | 0.989 | The two firefly point lights are animated but Prism's animation did not move light nodes. Fixed: the pose moves every node item, lights included; now FLIP 0.0069, covered 0.078 (std.prism.025). |
  | NodePerformanceTest | 0.0137 | 0.268 | 0.838 | Thousands of sub-pixel nodes: coverage and aliasing of tiny triangles under 4x MSAA, Prism's box resolve of HDR samples (std.prism.materials.001). |
  | CompareAnisotropy | 0.0135 | 0.134 | 0.998 | Anisotropic environment reflection at grazing angles: the rim of the second sphere (std.prism.materials.002). |
  | IridescenceLamp | 0.0135 | 0.114 | 0.996 | Was 0.0156 with IoU 0.86 before the matte coverage. Rest: glass bulb transmission and the iridescent base (std.prism.materials.002). |
  | TextureSettingsTest | 0.0133 | 0.074 | 0.999 | Every row passes; errors only on glyph edges: texture minification, Prism's 16x anisotropic filtering against SwiftShader's sampling. Not a defect. |
  | ChronographWatch (KTX-BasisU, 0.0115 plain) | 0.0129 | 0.097 | 0.998 | The dial under the watch glass is brighter and crisper in Prism: transmission and Fresnel of the cover glass (std.prism.materials.002, 028). |
  | ToyCar | 0.0128 | 0.175 | 0.996 | Sheen of the red cloth, more saturated, as SheenChair (std.prism.materials.002). |
  | SheenWoodLeatherSofa | 0.0127 | 0.105 | 0.997 | Sheen fabrics, as SheenChair (std.prism.materials.002). |
  | VertexColorTest | 0.0126 | 0.071 | 0.998 | Every check passes; a slight hue shift on the blue panel and check-mark edges (std.prism.materials.001 diffuse light, aliasing). |
  | CompareSheen | 0.0122 | 0.117 | 0.998 | The sheen sphere's rim glow is weaker in Prism (std.prism.materials.002). |
  | PointLightIntensityTest | 0.0120 | 0.073 | 0.995 | Point light falloff and colors match; errors on the small unlit labels' text and frame edges (filtering, aliasing). |
  | SpecularTest | 0.0120 | 0.072 | 0.990 | Specular spheres match closely; errors on label text and sphere edges (filtering, aliasing; std.prism.materials.002 for the colored specular row). |

  The skinned-normal defect of the reference inflated the animation tier's covered FLIP: three of
  its eight scenes (and BrainStem's Meshopt variant) cannot match without copying the defect.
  `scenes.json` now flags those four variants with `referenceDefect: skinned-normals`, a defect
  of the top-level `referenceDefects` that names the package and the versions that have it
  (`@khronosgroup/gltf-viewer` 1.2.0, the vertex shader multiplying the skinned normal by the
  mesh node's normal matrix). The scenes still render and score; the report shows the defect
  beside them, the tier means leave them out, and `compare` lists their image changes as
  `flagged` unless `--include-reference-defects`. Pinning a version the defect does not list
  scores them again. Prism is not changed to match.
- Evidence: the Sample Viewer has image-based lighting only, so it cannot judge global
  illumination. The manifest's `gi` entry adds fixtures that can: `sponza` reuses the pinned
  Sponza files under rigs the manifest owns (`noon` and `afternoon`, a 100000 lux punctual sun at
  two positions under a constant sky, and `lamp`, one 2000 cd point light at night) and five
  pinned cameras. `gireference.py` renders the ground truth with the pinned Mitsuba 3.6.4
  (`llvm_ad_rgb`, `volpath`, 12 vertices, a BSDF with the formulas of `shadeLight`), both the full
  transport and the direct light of the punctual emitters, cached by manifest entry, settings and
  source; `prismbench -sky` renders the same rig through `Prism.Renderer` and saves linear
  brackets; `run.py gi-reference` and `run.py gi-run` score each view (README, "Global-illumination
  fixtures"; baseline in std.prism.gi.001). The direct light, which Prism computes as the reference
  does, agrees within 0.3 to 7 % under the sun and 4 to 17 % under the point light, which validates
  the conversion, the camera and the shadow maps.
- McGuire's Crytek Sponza has its own in-repository Vulkan lighting benchmark. The external
  quality ladder uses Khronos Sponza and its Mitsuba reference.
- Next: pin a Sample Viewer release without the skinned-normal defect once one is published, and
  drop the flag (the defect lapses by itself when the pinned version changes). Compare frames at several animation times,
  not only time zero, once the reference can be stepped the same way. Run the scenes with
  punctual lights a second time with Prism's shadows on, as their own measure, since the reference
  has none. Add Filament and Babylon.js as further references. Add an optional tier for large
  published environments (Intel's Sponza with its curtains and ivy, Amazon Lumberyard Bistro,
  other NVIDIA ORCA scenes, McGuire's San Miguel). The benchmark README lists
  [external sources and Cloud import steps](../bench/render-benchmark/README.md#external-scenes).
  Add a repeatable forward-transparency campaign for Vitrine, Bistro, Commercial Refrigerator,
  A Beautiful Game, Stained Glass Lamp and ChronographWatch. Pin the original assets, camera
  paths, daylight or punctual-light rigs, exposure and reference settings beside each scene
  in the [benchmark documentation](../bench/render-benchmark/README.md#forward-transparency).
  Score the affected regions as well as the whole image. Check reversed submission, motion
  and disocclusion. Use Cycles for transport and a real-time reference that supports the
  effect being scored, including off-screen reflections for the glass tests. Record importer
  and reference limitations with the captures. Keep the large assets in the external cache.
  The [Intel Arc corpus](../bench/render-benchmark/reports/intel-arc-corpus.md) scored all 90 scenes and gives
  the median and p95 of each active pass. Repeat this configuration on comparable desktop NVIDIA,
  AMD and Intel GPUs, and capture the glass ray passes with traced lighting enabled.
- Done when: one command produces, on a GPU machine, a report with an image score and frame
  times for every scene of every tier, and a change to Prism is judged by the score and the
  times it moves.
- Related: std.prism.006, std.prism.008, std.prism.materials.001, std.prism.materials.002,
  std.prism.shadows.001, std.prism.streaming.001, std.prism.025

### std.prism.validation.002 — Render a path-traced reference inside Prism

- Tags: #feature #test #gpu #rendering #3d
- Evidence: global illumination is judged against Mitsuba renders of pinned rigs
  (std.prism.validation.001), which requires a conversion per scene and cannot judge an arbitrary view in
  Swag Scope.
- Evidence: a throwaway version in place of `restir.comp` traced two paths per pixel and frame with
  light sampling, `traceEvaluate` and a depth of 12. On Cove after 200 frames its error against
  Cycles was 6.02 codes, mostly noise, and 1.38 after a 17-pixel blur, with a bias of +0.70. The
  traced scene and its material functions are therefore close enough to judge the real-time
  light. It lacked thin glass and diffuse transmission.
- Next: add a progressive path tracer over the traced scene (`RayScene`) that uses the same
  material and light functions as the raster passes and accumulates while the camera rests,
  selectable as a view mode and from `prismbench`.
- Done when: Sponza's path-traced view converges within the benchmark thresholds of the Mitsuba
  reference, and Swag Scope can switch any view between real-time and path-traced rendering.
- Related: std.prism.validation.001, std.prism.gi.001, std.prism.gi.004

### std.prism.validation.004 — Fit the Prism CPU goldens to the repository golden layout

- Tags: #refactor #test #3d
- Evidence: `pixel`, `gui` and the applications name goldens `topic.variant.png` or `.txt` in one
  flat `tests/goldens` folder and keep one `cases/golden/<topic>.swg` per topic. The Prism goldens
  use `cpu/<family>/<name>.png`, `graph/<name>.txt`, test files named both `cpu.<family>.swg` and
  `cpu<family>.swg`, and five near-identical helpers (`cpugolden.<family>.swg`). One helper keeps a
  `#static if #cfg == "release"` branch although a golden test never runs outside Release.
- Next: choose flat dotted names or document the folders as the module convention, name the test
  files one way, merge the helpers into one `GoldenRig` over `renderScene`, remove the
  configuration branch, and describe the golden tests, the reduced BRDF table (std.prism.validation.008) and
  the first-frame cost in `std/modules/prism/tests/README.md` and `tools/README.md`.
- Done when: a reader finds a Prism golden by the same rule as a `gui` golden and the module has
  one golden helper.
- Related: std.prism.validation.005, std.prism.validation.008

### std.prism.validation.005 — Keep the CPU-device functional tests valid and cheap in Safe

- Tags: #test #3d
- Evidence: `cpudevice.draw`, `cpudevice.render`, `cpudevice.resources` and `cpudevice.targets`
  carry no tag, so the default `functional` pass runs them in Safe, where they were never run.
  `cpudevice.render` bakes the studio environment and renders frames through the interpreter, which
  costs seconds in Release.
- Next: run them with `-bc safe`, measure, keep the cheap behavioral cases in `functional`, and
  tag renders that only prove a golden `golden` or `stress`.
- Done when: the `functional` pass of `prism` stays within its current duration and passes in
  Safe.
- Related: std.prism.validation.004

### std.prism.validation.006 — Take the CPU-versus-Vulkan oracle out of the default passes

- Tags: #test #3d
- Evidence: `cpuoracle.swg` and `cpugi.oracle.swg` carry `integration.renderer.vulkan.long`, which the
  default integration selection of Windows runs, and `cpuexplore.swg` (`integration.renderer.cpu`) writes
  scratch PNGs into `tests/goldens/scratch` inside the module tree. A comparison tool should not
  leave files in the sources.
- Next: assert the comparison with `Pixel.Testing.assertRenderersAgree`-style tolerance, or
  write the scratch output outside the tree, and register one capability tag in the integration
  campaign.
- Done when: the integration pass leaves the working tree clean and the oracle has a named campaign.
- Related: std.prism.validation.004

### std.prism.validation.007 — Add the Prism goldens the first set does not cover

- Tags: #test #rendering #3d
- Evidence: no image golden turns on `visibilityBuffer` or `softwareRaster`. Ray queries and
  mesh shaders are not reported by the CPU device, so traced shadows and reflections draw
  nothing. The Draco fixture exists only as a raw `.drc` without a glTF that references it.
  There is no golden of HLOD page residency, no animation graph dump, and local-light shadows
  inside volumetric fog are untested.
  `shade-black` renders entirely black.
- Next: add the missing text and image goldens that the CPU device can draw, build a glTF that
  references the Draco stream, and decide per item whether it waits for std.softgpu.002.
- Done when: every renderer feature that the CPU device reports has an image or graph golden.
- Related: std.softgpu.002

### std.prism.validation.008 — Cover the production BRDF table and studio environment with a golden

- Tags: #optim #test #rendering #3d
- Evidence: the CPU goldens use `RendererOptions.brdfTableSize 64` with 128 samples because the
  default 256 by 256 table with 512 samples takes about a minute on the CPU device, and the studio
  environment bake dominates every first frame. The goldens therefore do not cover the shipped table.
- Next: cook the default BRDF table and the studio environment once, load them as fixtures, or
  speed the passes up (std.softgpu.006), and add one golden at the default size.
- Done when: a golden renders with the default BRDF table.
- Related: std.softgpu.006, std.prism.088

### std.prism.validation.009 — Explain six large benchmark errors

- Tags: #bug #test #investigate #rendering #3d
- Evidence: six scenes stay far from Cycles and do not change with the visibility buffer or the virtual
  shadow maps: Canopy 23.02 (bias -17.98), ExhibitWide 12.65 (-12.00), UplinkSilver 10.56 (-7.93),
  RelaySilver 10.30 (+0.51), WhiteLamp 8.83 (+6.02) and BounceLamp 8.21 (-4.82).
- Evidence: in ExhibitWide the largest error is a dark arc along the edge of each spot on the wall,
  where light is direct. The archived Prism capture of Canopy scores 4.86 against the calibrated
  reference of std.prism.materials.014 (`reports/canopy-linear/Canopy-linear.png` in the archive) and 15.44
  against the original one (`protocols/Night/Canopy-cycles.png`). Both are below 23.02, so the tint
  convention does not explain the whole error.
- Next: compare the cone falloff of the spots with Blender's blend, and score the
  present Canopy capture against the calibrated reference, then find what darkened it since the
  archived capture. Then measure the two lamps, UplinkSilver and RelaySilver with indirect light
  removed on both sides, to separate direct light from the bounce. Nothing excludes the bounce yet:
  std.prism.gi.016, std.prism.gi.017 and std.prism.shadows.004 already describe missing indirect light in
  BounceLamp, UplinkSilver, RelaySilver and ExhibitWide.
- Done when: each of the six errors has a named cause with its own entry, or a corrected reference.
- Related: std.prism.gi.016, std.prism.gi.017, std.prism.materials.014, std.prism.shadows.004

### std.prism.validation.010 — Explain the look of the Bistro exterior

- Tags: #bug #investigate #rendering #3d
- Evidence: the scene draws flat in Swag Scope (procedural sky, noon): no shadow of the sun on
  the street, bright lines along the foot of the walls and the kerbs. The shadow pages are not the
  cause: with the clip paused every asked page is cached (432 of 432) and the look is the same.
- Lead: the file comes from `FBX2glTF v0.9.7`. Its directional light (`directionalLight1`, node
  2, color 0.73 0.58 0.38, intensity 150) has a rotation of 28.8 degrees about X, so along the
  local -Z of glTF it travels upward, (0, 0.48, -0.88). The node sits at (0, 18.45, 10.14), and
  the direction from there to the origin, (0, -0.876, -0.482), is exactly its local -Y: the
  exporter keeps the FBX orientation of lights. Headless without a sky the walls are lit
  from below and light passes under them, which gives the bright lines. In v0.9.7,
  `ReadLight` in `src/fbx/Fbx2Raw.cpp` attaches the
  light without rotating it, and `src/gltf/Raw2Gltf.cpp` copies the node rotation unchanged.
  The two ancestors in this GLB have identity rotations. Autodesk documents local -Y as the
  FBX light axis.
- At noon `prepareFrameEnvironment` uses only the authored light's horizontal bearing.
  `frameSun` emits downwards (Y = -0.940) and replaces that light in the light grid.
- Lead: the `direct` and `unshadowed` diagnostics of Swag Scope show a dark cloud-like image on
  this scene, not its surfaces.
- Evidence: at rest in Swag Scope (1280x800, High, Arc) the frame takes 84 to 87 ms of GPU:
  forward 13.7, emissive samples 12.8, adaptive final gather 11.4, virtual shadow marks 9.4,
  traced reflection trace 6.3, lit scene copy 6.0, traced reflections 4.4, g-buffer 4.1.
- Next: decide the rule for lights from this exporter once the convention is confirmed, then
  look at the sun of the sky and the two diagnostics.
- Done when: the street shows the sun and its shadows as the reference pictures of the scene do,
  or each lead is explained.
- Related: std.prism.shadows.006

### std.prism.validation.014 — Explain a cook lookup that misses a shared result

- Tags: #bug #test #flaky #investigate #windows #3d #streaming
- Evidence: on 2026-12-23, `cook/tiers.swg` failed twice in full safe passes on Windows, at
  `missing.tier == 1`: a pack evicted from the local tier was not found in the shared one. The second time,
  the lookup already waited 60 seconds, so its timeout is not the cause.
- Evidence: under load, 3147 runs of the file and 636 runs of its batch did not fail. Both failures came
  within a minute of a build of the test executable.
- Unverified lead: `writeReplacing` renames a file that was just written, and its callers ignore a refusal.
  Another process that holds the new file for a moment would lose the shared copy or the local one.
- Next: read the counters that the test now prints when it fails.
- Done when: the cause is known, and the test passes in every full pass.

### std.prism.validation.017 — Add editor maps to scene import coverage

- Tags: #test #conformance #rendering #3d
- Evidence: focused tests exercise separate reader paths. They need a reproducible native map
  corpus that covers dependency trees and native Scope viewing. Candidate fixtures from the audit
  exercise different failure modes.
  - [Action Roguelike 4.25](https://github.com/TomLooman/ActionRoguelike/tree/7e16197eda3a6b73fad95fa27a3e7b3c4becf9d4/Content)
    covers Blueprint placements and absent engine content.
    [Action Roguelike version 5](https://github.com/TomLooman/ActionRoguelike/tree/42a9f05f678373fddc86346b1470e3147d14ace9/Content/ActionRoguelike)
    supplies TestLevel, the authored menu camera and AnimPerfTests with 24 reference-pose
    mannequins and no imported skins or clips.
  - [Obstacle Assault](https://github.com/Prasham-Desai/ObstacleAssault/tree/2446f986095ca1e571365ee6d36bceb9d55e6bed)
    exercises original FBX and collision fallbacks in Lvl_ThirdPerson and a missing Marketplace
    pack in Lvl_ObstacleAssault. [ExFrameWork](https://github.com/dxerr/SampleProject/tree/eda0f2b18c7657db9a9d8fc26f7539c204aa250d)
    exercises /Game references from a map under Plugins/GameFeatures.
  - [Level-Streaming](https://github.com/m-abdullahabid/Level-Streaming/tree/b1adc45e03be885e06ef23b90c8b185f3d179aec),
    [Classic level streaming](https://github.com/MoonHJ98/Unreal_LevelStreaming/tree/624504e05d37f46e9a328c465fbf1a9f94088d560)
    and [LSMDemo](https://github.com/Dexied/LSMDemo/tree/56e98fabc9217f08ba2576740df3f3b032a4394f)
    exercise classic sublevels, external Level Instances and 16 Landscape patches from collision.
  - [Asian Village 5.5](https://github.com/FahimKamal/UE5_HybridRPG/tree/e755e25cceb72186b53cf8b177979082cf67d975/HybridRPG/Content/Asian_Village)
    exercises legacy RawMesh props, saved foliage, water, 64 collision height patches and
    Oodle-backed weights and textures. The same map with the historical PNG texture packages
    exercises the dominant-layer fallback with readable layer textures (app.scope.model.019).
  - [Door of Heaven 5.4](https://github.com/Ritvik-io/DoorOfHeaven/tree/0bba3ebd9036e86b12ed2bfd36c3b45bc37a3024)
    exercises external actors, Fab meshes, high-resolution material inputs and missing engine
    content. Use the [local integration test](../apps/modules/swagscope/tests/cases/integration/viewers/model/unrealmap.swg)
    to compare project and map entry points and add actor and pixel assertions.
- Next: record package hashes, required mounts and sidecars, source and use rights, editor version,
  and camera and exposure settings. Separate native Kraken, unsupported codec, optional library
  and readable source cases. Add small native fixtures for visibility holes, five-layer paint, Data Layers,
  spline water, a bound animation and a missing baked-lighting package.
- Done when: native Scope tests check actor identities, transforms, terrain heights and paint,
  meaningful material and geometry diagnostics, and at least two displayed camera frames. Matched
  Source editor and Scope captures use the same camera, exposure and texture inputs and are saved as
  downloadable references. The corpus preserves original package layout and documents which larger
  files and decoder must be supplied locally.
- Related: std.prism.import.001, app.scope.model.015, app.scope.model.016, app.scope.model.017,
  app.scope.model.019, app.scope.model.022, app.scope.model.025, app.scope.model.031, app.scope.model.035.

### std.prism.validation.019 — Separate forest world size, visible density and transition cost

- Tags: #optim #test #validate #memory #gpu #rendering #3d #streaming
- Next: run [forest.py](../bench/render-benchmark/jungle/forest.py) at 24 and 128 cells per side
  with `--cache-mode paired --repeats 3 --no-captures` and the same window and seeds. Then vary
  window and density independently. Compare authored proxies, wind and shadows one switch at a time.
  Then run [horizon.py](../bench/render-benchmark/jungle/horizon.py) with `--forest-cut`
  at 1, 4, 12 and 24 tiles, then allow multiple detailed tiles. Include fast turns and
  return trips. Record adapter, driver, resolution, settings and pack hash for three or
  more repetitions per cold and warm case on integrated and discrete GPUs.
- Evidence: the 2.77 M placement pack held 13,814 active instances in the wide view.
  The reported lavapipe run excluded shadows. The horizon driver normally allows one
  detailed tile among four foreground tiles.
- Done when: reports separate moving and settled frames, software and hardware, active,
  tested and drawn counts by path, CPU/GPU p50/p95/p99, shadow cascade work, readiness,
  missing coverage, and live, reserved and retiring bytes. Flag holes and sustained memory
  growth. Test a provisional 10% limit on settled CPU p95 growth at fixed window across
  pack sizes. Report whole-frame headroom against 16.67 ms at 1080p separately.
- Related: std.prism.geometry.085, std.prism.streaming.157, std.prism.materials.023

### std.prism.validation.020 — Benchmark identical terrain cuts on physical GPUs

- Tags: #optim #test #validate #memory #gpu #rendering #3d #streaming
- Next: freeze tile IDs, morph factors, patches, mip levels and camera for forward, hardware
  visibility and compute visibility. Use [flight timing](../bench/render-benchmark/terrain/README.md#measure-streaming-in-flight)
  for free-streaming runs with cold and warm caches, rapid turns and a ground-to-air return.
- Evidence: the historical lavapipe comparison ended with six versus three refined patches
  at the same pose. The software round trip reached 27.76 MiB of a 28 MiB geometry budget.
- Done when: reject mismatched cuts in pass comparisons. Record device, driver, pack hash,
  internal resolution and settings for at least three repeats per cache state on integrated
  and discrete GPUs at 1080p and 4K. Report moving and settled CPU/GPU p50/p95/p99, frame
  joins, request latency, camera and shadow triangles, compute fallback, residency and holes.
  Show whole-frame headroom at 60 Hz separately from the terrain budget.
- Related: std.prism.geometry.002, std.prism.geometry.097, std.prism.streaming.161,
  std.prism.validation.021, std.prism.validation.022

### std.prism.validation.021 — Detect terrain seams, aliasing and loss of surface detail

- Tags: #test #validate #gpu #rendering #3d
- Next: reproduce the [reference views](../bench/render-benchmark/terrain/README.md) at
  1080p and 4K. Compare alpine ridges with forced fine geometry and denser source data.
  Isolate canyon edge bands with coloured skirts, depth and shadows off in separate runs.
  Sweep grazing angles on the valley wall and ground with UV warp, mip bias, parallax
  and occlusion varied independently. Include a region corner, reversal and origin shift.
- Evidence: low-resolution stills show angular crests, repeated ground grain and bands
  on the descent. Determine which come from source content, sampling or geometry.
- Done when: automated comparisons flag uncovered pixels and regressions against recorded
  bounds for silhouette distance, edge normals, shadow depth, paint coverage, reprojected
  flicker and raster-to-proxy height. Include a forced defect to check each detector and
  distinguish intentional fine relief from a discontinuity in traced lighting.
- Related: std.prism.geometry.100, std.prism.materials.024, std.prism.materials.026,
  std.prism.validation.020, std.prism.gi.001

### std.prism.validation.022 — Locate the depth prepass crossover on streamed terrain

- Tags: #optim #test #validate #gpu #rendering #3d
- Next: alternate the opaque forward control and a single-pass variant on identical flight
  cuts. Sweep from open slopes to overlapping ridges and dense scatter. Count shaded
  fragments per covered pixel and measure depth, shading and total GPU time independently.
- Evidence: the [Arc comparison](../bench/render-benchmark/reports/intel-arc-scale.md#terrain-geometry-experiments)
  favoured one pass for 50 million opaque triangles at 720p. Two overlapping planes reversed
  the gain in a separate test. Recheck with layered terrain, shadows and current shaders.
- Done when: record the crossover by device and material load, including p95 and image
  parity on moving views. Document which depth consumers require the prepass. Keep the
  control wherever a safe eligibility rule fails to predict a gain.
- Related: std.prism.geometry.001, std.prism.validation.020

### std.prism.validation.024 — Verify water optics against controlled radiance references

- Tags: #test #validate #gpu #rendering #3d
- Next: sweep a camera through the near-plane mask with a fixed emitter behind the
  surface and an opaque foreground edge. Compare per-pixel linear radiance and mask
  coverage in a paired orthographic and perspective replay at MSAA 1× and 4×.
- Evidence: the [flat-interface probes](../std/modules/prism/tests/helpers/water/helpers.swg)
  isolate reflection, transmission and turbid in-scattering on CPU and Vulkan. The sweep
  on either side resolves the 2.0373% normal-incidence reflectance and brackets the 48.6066°
  critical angle. The measured-path probe also checks foreground extinction at the near plane.
- Done when: the crossing replay isolates radiance discontinuities from changes in sample
  coverage, with numerical tolerances for both. Reject nonfinite values in clear and turbid
  water and record how the reference treats rays that miss the opaque foreground.
- Related: std.prism.materials.008, std.prism.materials.019

### std.prism.validation.025 — Separate steady sky, animated environment and fog costs

- Tags: #optim #test #validate #gpu #rendering #3d
- Next: Extend [prismbench](../bench/render-benchmark/README.md) with Sponza atrium and a
  scripted valley, forest and lake flyover. Compare fixed noon, real time, a day in 60 seconds
  and a 07:00 to 17:00 jump. Toggle fog independently. Fix seed, exposure, wind, camera and
  internal resolution.
- Evidence: The [background
  control](../bench/render-benchmark/reports/intel-arc-shader-experiments.md#procedural-sky-in-the-background)
  holds lighting fixed. The [pixel
  report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#solar-sky-fog-and-local-exposure)
  cannot isolate animated bakes or attribute the full frame delta to fog.
- Done when: Publish cold start separately from warmed A/B/B/A runs with at least 300 measured
  frames per leg on integrated and discrete GPUs. Cover 720p, 1080p and 4K High and UltraHigh
  with one and two views. Record revision, driver, CPU jobs, GPU passes, frame median and p95,
  submissions, allocations, resident bytes, selected shapes and active cells.
- Related: std.prism.atmosphere.002, std.prism.postprocess.015, std.prism.postprocess.018

### std.prism.validation.026 — Compare atmospheric radiance and distance contrast to physical references

- Tags: #test #validate #gpu #rendering #3d
- Next: Extend solarsky.swg integration tests with visible sky and neutral ridges at 100 m, 1,
  10 and 50 km. Sweep elevation 2°, 15° and 70° at sea and mountain altitudes. Vary one aerosol
  or time parameter per capture. Match units, solar spectrum, ground albedo and density profiles
  to [Bruneton](https://github.com/ebruneton/precomputed_atmospheric_scattering) or the Hillaire
  path tracer.
- Evidence: The [CPU sky pair](../std/modules/prism/tests/cases/golden/cpusky.swg) changes both
  hour and profile and primarily shows illuminated geometry.
- Done when: Store reference inputs and tolerances for linear luminance, chromaticity, direct
  and diffuse irradiance, RGB transmission and contrast. Test horizon continuity, below-horizon
  views and nonfinite values. Evaluate FLIP separately after identical display mapping.
- Related: std.prism.atmosphere.003, std.prism.atmosphere.004, std.prism.atmosphere.005

### std.prism.validation.027 — Check fog path length and temporal response independently

- Tags: #test #validate #gpu #rendering #3d
- Evidence: The Vulkan local-volume fixture compares moving, resized and removed overlapping
  volumes with unfiltered frames at 30, 60 and 120 Hz, and a disjoint region with a stationary control.
- Next: Extend the near-plane and horizon controls to exponential absorption against
  double-precision optical depth and to glass.
- Done when: Assert finite transmission in [0,1] and absolute error ≤ 0.01 for homogeneous
  absorption. Cover both projections, sky, opaque, blended and glass paths. At 30, 60 and 120 Hz
  compare changed footprints to history-free frames and report decay, edge error and static
  variance separately.
- Related: std.prism.postprocess.014

### std.prism.validation.028 — Measure cloud detail, temporal reconstruction and shadow alignment

- Tags: #test #validate #gpu #rendering #3d
- Next: Replay seeded 0%, 50% and 100% coverage with wind, backlighting, a camera cut, a flight
  through the shell and a rapid pan behind foliage. Compare quarter and half resolution per axis
  to full-resolution dense stepping. Include a moving shadow across forest, lake and fog.
- Done when: Record primary and light steps, empty skips, noise reads, GPU p95, history bytes
  and rejection rate at 1080p and 4K. Bound linear radiance and transmission error,
  motion-compensated flicker, edge leakage and receiver shadow displacement against stored
  references. Verify clear weather bypass and rebasing.
- Related: std.prism.atmosphere.008, std.prism.atmosphere.009, std.prism.atmosphere.010,
  std.prism.atmosphere.011

### std.prism.validation.029 — Measure the cost of light density independently of world size

- Tags: #optim #test #validate #gpu #rendering #3d
- Next: Extend [prismbench](../bench/render-benchmark/README.md) with 100, 1,000, 10,000 and
  100,000 short-range points. Grow world area at fixed density then hold area fixed. Start with
  the [Arc control](../bench/render-benchmark/reports/intel-arc-scale.md) at 720p. Add one broad
  source, mixed shapes, shadows, fog and GI one at a time. Bound allocations before dense runs.
  Pin exposure, seed and internal scale before testing dynamic resolution.
- Evidence: High and UltraHigh target 30 Hz and cap internal pixels at 1080p and 1440p
  equivalents. A 4K output can hide a render-scale change.
- Done when: Publish warmed A/B/B/A runs of at least 300 frames per leg on integrated and
  discrete GPUs. Record actual shading path, CPU vs GPU clustering, uploads, list
  p50/p95/p99/max, secondary rays, shadow coverage, resident bytes and frame percentiles.
  Separate cold pipelines, readback and GPU span. Compare 720p, 1080p, 1440p and explicit native
  4K with 16.67 and 33.33 ms budgets and HDR parity.
- Related: std.prism.shadows.015, std.prism.shadows.016, std.prism.shadows.018, std.prism.gi.157

### std.prism.validation.030 — Verify photometric units and material energy across lighting paths

- Tags: #test #validate #conformance #gpu #rendering #3d
- Next: Extend the white furnace in tests/cases/integration/materials.swg with metal, coat,
  cloth, fiber, thin dielectric and diffuse transmission. Sweep angle and roughness under
  constant environment, discrete lights and a panel at matched illuminance. Check inverse-square
  candela falloff, spot cone, lux, flux conversions, area and source rotation.
- Evidence: The fit and the traced center approximation have different error distributions even
  at equal total flux. The functional light test verifies inverse-square illuminance from shader
  records at 1, 2 and 4 m. Integrating a 10 cd spot with 15-degree inner and 30-degree outer
  half angles gives 4.233 lm; the uniform-cone conversion of Light.power gives 8.418 lm.
- Done when: Publish integrated energy and peak and p95 errors against dense quadrature in
  linear HDR, including grazing and back faces. Test opaque, masked, blended, forward,
  visibility and traced paths. Reject nonfinite results. Record separate tolerances per material
  and source family.
- Related: std.prism.shadows.002, std.prism.shadows.022, std.prism.gi.038,
  std.prism.validation.008

### std.prism.validation.031 — Separate lighting fidelity, motion stability and recovery in regressions

- Tags: #test #validate #gpu #rendering #3d
- Next: Replay the [fixed corpus](../bench/render-benchmark/reports/quality-replay.md) and
  [motion suite](../bench/render-benchmark/motion.md). Start with RelaySilver, Cove, BounceLamp,
  Bistro and Namaqualand. Save linear direct, bounced, reflected, emission, visibility and
  output buffers at matched poses. Repeat light-well-oculus Turn and transparency-intersection
  Travel to isolate timing outliers.
- Evidence: The archived 59 fixed views give median RGB MAE 4.65/255 and nearest-rank p95 14.48.
  Across 82 paths median motion error is 2.03 and median stop error falls from 1.79 to 0.69.
  These are historical controls for complete images.
- Done when: Report per-view RGB error versus Cycles separately from luminance residual against
  settled poses, entering edges, variation and recovery at 1 and 32 frames. Publish p95 between
  views separately from p95 frame time. Match revisions, driver, exposure and display transform
  and establish repeat noise before setting regression limits.
- Related: std.prism.validation.001, std.prism.gi.042, std.prism.gi.154, std.prism.shadows.011

### std.prism.validation.032 — Compare directional energy across lighting receivers

- Tags: #test #gpu #rendering #3d
- Evidence: The raster and traced light tables agree on the selected sources at tied scores
  and across a solar or authored brightness crossover. Water uses one of those sources. The Vulkan
  fog fixture gives the same image with four directionals and with twelve dimmer sources
  inserted before them in reverse admitted order. Muting the fourth source changes fog.
- Next: Permute one to sixteen directionals and rotate the authored primary. Compare linear
  energy in raster surfaces, traced hits, shadow views, fog and water, including when a source
  enters or leaves the four-light budget.
- Done when: Quantify residual energy against an uncapped reference and verify that no receiver
  counts the solar light twice. Observe the response across consecutive frames.
- Related: std.prism.atmosphere.001, std.prism.shadows.014, std.prism.postprocess.019

### std.prism.validation.033 — Isolate imported material differences before comparing shading

- Tags: #test #validate #conformance #gpu #rendering #image #3d
- Next: Use the same textured UV chart in glTF, USD, FBX and OBJ for their common semantics.
  Compare normalized factors, channels, decoded texels and tangent handedness before rendering.
  Add mirrored U, UV transforms, vertex color, ORM sharing, coat, sheen, anisotropy, thin film
  and transmission where supported. Document unsupported mappings.
- Evidence: The [corpus](../bench/render-benchmark/reports/intel-arc-corpus.md) uses shared
  cameras and PBR Neutral. Whole-image averages can hide small highlights and cutout errors.
- Done when: Trace differences to import, filtering, lobe evaluation or output. Compare direct,
  visibility and traced views to the same glTF control and integrated references. Report
  foreground FLIP, edge IoU and linear energy under locked exposure. Repeat with animated
  variants during eviction.
- Related: std.prism.materials.001, std.prism.materials.002, std.prism.materials.017,
  std.prism.validation.030

### std.prism.validation.034 — Separate material table scaling from shader and texture costs

- Tags: #optim #test #validate #memory #gpu #rendering #3d
- Next: Hold geometry, projected area and image set fixed. Sweep 1,000, 10,000 and 100,000
  distinct records then reuse one record across the same draws. Vary factors, texture masks and
  pipeline state separately. Update 1%, 10% and all records with tracing off and on. Collect
  descriptors, dirty ranges, upload bytes, cold compilation and warm shading.
- Evidence: The [Arc CSV](../bench/render-benchmark/reports/intel-arc-corpus-passes.csv) gives
  median scene times of 0.580 ms with a transmission copy and 0.343 ms without among 25 material
  cases. The groups have different content. Use paired controls before attributing cost.
- Done when: Publish CPU and GPU p50/p95/p99, native stride, peak and retained bytes and
  fallback duration by draw path. Capture the first conforming frame. Compare same-scene
  transmission on and off on DragonAttenuation, TransmissionRoughnessTest and
  SheenWoodLeatherSofa.
- Related: std.prism.materials.040, std.prism.materials.041, std.prism.validation.036

### std.prism.validation.035 — Test transparency transitions under changing internal resolution

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Render 2, 8 and 32 colored crossing layers with a blocker, particles and one to three
  curved panes. Reverse submission and move the camera. Sweep the ordered-alpha and mixed-depth
  limits in both directions at 1×, 2× and 4× MSAA. Capture the selected path and reason for
  fallback per frame.
- Evidence: The [Arc threshold
  case](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#transparency-budget-boundaries)
  switched from ordered capture at 1080p to sorting at 1936 × 1089. The lower GPU time at higher
  resolution came with a different compositor.
- Done when: Compare against complete per-pixel sorting and independent glass exit, absorption
  and total internal reflection controls. Report edge errors, temporal jumps, lost layers,
  per-pass p95 and peak bytes. Cover cold pipelines, unsupported atomics and dynamic scale
  oscillation.
- Related: std.prism.materials.003, std.prism.materials.006, std.prism.materials.012,
  std.prism.materials.014, std.prism.materials.042

### std.prism.validation.036 — Measure useful texture residency under sustained camera motion

- Tags: #optim #test #validate #memory #gpu #rendering #image #3d #streaming
- Progress: The [texture motion replay](../bench/render-benchmark/residency/README.md)
  compares actual whole-mip and virtual-page delivery under 2 MiB. It pans, reverses and
  teleports across a 2K RGBA8 facade with 1/64 of the map visible. An unbounded KTX2 replay
  matches the eager reference at both ends of the route.
- Replay on llvmpipe over 300 frames per A/B/B/A leg: whole mips used 1,399,040 physical
  texture bytes at mip two and pages used 2,049,828 bytes. Mean visible mip deficit fell
  from 2.00 to 0.77 and mean display RGB error from 21.64 to 4.34. Fine coverage averaged
  80.8%. Each page leg reached two RGB levels of error or less in 160 of 300 frames,
  and in two frames after each teleport. Whole mips stayed above that threshold. The
  median draw with blocking readback was 12.53–12.98 ms for whole mips and 13.62–15.33 ms
  for pages. The replay logs separate CPU submit and page service times. A 320-frame Vulkan
  synchronization validation run and a software check produced the same quality trend.
- Next: Compare 100 and 1,000 unique 4K sets against shared maps. Use BC7 base and ORM and BC5
  plus BC4 normals. Extend the route to terrain and rocks with 1/64 of an 8K atlas visible, then
  the whole atlas and many small maps. Separate cold cooking, warm packs and staged retirement.
- Evidence: A full 4K set is about 74.67 MiB and its 2K-to-4K promotion adds 56 MiB. The 8K top
  level alone is 224 MiB. An aligned 1,024² patch needs about 3.95 MiB for 64 fine pages with
  four-texel gutters before parents and metadata. These are storage models.
- Done when: Report time to usable and correct detail, visible mip deficit, useful versus
  allocated bytes, feedback cost, upload p95 and peak memory including retiring and staged
  copies. Compare integrated and discrete GPUs at fixed 720p through native 4K before dynamic
  scaling. Use warmed A/B/B/A runs with at least 300 frames per leg and record p50/p95/p99 and
  motion residuals.
- Related: std.prism.streaming.002, std.prism.streaming.037, std.prism.streaming.070,
  std.prism.streaming.163

### std.prism.validation.037 — Qualify interior and forest editor showcases in Prism

- Tags: #test #validate #conformance #memory #gpu #rendering #3d #streaming
- Evidence: the [5.3 Sponza port](https://github.com/kovanci/Sponza/tree/805c9eba72159482b9b37d3fbc6ab5d5cbda161f)
  pairs `Content/Maps/Map_Sponza.umap` with `ss.png`. Reprojection onto the imported geometry
  gives a 73.70-degree vertical FOV and aligns 113 retained landmarks to a median 0.46 pixels
  at 640 pixels wide. Use `SWAGSCOPE_TEST_UNREAL_POSE` with eye `5.989448 1.119985 -0.192446`,
  target `-3.801871 3.147584 -0.329973`, FOV `73.703557` and aspect `1.575928`.
  The [5.6 Castle Environment](https://github.com/thuan310/CastleEnvironment/tree/bf17edca2e2bbed91417ec07d4e0da8b399cc2b6)
  pairs saved terrain viewpoints with outdoor screenshots. Bookmark 2 aligns the river, cliffs
  and mountains in `HighresScreenshot00000.png`. The shipped `Castle.umap` has no saved castle
  or tree placements matching that image. Use only its shared landmarks.
- Progress: the Castle terrain palette recovered 15 images for a total of 49 and 1,776,509
  triangles. The High capture at Bookmark 2 shows the terrain textures. Missing castle and tree
  placements, missing Fab parent materials, and the remaining slope and triplanar differences
  keep this source from qualifying as a complete visual fixture.
- Evidence: the [alternate CastleFinal project](https://github.com/Spiffy07/CastleEnvironment/tree/9eae9c425ed527dca0faee6a1119e0c611d03616)
  places castle walls and towers, which are visible in a Low control. The project still references
  129 missing meshes, including vegetation. A missing landscape texture now leaves the other
  layers in use. The 91 whole-component paint omissions in the control are absent when the
  palette retains the saved color factors. Several surface textures are absent from this project.
- Evidence: Sponza resolves all 25 material references and 37 images after recovering the authored
  diffuse bindings and height-derived normals. The 25 reported approximations include the
  Interchange conversion and the normals derived from the connected height textures.
  Compare from the same atrium landmarks with the imported directional light and sky. The capture
  uses those inputs when present. Record the Prism solar rig only when it supplies fallback lighting.
  The calibrated 1280 × 812 High replay converged at frame 16 with all seven visible streamed
  textures settled at their requested detail. The sunlit strip and cast shadow align with
  the reference. In a paired High capture, the imported film response moves the sky sample
  from RGB (152, 187, 241) to (174, 200, 223) against (198, 205, 212) in the reference. The shaded
  floor remains too bright, and a Low control shows its strong sensitivity to the authored
  indirect sun multiplier of four. The source engine also applies that multiplier. Compare bounce
  distribution and color transforms with the same multiplier and grading on both sides.
  The engine LUT is required for the authored grading comparison.
  Compare the remaining normal, gloss and opacity differences with the saved reference.
- Evidence: the [5.4 Tormented Shrine](https://github.com/2x-Helix/Tormented-Shrine/tree/775e1a1e08ab0580709b7204abba237058c27327)
  supplies `Content/FirstPerson/Maps/FirstPersonMap.umap`, four editor bookmarks and author
  screenshots. Scope imports 115 external actors, 464 instances, 1,545,882 triangles and 37
  images after following redirects and active material attributes. The unresolved mesh,
  material and normal texture belong to `/Engine`. The frontal author screenshot in
  `FIT3097-A1_Custom-Shaders_MatthewSiegenthaler.pdf` aligns the gate, statues and lanterns with
  the Prism replay using eye `15.65 2.97 9.45`, target `15.65 2.97 19.45`, vertical FOV
  `56.66` and aspect `1.85484`. Low settles 23 visible streamed textures in 29 frames.
  The native High replay at 1280 × 690 settles the same 23 textures and four streamed meshes
  in 30 frames on Vulkan with Lavapipe. The gate and lantern pools align at the frontal view.
  Scaling the sky with the 0.36-lux sun removes the daylight glare. Linking external actor
  attachments restores the orange pools around the stone lanterns at the same camera. The
  author reference has a darker, more cyan sky with clouds and a different bloom and material
  response. Use the same angle for light and shadow comparisons. Qualify foliage animation,
  wetness, moss layering and the independent water view once their source graphs cook.
- Evidence: the [5.3 FreePalestine city](https://github.com/HakanAkkurt/FreePalestine/tree/f15f7064ccb5177912c1ef1a957540cf7744ea6e)
  supplies `Content/ThirdPerson/Maps/ThirdPersonMap.umap` and eight editor screenshots. The
  8,348 checked-in project files were verified against that revision. Scope reads 5,917
  external actors and 7,205 nodes. Reading the 5.3 cloth mesh adds 8,820 placed triangles
  in its saved pose, for a total of 535,796. With 422 unresolved meshes and 66 unresolved
  materials, use the fixture to exercise World Partition and unavailable packs until all scene
  dependencies are available for a visual comparison.
  Package-level Blueprint failures now leave 41 missing-package diagnostics where the
  previous capped report held 600 component entries for those packages. The resulting 531
  reports retain the material dependencies alongside the mesh and Blueprint diagnostics.
  The low street view at eye `-11.042791 7.464279 39.045521`, target
  `-1.320394 5.253049 39.810692` and vertical FOV `53.1301` shows the missing surroundings.
  A dedicated Low view at eye `267 30 134`, target `331.61246 20 183.78866` and vertical
  FOV `49` isolates the imported Dome of the Rock. The aerial view at eye `221 99 105`,
  target `316 10 169` and vertical FOV `53` shows the incomplete ground and streets.
  All three 640-pixel captures settle their 16 visible streamed images. The largest sets
  of missing mesh packages come from Middle Eastern Town (139), MOUT Arabian (67) and
  The Bazaar (56). The scanned Trampled Sandy Soil instance is also absent. The project
  supplies an independent specialized-material replay at `LevelPrototyping/Meshes/SM_Cube.uasset`.
  Render it with eye `2.25 1.65 2.75`, target `0.5 0.5 0.5` and vertical FOV `42`.
- Evidence: [SakuraDays 5.8](https://github.com/DhruvGadia/SakuraDays/tree/e7d585acedea110f4106c6e6ae93e010c1c13863)
  supplies the urban comparison at `Content/SakuraDays/Maps/L_SakuraStreet.umap`. The 660 visual
  packages were retrieved from Git LFS and checked against their object hashes. Each direct
  visual `/Game` dependency of the street is present. The author captures the
  [afternoon](https://github.com/DhruvGadia/SakuraDays/blob/e7d585acedea110f4106c6e6ae93e010c1c13863/Docs/Images/PaintedSpring/Afternoon.jpg)
  and [midnight](https://github.com/DhruvGadia/SakuraDays/blob/e7d585acedea110f4106c6e6ae93e010c1c13863/Docs/Images/PaintedSpring/Midnight.jpg)
  in the source editor at 1920 by 1080. The facade lines, lamp and road markings match the saved
  `JP_Camera_MainStreet` camera. Use Prism eye `-4.5 2.25 -1.8`, target
  `5.469506 2.235551 -1.019778`, vertical FOV `46.69213` and aspect `1.777778`.
  With 5.8 mesh name arrays decoded, the map produces 764,629 triangles. The baseline
  had 4 generated shader assets and 85 approximated materials. Translated surface pins
  and Custom nodes now produce 38 shader assets and 37 reported approximations. The
  remaining reports include 35 materials using the saved material collection values.
  The 640-pixel Low Vulkan capture cooks the shaders with fallbacks disabled and
  settles all 23 visible streamed images and 6 visible streamed meshes. Use Medium at the
  same 640-pixel width for the shadow comparison. The authored sunlight and skylight already
  match the opening 15:00 key in the level sequence. The imported sky luminance and independent
  skylight intensity bring the sky closer to the reference. The reference also shows the stock
  Engine volumetric cloud layer and the pawn spawned and moved by the Play-in-Editor capture script.
  The Engine cylinder originally remained unresolved. The stock cylinder substitute brings
  the map to 800,341 placed triangles and zero unresolved meshes, with WorldGridMaterial
  still unavailable. Use the saved afternoon scene for the first
  comparison and track midnight separately because it advances the level sequence in the source editor.
- Evidence: [BrickGI 5.8](https://github.com/mink365/BrickGIProject/tree/4f3e2f74469b742e3111f2c60d91b3a3615d51ff)
  provides `Content/Maps/L_OpenWorld_4K_BrickGI.umap` and the
  [VistaOverview reference](https://github.com/mink365/BrickGIProject/blob/4f3e2f74469b742e3111f2c60d91b3a3615d51ff/specs/020-pack13-openworld-hism-ism-cpu-scheduling/assets/01_OpenWorld_VistaOverview.png).
  Select `Cam_OW_01_VistaOverview` with `SWAGSCOPE_TEST_UNREAL_CAMERA`. Substituting the
  unavailable stock cone and cylinder raises the imported instance count from 696 to 1,916
  and the placed triangle count from 3,870,591 to 4,120,383. There are no unresolved mesh
  references. Medium and 1280 by 720 High Vulkan captures settle ten visible streamed meshes.
  The author uses the
  MobileBrickGI plugin, and the published reference also has different distant placements.
- Evidence: the CC BY 4.0 [AV Environment 5.8](https://github.com/kate-vinci/AV_Environment-UE5/tree/78c58de6946c78cbb747193fdeac8bf9ecea3969)
  provides `Content/Maps/Site.umap`, the [junction reference](https://github.com/kate-vinci/AV_Environment-UE5/blob/78c58de6946c78cbb747193fdeac8bf9ecea3969/media/env_F.jpg)
  and the [track reference](https://github.com/kate-vinci/AV_Environment-UE5/blob/78c58de6946c78cbb747193fdeac8bf9ecea3969/media/env_T.jpg).
  `Sensors_F_cam1_front` and `Sensors_T_cam1_front` import the saved manual bias of
  +1.6 and +2.0 stops respectively, with physical exposure disabled. The sky dome material
  is evaluated as a linear panorama and retains the authored SkyLight intensity separately.
  The scene imports 30,870 instances. Interchange Phong instances preserve their stored
  diffuse, specular and shininess values through the shared conversion shader when the
  plugin material is absent. The 46 unresolved meshes are primarily external Megaplants.
  The reference car is placed by the replay script.
- Evidence: [Neon District](https://github.com/SeoHyeon-MA/neon-district-vertical-slice/tree/7f17ec797fbbe3c6c6c163f84ee0caa11a7b3c11)
  imports 540 external actors, with 116 meshes absent from the source distribution. Its
  published images show the blockout. [Mist Forest](https://github.com/ArisFrsy/UE5-MistForest/tree/5ae87db3b21811e1f4e81d6f6b2d9da9d705f9b9)
  intentionally omits the landscape pack that owns the foliage and terrain materials.
  These projects exercise missing-dependency reporting.
- Next: use the import report and a 640-pixel Low capture to verify visible placements and
  texture assignments. Once the scene content matches, capture High at the same camera to
  compare light, shadows and material detail. Compare Sponza at fixed exposure. Inspect Castle's
  terrain layer blending and mountain color. Pin a licensed forest or jungle with all placements present and
  use a camera path across a partition boundary. Include cold and warm opens, cancellation and
  an intentionally absent plugin.
- Done when: Publish a reproducible manifest, dependencies, fixed time, FOV, exposure, internal
  resolution, hardware, driver and quality. Define tolerances before comparison. Check IDs,
  transforms, depth, normals, masked coverage, shadows, fog, material samples, image differences
  and temporal popping. Record first useful and full-detail frames, peak RAM, VRAM and disk, p95
  frame time and unresolved content on Linux and Windows GPUs. Separate software smoke checks from
  hardware results.
- Related: std.prism.validation.017, std.prism.validation.036, std.prism.import.044,
  app.scope.model.048.

### std.prism.validation.038 — Prove visible imported resources have converged before capture

- Tags: #test #robustness #rendering #3d #streaming
- Progress: editor package screenshot tests wait for visible texture requests to settle under the
  current memory budget. The Sponza Low replay settled all seven visible streamed images
  with zero coarse images. Capture logs distinguish missing, settled and coarse images.
- Next: Delay the first visibility feedback and individual mesh and image completions. A first
  frame can report zero missing resources before subsequent frames request their data. Compare a
  static view, a camera jump and a failed dependency.
- Done when: Capture waits for feedback from the requested camera and completed visible work over
  consecutive frames. A blank image, unresolved placeholder, timeout or failed cook has a specific
  test failure. Save a clean PNG and separate residency and approximation diagnostics.
- Related: std.prism.validation.017, std.prism.validation.037, app.scope.model.017.
