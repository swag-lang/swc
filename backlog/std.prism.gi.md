# Prism global illumination

Indirect lighting, probes, radiance caches, reflected light, emissive sampling and signal reconstruction.

[Prism backlog](std.prism.md)

### std.prism.gi.001 — Light scenes with real-time global illumination

- Tags: #feature #gpu #rendering #3d
- Next: check the BVH and triangle tables against the same storage descriptor limit as the
  vertex table when importing larger scenes. The original Bistro exterior requires a
  140,154,192-byte vertex buffer, split into descriptor ranges where the Vulkan limit is
  134,217,728 bytes. Add a scale control that reaches the next table limit independently.

- Ray materials use the same affine texture mappings as the forward passes. Each mapped slot
  applies its transform before sampling the ray hit's first UV set. The material table grows
  by 224 bytes per material, with no change to traced vertices or the ray budget. A Vulkan
  regression puts an off-screen emitter on the transparent part of its transformed alpha map.
  Its false red reflection drops from 248 to 50 codes, matching the clear control. A second
  case reads the black part of an emissive map after applying its transform. Selecting UV
  sets beyond the first in the traced geometry remains separate work.

- Ground-truth ambient occlusion evaluates the directional limit of a mirror lobe against the
  open cone around the bent normal. Finite lobes use their actual area to normalize the
  overlap. In the Vulkan white furnace, enabling ambient occlusion on an open mirror used
  to reduce a pixel from 188 to zero. The test now retains 188 at both zero and 0.05 roughness.
  The change uses the same depth input, reflection budget and rendering passes.

- Screen-space reflection rays reject the camera-facing color of a surface whose normal faces
  away from the ray. The depth walk can still find a later hit within its original step budget.
  A Vulkan mirror test sees a red panel when tilted toward it and loses the red when it sees only
  the panel's back. On ChronographWatch, the count of pixels with every display channel above 240
  after 32 frames falls from 6,341 to 5,918 with screen reflections alone. Reusing the camera's
  outgoing specular radiance in a different direction remains the larger error.
- Metallic screen hits weight the stored radiance by the overlap of the ray and camera lobes.
  The G-buffer's existing two alpha bits carry metallicity, and the hybrid path uses the same
  weight to fill the uncovered lobe with traced radiance. A directional light makes the Vulkan
  mirror fixture's metal panel read 255 from the camera. Its false reflected red falls from
  214 to 25 while the same unlit panel remains visible in reflection. The ChronographWatch count
  after 32 frames falls further to 5,048 with screen reflections alone. The hybrid frame recovers
  much of the gold on the upper strap; the clasp still clips under the benchmark HDR environment.

- Probe rays and their shadow rays transmit through the nearest smooth thin pane with dielectric
  Fresnel and material tint. Placement still measures the geometry. A white emitter outside a
  sealed room gives a green floor value of 165 out of 255 through a green ceiling and zero through
  the opaque ceiling. A second test sends sunlight through a green pane and a diffuse roof into
  a corridor, yielding wall RGB 13, 53, 13. Both software traversal and ray queries preserve the
  filtered sunlight within four codes. The traversal uses the existing ray budget.
- The raster shadow filter evaluates the same thin pane from the light's view. The existing
  per-view filter stores its absorption and depth, with no change to the opaque atlas. A Vulkan
  fixture checks the colored ground inside the directional shadow and the unchanged light beside
  it. On a matched thin-sheet fixture, a display pixel in the shadow changes from RGB 196, 196, 196
  to 39, 183, 39; a Cycles render using the two-sided dielectric Fresnel gives 40, 185, 40.

- Probe rays evaluate diffuse transmission on thin materials. A backlit cloth sends tinted
  radiance into the room, and a shadow ray can transmit light through the nearest sheet
  to a second surface while an opaque blocker still extinguishes it. Both use the material
  color, transmission factor and nonmetallic share. Placement rays only evaluate geometry.
  The Vulkan corridor regression lights a vertical wall through a red or blue ceiling, then
  covers the ceiling to check the indirect contribution vanishes.

- On Khronos Emissive Strength Test, a rare ray hitting a bright cube could make a patch
  of wall pulse during cold start. Probes now average the first-hit emission independently
  of the faster bootstrap of light that has bounced. The existing ray payload carries the
  emitted RGB, and eight extra RGBA16F rows per tile row store its directional history.
  Across 160 consecutive High Vulkan frames at fixed exposure, the largest one-frame
  darkening on five wall patches fell from 11.45 to 3.25 display codes out of 255. The
  strongest panel averaged 165 at frames 17–32 and 163 at frames 145–160. Averaging the
  entire signal instead left the enclosed Sponza gallery below its lighting reference.
- On Khronos Emissive Strength Test, raising the orbit camera pulled the finest probes outside
  the scene. The same back-wall patch ranged from 57 to 168 on an 8-bit luminance scale while
  the cube itself stayed constant. Scrolling cascades now follow the nearest point of the live
  geometry bounds to the eye. Across 140 consecutive High Vulkan frames rising to 38 degrees,
  holding, and returning, the patch stayed between 163 and 168 with fixed exposure. The
  regression measures the wall and the emitter separately. The Sponza orbit and travel tests
  still pass.
- Evidence: indirect light is the environment, unshadowed: Prism lights an arcade under the sky as
  if it stood in the open. Interiors such as Sponza need bounce light, occlusion and reflections
  that follow the lights and geometry as they change.
- Evidence: baseline of the `sponza` GI fixture (std.prism.validation.001), 2026-12-11, Linux sandbox without
  a GPU, Prism through Vulkan on lavapipe, reference at 640x360 and 256 samples per pixel (the
  pinned 1280x720 at 1024 takes about 1.5 h per view on four cores; this run took 3 to 9 min per
  view on a loaded machine). Radiance errors are on 4x4 blocks of linear luminance: Rel. is the
  mean absolute error over the mean reference, Energy the ratio of means, Indirect the full light
  minus the light of the sun and point lights. Ref. noise is the path tracer's own relative error.

  | Rig | Camera | FLIP | SSIM | PSNR dB | Rel. | Energy | Direct rel. | Indirect rel. | Indirect energy | Ref. noise | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 | 0.050 | 2.7 | 38.9 | 39.9 | 0.019 | 46.1 | 47.1 | 0.084 | 735 |
  | noon | gallery | 0.961 | 0.051 | 3.4 | 48.6 | 49.6 | 0.003 | 48.6 | 49.6 | 0.108 | 784 |
  | noon | atrium | 0.399 | 0.434 | 16.3 | 1.09 | 2.09 | 0.024 | 2.21 | 3.21 | 0.020 | 1017 |
  | noon | floor | 0.417 | 0.398 | 16.0 | 0.49 | 1.49 | 0.030 | 6.50 | 7.50 | 0.015 | 944 |
  | noon | court | 0.298 | 0.264 | 19.5 | 1.01 | 2.01 | 0.038 | 4.71 | 5.71 | 0.017 | 694 |
  | afternoon | arcade | 0.970 | 0.010 | 2.3 | 270 | 271 | 0.043 | 333 | 334 | 0.152 | 807 |
  | afternoon | gallery | 0.957 | 0.118 | 4.1 | 9.89 | 10.9 | 0.074 | 20.5 | 21.5 | 0.053 | 749 |
  | afternoon | atrium | 0.481 | 0.166 | 14.7 | 3.30 | 4.30 | 0.038 | 4.32 | 5.32 | 0.017 | 886 |
  | afternoon | floor | 0.494 | 0.222 | 14.9 | 5.38 | 6.38 | 0.036 | 10.2 | 11.2 | 0.036 | 724 |
  | afternoon | court | 0.252 | 0.607 | 20.9 | 0.50 | 1.50 | 0.030 | 2.58 | 3.58 | 0.014 | 694 |
  | lamp | arcade | 0.076 | 0.523 | 28.0 | 0.49 | 0.65 | 0.170 | 0.79 | 0.23 | 0.060 | 480 |
  | lamp | gallery | 0.062 | 0.545 | 30.8 | 0.30 | 0.76 | 0.129 | 0.82 | 0.21 | 0.049 | 533 |
  | lamp | atrium | 0.080 | 0.806 | 29.0 | 0.19 | 0.95 | 0.139 | 1.02 | 0.02 | 0.034 | 721 |
  | lamp | floor | 0.092 | 0.766 | 30.4 | 0.09 | 0.93 | 0.042 | 1.01 | 0.01 | 0.017 | 674 |
  | lamp | court | 0.052 | 0.877 | 36.1 | 0.13 | 0.92 | 0.066 | 0.99 | 0.03 | 0.018 | 720 |

  Under the sun the indirect light is 3 to 334 times too bright: the unshadowed sky fills the
  arcades and galleries, which see little of it. At night it is 2 to 23 % of the reference: the
  point light does not bounce. The response error of the indirect light from `noon` to
  `afternoon` is 1.000 in all five views: Prism's indirect light does not follow the sun at all.
- Decision: the screen-space half of the hybrid lighting reads a G-buffer of its own, drawn by
  a pass of the opaque and masked draws before the forward pass: single-sampled whatever the scene
  color has, octahedral normal and perceptual roughness in `Rgb10A2`, motion in texture units in
  `Rg16Float`, and a sampled depth. Motion uses the previous transform of each instance slot (kept
  with its generation by the renderer's `TemporalState`, since the render world is const during a
  frame), the previous view, and for skinned and morphed draws the previous frame's joint matrices
  and weights, which `DeformationResources` keeps in a second element array. The G-buffer stays
  independent of MSAA; a single-sampled frame draws it before the scene color and copies its depth
  into the scene color with a full-screen pass (`shaders/depthcopy.frag`, `gl_FragDepth` from the
  sampled 32-bit depth, bit for bit) instead of a depth prepass, so the opaque draws rasterize
  their depth once. The G-buffer and forward vertex stages share `invariant gl_Position`, so the
  forward pass's test for equality keeps exactly the fragments a prepass keeps; a multisampled
  frame keeps its prepass.
- Evidence: on the PBR Sponza fixture at native 640x360 High, the ten depth levels take three
  dispatches. On Vulkan lavapipe the median time for the pyramid over 24 frames fell from
  4.21 to 3.51 ms in the atrium and from 4.35 to 3.54 ms in the gallery. Both fixed views
  and four captures during camera motion matched the previous renderer byte for byte.
- Decision: the passes are compute passes of the render graph, one recorder type
  (`ScreenDispatch`) whose descriptors are filled from the graph during execution, each in its own
  pass so that the graph derives every barrier: the hierarchical depth (min and max, `Rg32Float`,
  first level half the next power of two, `HzbLayout`) builds up to four levels per dispatch.
  An 8x8 workgroup reduces its tile in shared memory, and the first level also writes the
  full-resolution linear depth history. GTAO (Jimenez et al. 2016: horizon search per slice,
  closed-form cosine-weighted integral, bent normal, multiple-bounce fit) at half or full
  resolution, then a temporal pass with min-max clamping whose upsample also blurs it (a Gaussian
  of one signal texel over three by three texels, weighted by depth and normal: the blur fused into
  the accumulation); reflections drawn from the GGX distribution of visible normals (Heitz 2018),
  traced through the hierarchical depth, resolved at the resolution of the rays by reusing the rays
  of neighbors with the ratio estimator (sum of f/pdf times light over sum of f/pdf, Stachowiak
  2015) and Karis weighting, the light read from the previous frame's lit scene at the reprojected
  hit, then a temporal pass clipping in YCoCg; diffuse light with the same tracer and resolve over
  cosine rays, a 5x5 edge-aware blur at the ray resolution, and the temporal pass. Only the temporal
  passes work at full resolution: they upsample from the three by three signal texels around each
  pixel, by the bilinear tent (with a small floor, so that a matching texel further away stands in
  where the nearest ones lie on another surface) times closeness in depth and normal. A guide of
  each signal resolution (`shaders/guide.comp`, `Rgba32Float`: linear depth, octahedral normal and
  roughness of the pixel each signal texel stands for this frame) replaces the G-buffer reads of
  the resolves, the blur and the upsample, and the blur and temporal passes load their texels and
  guides once per workgroup into shared memory.
  Histories are graph histories: linear depth, lit scene with mips (copied after the transparent
  pass), occlusion, reflections, diffuse light; a frame of another size or after a frame without
  the passes starts them over. Reflections and diffuse light start on the second frame.
- Decision: the shading reads the results through one input, `screenTextures` of the frame
  (texture entries of occlusion, reflections, diffuse light, then a sampler; zero for none). The
  occlusion goes through the lights' `PRISM_AMBIENT_OCCLUSION` hook, which the opaque pass provides
  from it: its bent normal turns the diffuse lookup and brings the ground-truth specular occlusion
  (cone-cone intersection, Oat and Sander 2007), taken relative to the open hemisphere so that open
  floors seen at grazing angles stay lit, and its visibility the multiple-bounce fit, apart from the
  material's occlusion map. Composition rule: specular is the fallback (environment or probes,
  through `indirectSpecularFallback`) times the specular occlusion, moved toward the screen-space
  reflection by the share of the lobe its hits cover; diffuse is, with screen-space diffuse light,
  its light for the share `h` of the hemisphere its hits cover plus the fallback along the bent
  normal times `min(visibility, 1 - h)`, and without it the fallback times the multiple-bounce
  visibility. Probes (worldgi) replace the fallback hooks (`indirectDiffuseFallback`,
  `indirectSpecularFallback`) and take the misses of the rays; the screen keeps what it sees.
- Decision: `RenderSettings.screenSpace` (`ScreenSpaceSettings`) turns the passes on per frame,
  with occlusion, reflection, diffuse and
  temporal settings and a debug view (occlusion, bent normals, reflections, diffuse light, hit
  coverage, motion, normals, roughness) drawn over the display after the output pass. They run where
  the device has compute, storage textures, storage buffers, sampled depth and two color images; the
  frame graph is unchanged elsewhere.
- Decision: the screen-space passes are on by default (`ScreenSpaceSettings.enabled`, occlusion and
  reflections), and every level of `setQuality` enables the diffuse light too. A program or test
  that compares frames asks for `RenderQuality.Reference` (`RendererOptions.quality`, or
  `RenderSettings.setQuality`): the histories make each frame depend on the ones before it. The
  render benchmark starts from `Reference`, so its direct and GI baselines are unchanged.
- Decision: temporal anti-aliasing (`ScreenSpaceSettings.antiAliasing`, `AntiAliasingSettings`, off
  by default) resolves the Halton jitter of the projection, which it turns on: a compute pass
  (`shaders/taa.comp`) after the transparent pass and the lit scene copy, before post-processing,
  reads the resolved scene color (a target declared with descriptors, multisampled or not), takes
  the motion of the nearest surface of the three by three neighborhood (the background reprojected
  at the far plane), reads its history (graph history "anti-aliased scene") with a Catmull-Rom
  filter of five bilinear taps, clips it toward the neighborhood's mean in YCoCg and coverage
  within `clipGamma` deviations and its bounds (Salvi), scales it by the exposure ratio, and blends
  with weights divided by luminance (Karis 2014). Post-processing and the output pass read the
  anti-aliased texture (`bindColor`). It needs the G-buffer's motion, so it runs with the
  screen-space passes.
- Decision: transparent surfaces get a reactive mask, not motion, for the anti-aliasing
  (2026-12-12). The G-buffer holds the opaque surfaces alone, so the pixels of a transparent
  surface follow the surface behind it, and where the clipping box is wide (fine detail behind
  it) a moving transparent surface leaves a trail. A frame with transparent draws and
  anti-aliasing copies the resolved scene color before the transparent pass (`opaque scene copy`,
  `shaders/opaquecopy.comp`); the anti-aliasing takes the largest change of the three by three
  neighborhood between that copy and the final color, in tone-mapped color (`x / (1 + x)`), times
  `AntiAliasingSettings.transparencyResponse` (4), as the reactive mask of the pixel (the automatic
  reactive mask of FidelityFX Super Resolution 2), keeps it as graph history "anti-aliasing
  reactive mask", and raises the weight of the current frame toward one by the larger of the mask
  now and the mask the previous frame left at the reprojected place: where the surface is, and
  where it was. Motion of the transparent surfaces would need a second motion target written by
  the transparent pass, and would still not say which of two layers a pixel follows; the mask
  costs one full-resolution copy, only in frames that draw transparent surfaces.
- Decision: a camera cut is told from the depth history (2026-12-12). From the second frame, one
  workgroup (`camera cut`, `shaders/cut.comp`) tests sixteen by sixteen pixels spread over the
  frame: each static surface it finds (whose G-buffer motion is the camera's within a pixel) is
  reprojected into the previous frame, and the linear depth stored there is compared with the depth
  the point had then, within `temporal.depthTolerance`; a point behind the previous camera or
  farther off misses, one that reprojects off screen is not counted (an ordinary turn uncovers
  those). More than half of at least 16 counted points missing makes the frame a cut, and the one
  texel it writes makes the temporal passes of occlusion, reflections and diffuse light and the
  anti-aliasing drop their histories. The per-pixel depth test of the temporal passes already drops
  most of a cut; the flag also drops the pixels whose depth happens to match, and gives the
  anti-aliasing, which has no per-pixel depth test (its jittered edges would fail one), a cut at
  all instead of the clipping alone.
- Progress: on lavapipe under the validation layer (no message), `integration/screenspace.swg`
  checks that the occlusion darkens the inner corner of a floor and a wall (debug view: visibility
  0.77 at the corner against 0.99 on the open floor) and the lit corner (189 to 121 of 255 in red)
  while the lit open floor keeps its light (228 to 223), that a mirror floor shows an emissive red
  cube where its mirror image is seen (reflection view 196 red, 0 beside it), and that a cube moved
  by 0.1 m between two frames has motion toward +X (184 of 255, 128 being none) while the floor has
  none. `functional/screenspace.swg` checks the Halton jitter, the jittered projection, the
  reprojection, the previous transforms by slot and generation, the hierarchical depth sizes, the
  slice integral, the multiple-bounce fit, the specular occlusion, and the graph on the recording
  device: the passes of the first and second frames, the histories, the G-buffer target, nothing
  without the setting or without storage textures, and the restart after a resize; that every
  pass before the histories writes at the signal resolution, that a single-sampled frame has a
  depth copy and no prepass and a multisampled one the reverse, and that anti-aliasing jitters the
  frame and the output reads its history, with one or four samples.
- Progress: on lavapipe under the validation layer (no message), the depth copy shows exactly the
  frame of the depth prepass (0 pixels differ, two materials, overlapping boxes); temporal
  anti-aliasing of a glowing box against black, after 16 frames, gives 78 partly covered edge
  pixels against 84 with four samples per pixel and 0 single-sampled, within 32 of 255 of the
  four-sample value on average, and keeps the inside exact; a glowing cube resting 12 frames then
  moving 0.35 m per frame leaves no trail where it rested and where it passed (71 of 255 with and
  without anti-aliasing) and shows at once where it arrived (250 and 250).
- Progress: cost of each pass on lavapipe at 320x180 (four shared cores, the last frame of twelve,
  occlusion, reflections and diffuse light at half resolution, a room of four boxes): G-buffer
  0.62 ms, hierarchical depth 1.64 ms (all levels), GTAO 1.11 ms, its blur 2.11 ms, its temporal
  pass 2.08 ms, reflection trace 2.10 ms, resolve 3.13 ms, temporal 1.40 ms, diffuse trace 1.50 ms,
  resolve 5.29 ms, blur 4.67 ms, temporal 2.63 ms, lit scene copy 1.29 ms; the frame's GPU median is
  44.3 ms against 4.2 ms without. lavapipe runs compute on the CPU, so these weigh the passes
  against each other, not against a GPU; the full-resolution passes (resolves, blurs, temporal
  passes) dominated.
- Progress: the same scene after the resolves, the diffuse blur and the guides moved to the ray
  resolution and the occlusion blur into its temporal pass, 2026-12-12, measured as each pass's
  shortest time over 40 frames after 8 of warm-up (the cost test now keeps minima, which other work
  only lengthens), the best of two runs alternating the master build and this one on a machine at a
  load of about 20 on four cores: G-buffer 0.83 to 0.83 ms, hierarchical depth 1.09 to 1.17, guide
  (new) 0.25, GTAO 1.91 to 1.84, its blur 2.39 to none, its temporal pass 2.48 to 3.32, reflection
  trace 2.54 to 2.84, resolve 5.83 to 1.80, temporal 2.59 to 4.17, diffuse trace 2.55 to 2.70,
  resolve 21.0 to 5.17, blur 19.8 to 0.96, temporal 2.54 to 3.45, lit scene copy 0.90 to 0.92. The
  passes that were at full resolution (resolves, blurs, temporal passes) fall from 56.6 to 18.9 ms,
  the screen-space passes from 65.6 to 28.6 ms, the frame's best GPU time from 150 to 92 ms (10 ms
  without the passes). The load inflates the heavy passes of the master build most (its diffuse
  resolve and blur measured 10.7 and 4.8 ms in a quieter run), so the ratio is uncertain, not its
  direction. The temporal passes cost more than before: nine guided taps and a shared tile.
- Progress: the `sponza` fixture with probes and screen (`gi-run --frames 120`, `-gi` and
  `-screen-space`), 2026-12-12, master build to this one: noon atrium FLIP 0.0745 to 0.0749, SSIM
  0.788 to 0.789, PSNR 30.22 to 30.21 dB, Rel. 0.0881 to 0.0879, indirect rel. 0.153 to 0.152,
  indirect energy 0.953 to 0.952; lamp atrium FLIP 0.0598 to 0.0599, SSIM 0.867 to 0.867, PSNR
  29.94 to 29.94 dB, Rel. 0.1405 to 0.1406, indirect rel. 0.445 to 0.444, indirect energy 0.870 to
  0.867. The master build reproduces the earlier table exactly; the screen-space change is
  neutral in quality.
- Progress: one temporal pass for the three signals (one G-buffer read and one reprojection test
  per pixel, each signal's tile in shared memory, the three histories written by one dispatch of
  128 bytes of push constants), 2026-12-12, measured against the three passes in the same build and
  run (two renderers alternating frames, 640x360, a room of four boxes, 120 paired frames after 8 of
  warm-up, a machine at a load of 12 to 16 on four cores): the median ratio of the merged pass to
  the sum of the three is 1.03 (quartiles 0.87 and 1.24; medians 79.6 and 75.1 ms). Separate runs
  of the master build and the merged build at 320x180 ranged 8.6 to 15.0 ms for the three passes
  and 12.6 to 15.8 ms for the merged one. On lavapipe the shared reads are a small part of passes
  whose nine guided taps and clipping run per signal anyway, so the merge does not win and was not
  kept: the three passes stay, each with the camera cut. It may win on a GPU, where the G-buffer
  reads are memory traffic; it needs a GPU timing, as does the other route, accumulation at the
  signal resolution with the upsample moved into the shading.
- Progress: on lavapipe under the validation layer (no message), 2026-12-12: a smoky transparent
  box (black, alpha 0.7) resting 12 frames over white bars three pixels apart, then moving 0.35 m
  per frame, leaves a trail where it rested without the reactive mask (linear red 0.620 against
  0.706 where no box passed) and none with it (0.706); where it arrives it shows as the same box at
  rest does (0.103 and 0.103), where the mask of the pixel alone, without the neighborhood, kept
  the bars' history inside the box (0.134; 0.128 without a mask). After twelve frames of a grey
  wall, a camera that jumps through it to a fine black and white checker further away, which
  reprojects onto the wall, shows the checker at once with the cut (deviation of red 118 against
  120 for a frame without history), where the clipping alone keeps the grey (deviation 32). The
  graph tests check that the cut pass runs from the second frame and that the anti-aliasing reads
  its flag, and that the opaque copy and the reactive mask exist only with transparent draws and a
  positive response.
  After the merge of master's anti-aliasing (the current frame read at its unjittered position,
  the history of moving pixels dropped by depth), the same day: the box leaves a trail without the
  mask (0.620 against 0.703) and none with it (0.708), and shows as at rest (0.103 and 0.103,
  0.131 without the mask). The depth test of the moving pixels now drops the wall at the jump by
  itself, so the cut test compares with a frame without history drawn with the same jitter
  (equal, deviation 88), and adds a change of scene under a still camera, which moves no pixel:
  there only the cut drops the wall (deviation 88, as without history; 32 with the cut flag
  forced off). The cut pass costs 0.05 ms at 320x180 on lavapipe.
- Progress: sharpness of the anti-aliasing, 2026-12-12, lavapipe: white bars six pixels apart,
  standard deviation of linear red over the middle of the frame after 24 frames: 0.430 with one
  sample, 0.396 with four, 0.399 resolved and still, 0.353 resolved while moving a third of a pixel
  per frame (89 % of still). The Catmull-Rom fetch keeps a still frame as sharp as four samples and
  softens a slowly moving one by a tenth; a sharpening pass would sharpen still frames past the
  reference as well, for a loss the moving camera hides, so none is added. The measure is a test
  (`integration/screenspace.swg`, moving contrast at least 80 % of still). It found a bias instead:
  the weights divided by luminance darken the partly covered pixels of a bright edge, which
  converge to 52 and 81 of 255 at a still edge of a glowing box where four samples give 120.
  With master's anti-aliasing the resolved bars keep 0.378 still and 0.376 moving (99 %): reading
  the current frame at the unjittered position costs a little of the still contrast and makes the
  motion cost nothing, so the decision stands.
- Decision: temporal anti-aliasing belongs to `High` and `UltraHigh` only, and `Reference` keeps four
  samples per pixel without it (2026-12-12), judged on the `sponza` fixture with probes and screen (`gi-run --frames 120`, `-gi`
  and `-screen-space`, 640x360 against the cached 256-sample reference, lavapipe, a machine at a
  load of 12 to 16), four samples against one sample with anti-aliasing (`prismbench -samples 1
  -anti-aliasing true`):

  | View | FLIP | SSIM | PSNR dB | Rel. | Energy | Indirect energy | Frame median ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon atrium, 4 samples | 0.0761 | 0.785 | 29.87 | 0.0967 | 1.024 | 1.030 | 2340 |
  | noon atrium, TAA | 0.0757 | 0.785 | 30.10 | 0.0931 | 1.018 | 1.016 | 1450 |
  | lamp atrium, 4 samples | 0.0601 | 0.865 | 29.91 | 0.1414 | 1.027 | 0.853 | 2009 |
  | lamp atrium, TAA | 0.0594 | 0.866 | 30.23 | 0.1359 | 1.008 | 0.648 | 1298 |
  | noon arcade, 4 samples | 0.1216 | 0.531 | 25.30 | 0.4800 | 0.824 | 0.789 | 1680 |
  | noon arcade, TAA | 0.1208 | 0.538 | 25.39 | 0.5197 | 0.741 | 0.646 | 1100 |

  The anti-aliasing wins on FLIP, SSIM and PSNR in the three views and costs about a third less
  per frame (one sample, a depth copy instead of a prepass, then one pass), but it loses light: the
  arcade's energy falls from 0.824 to 0.741 (0.858 with one sample and no anti-aliasing, so the
  loss is the anti-aliasing's), its Rel. rises from 0.480 to 0.520, and the indirect energy of the
  lamp atrium falls from 0.853 to 0.648 (the indirect light is the full frame less the direct one,
  so a small loss of the full frame shows large there). A plain blend instead of the weights
  divided by luminance recovers half of the arcade's loss (energy 0.783, Rel. 0.480, FLIP 0.1203;
  lamp atrium FLIP 0.0594, indirect energy 0.681); the rest is likely the clipping of sub-pixel
  highlights that one jittered sample shows in some frames only. A default that darkens the
  reference views is not taken; the tests that compare frames need no change. The master build
  and this one give the same four-sample frames (noon atrium FLIP 0.0761, lamp atrium 0.0601, every
  score equal): the camera cut and the reactive mask leave the screen-space lighting as it was.
  The traced reflections denoise through the shared temporal pass, so a camera cut resets
  their accumulation as it resets occlusion, reflections and diffuse light.
- Progress: the `sponza` fixture with the screen-space passes on (`gi-run --prism-option=-screen-space
  --prism-option=true`, occlusion, reflections and diffuse light at their defaults, five steady
  frames), 2026-12-11, lavapipe, 640x360 against the cached 256-sample reference, four views:

  | Rig | Camera | FLIP | SSIM | PSNR dB | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 to 0.946 | 0.050 to 0.057 | 2.7 to 3.9 | 38.7 to 28.1 | 45.9 to 33.3 | 46.9 to 34.3 | 277 to 421 |
  | noon | atrium | 0.394 to 0.292 | 0.442 to 0.561 | 16.4 to 19.1 | 1.07 to 0.71 | 2.18 to 1.42 | 3.18 to 2.42 | 333 to 475 |
  | lamp | arcade | 0.076 to 0.078 | 0.523 to 0.473 | 28.0 to 28.5 | 0.49 to 0.47 | 0.79 to 0.76 | 0.23 to 0.26 | 237 to 365 |
  | lamp | atrium | 0.078 to 0.072 | 0.811 to 0.825 | 29.5 to 29.8 | 0.17 to 0.16 | 1.02 to 0.82 | 0.02 to 0.28 | 274 to 417 |

  The occlusion takes a quarter of the excess sky light out of the sun rigs, and the screen-space
  diffuse light brings the lamp rig's bounce from 2 to 28 % of the reference in the atrium, where
  the lit walls are on screen. The arcade stays 34 times too bright: its sky is hidden by geometry
  beyond the occlusion radius and off screen, which only world-space visibility (probes) removes.
  The lamp arcade's SSIM falls with the noise of the diffuse rays after five frames.
- Decision: the GI benchmark compares Prism's real-time lighting to the offline Mitsuba
  reference. Emissive surfaces light opaque surfaces through reservoir resampling on the
  shared traced scene (std.prism.gi.002).
- Decision: the world-space half is a probe volume after Majercik et al. (DDGI, 2019 and 2021),
  `RenderSettings.globalIllumination` (`GlobalIlluminationSettings`, off by default): cascades of
  probes around the eye, three by default of 16x8x16 probes one meter apart in the finest, each
  twice as coarse as the one before; they scroll with the eye through modulo storage, and a probe
  whose stored grid coordinate is not its current one is fresh and gives no light until it updates.
  Each probe has an 8x8 octahedral irradiance map (`Rgba16Float`) and a 16x16 map of the mean and
  mean square distance (`Rg16Float`), with a one-texel border, in two atlases. A ray budget
  (131072 rays of 128 per probe by default) updates the probes by priority (below), along a spherical Fibonacci
  set turned by a random rotation each frame; 32 fixed rays per probe relocate it out of walls and
  classify it (inactive in open space or inside a wall: traced with its fixed rays only, never
  read). Updates blend with a hysteresis per frame and a ramp for new probes (below). Shading reads the
  eight probes of the cell of each cascade around the point moved toward the viewer and along the
  normal, weighted by a backface term, Chebyshev visibility with weights below 0.2 crushed, and
  trilinear weights, interpolated in the square root of irradiance; inner cascades fade into the
  next over their last cell, the last one fades out one cell beyond its probes, and the environment
  lights what no cascade covers. Four compute passes of the frame graph, in `lighting/`: trace,
  relocation and classification, irradiance blend, distance blend.
- Decision: one traced scene. `RayScene` (std.prism.gi.002) keeps the triangles, materials,
  instances and lights. The probes walk its BVH in compute, including the shadow rays they
  launch after a hit. For emissive lighting and traced reflections,
  `RayTracingScene` provides hardware acceleration on devices with ray queries. The hardware
  path for probe rays returned almost no bounce for Crytek Sponza on Intel Arc 101.8860, while
  the compute traversal passed the test with the same cameras and lights. A masked candidate
  uses the same alpha test in both traversals.
- Open: hardware ray queries on Windows, Intel Arc Graphics driver 32.0.101.8860, Release
  (2026-12-12). The one-triangle ray query in `tests/cases/integration/lighting.swg` read back
  zeros for both the known hit and the known miss. The control shader that wrote a constant to the
  same output returned that constant. The failure reproduced with validation disabled and with the
  builds submitted and completed before dispatch. In `tracedreflections.swg`, a metal floor showed
  no red reflection of the off-screen emissive slab. Changing only that ray to the GPU software
  BVH gave mean RGB (248, 72, 72) at the expected reflection, with the control patch still gray.
  The slab test also failed before the Sponza material update. The cause within the hardware query
  path on that driver needs the device-address retest in std.prism.gi.015. Keep the
  101.9261 triangle result separate from the older driver and full-scene controls.
- Decision: a probe ray that hits a surface brings its emission plus its diffuse light: the punctual
  lights with traced shadows, the probes themselves (every further bounce), and the environment
  times one minus the probes' coverage; one-sided back faces store a negative distance a fifth of
  the hit's, which relocation reads; a miss brings the environment. Emissive surfaces reach the
  probes through these hits, not through next-event estimation of the emissive list: the volume's
  rays already integrate the hemisphere, and sampling the emissive list at each hit as well would
  count a surface twice.
- Decision: composition with the screen. The probes are the screen-space lighting's fallback,
  through `indirectDiffuseFallback` (their irradiance over pi where they cover the point) and
  `indirectSpecularFallback`: the environment's prefiltered reflection occluded by the ratio of
  the irradiance the probes hold toward the reflection to the environment's, up to one, moving to
  the probes' radiance toward the reflection as roughness goes from 0.5 to 1. The screen-space rule
  above is unchanged: its light replaces the fallback for the share of the lobe or hemisphere its
  hits cover, the fallback lights the rest, so nothing counts twice. `sampleProbeRadiance` of
  `lighting/shaders/probes.glsl` is the lookup for any other pass that needs the probes' light from
  a direction.
- Decision: `GlobalIlluminationSettings.debugView` draws a sphere per probe the volume reads,
  shaded with its stored irradiance (red when inactive, coarse cascades hidden where a finer one has
  a probe), or the irradiance or distance atlas over the frame, after the forward pass
  (`lighting/probedebug.swg`).
- Progress: on lavapipe under the validation layer (no message), `integration/globalillumination.swg`
  checks that probes filled by hand light a white floor with their irradiance over pi (to 0.02) and
  inactive ones not at all, that turning the volume off frees it, the three debug views, a closed
  room lit only by its glowing ceiling (black without the glow, the floor lit through the probes,
  the red and green walls bleeding onto the floor on opposite sides, about the same floor light with
  the screen-space lighting), and a sun moving from overhead to a red wall (the red bounce grows and
  settles within a few frames); no explicit barrier disagrees with the device's state except the
  shadow passes' one per frame, which predates the volume. Cost on lavapipe at 64x64, one cascade of 150 probes of 64 rays,
  every probe each frame, the last of twelve frames: top level 1.58 ms, trace 1.75 ms, relocation
  0.18 ms, irradiance blend 7.00 ms, distance blend 1.82 ms, forward 5.56 ms; frame GPU median
  15.1 ms against 0.95 ms without. These were the last frame alone, on a loaded machine: the
  medians below do not show the irradiance blend dominating.
- Progress: the `sponza` fixture with the probe volume (`gi-run --prism-option=-gi
  --prism-option=true --frames 120`, default settings), 2026-12-12, lavapipe, 640x360 against the
  cached 256-sample reference; the baseline above to the volume. Frame times are the medians of 120
  frames on a loaded machine against 5 for the baseline: they only show the order of the cost.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.967 to 0.116 | 0.050 to 0.513 | 38.9 to 0.49 | 46.1 to 0.57 | 47.1 to 0.87 | 734 to 413 |
  | noon | gallery | 0.961 to 0.094 | 0.051 to 0.524 | 48.6 to 0.41 | 48.6 to 0.41 | 49.6 to 0.84 | 784 to 394 |
  | noon | atrium | 0.399 to 0.082 | 0.434 to 0.767 | 1.09 to 0.12 | 2.21 to 0.22 | 3.21 to 1.12 | 1017 to 534 |
  | noon | floor | 0.417 to 0.078 | 0.398 to 0.809 | 0.49 to 0.05 | 6.50 to 0.45 | 7.50 to 1.13 | 943 to 524 |
  | noon | court | 0.298 to 0.043 | 0.264 to 0.846 | 1.01 to 0.09 | 4.71 to 0.28 | 5.71 to 1.14 | 693 to 471 |
  | afternoon | arcade | 0.970 to 0.030 | 0.010 to 0.810 | 270 to 0.58 | 333 to 0.67 | 334 to 0.77 | 806 to 399 |
  | afternoon | gallery | 0.957 to 0.170 | 0.118 to 0.421 | 9.89 to 0.25 | 20.5 to 0.38 | 21.5 to 1.06 | 748 to 422 |
  | afternoon | atrium | 0.481 to 0.035 | 0.166 to 0.892 | 3.30 to 0.13 | 4.32 to 0.12 | 5.32 to 1.05 | 885 to 532 |
  | afternoon | floor | 0.494 to 0.038 | 0.222 to 0.868 | 5.38 to 0.16 | 10.2 to 0.24 | 11.2 to 0.94 | 723 to 501 |
  | afternoon | court | 0.252 to 0.062 | 0.607 to 0.885 | 0.50 to 0.06 | 2.58 to 0.21 | 3.58 to 0.95 | 694 to 477 |
  | lamp | arcade | 0.076 to 0.050 | 0.523 to 0.808 | 0.49 to 0.36 | 0.79 to 0.45 | 0.23 to 0.91 | 480 to 383 |
  | lamp | gallery | 0.062 to 0.040 | 0.545 to 0.830 | 0.30 to 0.21 | 0.82 to 0.42 | 0.21 to 0.71 | 532 to 401 |
  | lamp | atrium | 0.080 to 0.063 | 0.806 to 0.855 | 0.19 to 0.15 | 1.02 to 0.50 | 0.02 to 0.85 | 721 to 520 |
  | lamp | floor | 0.092 to 0.060 | 0.766 to 0.898 | 0.09 to 0.06 | 1.01 to 0.39 | 0.01 to 0.81 | 674 to 473 |
  | lamp | court | 0.052 to 0.040 | 0.877 to 0.897 | 0.13 to 0.10 | 0.99 to 0.47 | 0.03 to 0.69 | 719 to 456 |

  The response error of the indirect light from `noon` to `afternoon` falls from 1.000 to 0.61
  (arcade), 0.60 (gallery), 0.43 (atrium), 0.67 (floor) and 0.49 (court): the bounce follows the
  sun. Two steps made the arcades: the probes' occlusion of the environment's reflections (before
  it, the noon arcade's indirect energy was still 14, the walls' sheen of the open sky), and the
  third cascade (with two, the far end of the arcade lay outside the volume and kept the sky's
  light: energy 1.84, then 0.70 with three after 40 frames and 0.80 after 120). The remaining
  error is mostly the reference's glossy bounces, which the volume does not trace, and convergence:
  the lamp rig's bounce is 69 to 91 % of the reference after 120 frames.
- Progress: the same views with the screen-space lighting as well (`--prism-option=-screen-space
  --prism-option=true`), probes alone to probes and screen: indirect energy noon arcade 0.87 to
  0.58, gallery 0.84 to 0.68, atrium 1.12 to 0.95, floor 1.13 to 0.99, court 1.14 to 0.99;
  afternoon arcade 0.77 to 0.49, gallery 1.06 to 0.90, atrium 1.05 to 0.93, floor 0.94 to 0.79,
  court 0.95 to 0.87; lamp arcade 0.91 to 0.70, gallery 0.71 to 0.60, atrium 0.85 to 0.87, floor
  0.81 to 0.89, court 0.69 to 0.71. Indirect rel. improves in eleven views of fifteen (noon atrium
  0.22 to 0.15, floor 0.45 to 0.36), and the response error falls to 0.59, 0.47, 0.31, 0.57 and
  0.46; the frame median rises by about 130 ms. The screen darkens the enclosed views (the arcades
  most): its occlusion applies to probe light that already holds the arcade's occlusion beyond the
  probe spacing, and its diffuse hits read the previous frame's dark arcade.
- Decision: over probes, the screen measures the near field only. With the volume active, the
  occlusion radius and the reach of the diffuse rays are limited to half the spacing of the finest
  cascade (`nearFieldSettings`, `renderer/screenspace/nearfield.swg`; 0.5 m and 0.5 m instead of 1 m and 3 m
  by default), since the probes' rays and Chebyshev visibility already hold how farther geometry
  hides the light; the diffuse composition rule is unchanged. The screen's specular occlusion (the
  bent-normal cone) gives way to the material's own where the probes cover the point
  (`materialSpecularOcclusion`, mixed by the coverage `indirectDiffuseCoverage` returns): the
  probe fallback already occludes the reflection by the probes' light toward it. Without probes
  nothing changes, by construction. Measured on noon arcade (indirect energy; probes alone 0.87,
  probes and screen 0.58): screen reflections off 0.59, the diffuse occlusion ignored over probes
  0.59, the screen's diffuse light ignored over probes 0.65, the occlusion without the screen's
  diffuse light 0.66, the radius limited to 0.5 m and the reach to 1 m 0.65, plus the specular
  occlusion given way 0.73, the reach at 0.5 m as well 0.76 (this decision), the radius at 0.25 m
  0.77, reading the probes along the normal rather than the bent normal 0.77, and every screen
  occlusion and diffuse hit ignored over probes 0.82. The near field the screen still measures,
  the bent normal and the reflections keep the enclosed views below the probes alone.
- Progress: `integration/probeocclusion.swg` pins the rule on lavapipe under the validation layer:
  probes half a meter apart light a closed gray corridor 0.9 m wide by its glowing ceiling; the
  middle of the floor keeps the probes' light within 5 % with the screen-space occlusion (0.178 to
  0.178; 0.168 before) and with the screen-space diffuse light (0.175; 0.129 before), and the inner
  corner still darkens (0.212 to 0.171 with the occlusion). The whole fixture, same settings as
  above, 2026-12-12, probes alone, probes and screen before, and after:

  | Rig | Camera | Indirect rel. | Indirect energy |
  | --- | --- | --- | --- |
  | noon | arcade | 0.565, 0.561, 0.545 | 0.869, 0.583, 0.759 |
  | noon | gallery | 0.411, 0.423, 0.404 | 0.836, 0.683, 0.783 |
  | noon | atrium | 0.223, 0.153, 0.170 | 1.121, 0.953, 1.041 |
  | noon | floor | 0.449, 0.364, 0.391 | 1.134, 0.994, 1.072 |
  | noon | court | 0.282, 0.219, 0.232 | 1.136, 0.989, 1.072 |
  | afternoon | arcade | 0.669, 0.627, 0.642 | 0.767, 0.487, 0.661 |
  | afternoon | gallery | 0.381, 0.304, 0.347 | 1.064, 0.900, 1.019 |
  | afternoon | atrium | 0.124, 0.102, 0.105 | 1.047, 0.931, 1.007 |
  | afternoon | floor | 0.237, 0.291, 0.239 | 0.942, 0.790, 0.877 |
  | afternoon | court | 0.209, 0.217, 0.197 | 0.947, 0.868, 0.933 |
  | lamp | arcade | 0.451, 0.437, 0.443 | 0.912, 0.695, 0.852 |
  | lamp | gallery | 0.416, 0.454, 0.423 | 0.714, 0.598, 0.677 |
  | lamp | atrium | 0.497, 0.445, 0.441 | 0.851, 0.870, 0.898 |
  | lamp | floor | 0.391, 0.335, 0.338 | 0.812, 0.889, 0.866 |
  | lamp | court | 0.471, 0.395, 0.416 | 0.686, 0.710, 0.677 |

  Indirect rel. is now below the probes alone in thirteen views of fifteen (lamp gallery 0.416 to
  0.423 and afternoon floor 0.237 to 0.239 are the two left), against eleven before; the energy
  is closer to one than with the probes alone in seven views (noon atrium, floor and court,
  afternoon gallery and atrium, lamp atrium and floor) and closer than before the change in eleven
  (not noon floor and court, lamp floor and court, where the double occlusion had brought it near
  one). The arcades and galleries stay darker than with the probes alone (noon arcade 0.76
  against 0.87, afternoon 0.66 against 0.77), and part of the screen's gain in the open views is
  given back (noon atrium 0.15 to 0.17, floor 0.36 to 0.39): it came in part from the same
  double occlusion, which also pulled the probes' excess there toward one.
- Observation: the screen-space diffuse rays read darker light than the probes predict along the
  same rays, so no composition that trusts them keeps the enclosed views as bright as the probes
  alone. Tried on noon and afternoon arcade (indirect energy; probes alone 0.869 and 0.767, the
  near-field rule above 0.759 and 0.661, 0.761 again after the merge of the TAA and the resolve at
  the ray resolution):
  - a miss of the diffuse resolve brings the probes' light along the ray (`sampleProbeRadiance`)
    instead of the hemisphere mean: the corridor's floor fell from 0.178 to 0.114, since that
    estimate is the irradiance of a surface facing the ray over pi, a radiance blurred by a cosine
    that a second cosine gathering blurs again, which loses a third of light coming from a narrow
    cone;
  - a ratio estimator in the resolve, the probes' irradiance on the surface times the ratio of the
    rays' light (screen at the hits, the probes' estimate elsewhere) to the probes' estimate along
    the same rays, so that the blur divides out (the corridor's floor 0.175, the corner 0.114):
    0.747 on noon arcade, and 0.720 and 0.637 with the near-field multiple-bounce visibility on it;
    the hits within half a meter (columns, walls) are darker than the estimate, partly because the
    previous frame's arcade they read already lacks the light the reference has, partly because
    the estimate's sample point moves toward the ray by a third of the spacing, past near
    geometry;
  - the near field taken from coarser cascades: bounded by a reach of the whole finest spacing
    (1 m) instead of half, noon arcade 0.761 to 0.713 (indirect rel. 0.545 to 0.570) and court
    1.069 to 1.061 (0.231 to 0.229); a per-cascade reach would darken the far arcade for no gain
    in the court, and is not done.
  With every screen occlusion and diffuse hit ignored over probes, noon arcade reaches 0.82; the
  rest of the gap to 0.87 is the bent-normal lookup and the reflections. The arcades are darker
  than the reference with the probes alone already (glossy bounces the volume does not trace), so
  the screen cannot reach the probes' energy there by measuring the near field more faithfully.
- Progress: cost of the blends. Both already ran one probe per workgroup with the rays of the
  probe gathered in shared memory; the 7.0 ms above was one frame. The pass timing test now prints
  the median of the recent frames, for 150 probes of 64 rays and for 1200 of 128 (the default ray
  count); under the load of four agents the medians still move by a factor of two from run to run,
  so the two blends were compared in one process, alternating every four frames (1200 probes of
  128 rays, about 20 frames each): irradiance 8.6 to 8.7 ms, distances 32.1 to 23.0 ms, trace
  29.7 and 28.8 ms. The distance blend raised the cosine to the power 50 with `pow` for each texel
  and ray; it multiplies squares now, after dropping cosines below one half (a lobe under 1e-15),
  whose powers otherwise fall to denormal numbers that a processor handles slowly: without that
  cutoff, the products made the pass slower than `pow` (162 ms against 100 in the same kind of
  run). Each blend reads a radiance or a clamped distance and square prepared once per ray in the
  gather. The irradiance blend, a dot product and a multiply-add per texel and ray, is no faster:
  its cost on lavapipe is the reads of shared memory, not arithmetic.
- Progress: convergence. On `sponza` with the default volume (6144 probes, 1024 updated per
  frame, so each probe every sixth frame), indirect energy and indirect rel. after 10, 30, 60 and
  120 frames from a cold start: noon arcade 3.34 / 2.48, 0.79 / 0.58, 0.88 / 0.57, 0.87 / 0.57
  (before the probes update, the environment lights the arcade); lamp atrium 0.81 / 0.50, 0.80 /
  0.48, 0.80 / 0.48, 0.85 / 0.50. The lamp rig's 69 to 91 % is therefore not slow convergence: the
  atrium holds about 0.8 from the tenth frame on, and the remaining gap is bias, likely the glossy
  bounces the volume does not trace, as in the sun rigs.
  After a light change it was slow: the blend kept `min(h, 1 - 1/updates)` of the past and cut
  the hysteresis by 0.75 only for a texel whose update differed from it by a quarter of its
  irradiance, a test that noise passes and gradual changes do not. `prismbench -before-sun
  -before-frames` renders 120 frames of the noon sun, then the afternoon rig (`run.py gi-run
  --prism-option=...`). Afternoon arcade, indirect energy and indirect rel. after the move (the
  noon state lights it three times too bright):

  | Frames after the move | 1 | 10 | 30 | 60 | 120 |
  | --- | --- | --- | --- | --- | --- |
  | Per-texel test (before) | 2.99 / 2.39 | 1.48 / 0.84 | 0.96 / 0.66 | 0.90 / 0.76 | 0.87 / 0.66 |
  | Probe test, own noise, 1.5 to 3, 0.5 | 3.37 / 2.83 | 2.02 / 1.53 | 1.08 / 0.73 | 0.82 / 0.68 | 0.69 / 0.69 |
  | Probe test, own noise, 1.25 to 2, 0.3 | | | 0.78 / 0.65 | | 0.64 / 0.68 |
  | Probe test lasting two updates | | | 0.97 / 0.69 | | 0.72 / 0.68 |
  | Probe test of the previous update, 1.25 to 2 | | | 1.12 / 0.65 | | 0.90 / 0.66 |
  | Probe test of the previous update, 1 to 1.5 (kept) | | | 1.11 / 0.65 | | 0.89 / 0.65 |

  The per-texel test was already quick on Sponza, whose noisy probes passed it at most updates:
  it converged by noise, and flickered (below). The probe-wide variants that weigh an update by
  what that update itself shows kept sinking after 30 frames: an update whose rays all missed a
  small bright source (a sun patch) has halves that agree, so a small noise, and lies far below
  the history; it read as a change and pulled the probe dark. Requiring the change to last two
  updates halved that drift (0.64 to 0.72) without removing it. A weight chosen from the sample it
  weighs biases the mean of a skewed signal either way (the per-texel test, which caught bright
  outliers more than dark ones, likely biased it bright); a weight chosen from the previous update
  alone does not. With it the arcade reaches 0.89 after 120 frames, about nine tenths of the way
  from the noon state after 30, and its indirect rel. matches the per-texel test (0.65 against
  0.66). From a cold start, 120 frames, indirect energy / indirect rel., per-texel test to the
  kept rule: noon arcade 0.87 / 0.565 to 0.90 / 0.578, afternoon arcade 0.77 / 0.669 to 0.83 /
  0.624, lamp atrium 0.85 / 0.497 to 0.81 / 0.484. A cold start converges more slowly than with the
  per-texel test, which took most noisy early updates fast: the corridor of
  `integration/probeocclusion.swg` reads 0.156 on its floor after twelve frames, against 0.178.
- Decision: a variance-guided hysteresis for irradiance. The blend sums, over the whole probe, the
  luminance difference between the update and the stored irradiance, and half the difference
  between the irradiance of the update's even and odd rays, which has the spread of the update's
  noise, the noise floored at 2 % of the larger luminance. Each update keeps how far beyond its
  noise it lies, from zero at a ratio of one to one at 1.5, in the alpha channel of its irradiance
  texels, and the next update of the probe takes a hysteresis that falls by that much toward 0.3:
  the update that finds a change never sets its own weight, so the mean stays unbiased, at the
  cost of one update of delay. The per-texel test is gone. Tried and dropped: a per-probe noise
  taken from past changes (the settling of a new probe left it too high, and a light change six
  updates later went undetected), the larger of the update's noise and a stored mean of it (the
  sun test of four frames failed), the update's own test (dark drift above), and thresholds of
  1.25 and 2 (the corridor test of the screen's diffuse light failed, 7.6 % against 5 %, on probes
  slower to converge from a cold start). The default hysteresis stays 0.97 and the distance blend
  keeps the ramp alone.
- Progress: `integration/globalillumination.swg` moves the sun with the ray budget updating each
  probe every sixth frame and reads the red bounce on the ground over a 7x7 block (one pixel moved
  by whole codes of the 8-bit target): it reaches nine tenths of its new value after 14 frames,
  against 91 before, and then stays within 1.3 % of the change over 30 frames, against 8.8 %
  before (the per-texel test flickered); the test requires 30 frames and 10 %. The older sun test,
  every probe each frame, still settles within four frames.
- Decision: the second pipeline of the probe debug pass is explained, and it is ours, in the
  renderer, not in the device or lavapipe. The debug pass runs after the forward pass and before
  the transparent pass, and the test's floor is blended: a pipeline without the depth test writes
  no depth (`PipelineDesc.depthWrite` applies only with the test), so the transparent floor, drawn
  afterwards, covered the atlas. Reproduced by restoring the second pipeline with `depthTest:
  false` (the atlas view test fails) and with `depthCompare: .Always` (it passes: the depth is
  written at the near plane); the `Always` case of the observation must have written no depth.
  `integration/pipelines.swg` draws pipelines that differ only by depth state, created one after
  another from the same shaders, in resumed passes on lavapipe under the validation layer: each
  draws. The pass keeps its one depth-tested pipeline, documented in `probedebug.swg`.
- Decision: glossy reflections are traced through the shared traced scene where the screen cannot
  see (`RenderSettings.tracedReflections`, `TracedReflectionSettings`, off by default; it needs
  ray queries and the screen-space frame, whose G-buffer and view record it reads). Three compute
  passes in `renderer/raytracing/tracedreflections.swg`, one delimited block of the frame graph after the
  screen-space passes: a trace of one ray per texel at half resolution (each texel taking its two
  by two block in turn) drawn from the GGX distribution of visible normals and walked with
  `traceClosest`, whose hit is shaded as the probe rays shade theirs plus the lights' specular
  (emission, punctual lights through `traceEvaluate` with `traceAny` shadows, the probes'
  irradiance for the diffuse part and their radiance toward the mirror direction times Fresnel for
  the specular part, the environment beyond the volume), a miss bringing the environment; a
  full-resolution resolve with the ratio estimator over six neighboring rays and Karis weights,
  as the screen-space resolve; an accumulation whose history keeps each texel's linear depth for
  the disocclusion test, clipped in YCoCg, which also writes the reflection input of the shading.
  Each traced ray records whether the screen-space reflections cover it (its hit projects inside
  the image, within the screen tracer's thickness of the stored depth and its distance, from a
  surface no rougher than the cut); the resolve estimates the light of the uncovered rays, so the
  composition is: below `screenRoughness` (0.4), the screen-space light for the share `a` of the
  lobe its hits cover plus the traced light of the missed rays for `1 - a`; above it, the traced
  light alone; the probe and environment fallback no longer lights a traced lobe, and the traced
  input carries no specular occlusion, being traced visibility. `material.glsl` is unchanged: the
  composite replaces the screen-space reflections in `screenTextures`.
- Progress: on lavapipe under the validation layer (no message), `integration/tracedreflections.swg`
  renders a metallic floor of roughness 0.2 under a red emissive slab above the top of the image:
  with the screen-space lighting alone the floor at the slab's mirror image reads 51 in red (the
  environment), with the traced reflections 246 red against 63 green, and the floor away from it
  keeps 49. `functional/tracedreflections.swg` checks on the recording device the passes, their
  order after the screen-space passes and before the forward pass, the extra history, every
  resource state, and that nothing is traced without the setting, without the screen-space lighting
  or without ray queries. Cost at 320x180, the last of twelve frames, two loaded runs: top level
  1.1 and 12.2 ms, trace 1.7 and 1.8 ms, resolve 13.9 and 17.2 ms, accumulation 3.9 and 16.0 ms;
  the CPU-run full-resolution passes dominate, as for the screen-space passes.
- Progress: the `sponza` fixture with the probe volume and the screen-space lighting, without and
  with the traced reflections (`gi-run --frames 120 --prism-option=-gi --prism-option=true
  --prism-option=-screen-space --prism-option=true`, then `--prism-option=-traced-reflections
  --prism-option=true`, default settings), 2026-12-12, lavapipe, 640x360 against the cached
  256-sample reference, all fifteen views; the frame times are medians on a machine shared by
  four agents and only show the order of the cost.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.113 to 0.107 | 0.533 to 0.551 | 0.48 to 0.47 | 0.56 to 0.55 | 0.58 to 0.58 | 2983 to 3354 |
  | noon | gallery | 0.096 to 0.090 | 0.515 to 0.545 | 0.42 to 0.43 | 0.42 to 0.44 | 0.68 to 0.68 | 2207 to 3256 |
  | noon | atrium | 0.074 to 0.072 | 0.788 to 0.782 | 0.09 to 0.09 | 0.15 to 0.16 | 0.95 to 0.96 | 3094 to 3748 |
  | noon | floor | 0.070 to 0.069 | 0.827 to 0.833 | 0.05 to 0.05 | 0.36 to 0.39 | 0.99 to 0.91 | 3058 to 1703 |
  | noon | court | 0.041 to 0.037 | 0.849 to 0.878 | 0.07 to 0.07 | 0.22 to 0.21 | 0.99 to 0.92 | 932 to 1630 |
  | afternoon | arcade | 0.030 to 0.028 | 0.807 to 0.823 | 0.53 to 0.54 | 0.63 to 0.64 | 0.49 to 0.51 | 754 to 2524 |
  | afternoon | gallery | 0.157 to 0.147 | 0.429 to 0.433 | 0.21 to 0.23 | 0.30 to 0.35 | 0.90 to 0.81 | 1582 to 2224 |
  | afternoon | atrium | 0.035 to 0.033 | 0.892 to 0.907 | 0.10 to 0.12 | 0.10 to 0.11 | 0.93 to 0.94 | 2260 to 2962 |
  | afternoon | floor | 0.042 to 0.040 | 0.858 to 0.866 | 0.18 to 0.19 | 0.29 to 0.30 | 0.79 to 0.77 | 1576 to 1412 |
  | afternoon | court | 0.064 to 0.049 | 0.883 to 0.891 | 0.06 to 0.05 | 0.22 to 0.18 | 0.87 to 0.91 | 970 to 1188 |
  | lamp | arcade | 0.049 to 0.043 | 0.815 to 0.841 | 0.34 to 0.31 | 0.44 to 0.36 | 0.69 to 0.83 | 884 to 872 |
  | lamp | gallery | 0.040 to 0.035 | 0.832 to 0.872 | 0.22 to 0.20 | 0.45 to 0.37 | 0.60 to 0.75 | 600 to 777 |
  | lamp | atrium | 0.060 to 0.060 | 0.867 to 0.868 | 0.14 to 0.14 | 0.44 to 0.43 | 0.87 to 0.92 | 1100 to 835 |
  | lamp | floor | 0.055 to 0.055 | 0.908 to 0.908 | 0.05 to 0.05 | 0.33 to 0.32 | 0.89 to 0.95 | 799 to 883 |
  | lamp | court | 0.036 to 0.035 | 0.915 to 0.914 | 0.09 to 0.08 | 0.39 to 0.33 | 0.71 to 0.81 | 635 to 1216 |

  FLIP improves in fourteen views and is equal in one, SSIM in twelve. At night the traced
  reflections carry the lamp's light into the glossy lobes the probes blurred: indirect rel. falls
  from 0.44 to 0.36 (arcade), 0.45 to 0.37 (gallery), 0.39 to 0.33 (court), and indirect energy
  rises from 0.69 to 0.83, 0.60 to 0.75 and 0.71 to 0.81. Under the sun the relative errors are
  flat or slightly worse in the galleries and on the floors (afternoon gallery indirect energy 0.90
  to 0.81): the traced lobes are darker than the fallback they replace there. Part of it is the
  Karis weights of the resolve, which favor dark rays where sunlit and shaded hits mix: the
  afternoon gallery without them reads indirect energy 0.86 and indirect rel. 0.34 (0.35 with them,
  0.30 without the traced reflections); the rest is the hit shading, whose further bounce is the
  probes' diffuse irradiance.
- Observation: why the screen's diffuse hits read darker than the probes, measured on noon and
  afternoon arcade (`gi-run --frames 120`, `-gi` and `-screen-space`, 2026-12-12, lavapipe, before
  the merge of the radiance cache; indirect energy / indirect rel.). Probes alone 0.897 / 0.578 and
  0.827 / 0.624; probes and screen 0.789 / 0.554 and 0.723 / 0.597. Each part of the composition
  ignored over probes alone: the screen's diffuse hits 0.813 and 0.738; the bent normal (probes read
  along the normal) 0.797 / 0.562 and 0.738 / 0.600; the ambient visibility 0.806 and 0.736; the
  screen reflections 0.819 / 0.574 and 0.752 / 0.614. With the ratio estimator of the observation
  above (multiple-bounce visibility on it), the probes' estimate along each ray sampled where it was
  (biased a third of a spacing along the ray) 0.747 and 0.696, at the ray's origin without the bias
  0.753 and 0.698, at the hit itself (looking from just before it toward it) 0.754 and 0.698: the
  sample point moves the result by less than 0.01, and the hits stay darker than the probes'
  estimate at the very surface they hit. The Karis weights of the resolve, which a sample's own
  luminance sets, are not it either (all weights one: 0.790 and 0.724). The hits read the previous
  frame's lit scene; lit instead with the probes' light at the hit, the arcades reach 0.861 / 0.547
  and 0.782 / 0.600. The deficit is in the light the hits read back: a shaded hit's light is mostly
  the frame's own indirect light, which carries every darkening above (occlusion, bent normal,
  reflections, the hits themselves) into the next frame. Bounding this feedback apart from a
  possible excess of the probes' estimate at a hit was not measured.
- Decision: over probes, the screen's diffuse hits are lit by the probes. The diffuse resolve
  (`shaders/resolve.comp` with `SCREEN_PROBES`, the probe lookup reached through
  `shaders/screenprobes.glsl` and `ScreenProbes` of `renderer/screenspace/nearfield.swg`) reads, for each hit
  of a ray, the probes' irradiance over pi at a point just before the hit, facing the hit, mixed
  toward the previous frame's light by the probes' coverage there; the composition in
  `material.glsl` is unchanged. Within the near field the screen says which directions nearby
  geometry blocks, the probes how bright it is. The bent-normal lookup stays: reading the probes
  along the normal raises the arcades' energy by 0.01 to 0.015 but raises their indirect rel. in
  both (0.554 to 0.562, 0.597 to 0.600). The ratio estimator is not kept.
- Progress: before the merge of master's radiance cache, with the change, `gi-run --frames 120`,
  probes and screen, the fifteen views against probes alone (current hysteresis where measured,
  the table of the near-field rule above otherwise; the probes-alone run was stopped after seven
  views to free the machine), indirect rel. and indirect energy:

  | Rig | Camera | Indirect rel. alone | Indirect rel. | Indirect energy alone | Indirect energy |
  | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.578 | 0.547 | 0.897 | 0.861 |
  | noon | gallery | 0.373 | 0.369 | 0.925 | 0.889 |
  | noon | atrium | 0.221 | 0.191 | 1.113 | 1.062 |
  | noon | floor | 0.440 | 0.400 | 1.143 | 1.100 |
  | noon | court | 0.262 | 0.230 | 1.104 | 1.070 |
  | afternoon | arcade | 0.624 | 0.600 | 0.827 | 0.782 |
  | afternoon | gallery | 0.359 | 0.331 | 1.162 | 1.116 |
  | afternoon | atrium | 0.124 (old) | 0.113 | 1.047 (old) | 1.020 |
  | afternoon | floor | 0.237 (old) | 0.219 | 0.942 (old) | 0.885 |
  | afternoon | court | 0.209 (old) | 0.221 | 0.947 (old) | 0.896 |
  | lamp | arcade | 0.451 (old) | 0.438 | 0.912 (old) | 0.888 |
  | lamp | gallery | 0.416 (old) | 0.424 | 0.714 (old) | 0.680 |
  | lamp | atrium | 0.497 (old) | 0.443 | 0.851 (old) | 0.855 |
  | lamp | floor | 0.391 (old) | 0.335 | 0.812 (old) | 0.827 |
  | lamp | court | 0.471 (old) | 0.453 | 0.686 (old) | 0.667 |

  The arcades reach 0.861 and 0.782 (goal 0.85 and 0.75; 0.789 and 0.723 before); indirect rel. is
  below the probes alone in all seven views measured against the current probes and in thirteen
  of fifteen counting the older table (afternoon court and lamp gallery are the two left, which
  were afternoon floor and lamp gallery before). On lavapipe under the validation layer, the
  functional suite (281) and the Vulkan integration suite (98) pass; the corridor of
  `integration/probeocclusion.swg` keeps its floor within 3.6 % of the probes alone with the
  screen-space diffuse light (0.1506 against 0.1563). These were measured on the branch before the
  merge of master's radiance cache and probe lookup (whose irradiance lookup now biases along the
  normal only; the resolve starts its lookup 1.6 biases before the hit so that the point read
  stays 0.6 of a bias in front of it, as before): the merged tree compiles its resolve to SPIR-V
  but could not be built or scored here, as the prebuilt compiler predates master's `pixel`
  module, and the 15-view table was not re-run on it.
- Decision: the traced reflections resolve at the resolution of their rays and the shared temporal
  denoiser upsamples them, as the screen-space signals do. The resolve reads the guide of the rays'
  resolution (`ScreenSpaceLighting.guide`: the screen-space passes' own when they declared it, else
  declared for the traced reflections after their trace) instead of the G-buffer, and rough lobes
  reuse more rays: `samples` for a mirror, twelve at roughness one, the last four further away.
  The shared denoiser receives the ray resolution and its scale, so its guided three by three
  upsample replaces the full-resolution resolve; the composition pass is unchanged. (The
  measurements below were taken with the traced reflections' own accumulation, which upsampled
  the same way from a shared tile, before master moved them to the shared denoiser.)
- Decision: the Karis weights of the traced resolve give way to a bound of the brightest ray: by
  sixteen times the weighted mean luminance of the other rays, but never below the second brightest
  ray nor below sixteen times the white of the exposure. Only an isolated ray far above white is
  bounded, so lobes that mix sunlit and shaded hits keep their mean. On the six arcade and gallery
  views (120 frames) a bound of four times the others alone cost noon arcade indirect rel. 0.477 to
  0.511 and energy 0.80 to 0.70, and lamp arcade 0.364 to 0.406; eight times with four times white
  still cost noon arcade 0.477 to 0.485; sixteen and sixteen stay within 0.002 of no bound at all
  (noon arcade 0.479, noon gallery 0.346 against 0.343). The afternoon gallery, which lost energy
  to the Karis weights (0.90 to 0.81 in the table above), now reads indirect energy 0.98 and
  indirect rel. 0.290 with the traced reflections (`screenRoughness` 0 and 0.6) against 1.11 and
  0.321 without, FLIP 0.134 against 0.143; the lamp arcade keeps its gain, indirect rel. 0.433
  without against 0.364 with, energy 0.86 against 0.94 (120 frames, current master).
- Decision: `screenRoughness` stays 0.4. On the six arcade and gallery views, 0, 0.4 and 0.6 differ
  by at most 0.002 in indirect rel. and 0.0005 in FLIP: Sponza's surfaces are rough enough that the
  screen-space hits hardly ever cover a traced lobe, and 0.4 keeps the screen's exact hits where a
  glossier scene has them. `prismbench -screen-roughness` overrides it.
- Decision: hits keep the probes' irradiance for their diffuse part and the probes' radiance
  toward the mirror direction for their specular part (the optional radiance-cache shading is not
  needed: the second glossy bounce already reads the probes' radiance).
- Progress: cost at 320x180 on lavapipe under the validation layer, the last of twelve frames
  (`integration/tracedreflections.swg`), before then after: trace 1.6 then 1.0 ms, resolve 17.3
  then 1.4 ms, accumulation 4.2 then 3.5 ms, the three passes 23.1 then 5.9 ms (a quarter); the
  mirror image of the slab reads 247 red against 66 green (246 and 63 before), the floor away from
  it 48. After the merge with the shared denoiser: trace 1.0 ms, resolve 1.3 ms, shared denoiser
  3.5 ms, composition 0.7 ms, 6.5 ms in all; the frame's GPU median 24.3 ms without the traced
  reflections, 32.2 ms with them. `functional/tracedreflections.swg` checks that half resolution
  shares the screen-space guide and that full resolution declares the full-resolution guide between
  the trace and the resolve.
- Progress: Sponza with the probe volume and the screen-space lighting, without then with the traced
  reflections, 2026-12-12, lavapipe, 640x360 against the cached 256-sample reference,
  `--frames 60`. The fifteen-view table was not re-run (benchmark budget of the campaign); the three
  views below are the campaign's reference views; frame times are medians on a machine shared by
  four agents. FLIP, SSIM and indirect rel. improve in all three, rel. is equal; the afternoon
  arcade's indirect energy falls from 0.96 to 0.88 while its indirect rel. falls from 0.615 to
  0.558, the lamp atrium's rises from 0.84 to 0.90.

  | Rig | Camera | FLIP | SSIM | Rel. | Indirect rel. | Indirect energy | Frame ms |
  | --- | --- | --- | --- | --- | --- | --- | --- |
  | noon | arcade | 0.107 to 0.093 | 0.539 to 0.563 | 0.46 to 0.39 | 0.527 to 0.446 | 0.76 to 0.76 | 1136 to 1269 |
  | afternoon | arcade | 0.027 to 0.026 | 0.831 to 0.837 | 0.53 to 0.48 | 0.615 to 0.558 | 0.96 to 0.88 | 1187 to 1015 |
  | lamp | atrium | 0.060 to 0.059 | 0.866 to 0.869 | 0.14 to 0.14 | 0.433 to 0.415 | 0.84 to 0.90 | 1381 to 1465 |

- Decision: traced reflections turn on with the probe volume, at `High` and `UltraHigh` through
  `RenderSettings.setQuality`, where the device can trace. The numbers allow it: no scored view is
  worse, and the three passes cost a quarter of what they did. The hits' further bounces are the
  probes', which every level enables, so the upload already builds the traced scene.
- Decision: the probes a frame updates are scheduled on the GPU. A schedule pass of one workgroup
  (`lighting/shaders/probeschedule.comp`, before the trace) lists them in a buffer by three sweeps
  over every probe in turn, within the ray budget: the fresh probes (entered the volume, or woke up
  and were never blended there), then those whose last irradiance update lay at least twice beyond
  its noise (`ProbeVolume.ChangePriority`, the excess the blend now keeps in the probe data), then
  every other probe. A probe that traces every ray costs the rays per probe; an inactive probe
  traces its 32 fixed rays only and costs those, not a slot. The first probe the budget no longer
  covers ends the schedule and becomes the cursor of its sweep, each sweep keeping its own, so a
  flood of fresh probes (a moving camera) does not skip the turn of the others. The pass writes the
  arguments of the indirect dispatches of the trace (twice: the probes that trace every ray, then
  the fixed-ray ones), the relocation and the two blends; ray results are packed by slot, so the
  ray buffer holds the budget. The probe data grew to three texels: the frame of the last blend, the
  frames since the one before, and the last excess. After the merge with master's pending state,
  the fresh sweep also lists pending probes (moved, or woken from their fixed rays, waiting for a
  complete ray set), and master's update count, which restarts whenever a probe leaves the active
  state, replaces the branch's separate blend count. `ProbeVolume.scheduled` is the CPU
  statement of the rule.
- Decision: the hysteresis is per frame. `GlobalIlluminationSettings.hysteresis` (now 0.995) is
  raised to the frames since the probe's previous blend, 0.970 for a probe updated every sixth
  frame, so the history lasts as long whatever the budget and the priority give a probe; a volume
  updated whole each frame keeps 0.995 per update. A light change is handled by the lighting edit
  below, not by the noise estimate.
- Decision: the cold start weighs a new probe's irradiance updates by the cube of their rank
  (`min(h, 1 - 4 / (updates + 3))`) rather than equally: the early updates read probes that do not
  hold the further bounces yet, and the plain mean kept them, a bias decaying as one over the
  updates; with weights of power a it decays as one over the updates to the a + 1. A model of the
  bounce iteration (an update brings `e + rho * stored`) after 12 updates: rho 0.5, mean 0.84 of
  the converged light, linear weights 0.92, squares 0.96, cubes 0.97; rho 0.7, 0.64, 0.76, 0.82,
  0.86. The price is noise while the ramp lasts, four times as many blends before it reaches the
  hysteresis. The distance blend keeps the mean.
- Progress: `functional/probevolume.swg` checks the rule (each probe once per round, fresh then
  changed probes first whatever the turn, a flood of fresh probes leaving the other cursors in
  place, inactive probes costing their fixed rays: seven slots of 64 rays serve three active and
  eight inactive probes). `integration/globalillumination.swg` checks the GPU pass on lavapipe
  under the validation layer against that statement, frame by frame, from the probe data and
  cursors the previous frame left: 512 fresh probes served once each over eight frames of 64
  slots, then more probes than slots per frame once the yard's inactive probes are known, and the
  plane of probes entering the volume as the camera moves by one probe served first. The sun-move
  test reaches nine tenths of the change after 9 frames (14 before) and stays within 2.9 % of it
  (1.3 % before, the ramp's noise; the test asks 10 %). The corridor of
  `integration/probeocclusion.swg` after twelve frames: probes 0.168 (0.156 before), with the
  screen's diffuse light 0.162 (0.151), so 3.7 % of its 5 % (3.6 % before); with linear weights
  4.6 %, squares 4.9 %.
- Observation: the corridor's gap is the screen's lag, not the probes' cold start. Over 128 frames
  the probes alone read 0.154, 0.168, 0.165, 0.188 at frames 6, 12, 24, 48 and 0.168 on average
  over frames 64 to 128 (master: 0.147, 0.156, 0.162, 0.198, mean 0.168): the probes now hold
  their settled light by frame 12 (93 % before). The screen's value, 3.7 % below the probes at
  frame 12, is 3.6 % above them at frame 48. The floor's 3x3 block swings by up to 9 % of its mean
  between frames once settled (8 % on master), the noise of 32 random rays per update read by few
  probes; the noise of those rays sets the margin.
- Observation: square-root interpolation in the probe volume contributes to the lamp rig's
  bias. In the lamp atrium, the raster direct light holds 1.050 of the offline reference's direct
  light (std.prism.shadows.001), and the probe frame's full energy is 1.021. Interpolating the
  irradiance linearly instead of in its square root raises the lamp's indirect energy from 0.798
  to 0.857 (atrium) and 0.850 to 0.987 (arcade): the Jensen gap of the square root is largest
  where a point light makes neighboring probes differ most. It is not the fix: indirect rel rises
  (0.480 to 0.489, 0.448 to 0.474), and under the sun the square root is what keeps the sunlit
  probes from leaking into the arcades (noon arcade indirect energy 0.868 to 1.357, indirect rel
  0.576 to 0.714; afternoon after noon 0.870 to 1.128, 0.664 to 0.772). The glossy bounces add
  about five points (lamp atrium 0.87 to 0.92 with the traced reflections, above). The Chebyshev
  weights and the octahedral resolution normalize their weights and lose no energy by
  construction. The traced point light uses the punctual falloff and shadow ray in
  `tracePunctual` and `traceAny`.
- Progress: Sponza with the probes alone (`gi-run --frames 120 --prism-option=-gi --prism-option=true`),
  2026-12-12, lavapipe, 640x360 against the cached 256-sample reference, master (b50d9162 and
  later) then this change; the afternoon arcade "after noon" view renders 120 noon frames first
  (`-before-sun 0.309017 0.951057 0 -before-frames 120`), then the frames given:

  | View | FLIP | Indirect rel. | Indirect energy |
  | --- | --- | --- | --- |
  | noon arcade | 0.126 to 0.111 | 0.578 to 0.576 | 0.897 to 0.868 |
  | afternoon arcade, 30 frames after noon | 0.034 to 0.031 | 0.649 to 0.682 | 1.110 to 0.955 |
  | afternoon arcade, 120 frames after noon | 0.030 to 0.029 | 0.655 to 0.664 | 0.887 to 0.870 |
  | lamp atrium | 0.062 to 0.062 | 0.484 to 0.480 | 0.811 to 0.798 |
  | lamp arcade | 0.051 to 0.054 | 0.433 to 0.448 | 0.919 to 0.850 |

  After the sun moves, the arcade holds 0.955 of the reference's indirect energy 30 frames later
  where master still held the noon excess (1.110). Lamp arcade without the changed sweep reads
  0.901 / 0.451, with the plain mean ramp 0.874 / 0.436: both parts move it by about the noise of
  one run. The fifteen-view table was not re-run: the run was stopped after thirteen views to
  spare the shared machine (lamp floor and court missing). Against the probes-alone table above
  (before the variance-guided hysteresis), FLIP / indirect rel. / indirect energy: noon gallery
  0.094 to 0.109 / 0.411 to 0.475 / 0.836 to 0.764, noon atrium 0.082 to 0.081 / 0.223 to 0.213 /
  1.121 to 1.103, noon floor 0.078 to 0.077 / 0.449 to 0.445 / 1.134 to 1.134, noon court 0.043
  to 0.042 / 0.282 to 0.271 / 1.136 to 1.117, afternoon gallery 0.170 to 0.147 / 0.381 to 0.336 /
  1.064 to 1.148, afternoon atrium 0.035 to 0.036 / 0.124 to 0.127 / 1.047 to 1.047, afternoon
  floor 0.038 to 0.041 / 0.237 to 0.223 / 0.942 to 0.940, afternoon court 0.062 to 0.062 / 0.209
  to 0.208 / 0.947 to 0.939, lamp gallery 0.040 to 0.040 / 0.416 to 0.424 / 0.714 to 0.697.
- Decision: an edit of the lighting (master's hash of the lights and environment) stamps its frame
  in the volume constants, and each probe blends the plain mean of its updates since the edit,
  never below a hysteresis of 0.3, so an animated light keeps master's 0.3. The excess of an update
  over its noise now only orders the schedule's changed sweep and no longer lowers the hysteresis.
  On the merged tree, `integration/globalillumination.swg`'s sun move reached nine tenths of the
  change after 35 frames (master 022ac559: 37): the light arrived within two frames but swung by up
  to 12 % of the change once settled. Master's relighting window (0.3 for every blend for two
  rounds of the budget) left every probe as noisy as one update, which 0.97 per update then
  averages out over some 200 frames; and the variance-guided hysteresis fired on 20 to 40 % of a
  settled scene's active probes at any frame (half of 32 random rays is a coarse estimate of the
  noise). Without the window: 71 frames (spikes of 20 %); the window as a restarted cube ramp: 35;
  without the variance-guided hysteresis: 28, spread 1 %; with the plain mean: 8, spread 2 %.
- Decision: a probe that moved but stays inside geometry or far from any surface stays inactive;
  only a probe that shading would read becomes pending (master made every moved probe pending).
  Relocation reads the fixed rays alone, so the full rays of a pending probe bought nothing, and a
  probe deep in a wall or the ground steps out over several traces: in the yard, 64 to 128 probes
  stayed pending for dozens of frames, each taking a full slot of the fresh sweep, which starved the
  other sweeps under a small budget. The sun-move test then reaches nine tenths after 3 frames,
  spread 2.4 % of the change.
- Next: score the probe-lit diffuse hits on the merged tree (noon arcade, afternoon arcade, lamp
  atrium) once a compiler builds it, and the fifteen views against probes alone on one build;
  bound the feedback of the lit scene into the hits apart from the probes' estimate at a hit (a
  hit lit by the current frame's direct light plus the probes' light needs the hit's albedo, which
  the G-buffer does not keep); keep the sunlit hits' direct light, which the probes blur (lamp
  gallery and afternoon court are the views left above the probes alone); the screen reflections
  now cost the arcades the most (0.03 of energy each). Shorten the screen's
  temporal lag from a cold start, which sets the corridor test's margin now that the probes hold
  their settled light by frame 12. Probes: an interpolation that keeps the leak control of the
  square root without its Jensen loss where a point light makes neighbors differ (interpolate
  linearly among the probes the visibility test trusts, or correct the square root's mean by the
  spread of the eight values); lower the noise of an update (more random rays, or the fixed rays
  in the irradiance with their own weight), which the faster ramp exposes; place the probes of a
  floor at its height, or weigh them by the height of the point, where they now read 14 % bright
  in the corridor; time the schedule pass on a GPU and split it across workgroups for volumes of
  many probes (one workgroup walks every probe three times); prioritize inactive probes that wake
  up; then the 15 views.
  Traced reflections: continue the screen-space rays that leave the screen or pass behind a surface
  in the traced scene from where they stopped, instead of tracing a second ray and classifying it;
  find why the traced lobes of the sunlit arcades read darker than the reference (noon arcade
  indirect energy 0.76 with or without them), with the hit shading's further bounce as the probe;
  turn them on by default with the probe volume; re-run the fifteen views once the campaign's
  benchmark budget allows.
  Screen-space: time the passes on a GPU, where the shared tiles should pay, and on an idle machine
  for a firm ratio; there, measure again one temporal pass over the three histories (one G-buffer
  read, one reprojection test), which did not win on lavapipe, against accumulation at the signal
  resolution with the upsample moved into the shading. Find the light the anti-aliasing loses on
  Sponza (the weights divided by luminance, half of it in the arcade, and the clipping of sub-pixel
  highlights), also the bias of those weights at bright edges, then judge it against four samples
  again for the default, with the anti-aliasing of master since 2026-12-12 (the current frame
  read at its unjittered position, moving pixels rejected by depth), which the table above
  predates.
  Measure higher probe-ray budgets with hardware ray queries on a mid-range GPU, against the
  pinned offline reference and an interactive frame-time budget. Render the pinned 1280x720,
  1024-sample reference once on a workstation and keep its cache.
- In the Bistro comparison, shaded facades and planters are brighter than Cycles. On the oblique
  view, screen-space reflections alone keep the rough stone close to the probes, while the
  geometry-traced reflections cause most of its excess brightness. Measure the incident glossy
  lobe at the same camera and sky, including sky misses and the light returned by second hits.
  The original GLB's black material occlusion maps expose gaps in traced coverage wherever the
  renderer falls back to the environment.
  [Bistro fixture and public renders](../bench/render-benchmark/README.md#external-scenes)
  Keep the Vitrine floor under the tabletop as a near-field visibility control in the same
  campaign. Run the existing probe-lit recipe at all three angles and check the same patches
  with probes disabled and after a camera cut. Compare the occluded floor and exposed floor
  under the same sky when adjusting probe visibility or screen-space contact shading.
- The repaired 986 MB FBX2glTF exterior on the workstation is a separate Bistro control.
  Its almost grey materials reproduced on Intel Arc and on lavapipe with the same camera,
  lights and exposure. All 274 textures arrived, including 132 BC5 normals. Decoding the
  missing blue channel as a negative Z turned the normals inward, including in cached
  texture packs. Reconstructing Z from XY in the material shader restores the painted
  scooter, red awnings, foliage and paving on the Intel Arc with the same packs and on
  lavapipe with freshly cooked textures.
  Compare the remaining differences with Cycles using the corrected normals before tuning
  probe visibility and bounced irradiance on this scene.
- Done when: in Sponza, moving the sun changes the bounced light in the galleries within a few
  frames, at interactive frame times on a mid-range GPU, and the image stays close to the path-
  traced reference.
- Geometry: streamed primitives are traced through a fixed proxy level of detail, built and
  measured in std.prism.streaming.001 (stage 9); what remains of it is listed there.
- Related: std.prism.materials.001, std.prism.shadows.001, std.prism.geometry.001

### std.prism.gi.002 — Light scenes with emissive surfaces at interactive rates

- Tags: #feature #optim #validate #gpu #rendering #3d
- Evidence: `RenderSettings.emissiveLights` lights opaque surfaces with world-space emissive
  triangles through spatiotemporal reservoir resampling (ReSTIR DI). The pass samples triangles
  by power through a Vose alias table, then uniformly in area. It reuses visible samples from the
  previous frame and nearby pixels with matching surfaces.
- Decision: probes, emissive lighting and traced reflections share `RayScene` and
  `shaders/raytrace.glsl`. They use a hierarchy per primitive and a hierarchy of the instances.
  The trace shader traverses either the GPU buffers or acceleration structures where supported.
- Evidence: on Intel Arc, the ray-query configuration with 8,192 emissive triangles took
  0.81–0.93 ms at 640x360 and 9.61 ms at 1920x1080 for the emissive pass.
  [Ray-query measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md#emissive-lighting)
- Next: verify occlusion against an opaque blocker on hardware after isolating std.prism.gi.005.
  Sample punctual, sun and area lights through the same reservoirs where that wins. Evaluate the
  full forward material shading on the kept sample, denoise the radiance and extend the pass to
  transparent surfaces.
- Done when: scenes with thousands of emissive triangles light opaque and transparent surfaces
  at interactive frame times on a mid-range GPU.
- Related: std.prism.materials.001, std.prism.materials.002, std.prism.shadows.001, std.prism.gi.001

### std.prism.gi.003 — Check Sponza's response to a moving sun

- Tags: #test #rendering #3d
- Evidence: the in-repository Sponza integration checks direct illumination and probe bounce
  for its authored lighting rig and both cameras. It cannot catch a stale indirect image
  after the sun direction changes.
- Next: move the fixture's sun during the Vulkan integration, measure the response in
  the gallery and arcade patches, and check the new steady values and the convergence time.
- Done when: bouncing the old sun past a bounded number of updates fails the test without
  the external benchmark.
- Related: std.prism.008, std.prism.validation.001, std.prism.gi.001

### std.prism.gi.004 — Gather indirect light per pixel through a radiance cache

- Tags: #feature #gpu #rendering #3d
- Evidence: the probe volume (std.prism.gi.001) gives diffuse light at its spacing, one meter in the
  finest cascade, so contact bounces, thin occluders and glossy indirect light come from the
  screen, which forgets what leaves it. A persistent hashed cache gathers probe-ray hits and
  traced-reflection hits. A Vulkan integration test enables the optional cache and passes with the
  validation layer; the Sponza traced-reflection pipeline also compiles and renders on lavapipe.
  On its noon arcade view at 640x360, 32 spp and 120 steady frames, this change keeps indirect
  relative error at 1.058 versus 1.057 on the synchronized `HEAD`; the reference noise is 0.225.
  The adaptive final gather still needs a comparison across the Sponza views.
- Evidence: in `color-bleed`, the steady indirect energy is within 6 % of the reference at one
  meter spacing, while the error in the change when the lamp moves is 0.629. Halving the spacing
  at the same ray budget and probe count brings this response error down to 0.300, at the cost of
  halving the volume's reach on each axis. A single energy ratio hides this spatial error.
- Evidence: in the documented oblique Bistro view, matched lighting at 640x360 gives mean
  linear luminance 4.5 times Cycles on the Italian cypress and 8.7 times on the hedge. The
  masonry on the same shaded side is 5 to 15 % brighter. Isolating the directional sun leaves
  the leaves dark in both renderers. Disabling the probes with screen-space lighting off also
  leaves them dark in Prism. Their occlusion maps are black and their alpha-blended surfaces
  bypass the opaque G-buffer used by screen-space occlusion. This makes the foliage a case
  for testing visibility of indirect light among overlapping leaf surfaces.
- Evidence: a reduced-resolution ray-query grid restores nearby occlusion for the front
  layers of alpha-blended surfaces. It samples up to two short diffuse visibility rays per
  receiver, within half a probe spacing. The corridor test picks up the wall's indirect shadow
  on the blended floor and keeps its open center lit. Bistro foliage farther behind the sampled
  layer still draws light from the probes without local visibility, and the hedge remains much
  brighter than in Cycles. Eevee with screen traces and fast GI also lights these regions more
  strongly than Cycles under the matched camera, sun and sky.
- Evidence: normalizing by attenuated weights restored almost all of the interpolated light when
  every contributing probe was occluded. Bounding the divisor by the minimum unobstructed wrap
  weight uses the same visibility data and lowers `sky-sealed` leakage from 0.0285 to 0.0209.
  The daylight response error in Sponza's gallery falls from 0.529 to 0.517. In that gallery the
  afternoon indirect error falls from 0.375 to 0.351, and the noon error rises from 0.349 to 0.361.
  The interpolant still cannot recover the local bounce distribution at a shadow boundary.
- Evidence: on Intel Arc in the Crytek Sponza atrium, using the optional cache with 65,536
  software probe rays raised GPU median time by 0.42–1.01 ms. The cache update pass took about
  0.12 ms and the image changed, so quality needs a transport-reference comparison.
  [Shader experiment](../bench/render-benchmark/reports/intel-arc-shader-experiments.md#sponza-probe-radiance-cache)
- Evidence: at 37767f77a6, High, 960x720 and 160 frames, the mean RGB error against Cycles over 44
  rooms of the [quality archive](../bench/render-benchmark/reports/quality-replay.md) is 6.7 codes,
  against 22.7 for the archived captures of the reference engine. Only SunBlind, Slit and Blackout score
  worse than it. The emissive rooms lead the list of errors and of noise.
- Order: the light that indirect paths still miss (105, 112), then the cost and the noise of emitters
  (107), edits and cache (115, 114), and last the changes that spend the time recovered (120, 121).
  std.prism.gi.042 gives the measures.
- Next: isolate small emissive sources in ArcadeGlow and HallSmall with the cascaded DDGI
  volume and the directional screen probes. Three spatial passes with adaptive elevation
  barely changed convergence at higher cost. Test how the rays acquire light before adding
  more filtering. Compare each change separately at equal ray budgets.
  - Audit the mesh-light and hemisphere sampling paths in `probetrace.comp`. Test multiple
    importance sampling where both paths can reach the same emitter. Account for the direct
    term already supplied by ReSTIR DI and check energy against a path-traced reference.
  - Test spatial and temporal reuse of emissive samples at indirect hits with ReSTIR GI.
    Recheck visibility and sample weights at the new receiver. Reject stale reservoirs
    when an emitter moves, a blocker changes or a probe slot changes world cells.
  - Measure direct emission and later bounces separately. Test independent history weights
    for rare bright samples and propagated light, including a light switch and a camera stop.
- Next: compare master and each candidate on Porch, Atrium, Patio, Vestibule, Gallery, Oculus,
  HallSmall, HallPin and ArcadeGlow. Match camera paths, fixed exposure and PBR Neutral output.
  Verify glTF emission in raw HDR before comparing with the reference engine. Investigate HallPin's missing
  indirect light in its software mode before including it in cross-engine aggregates. Measure
  error 16 frames after each stop against frame 80, temporal noise, dark patches against
  Cycles and median and P95 GPU time in motion and after stopping.
- Next: measure the response in `color-bleed`, leakage in `thin-divider`, daylight in `sky-aperture`, and
  foliage visibility in the oblique Bistro view, then score it against probes plus screen on
  Sponza. Separate shaded masonry, the cypress and the hedge on the intact Bistro, then repeat
  on the front and overview cameras. Measure what reaches the deeper blended leaves after
  the front layers occlude the light. Check both leaked energy and loss of valid bounce light
  when changing probe visibility or coverage limits.
- Done when: Sponza's indirect light is closer to the path-traced reference than probes plus
  screen in every view, without the arcades' dark bias, at a cost a mid-range GPU affords.
- Related: std.prism.gi.001, std.prism.gi.002, std.prism.gi.006, std.prism.gi.021

### std.prism.gi.005 — Light scenes with global illumination on devices without ray queries

- Tags: #bug #feature #investigate #gpu #rendering #3d
- Evidence: `RayScene` and the trace shader already provide software BVH traversal, and probes now
  use it when `rayQuery` is absent; a Vulkan integration test compares the Cornell probe result
  through software BVH traversal and ray queries on lavapipe. It verifies the software run has no
  built structures, both runs trace probes, and their center floor luminance differs by less than
  0.05 after eight frames. Vulkan lavapipe 25.0.7 on this machine exposes `VK_KHR_ray_query`, so its
  640x360 noon arcade run measures the ray-query path: lowering the probe budget from 131072 to
  16384 changes median frame time from 633 ms to 530 ms, but indirect relative error rises from
  1.058 to 5.128 after 120 frames. A GI-only Sponza comparison at 131072 rays per frame gives the
  same indirect relative error (1.281) for software BVH and ray queries after 120 frames; median
  frame time is 491 ms and 459 ms respectively. The Cornell integration comparison also passes.
  These runs exercise software traversal but do not measure it on a ray-query-free device. Traced
  reflections still require ray queries; there is no scene reflection capture or offline probe bake.
- Evidence: on Intel Arc, Sponza with hardware ray queries matched the GI-off image at all three
  tested ray budgets. Software traversal produced diffuse bounce. The Cornell comparison failed
  on the same adapter, and the isolated one-triangle query returned a zero result.
  [Ray-query measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md#sponza-diffuse-gi)
- Evidence: compiling only software traversal for frames without a top-level acceleration
  structure reduced Sponza's median probe trace by 6.6–7.1% on Intel Arc across two cameras
  and two ray budgets. The renderer selects the traversal pipeline from the acceleration
  structure available to the frame.
- Evidence: on Windows Intel Arc at `18170bd97a`, the Vulkan integration test in
  `globalillumination.swg` reached the hardware traversal of the emissive room and failed
  at `vkQueueSubmit2`. The same call failed with the cell-relative distance atlas.
  Validation reported a timeline value of 18446744073709551615 before signal 44.
  The software traversal and the synthetic visibility checks passed on both versions.
- Next: use the driver-specific controls in std.prism.gi.015 before comparing traversal cost.
  On a ray-query-free device measure software traversal with a moving sun and a blocked
  emitter. Compare live probes, placed captures and an authored light volume, including
  transitions at their boundaries under std.prism.gi.160.
- Done when: Sponza with ray queries turned off keeps the probes' bounce within an agreed error
  of the ray-query path, at a cost a device without ray tracing affords.
- Related: std.prism.gi.001, std.prism.gi.002

### std.prism.gi.006 — Denoise every traced and screen signal with one shared denoiser

- Tags: #feature #dedup #gpu #rendering #3d
- Evidence: screen-space reflections, diffuse light and occlusion share the temporal screen pass;
  traced reflections now use it too, followed by their own composition pass. The temporal pass
  tracks per-pixel history length and adapts its blend to the depth/normal support of the current
  neighborhood, while keeping reflection coverage in its own alpha channel. Diffuse now uses the
  same edge-aware upsample filter. The shared spatial filter receives R32F hit-distance sidecars
  from screen and traced resolves and rejects neighbors with different hit distances. A clipped
  color history keeps only the share of its samples the clipping left (persistent confidence).
  The optional traced ambient occlusion (`AmbientOcclusionSettings.traced`) feeds the same
  denoiser in frames that trace the scene.
- Evidence: on lavapipe, against 256 spp references at 640x360, noon rig, 120 steady frames with
  probes, screen-space lighting and traced reflections, the shared denoiser scores indirect
  relative error 0.332 in the arcade (reference noise 0.084) and 0.296 in the gallery (0.108).
  Persistent confidence moved the arcade from 0.334 to 0.332 and left the gallery unchanged; 16
  frames after moving the sun from the afternoon position, the arcade went from 0.383 to 0.381.
  Traced occlusion with 2 rays, each frame drawing new points of its sample sequence, lowers
  indirect error to 0.330 and 0.293 and FLIP in the gallery from 0.0709 to 0.0705, but costs about 100 ms per frame on lavapipe against 10-18 ms for the
  horizon search, so it stays off by default. These are CPU Vulkan timings on a shared machine.
- Rejected: a variance-guided a-trous pass (one 5x5 iteration, luminance sigma 4, variance from
  the temporal neighborhood scaled by the blend) after the temporal pass left indirect error at
  0.334 and 0.296 after 120 frames, and 0.787 and 0.725 instead of 0.786 and 0.724 after 8, while
  adding about 140 ms of the 163-199 ms denoiser time per frame. Replacing the Karis weights of the
  screen resolve with the traced resolve's mean-preserving bound on the brightest hit changed no
  Sponza score by more than 0.0001. Weighting the temporal clipping moments by spatial, depth,
  normal and hit-distance supports raised the arcade's indirect error at 32 spp from 0.802 to 0.890.
- Sponza's shaded floor at grazing incidence exposed a separate source of flicker. A few new
  reflection rays could clip the accumulated radiance to a bright arcade or a dark wall on
  successive frames. The reflection history now uses the projected GGX lobe width to weight
  clipping and its response to motion. In the 960x540 High Vulkan regression, the fraction of
  floor pixels changing by over 12/255 between adjacent frames fell from 17.87% to 0.19%
  across eight jitter phases. The mirror reflection and camera-cut checks also pass.
- On Bistro exterior, a turn in place was clipping rough reflection history solely because
  the receiver moved across the screen. Subtract camera rotation before measuring lobe
  motion, keep screen motion for coverage, stratify directions and bound borrowed ray weights.
  Reduced lighting signals keep at least 480 texels on their shorter axis when the frame
  allows it. High and UltraHigh budget 33.3 ms of GPU work per frame.
- Filter the normal and roughness maps at shading resolution, share the two probe lookups
  at each ray hit and transition to directional probes earlier on rough dielectrics.
- Swag Capture, RTX 4050, High, 1457x779 output, camera 2 from the scooter. Over frames
  180-207 at 30 Hz, mean absolute luma change after optical-flow alignment in the shaded
  pavement crop (x 50-209, y 570-614 in the 1460x900 window) fell from 16.1/255 to 9.2
  with full-rate reflections alone and 2.65 with the combined changes. Repeated frames are
  excluded. This measures a moving region, including registration error and real light changes.
- Swag Scope can keep a second request in flight during CPU readback while playing a clip.
  Collect its serial with the image so the displayed camera follows the correct request.
  Without recording, the first nine seconds rose from 21.2 to 28.6 rendered fps between
  the initial temporal fix and the final build at the same median 801x428 internal size.
  Median GPU time changed from 29.2 to 28.8 ms. The turn at 16.5-19.5 s reached 31.6 fps.
- On the Khronos emissive strength fixture, the temporal resolve repeatedly clipped valid
  samples of the grouted panels and emissive silhouettes while the camera stood still.
  At 640x360 High after 160 frames, consecutive-frame luminance RMS over 32 frames fell from
  5.84 to 0.87 display codes out of 255. The stronger emitter still lights the receiving
  panel four times as brightly as the weaker one at the measured patches.
- On the PBR Sponza banners, losing a screen reflection removed even the low-frequency
  incident light from polished metal in a black environment. Local probe radiance now
  supplies that fallback. After a translation and turn at 960x540 High, smooth pixels
  changing by over 10% between the moving frame and the settled view fell from 1.24% to
  0.019%. The same regression after a slow orbit measured 0.078%.
- Evidence: the optional traced sun shadow (`ShadowSettings.traced`) replaces the shadow map and
  contact shadows of the brightest directional light in frames that trace the scene. It samples
  the sun's angular disk, lets thin panes transmit, and denoises through the shared
  temporal pass, whose history restarts when the light turns by more than its angular radius. A
  multisampled edge whose pixel holds another surface takes the shadow of the neighbor pixel
  nearest in depth. The light gets no cascades unless the frame has transparent surfaces, which
  keep the cascades of the settings, or volumetric fog, which takes one cascade over the whole
  depth; a recording-device test checks both cases. An analytic Vulkan test checks the penumbra
  of a slab edge against the integrated sun disk within 0.05.
- Evidence: on lavapipe at 640x360 against 256 spp references, 120 frames with probes,
  screen-space lighting and traced reflections, the traced shadow moves direct FLIP from the
  shadow map's 0.00067 to 0.00034 in the noon arcade, from 0.00031 to 0 in the noon gallery and
  from 0.0167 to 0.0135 on the floor view; floor relative error falls from 0.0341 to 0.0326 and the
  afternoon gallery's from 0.164 to 0.157. Taking edges from the neighbor pixels instead of the
  shadow map removed the gallery's remaining leaks (0.00011). On the floor view the trace and its
  history cost 94-160 ms against 121-203 ms for the sun's four cascades in the same rounds, and
  frames took 810-1273 ms against 850-1592 ms with the map, on a machine loaded by another job;
  `prismbench -direct-screen-shadows true` reproduces the scores. With fog, one cascade costs
  56-89 ms against 130-205 ms for four, and changes the fogged image by FLIP 0.0020 (floor) and
  0.0002 (arcade). The traced shadow stays in no quality level all the same: turned on, the Sponza
  Vulkan regression's first frame after travelling through the atrium differs from the settled
  view by 0.0170 in mean display luminance against 0.0160 with the shadow map (limit 0.016), as
  its single ray per pixel restarts on the uncovered surfaces. These are CPU timings: a GPU with
  hardware ray queries may rank the trace and the map differently.
- Rejected: tracing at half resolution cut the trace from 37 to 12 ms but raised the floor view's
  direct relative error to 0.0240, worse than the shadow map. Keeping the history when the sun
  moved left floor indirect error at 0.358 instead of 0.325 sixteen frames after the move, because
  edge pixels whose neighborhood straddles the shadow cannot be clipped. Letting the fog fall back
  to its screen-space march instead of drawing a cascade lit the arcade's fog through the unseen
  roof (FLIP 0.61 against the fog with cascades). Four fog cascades of a quarter or a half of the
  size changed the image by FLIP 0.0033 and 0.0022 on the floor but kept 81% and 90% of the
  cascades' cost; one cascade of half the size cost 47-77 ms but doubled the change to 0.0045.
- Next: carry colored glass and diffuse-transmission filtering through the shadow rays. Give the
  transparent surfaces a traced shadow too (ray queries in their shading, or a trace of the
  nearest transparent layer), so that they no longer bring back the sun's cascades. Steady the
  traced shadow where its history restarts (more rays there, or a wider spatial support) until
  the Sponza travel check passes with it on. Measure traced occlusion, traced shadows and the
  shared passes on a GPU with hardware ray queries before deciding their defaults; a spatial
  pass should be retried only against a metric that sees the residual noise, such as
  frame-to-frame flicker after a camera cut.
- Next: Replay [ArcadeGlow](../bench/render-benchmark/reports/prism-nrd-relax-arcade-glow.md)
  with the same noisy input for Prism and RELAX. Add camera motion, disocclusion and an emitter
  switching off. Sweep variance and history age. Report detail error, still flicker, step
  response and filter-only p95 separately. The fixed capture favors Prism for still variation
  (0.156 vs 0.796) and RELAX for late error (1.746 vs 2.444).
- Done when: the screen and traced signals share one denoiser, Sponza's scores are no worse than
  with the separate filters, and the passes cost less in total.
- Related: std.prism.gi.001, std.prism.gi.002

### std.prism.gi.007 — Reflect the scene through placed probes on devices without ray queries

- Tags: #feature #gpu #rendering #3d
- Evidence: glossy reflections come from the screen and from traced rays. Without ray queries
  (std.prism.gi.005), off-screen objects reflect only the environment, and interiors show the sky
  in their mirrors and floors.
- Next: capture local reflection probes placed by nodes (std.prism.025) as prefiltered cube
  maps, relit over frames from the G-buffer of their faces, with parallax correction against
  their boxes; blend them by influence volume under the screen reflections and use them as the
  fallback where traced rays are disabled.
- Done when: Sponza with ray queries turned off reflects its arcades in the floor and the glass
  instead of the sky, within an agreed error of the traced reflections.
- Related: std.prism.gi.001, std.prism.025, std.prism.gi.005

### std.prism.gi.008 — Settle the temporal noise left by the high preset

- Tags: #bug #rendering #3d
- Reproduction: the [quality regression map](../bench/render-benchmark/reports/quality-replay.md)
  links the original boards, commits, fixed inputs, camera paths and remaining checks
  for 064–081. Compare the candidate with the previous Prism image and with Cycles.
  Keep the archived controls unchanged when isolating a temporal difference.
- Evidence: after the noise reduction of the anti-aliasing, its thin-feature locks, the
  screen-space denoiser and the probe bootstrap, still frames of the Khronos sphere grid keep a
  speckle of the half-resolution ambient occlusion on the far sides of the spheres, and objects
  seen through the glass of the vitrine scene still flicker on 0.3% of the pixels.
- Evidence: the speckle comes from the box clamp of `temporal.comp` at rest. When the two slices
  of every half-resolution texel of a three by three neighborhood miss a nearby occluder in the
  same frame, the neighborhood shows no deviation and clamps a converged visibility back to one,
  which then decays over many frames. Without the clamp at rest, the debug view of the occlusion
  flickers on 2.2% of the pixels instead of 8.7%; relaxing the clamp would make the occlusion and
  the traced shadow, which share the denoiser, trail behind moving objects.
- Evidence: `gtao.comp` drew its step offsets from a white hash of the texel, so whole
  neighborhoods could miss an occluder in the same frame. Slice angles and step offsets now come
  from one R2 sequence indexed along a 64 by 64 Hilbert curve and advanced each frame, as in
  XeGTAO: the debug view of the occlusion flickers on 6.5% of the pixels instead of 8.7%, and the
  final image of the sphere grid on 0.08% instead of 0.11%, with the same converged mean; Sponza
  is unchanged. Measured and rejected: ten steps instead of six (7.1%, more steps find the
  occluder more irregularly), a step offset decorrelated per slice (6.6%), and a thickness
  heuristic on the falloff (no change, the occluders lie within the radius). Four slices reach
  4.7% and three 5.7%, at twice and one and a half times the cost of the search.
- Evidence: `temporal.comp` now clamps a still visibility history to the box of the frame only
  when it already left the box the frame before, a state kept beside the history length of the
  visibility signals. The debug view of the occlusion flickers on 3.2% of the pixels instead of
  6.5%, and the sphere grid on 0.07%; a cube removed from a floor leaves its contact occlusion
  one frame longer, then fades as before. Holding two frames reached 2.5% but delays the traced
  shadow of a moving caster by two frames. Shortening the history instead of clamping reached
  5.0% and left the contact line for three frames.
- Evidence: after a removed occluder, the faint visibility left inside the box of the frame, between
  its low bound and the mean minus the clip deviations, fades over ten frames, before and after.
- Evidence: behind the vitrine glass, the reactive mask of `taa.comp` took the largest change of a
  texel of the neighborhood; refracted edges seen through a still transmission glass differ from
  the opaque texel behind them by what the jitter shows of them, so the mask flickered on 7 to 10%
  of the glass pixels each frame as if the glass moved, and reset their history. It now compares
  the mean colors of the neighborhood: 0.13% of the pixels flicker instead of 0.35%, and a box
  moving over thin bars still leaves no trail. A range test against the previous mask of the three
  by three neighborhood reached 0.20% but let the box arrive with its old history.
- Evidence: the anti-aliasing and the upscaler reprojected the background through a point on the
  far plane rebuilt with the inverse of the jittered transform; its rounding gave a still view a
  motion of 0.01 to 0.05 texel over most of the sky, in rings. They now reproject the direction of
  the view ray, and a still sky has no motion.
- Evidence: the plume beside the candle holder of the vitrine came from the screen-space diffuse
  light, not from the glass: rays from the wall that hit the holder in front of it give a coverage
  whose rectification fired nearly every frame. The resolve reuses the rays of neighboring texels,
  so one frame's neighborhood deviates less than the frame's noise, and each clipping cut the
  history length. A still texel of the diffuse light now also lets its history stay within the
  noise measured over its frames (the mean distance of the history to the frame, over about eight
  frames, kept beside the history length). The plume flickers on 1.1% of its pixels instead of
  6.9%, and Sponza after convergence on 0.13% instead of 0.60%, with the same converged image.
  Measured and rejected: the same for the reflections (fireflies at the plinth of the vitrine
  stayed in the history), a widening capped at twice the deviation of the neighborhood (2.4%), and
  no hit-distance weight in the neighborhood (no change).
- Evidence: cf6e63f0 applies the near visibility of the screen-space occlusion to the sky part of
  a probe reflection. On the smooth floor of the vitrine, which reflects a bright sky, the noise of
  the occlusion and of its bent-normal cone at the foot of the plinth now flickers in the
  reflection: 4.8% of a band of pixels along that edge, none before it.
- The reduced-rate AO history now relaxes the clamp when very few samples match the
  receiver. Rotating the sample grid can otherwise snap visibility to the estimate of
  one sparse phase and flash along thin contacts. In a fixed 768 x 432 polished-floor
  replay, the contact strip shows 151 to 20 changes above 30 luma codes over 35
  transitions. Removing the occluder clears the contact on the same frame in both runs.
  The motion/depth rejection and the number of taps are unchanged. Widening the
  specular cone weakened the contact, and changing the angular sequence did not
  materially reduce these flashes.
  In three paired 36-frame pans on lavapipe, the frame median was 218.3 to
  220.0 ms and the AO history pass median was 69.9 to 67.9 ms. Both differences
  are smaller than the variation between runs.
- Evidence: Sponza's travel through the atrium flashed on 0.59% of the settled view after
  aa1340b7 (limit 0.1%; 0.02% before it, bisected). Its last frame left the camera just behind a
  one-sided surface. The focus rays hit its back at 6 to 13 cm, which the raster culls, and
  asked for a near grid at 1.6 cm, five levels finer. The focus now ignores the back of one-sided
  surfaces, as the probe traces do, and measures 0.83 m there.
- Evidence: the travel still fails, now on 3.1%. The near level then changes from 0.5 m to 1 m two
  frames after the stop (wanted 0.83 m against a coarsening threshold of 0.80 m). This is not
  convergence: the view 47 and 247 frames after the stop agrees (no flash), and the first frame
  after the stop differs from both on 2.8%. Converged lighting differs between the two pitches.
  Freezing the level after the first placement gives 0.017%.
- Courtyard exposes visible bands under camera translation. Pan the authored camera in
  `courtyard-porch.glb` 5.98 m along -X over 36 frames with Scope's overcast sky and High
  preset. At 854 × 560 the image at the stop differs from the same pose 108 frames later by
  22.54 mean RGB codes with auto exposure, 2.81 with fixed exposure, and 2.78 with fixed
  exposure and screen-space effects off. A Scope MCP round trip between X = -5.98 and +5.98
  at eye Y = 1.45, Z = -2.5 reproduces the local fluctuations at fixed exposure. The pitches
  stay at 0.5, 1.5 and 4 m. Holding the three origins while continuing to update the probes
  reduces the first-frame error at the return. Check larger moves that exceed the history
  retained outside the active grids, and moves that actually change the pitch.
- Evidence: in Scope at 1320 × 840, move the eye from (-5.35, 1.65, -6.25) to
  (-5.35, 1.65, -3.4) over 12 s with yaw 70° to 77° and back, and pitch -5° to -3°
  and back. The plaster between the red panels darkens as the camera moves. Keeping
  visibility moments valid for relocated corner probes and normalizing toward clearly
  visible probes reduces false occlusion. At fixed exposure, raising High from 64 to
  128 rays per probe cuts local dark excursions over four luma codes from 1.48% to
  0.57% with the visibility fixes applied. With the full change and default High,
  the two Swag Capture replays measure 2.03% to 1.06% over the moving wall after image
  registration and removal of the global brightness shift. Some patches still move.
- On the slow wall path the strongest remaining darkening coincides with the finest grid
  shrinking from 0.5 m to 0.25 m at about five seconds. The visible span still needs about
  0.32 m at that pose. Only refine when the smaller grid can cover the measured span.
  At grazing angles even the open parts of that wall picked up GTAO noise from integrating
  the whole hemisphere with two rotating slices. Integrate the blocked part against the
  exact open hemisphere to preserve the open visibility and bent normal.
- Evidence: on the same slow Porch replay, camera-centered fixed grids at 0.5, 1 and
  2 m keep their probe history but leave a dark band along the ceiling. At 0.75, 1.5
  and 3 m the band disappears and fewer wall pixels darken by four luma codes.
  Some patches remain. When comparing scrolling layouts, check the corner coverage
  as well as the temporal error on the wall.
- Next: decide whether a still view may change pitch. The options are rescaling only while the
  view moves, a wider dead band toward coarser pitches, or a crossfade of the near cascade.
- Next: settle that band, as a filtered near visibility for smooth reflections or a visibility
  the probe reflection reads from the denoised occlusion only.
- Done when: the per-pixel deviation of sixteen still frames of the sphere grid, the vitrine
  and Sponza after convergence stays below two levels of eight bits on every pixel but edges.

### std.prism.gi.009 — Check small rough-metal reflection differences after the larger lighting gaps

- Tags: #validate #rendering #3d
- Next: when revisiting metal reflections, repeat the fixed-camera pairs in the companion
  benchmark's `render-benchmark/reports/silhouettes/report.html` with warm pipelines. Compare
  the painted metal and terrace crops against repeated captures of the same build before
  attributing a visible change to the dominant reflection direction.
- Evidence: mean absolute luma error against Cycles (0–255) changed from 2.892 to 2.932 on
  Clear Coat Car Paint, 8.760 to 8.812 on Bistro terrace and 11.784 to 11.785 on the scooter.
  The rough sphere contour control improved from 19.67 to 15.36. The report includes the
  source fixtures, camera settings and the 15% outer ring used for that control.
- Done when: repeated captures show no reproducible visible loss, or the affected highlights
  match Cycles more closely without losing the rough sphere contours.

### std.prism.gi.010 — Reduce residual light in the vestibule after returning from outside

- Tags: #bug #investigate #rendering #3d
- Control: the two continuous 401-frame paths in the [replay protocol](../bench/render-benchmark/reports/quality-replay.md)
  differ by 0.36 and 1.55 RGB units out of 255 between settled stops in Vestibule
  and Atrium. Examine the moving frames as well. A small end-to-end difference
  cannot exclude a flash during a probe grid transition.
- Next: in the companion benchmark's `render-benchmark/reports/night/report.html`, compare
  frames 48 and 400 with probe coverage and irradiance displayed at the inner door. Separate
  the light stored by the middle cascade from the contribution of the newly positioned grid.
- Evidence: on the same 16 m walk, the vestibule at rest after the return has a mean absolute
  RGB error against Cycles of 2.38 with automatic placement and 1.56 at a fixed meter
  (0–255, images reduced to 240 × 180). The gallery improves from 4.56 to 4.24 on the way out.
  The separate `render-benchmark/reports/courtyard/report.html` compares three stationary
  960 × 720 views. Widening the intermediate grid and tracking the visible receivers
  restored indirect light along the arcades. Error fell from 7.33 to 3.41 in the court,
  9.12 to 4.99 under the pergola and 5.27 to 5.04 inside. The distant columns still
  lose light in the last view. On the original walk's stationary controls, the gallery
  moved from 4.08 to 4.53 and the vestibule from 1.18 to 1.21. Terrace error fell from
  4.72 to 4.66. Check these transitions in motion as well.
  Two 401-frame round trips exposed a separate sky flash on startup. Merging
  the first measured occlusion into the environment fallback reduced the largest
  frame-to-frame change in mean RGB from 48.89 to 2.35 in the vestibule and 38.97
  to 5.72 at the entrance to the court. See `render-benchmark/reports/startup/report.html`.
  The fourth frame of the sealed light well test dropped from 102.97 to 1.29 green
  while the settled value stayed at 0.12. Small bright patches remain where no probe
  has reported yet. The exterior terrace's first twelve frames averaged 5.33 error
  against Cycles, up from 5.15. After the return to the vestibule, error rose from
  1.24 to 1.26 and the initial settled view improved from 1.14 to 1.10.
- Done when: the return no longer brightens the vestibule compared with the initial view,
  while the gallery and the chessboard on the 20 m floor retain their indirect light.

### std.prism.gi.011 — Check the remaining sky tint on exposed silk folds

- Tags: #validate #rendering #3d
- Next: compare the top folds of Specular Silk Pouf under Cannon Exterior in the companion
  benchmark's `render-benchmark/reports/fabric/report.html`. Check the Charlie filter against
  the receiving hemisphere before changing its visibility for open surfaces.
- Evidence: on foreground pixels the mean absolute RGB error against Cycles goes from 6.06
  to 6.08 (0–255) outdoors, while the side-window scene improves from 3.27 to 2.42.
- Done when: repeated views agree within render noise outdoors and the cloth still darkens
  with the window sealed.

### std.prism.gi.012 — Check grazing light at the junction of the roof and the side walls

- Tags: #bug #investigate #rendering #3d
- Next: compare the visibility moments of probes beside the upper ends of the columns
  with the ray distances to the roof. Check both wall normals at the same corner.
- Courtyard side arcade: use `courtyard-porch.glb` with the eye at (-6.25, 1.5, 8.5), looking
  down -Z at a vertical field of view of 58 degrees. With Scope's overcast sky, probe shadows
  at the nearest pillar bases are softer than in Cycles. At 760 × 500 with PBR Neutral and
  fixed exposure, mean RGB error in the floor patch (300, 306) to (416, 350) is 9.72 out of
  255. Compare the probe diffuse contribution and screen occlusion separately in this patch.
  At the opposite arcade, Scope's authored camera translated 5.98 m along +X shows a broad
  dark band at the wall and ceiling joint with a fixed 1 m probe pitch. It persists after
  three seconds at rest and disappears with automatic spacing in the same 1706 × 1121
  viewport. When Scope opens the scene at a fixed pitch and then resets the view to Auto,
  the bands can persist across the floor, wall and ceiling. The upload had skipped the
  scene bounds needed by the adaptive middle cascade. The renderer now retains those
  bounds when probe lighting is enabled, regardless of the initial pitch. The Vulkan
  Courtyard test checks that the reset can select a 1.5 m middle cascade instead of 1 m.
  At 1320 × 840 on Intel Arc, the floor patch in that band rose from below 1 to 75–78
  luma codes out of 255 after 95 frames for a direct move, a 36-step pan and a detour.
  With the scene already loaded in Auto, the same settled poses changed by at most
  1.6 mean absolute RGB codes. The direct arrival can still differ transiently.
  At eye (-5.98, 1.45, -2.5) with the same heading and field of view, a narrow black band
  remains where the floor meets the back wall after reopening Scope in Auto. Disabling
  the screen-space passes leaves it visible. Disabling probe GI removes it. At the
  1.5 m pitch, the depth filter mixes near-floor rays with rays that reach the wall. The
  visibility variance now allows that spread for probes well in front of the receiver and
  nearly normal to it. The limit at grazing angles and the default bias stay the same.
  In a matched Scope GPU capture, the share of near-black pixels in the seam goes from
  81% to 5%. The sealed-room and beam-edge controls retain their probe shadows.
- Evidence: at 1317 × 629, import the unmodified Courtyard GLB into the reference engine and use
  Scope's overcast sky with fixed exposure in both engines. Compare from eye X = ±5.98,
  Y = 1.45, Z = -2.5, down -Z at a vertical field of view of 58 degrees. The reference gives the
  floor a smoother gradient under the columns in both its hardware and software modes.
  Disabling Prism's screen-space occlusion removes part of the ceiling halo. With all
  screen effects off, the floor and the foot of the back wall still show local darkening
  absent from the reference capture with its GI screen traces off. Raising probe bias from
  0.30 to 0.45 creates a new dark patch at the near bench and cannot serve as a fix.
  At rest with the cascades drawn separately, the dark streak across the floor beside
  the large pillar follows the fine grid's edge. The two grids estimate different
  irradiance there. Widening the fine grid's handoff reduces the streak. For the
  remaining dark spots at the wall and floor junction, compare each grid's visibility
  to the ray distances independently of the blend.
- Evidence: `render-benchmark/reports/light-well/report.html` compares the same room under
  three roofs. Fading probes behind the receiver reduced full-image RGB mean absolute
  error against Cycles from 9.42 to 5.08 with an opening, 9.00 to 4.69 with slats and
  8.08 to 2.63 out of 255 with a solid roof. A faint band remains at the top corners.
  The opaque paper lattice control moved from 0.47 to 0.48. The two translucent controls,
  silk room, chair and leather sofa all moved closer to Cycles.
  Limiting depth variance subsequently lowered the three room errors to 4.35, 3.85 and
  1.72. The sealed room still has isolated bright corners. The lattice improved to 0.30,
  while the side-lit silk control moved from 2.27 to 2.34.
    In `render-benchmark/reports/sky-visibility/report.html`, giving sky misses one
    eighth of the weight of measured distances brought these errors to 3.54, 2.94 and
    0.44. Under the Forge skylight with traced reflections the polished, satin and
    matte views moved from 4.62, 4.71 and 5.29 to 3.42, 3.24 and 3.92. A thin blue
    line remains in the sealed room and the slats look too dark. The chair moved
    from 1.75 to 1.83, silk from 2.34 to 2.37, gallery from 4.05 to 4.08, terrace
    from 4.70 to 4.72 and lanterns from 4.13 to 4.14. The three emissive salon views
    were unchanged to two decimals. Subtracting half a standard deviation from all
    depths raised the vertical strip error to 16.41 and produced dark wedges.
- Done when: the sealed room remains dark under the exterior HDRI at the ceiling and
  along both side walls without losing indirect lighting through the open roof.

### std.prism.gi.013 — Keep indirect light consistent on beams at different scene scales

- Tags: #bug #investigate #rendering #3d
- Next: isolate the extra blue light under the ceiling in the 1.2 m and 12 m depots.
  Inspect visibility across the thin beams and the bright patch near the right crate
  in the 120 m hall. Check the transition while the outer grid changes scale.
- Evidence: `render-benchmark/reports/depot/report.html` uses identical framing and an
  exterior HDRI for a uniformly scaled scene. Expanding the last cascade lowered the
  120 m view's full-frame RGB mean absolute error against Cycles from 65.88 to 3.23
  out of 255. The two smaller images stayed byte-identical at 6.42 and 5.63 respectively.
  In `render-benchmark/reports/beam-visibility/report.html`, storing the distance moments
  in cell units and bounding their variance reduced these to 2.49 and 3.60. The hangar
  moved from 3.233 to 3.234. A thin blue edge remains beneath the middle beam.
- Done when: all three views show comparable indirect light below the roof and the
  far wall remains shaded as the camera moves between near and distant surfaces.

### std.prism.gi.014 — Spread light from concealed strips across the room

- Tags: #bug #rendering #3d
- Next: compare energy on the center table and back wall under the salon cove lights.
  Separate probe relocation beside the narrow recess from subsequent diffuse bounces.
- Evidence: `render-benchmark/reports/salon/report.html` compares the same room and camera
  under three pairs of emissive materials without an environment. Retaining a scene-scale
  camera grid for emitters restored the missing ceiling light. Against Cycles, full-image
  RGB mean absolute error dropped from 32.19 to 18.08 for the cove, 23.76 to 15.07 for
  vertical strips and 6.01 to 5.60 for panels. The middle of the room remains too dark.
  Applying the same spacing to scenes without emitters raised the paper screen error
  from 5.15 to 6.83, so these scenes keep their previous spacing.
  In `render-benchmark/reports/salon-bounce/report.html`, linear irradiance interpolation
  during probe tracing for mesh lights lowered the cove error to 14.84 and the strip
  error to 14.63. Panel error rose to 5.66. Keep square-root filtering for display and
  sky-only scenes. Using linear interpolation everywhere raised the sealed light well
  error from 1.72 to 2.17. A second cosine ray reduced cove error to 11.97 but left
  visible noise on the floor and walls and added a traversal per diffuse hit.
- Done when: both colors reach the table without brightening the ceiling panels or
  changing the lighting of the three paper controls.

### std.prism.gi.015 — Recover scene intersections with hardware reflections on Intel Arc

- Tags: #bug #validate #investigate #gpu #rendering #3d
- Next: compare the corrected hardware and software paths on the three Forge fixtures.
  Recheck on driver 101.8860 before removing its device exclusion.
- Evidence: `render-benchmark/reports/forge/report.html` compares the same 48 frames
  with traced reflections enabled. On Intel Arc the hardware path lights the interior
  as though the walls were missing. Forcing opaque hits, all mask bits and a 1000 m
  limit did not change the polished view. A diagnostic build walking the software
  BVH in the same shaders restored the colored wall reflections. RGB mean absolute
  error against Cycles fell from 75.04 to 4.62 for polished metal, 76.42 to 4.71
  for satin and 71.64 to 5.29 for matte. With traced reflections off the original
  errors were 7.85, 6.78 and 4.98. The software experiment still shows bright seams
  under the roof and noise on satin.
- On Intel 8086:7D55 with driver 101.9261, `SHADER_STORAGE_WRITE` left the triangle
  readback one submission behind. With `SHADER_WRITE` the readback saw the current
  result, exposing a second failure. A standalone Vulkan query hit with the same
  top level at array slot zero and missed at slot one. Prism's traced passes now
  use the top-level device address, which passes the triangle and update test.
  Driver 101.8860 still takes the software path until verified. The low-level
  acceleration-structure descriptor array still needs coverage across array slots.
- The software BVH covers film coverage and glass exits when ray queries are unavailable.
  `render-benchmark/reports/forge-arc/report.html` reproduces the software results on
  the shipping path. At 960 × 720, GPU medians were 14.83, 16.37 and 13.02 ms versus
  7.87, 8.31 and 8.02 ms with screen-space reflections alone.
- Next: Before comparing times replay the known triangle hit, miss and update, logging ID,
  distance and barycentrics. Compare array slots zero and one with the device-address path, then
  a blocked panel, Cornell, Sponza GI on/off and an offscreen red reflector. Record actual
  traversal, driver, barriers and queue usage on both Intel drivers and two other GPU families.
  Keep the software fallback on failed controls. The [older Arc run](../bench/render-benchmark/reports/intel-arc-ray-queries.md#sponza-diffuse-gi) gave GI-off pixels at all three
  ray budgets.
- Check: Compare raw hits against an independent CPU oracle before denoising. Separate shared edges
  and ties, set scale-aware tolerances for distance and barycentrics, and require matching
  visibility and stable IDs elsewhere. Force a failed control and verify the host sees the reason
  for software fallback.
- Done when: hardware traversal preserves the room shadows and reflected panels on
  all three fixtures and agrees with software on the first hit of controlled rays.

### std.prism.gi.016 — Recover the ceiling bounce above a suspended panel

- Tags: #bug #rendering #3d
- Next: compare irradiance in the narrow gap between the bulb and the ceiling against
  the room grid. Check the floor for uneven light and distant shadows for depth precision.
- Evidence: in `render-benchmark/reports/workshop/report.html`, a 36 cd point source at
  unit exposure reached 384 m. Its near plane at 0.768 m excluded both the panel and the
  partition. Limiting the near plane to 1 cm lowered mean RGB error against Cycles from
  24.05 to 14.04 above the panel and 24.95 to 5.04 behind the partition. The open lamp
  stayed at 4.59. The ceiling remains too dark near the side walls. In the separate
  `render-benchmark/reports/studio/report.html` daylight controls the errors are 1.59,
  1.21 and 0.61 as the window narrows. With the slit, the mean is still 0.73 versus 0.32.
  Linear interpolation during local-light bounces improved the panel from 14.04 to
  10.17 but raised the partition error from 5.04 to 9.26. Keep the existing interpolation.
- Done when: ceiling bounce improves without adding a direct shadow on the floor,
  increasing the light behind the partition or washing out the daylight controls.

### std.prism.gi.017 — Remove the bright edge above the inclined reflector

- Tags: #bug #rendering #3d
- Evidence: `periscope-silver.glb`, camera 0, High, 960x540 at half scale, turning by +1 degree
  per frame. At frame 30 the volume reports sky visibility close to one at the left wall and
  floor junction (x 140..219, y 480..539), falling to zero after 16 still frames. The screen
  gather bounds this leak on rough receivers. Check the volume itself with the gather off.
- Evidence: same turn on `periscope-black.glb`, after 64 warmup and 12 still frames.
  At frames 30 and 31 a thin bright strip and a dotted line cross the floor at the foot of
  the left wall. In the same rectangle, 34 and 11 pixels exceed the corresponding pose
  after 64 still frames by more than 60 luminance codes on `887513bce1` (30 and 12 on
  `6545c5d1a5`, first pass). At frame 30 a repeat gave 58 and 48 respectively. The strip
  can be visible even below the silver fixture's 48-pixel limit.
- Tracing sky visibility at an uncached hit near a perpendicular receiver plane removes
  most of the excess. The final diffuse blend can still brighten the joint when the
  reflected lobe sees no sky. Rejecting that outlier brings the mean absolute seam error
  at frame 30 from 24.85 to 7.87 codes (19.51 to 4.64 on repeat). No pixels exceed the
  60-code threshold on either corrected pass, though a faint line remains.
- Next: check the ceiling seam in the dark control first. Separate probe visibility
  at the wall junction from screen-space reflections on the ceiling and the mirror.
- Evidence: `render-benchmark/reports/periscope/report.html` compares a 45-degree
  reflector under a skylight. One shadow ray toward the reflected sky at polished
  metallic hits lowered mean RGB error against Cycles from 12.82 to 7.23 on silver
  and 11.39 to 6.43 on copper. The polished forge improved from 6.79 to 5.78.
  The black panel, satin and matte controls were byte-identical across the change.
  The mirror image still shows bands and the bright lines at both sides of the
  ceiling persist in the black control.
- Mesh light: `render-benchmark/reports/arcade/report.html` isolates the same
  effect without a sky. Gathering emission at the first reflected hit lowered
  mean RGB error from 18.18 to 11.97 on silver and 15.59 to 10.40 on gold.
  The black panel stayed at 7.37. The ceiling blue channel measured 93, 57 and
  48 respectively in the Vulkan test. The sculptures remain too bright, and
  the reflected segment initially missed diffuse light from non-emissive walls.
- Spotlights: `render-benchmark/reports/uplink/report.html` replaces the emitters
  with two matte strips illuminated by ten upward spots. Shading the reflected
  hit with shadowed punctual lights reduced error from 23.80 to 13.09 on silver
  and 19.05 to 9.90 on gold. The black panel stayed at 7.66. The ceiling blue
  channel measured 66, 37 and 31 in the Vulkan test. The floor is still dark.
- Recessed strips: `render-benchmark/reports/relay/report.html` hides two
  emitters above the trim. Looking up the atlas at the reflected hit only
  lowered error from 28.33 to 26.04 on silver and 26.22 to 24.45 on gold.
  Sampling the mesh emitter there instead reached 15.73 and 14.14. Black
  stayed at 13.86. The walls remain dark and colored patches mark the edge
  of the ceiling. With exposed strips the silver and gold errors rose from
  12.48 to 12.89 and 10.62 to 10.91. Check mixed lighting since the explicit
  mesh sample replaces the entire atlas term at the reflected hit.
  Without emitters, keeping the atlas bounce separate from direct light
  lowered the spotlight cases from 13.09 to 10.81 and 9.90 to 8.31.
- Done when: remove the lines without losing the tinted ceiling or lighting the sealed well.

### std.prism.gi.018 — Round out the contact shadow under the foliage pot

- Tags: #bug #rendering #3d
- Next: inspect the floor where the fine grid blends into the camera grid. The angular
  shadow remains with screen-space effects disabled and disappears without probes.
- Evidence: `render-benchmark/reports/foliage/report.html` compares a backlit plant,
  side lighting and daylight. Cycles uses a translucent lobe with the leaf tint map,
  cutout and 0.1 transmission factor. Keeping the camera grid at scene spacing when the
  finest pitch drops to a quarter reduced mean RGB errors from 4.61 to 3.71, 2.91 to
  2.59 and 4.62 to 3.67. The daylight floor crop improved from 11.31 to 9.26.
  The chair, silk and leather rooms improved from 1.83 to 1.26, 2.37 to 1.93 and
  1.50 to 1.34. Switching after the first halving also changed the paper screen
  from 5.16 to 6.83, so the first halving retains the old pitch. Matched builds
  retained all three olive views. Since the earlier glass board their full-frame
  errors have risen from 4.41, 4.18 and 8.24 to 4.61, 4.28 and 8.56.
- A 480 × 360 replay of a matte cylinder under a uniform sky reproduces the dark corners
  with both automatic and fixed probe grids, with screen-space effects disabled. Linearly
  interpolating the exposed diffuse probe light reduces mean absolute linear-luminance error
  from 1.88 to 1.67 percentage points over four poses against the cosine-weighted visibility
  of the cylinder. On the same 2% of floor pixels with the most excess darkness in the baseline,
  the mean excess drops from 29.20 to 17.95 points. The existing square-root filter still handles
  diffuse light in scenes without a sky or where the probes sample direct mesh emitters.
- At 960 × 720 on Vulkan lavapipe, median GPU frame time was 188.57 to 184.27 ms over
  48 warmed frames per version in counterbalanced runs. The difference was smaller than
  the spread between repeated runs. The interpolation uses the same probe taps and passes.
- Done when: the tabletop darkens smoothly under the pot without a corner pointing
  toward the camera or a dark line where the rear wall meets the floor.

### std.prism.gi.019 — Show the lit diffuser on enclosed area lights

- Tags: #bug #validate #rendering #3d
- Control: compare ShadeWarm and ShadeBlack with the [fixed-frame replay](../bench/render-benchmark/reports/quality-replay.md).
  Check frames 49–53 in `convergence.csv` before attributing a small difference to a
  lighting change. The opaque control must stay dark as the warm diffuser converges.
- Next: check the faint mottling on the diffuser edges in motion, curved
  sheets and scenes with many overlapping leaves competing for cache slots.
- Evidence: `render-benchmark/reports/shades/report.html` compares four closed
  ceiling boxes with amber, blue and opaque covers. Tracing a cosine-weighted
  segment behind diffuse transmission hits lowered mean RGB error against
  Cycles from 68.06 to 28.15 for amber and 66.81 to 28.93 for blue. The opaque
  control stayed at 0.22. The Vulkan test measured red and blue of 142 and 44
  on the amber floor, 46 and 127 on blue, and below 1 with opaque covers.
  The six paper and open panel controls remained byte-identical.
- Visible covers: `render-benchmark/reports/shades-visible/report.html` reuses
  the transmitted light sampled by the probes on the sheet itself. Eight
  frames of surface samples occupy 256 KiB per volume. Amber fell from 28.15
  to 6.60 and blue from 28.93 to 6.79. The opaque control and eight other
  captures were unchanged. Four frames after moving the left pair of emitters
  outside the room, the red channel measured 56 on the left and 255 on the
  right. A hash collision can discard a sample and leave ordinary probe
  lighting in its place. Check coplanar sheets sharing a transform.
- Done when: both covers glow with their transmitted tint while the floor keeps
  its color, the opaque boxes stay black and the room stays dark with lights off.

### std.prism.gi.020 — Restore the CPU sky-illumination references

- Tags: #bug #test #rendering #windows #3d
- Evidence: `cpu.gi.sky.swg` fails on Windows Release at 8f3fc4a274. The
  `light-well-blackout` capture differs from its reference on 636 pixels,
  with a maximum channel difference of 169.
- Next: compare the light well on the CPU device and Vulkan before replacing
  the CPU reference.
- Done when: the CPU sky-illumination goldens pass and agree with the
  corresponding Vulkan lighting behavior.
- Related: std.prism.validation.006

### std.prism.gi.021 — Carry emitter light through every indirect path

- Tags: #bug #gpu #rendering #3d
- Evidence: with ReSTIR on (`directMesh`), `probetrace.comp` removes the emission of probe hits
  from the atlas, because ReSTIR lights opaque receivers directly. Other readers of the atlas
  then miss the light that goes from an emitter to a surface and on to the eye:
  - blended surfaces and `volumetricfog.comp` get no direct emitter light, except the near emission
    that a fully metallic blended surface reflects (`transparentvisibility.comp`);
  - glass shows an emitter only in its traced reflections, which already return its emission: do
    not add that part twice.
- Evidence: the later legs of `traceProbeRay` skip the atlas lookup when the scene has an emitter.
  Their comment says the atlas holds emitter light, which is false in `directMesh` mode. One small
  lamp therefore removes the sky light and all later bounces that reach the second hit, behind
  polished metal and diffuser sheets. The direct light of the sun and the lamps there is kept.
- Evidence: gather hits and reflected hits now sample the emitters (`traceMeshIrradiance`). High,
  960x720, 160 frames, mean RGB error against Cycles: Ribbons 10.65 to 7.92, Salon 6.77 to 5.18,
  HallSmall 4.38 to 3.00, ArcadeDark 6.10 to 5.37, RelayDark 7.58 to 5.32, Cove 7.67 to 7.04. On the
  Arc, the gather pass costs about 0.6 ms more in Cove and Ribbons.
- Evidence: ArcadeGlow and ArcadeGold are too bright, by +7.7 and +5.4 codes. With the gather off, the
  probes alone give the same excess (+7.1 and +5.0), and with the emissive pass off it grows (+11.5
  and +9.1). It lies along the ceiling edges, between the wall strips and on the contacts of the
  boxes, where thin recesses get light that should not reach them.
- Next: keep the atlas lookup of the later legs of `traceProbeRay` under `directMesh`. For fog and transparent
  surfaces, store the emitter part of each probe batch apart and add it only for those readers.
  Give it back the power samples of `probeSampleEmitter`, which `directMesh` turns off: in
  std.prism.shadows.003, adding them to the uniform probe rays lowered the error from 19.14 to 6.21 with
  6 cm panels.
- Next: at hits in emissive scenes, interpolate the atlas linearly as `propagateEmission` does for
  the probes. std.prism.gi.014 limits this to hits: everywhere, it raised the sealed well from 1.72
  to 2.17.
- Next: find the cause of the excess of the two arcades in the probes, not in the gather. Compare
  the probe irradiance inside a wall recess with the reference first.
- Done when: the two arcades score under 6, and a lamp lights the fog and a glass pane.
- Related: std.prism.gi.002, std.prism.gi.004, std.prism.gi.014, std.prism.gi.017, std.prism.shadows.003, std.prism.gi.022

### std.prism.gi.022 — Count the highlight of an emitter once

- Tags: #bug #gpu #rendering #3d
- Evidence: by reading, `restir.comp` integrates the diffuse and specular response to an emitter,
  and `forward.frag` adds all of it. A traced reflection that hits the same emitter returns its
  emission again, and a screen reflection reads it from the previous lit image. The error grows
  as roughness falls.
- Next: write the diffuse and specular parts separately from ReSTIR, as two packed RGB values in
  the present 16 bytes per pixel. Scale the specular part by `1 - screen.reflection.a`, taken
  after the `probeShare` fade of `shadeEnvironment`, because the atlas holds no direct emitter
  light.
- Done when: a glossy floor beside a panel matches the reference at roughness 0.1, 0.3 and 0.6
  with traced reflections on and off.
- Related: std.prism.gi.002, std.prism.gi.021

### std.prism.gi.023 — Halve the cost and the noise of direct emissive lighting

- Tags: #optim #memory #gpu #rendering #3d
- Evidence: the `emissive lighting` pass is the most expensive GI pass on the Arc. At 960x720, packed
  surfaces and reservoirs (96 bytes per pixel with their history, instead of 192) took it from 6.2
  to 4.5 ms in Cove, 7.0 to 5.6 in Ribbons and 6.5 to 4.8 in HallSmall, with the same scores. With
  `emissiveLights` off, frame-to-frame noise falls by 3 to 10 times. Salon, Ribbons, the halls and
  the arcades are the noisiest of 44 scenes.
- Evidence: `restir.comp` traces a camera ray per pixel although the G-buffer holds the camera hit,
  then a candidate ray and a final ray for one pixel in two.
- Evidence: a version without the candidate ray, which cleared a reservoir when its final ray was
  blocked, saved no time and darkened the rooms: Ribbons 7.93 to 8.85, HallSmall 3.00 to 4.11.
- Evidence: the reuse between pixels darkened the rooms. A post and the wall behind it shared their
  samples, and the result went back into the history. Samples are now shared on the same plane
  only, and the history keeps the reservoirs from before the sharing. Mean RGB error: Ribbons
  7.96 to 5.07, Salon 5.23 to 4.42, ArcadeDark 5.32 to 4.64. The change between two still frames
  falls by 14 to 38 %, and the error 80 frames after a camera stop by 8 to 16 %.
- Evidence: dividing by the count of the neighbors that face the light adds nothing to this. Exact
  integration of the diffuse light of each triangle (Heitz et al. 2018) costs about 1 ms in Cove
  and Ribbons and does not lower the error. It is kept only for a triangle whose longest edge
  exceeds the distance to its center, where it removes the grainy rim around the panels of Salon.
- Evidence: a third dispatch averages the light, divided by the reflectance, over 32 frames and 12
  pixels of the same plane. It pays for itself with 4 candidates instead of 8 and one pixel in two
  sampled per frame. Change between two still frames: Salon 0.205 to 0.030, Ribbons 0.153 to 0.036,
  HallSmall 0.084 to 0.024, ArcadeDark 0.108 to 0.027. Error right after a camera stop: Salon 3.56
  to 1.35, Ribbons 3.36 to 1.95, HallSmall 2.12 to 1.03. Mean RGB error: Salon 4.42 to 3.18,
  HallSmall 2.79 to 2.16. ArcadeGlow goes from 9.07 to 9.24 and Cove from 7.18 to 7.26.
- Evidence: lowest time of six alternated runs, before and after the filter: Ribbons 4.94 and 4.55 ms,
  HallSmall 4.42 and 4.48, Cove 4.17 and 5.32. The filter adds 32 bytes per pixel.
- Evidence: the passes `emissive samples`, `emissive shading` and `emissive filter` now have their own
  times: 1.75, 1.34 and 1.16 ms in Cove with 4 candidates. In the first, the camera ray and its
  surface take about 0.8 ms, the candidates of half the pixels 0.6 and the shadow ray 0.1. In the
  filter, the reprojection takes 0.4 ms and the 12 neighbors less than 0.1. With 2 candidates
  the first pass takes 0.3 ms less and the scores move by 0.05 at most. Over the whole effect, Cove
  stays 1 ms above its cost before the filter, and HallSmall 0.3 ms.
- Evidence: tried without gain in the filter: fewer neighbors once the history is long, one pipeline per
  dispatch, and the final light packed in 8 bytes.
- Evidence: what the filter must keep, each found by a defect:
  - the past is bounded by the luminance around the pixel, not by each color. A bound per color loses
    the light that is drawn rarely, and leaves orange and blue grain on the floor of Salon;
  - a pixel without any sample in a frame keeps its past and its count. Counting it as black darkens
    thin shapes;
  - a neighbor counts only if the opposite pixel is in the image too, or the borders darken;
  - the radius follows the height of the image.
- Evidence: the first dispatch now takes the surface of a dielectric from the G-buffer
  (`drawnSurface` in `restir.comp`), four steps of the stored depth nearer; a sky pixel casts no
  ray. Metals, emissive and unlit surfaces, scenes with proxies and frames without a G-buffer of
  three colors keep the camera ray. The three passes go from 4.32 to 3.86 ms in Cove and 4.12 to
  3.75 in Ribbons (lowest of six alternated runs); error and noise of six rooms do not move, and
  no shadow acne shows. An opaque surface behind a blended pane now gets the light: the camera
  ray stopped on the pane.
- Evidence: the three passes still take the most of the lighting in a strip room: samples 1.78,
  shading 1.37, filter 1.24 ms in Cove, against 2.06 for the gather and 3.05 for the forward pass.
- Evidence: keeping the evaluation of the sample a reservoir picks, instead of evaluating it
  again before its shadow ray, is identical and saves nothing measurable (3.92 and 3.97 ms).
- Next, each checked by reading the code and not yet timed:
  - the metals: store their base color, or F0, where the G-buffer has room, and drop the camera
    ray altogether. The later dispatches could then read the G-buffer too, and the record of a
    surface shrink to the depth and normal the next frame compares;
  - the reads of the previous surfaces (`loadReceiver`) take the first 16 bytes of a 32-byte
    record, and the light record is written for the sampled half only: split the first and halve
    the second, about 33 MB less to move a frame;
  - a pixel the checkerboard does not sample runs the candidate path masked. Dispatch the two
    halves apart; the half that draws nothing only merges its past reservoir;
  - `traceTriangleNear` is true over most of Cove, whose strips are boxes 5 m long cut in 12
    triangles: every evaluation pays the closed form. Bounding it by area is not free of bias,
    since one shadow ray then stands for the whole triangle; time it with the test forced false
    before anything else.
- Next: give the light without the reflectance to the forward pass, which would multiply it by that
  of its own material. The textures would stay sharp and the filter would not read the surface
  material. `shadeSurface` must then return the reflectance.
- Next: At fixed flux split one panel into 2, 128 and 8,192 triangles. Compare an animated
  screen and a concealed strip through a slit. Isolate explicit mesh light, screen and probe
  transport and their sum. Measure reservoir rejection, reused visibility bias at penumbrae,
  outliers, decay after switch-off and cost by resolution. Require invariance to tessellation
  and no duplicate first path using std.prism.gi.022.
- Done when: the pass costs under 3 ms in Cove at 960x720 on the Arc, the noise of Salon stays below
  0.1 code, and the shadow edges of the halls are no softer.
- Related: std.prism.gi.002, std.prism.gi.006, std.prism.shadows.003, std.prism.gi.022

### std.prism.gi.024 — Resolve one reflection signal instead of two

- Tags: #optim #refactor #dedup #gpu #rendering #3d
- Evidence: at High, screen-space and traced reflections each have a trace, a resolve and a history.
  The screen trace accepts roughness up to 0.6, but the composition ignores it above 0.4 as soon
  as a traced ray exists. `tracedreflections.trace.comp` shades a hit with shadow rays and probe
  lookups before testing whether the screen already shows it. std.prism.gi.001 records that
  `screenRoughness` 0, 0.4 and 0.6 differ by at most 0.002 in indirect error, but on Sponza only,
  whose surfaces are too rough for screen hits to cover a traced lobe. It kept 0.4 for glossier
  scenes, so this figure does not show that the screen trace is useless.
- Next: measure traced reflections alone on the arcades, the relays and Sponza, then on a streamed
  scene and an animated character. Rays meet a streamed mesh through its coarse proxy, so
  std.prism.streaming.001 keeps the screen reflection on mirrors, and they meet a character in its rest pose
  (std.prism.gi.028). If all the images hold, stop declaring the screen trace, its resolve and its
  history in frames that trace reflections, then the hierarchical depth and the lit scene copy when
  nothing else reads them. Keep them at Medium and in scenes that are not traced, where they are
  the only reflections. Otherwise, merge both hits before one resolve and test screen coverage
  before shading.
- Next: in `reflectedIndirectLight`, replace the two probe walks by one `sampleProbeLobes` call. Its
  specular result is `ProbePi` times the value of `sampleProbeRadiance`.
- Done when: one reflection history runs per frame and the glossy scenes score no worse.
- Related: std.prism.gi.001, std.prism.gi.006, std.prism.gi.040

### std.prism.gi.025 — Let the hardware commit opaque triangles in streamed scenes

- Tags: #optim #gpu #3d #streaming
- Evidence: `traceHardware` adds `gl_RayFlagsNoOpaqueEXT` to a guarded ray when an instance of the
  scene stands for a finer mesh (`traceFrame.counts.w`). Every candidate triangle of the ray that
  leaves the pixel then returns to the shader, even where it meets no proxy. Scenes without proxies
  no longer pay for it.
- Next: try `AccelerationInstanceFlags.ForceNoOpaque` on the proxy instances alone in place of the
  ray flag. It acts on every ray: probe, shadow and sky rays, which have no guard, would then return
  each proxy triangle to the shader too. Keep it only if the probe, gather and reflection passes gain
  together.
- Done when: a streamed Bistro gives an identical image with a measured gain in the gather and
  reflection passes.
- Related: std.prism.gi.001, std.prism.gi.004

### std.prism.gi.026 — Scale and vary the light of unlit and uncovered gather hits

- Tags: #bug #gpu #rendering #3d
- Evidence: by reading, `finalgather.comp` does not multiply the light of an unlit hit by
  `GlobalIlluminationSettings.intensity`, as its other branches do. The slots of a tile that repeat a
  receiver draw the same sky directions where probes do not cover their hits.
- Next: multiply the unlit branch. Add the slot to the pixel given to `sampleNoise` for the sky ray.
  Do not add it to the index, which already runs from 0 to 23 over the rays of one slot: index plus
  slot is the index of another ray.
- Next: skip every light when the hit reflects nothing.
- Done when: an intensity of 2 doubles the light an unlit panel gives through the gather, and the
  noise of a scene under the open sky falls.
- Related: std.prism.gi.004, std.prism.gi.041

### std.prism.gi.027 — Shade the hits of probes, gather and reflections alike

- Tags: #bug #dedup #gpu #rendering #3d
- Evidence: by reading, three shaders light the same surface differently, and the composition mixes
  their results by confidence, so the difference shows as a change of brightness:
  - the gather is built without `TRACE_THIN_GLASS`: a window pane stops its primary, sky and
    shadow rays, and daylight through glazing is lost;
  - the gather lights back faces that the probes and the reflections leave black;
  - the gather and the reflections ignore diffuse transmission, so a backlit curtain is dark
    in a mirror;
  - reflected hits stop the sun and lamps at a pane, and take the unoccluded environment where
    no probe covers them, which lets sky light into rooms after a camera cut.
- Evidence: the gather now gives metals the rule of the probes, with one more ray for a polished one
  (the second bounce of `gatherRay`). UplinkSilver goes from 10.58 to 8.48, UplinkGold from 7.50 to 6.21, RelaySilver
  from 9.05 to 8.65. ArcadeGlow and ArcadeGold rise by 1.5 and 1.2, where the probes are already
  too bright (std.prism.gi.021).
- Next: give the gather the back-face rule. Screen hits (`gatherScreenTrace`) read the reflectance that
  `forward.frag` writes scaled by `1 - metallic`, so metals stay black there until that output
  changes. `trace.comp` reads that output too.
- Evidence: the gather now follows its rays and shadow rays through thin panes and clear shells
  (`TRACE_THIN_GLASS`, `TRACE_GLASS_SHELLS`) and scatters light through diffuse sheets
  (`TRACE_DIFFUSE_TRANSMISSION`, `gatherScatter`). The three macros no longer depend on
  `PROBE_TRACES`. DyeHoney 4.11 to 2.68, DuoAmber 2.55 to 2.04, Canopy 23.10 to 20.61. Without
  them, the gather that replaces the probes left these rooms black (DyeHoney 14.5).
- Next: the shadow rays of `traceMeshIrradiance` still stop at a pane. Share one hit-shading
  function between the three shaders, and compile the glass and sheet variants only for scenes
  that hold such materials, as `diffuseTrace` does for the probes. Their cost in opaque scenes was
  not measured apart.
- Next: at a reflected hit with probe alpha below one, trace one sky ray scaled by the missing share.
  It replaces the environment texel of `reflectedIndirectLight` that std.prism.gi.037 would replace by
  the nine-coefficient irradiance, which no ray occludes: do only one of the two.
- Done when: a glazed room, a metal room and a curtained window agree with the reference in the
  gather and in a mirror, and opaque scenes cost the same.
- Related: std.prism.gi.001, std.prism.gi.004, std.prism.materials.014, std.prism.gi.019, std.prism.gi.037

### std.prism.gi.028 — Keep the rest pose of animated meshes out of the light

- Tags: #bug #gpu #rendering #3d
- Evidence: by reading, deforming instances sit in the traced scene in their bind pose with mask 2.
  Probes trace with mask 1 and skip them. Every other traced pass uses mask 3: the gather, ReSTIR,
  the reflections, and also glass, traced shadows, traced occlusion and
  `transparentvisibility.rays.glsl`, which passes 3 itself. A walking character leaves a still,
  invisible copy that blocks and reflects light, and its own rays hit that copy. `RayScene.place`
  also lists the emissive triangles of a deforming mesh in their bind pose, so ReSTIR lights the
  scene from there whatever the mask.
- Next: give the gather the probe rule in both the hardware and the software walk. Do the same for
  the shadow rays of ReSTIR and the reflections, after ReSTIR reads its receiver from the G-buffer
  (std.prism.gi.023): its camera ray would otherwise pass through the character.
- Next: in frames with a deforming instance on screen, run `gatherScreenTrace` before the ray query,
  so that the current pose darkens its surroundings.
- Done when: a skinned box moved away from its bind pose leaves no shadow or bounce there, checked
  by an integration test. Repeat with a morphing emissive arm beside a mirror and a diffuse
  wall. Check reflection, occlusion, direct shadows and sampled emitter positions separately
  against current deformed triangles. Quantify missing contributions when a mask excludes
  the actor. Compare a refit from cached vertices with rebuild cost on both ray paths.
- Related: std.prism.gi.023, std.prism.animation.018

### std.prism.gi.029 — Share a lasting cache of incident light between traced hits

- Tags: #optim #gpu #rendering #3d
- Evidence: the gather now keeps the light at its hits in world cells that last (`gathersurface.glsl`,
  `gatherIncident` in `finalgather.comp`). One table of 131,072 entries of 16 bytes. The key is a
  cell whose size doubles with the distance to the eye, the geometric normal quantized to a quarter
  per component, and the cell size. An entry holds the incident light as RGB9E5, a count of at most
  24 frames, the frame of its last refresh, and the two stamps (placements, lighting), which only
  shorten the count to 4 and 1 instead of emptying the table.
- Evidence: the first ray of a frame that meets a cell refreshes it with the direct light and one
  more ray that adds the light of the cell it meets, up to three cells in a row
  (`GatherCellChain`). The cells so hold every bounce, and the probes light a hit only before its
  cell exists. The other rays read the cell and trace nothing. A chain of one settles too slowly:
  Cove reached 0.75 of the reference light after 8 frames, against 0.79 with three.
- Evidence: the gathered light now replaces the probes wherever a screen probe lies on the plane of
  the pixel (`gatherfilter.comp`). It kept 30 to 100 % before, and the rest came from probes that
  miss half of the bounced light near a recessed strip. Measured in Cove by mean scene light against
  Cycles, after undoing the tone curve: 0.79 before, 0.92 with exact paths at the hits.
- Evidence: a hit scatters its specular lobe too, by a mean fitted over the roughness (0.085 to
  0.017 for an index of 1.5), and a metal scatters all it does not mirror. A refresh ray that meets a
  polished metal follows the mirror once: UplinkSilver went from -12.4 to -2.6 codes of bias.
- Evidence: High, 960x720, 28 scenes, 120 frames, mean RGB error against Cycles: 5.59 to 4.46. Still
  noise 0.039 to 0.034. Error 8 frames after a cut: 11.87 to 3.90. Cove 7.26 to 3.69, Ribbons 4.70
  to 2.70, Salon 3.22 to 2.36, UplinkSilver 8.51 to 5.40, RelayDark 5.22 to 3.13, ArcadeGlow 9.23
  to 7.51, ShadeWarm 6.60 to 3.39. Worse: Periscope 5.52 to 6.57, WallLamp 3.62 to 4.58 (its noise
  falls from 0.082 to 0.031), Porch 2.69 to 2.80. Error right after a camera stop, mean of 8 scenes:
  1.58 to 1.47. The gather pass costs the same on the Arc (minimum of alternated runs: Cove 1.99 and
  2.04 ms, ArcadeGlow 3.10 and 2.98, HallSmall 2.18 and 2.16).
- Evidence: ruled out as causes of the dark Cove before this change: the bound of the gather
  history, `traceGuard`, the specular light of the camera ray, and a bias of `traceMeshIrradiance`
  (a path tracer built on it matches Cycles within 7 %).
- Next: add a debug counter of hits that read a cell, refresh one, or fall back to the probes, and a
  view of the cells. Without it the share of rays that trace no shadow ray is unknown.
- Evidence: Periscope (+5.9), WallLamp (+4.5) and BounceLamp (+6.0, from -5.7) are now brighter
  than the reference. The reference stops diffuse paths at 6 bounces (`diffuse_bounces=6` in
  `protocols/Night/cycles.py`), which removes about a quarter of the bounced light of a closed
  room with walls of albedo 0.8. The cells hold every bounce.
- Next: render these three rooms again with 32 diffuse bounces before changing anything in Prism.
- Next: read the cells from the probes, then drop the probe lookup at hits (item 1 of
  std.prism.gi.043). Shade the cells in their own pass within a budget.
- Evidence: the traced reflections were made to read the cells at their hits, in place of the
  shadow rays and of the probes. Nothing is gained: the pass takes 0.3 ms either way, the error
  over 8 rooms stays within the spread between runs (4.95 to 5.11), and a wall seen in a glossy
  one trades a fine mottle (p99 2.9 codes in RelayGold) for slow patches the size of a cell (2.3).
  The mottle comes from the one emissive sample of `traceMeshIrradiance` at each reflected hit.
- Evidence: that sample is now kept among 16 points drawn by power instead of 4, at reflected hits
  only: the strips nearest to a hit were seldom among four. The deviation of the worst pixels
  (p99 over 16 still frames) falls from 2.5 to 1.4 codes in RelayGold, 1.8 to 1.3 in RelaySilver
  and 2.6 to 1.4 in RelayDark, for 0.03 to 0.08 ms in the reflection passes. 32 points give 1.2.
  The same 16 points at gather hits cost 0.17 ms and change nothing there: the cells average.
  Uplink and Arcade do not change: their flicker is not at reflected hits.
- Evidence: 64 frames a cell instead of 24 changes neither the error nor the noise (0.038 against
  0.039).
- Next: the cells flicker themselves: one emissive sample and one bounce a frame. Give each cell a
  reservoir of light samples (item 7 of std.prism.gi.043) before more passes read them.
- Evidence: where the 2.0 to 2.8 ms of the gather went, by builds that leave a part out (Cove
  and UplinkSilver, lowest of six alternated runs): no ray 0.07 ms; the rays, their hit surface
  and the key of its cell 0.4; with the refresh of the cells inline 2.0 and 2.8. In a settled
  view 7 to 13 % of the rays met a cell due for its refresh, under 0.1 % an empty cell or no
  entry: the tries of the table (4) are not a cost. The lanes of a thread run in step, so most
  ray steps waited for the few lanes that lit a cell.
- Evidence: a ray now only claims the refresh of a due cell (`gatherClaim`), and the pass
  `gather cell refresh` does the claims together, one a lane, up to 32768 a frame
  (`GATHER_REFRESH` in `finalgather.comp`; the claims follow the table in its buffer). Gather and
  refresh together, at rest: Cove 2.03 to 1.51 ms, BounceLamp 2.30 to 1.66, UplinkSilver 2.79
  to 2.22, Porch 2.20 to 1.93. During a fast turn: Cove 2.55 to 2.11, Porch 3.17 to 2.68, but
  UplinkSilver 3.19 to 3.60: every ray that meets a new cell lights it in full
  (`gatherLight`) until the pass has refreshed it, and no longer reads what the first ray
  wrote in the same frame.
- Evidence: the settled light does not change, but the rooms used to settle over hundreds of
  frames: Cove read 29.1 codes on average after 120 frames and 30.2 after 400, Periscope 40.6
  then 41.5. A cell of fewer than four frames does not hold its light yet, and the cells that
  read it followed it a bounce at a time. A refresh path now goes on through the surface of
  such a cell when it cannot refresh it, and leaves the cell alone: Cove reads 30.2 after 31
  frames, BounceLamp its settled level after 63. Error after 120 frames: Cove 3.70 to 3.14;
  ArcadeGlow 7.49 to 7.79 and Periscope 6.57 to 7.54 only reach sooner the level they had after
  400 frames (7.83 and 7.46), which the six bounces of the reference do not hold. A cold start
  settles in two thirds of the frames (error 16 frames after it 6.0 to 4.8 over four rooms).
- Next: a budget of 16384 claims saves 0.15 to 0.2 ms more at rest (Porch claims about 22000 a
  frame) by refreshing each cell less often: measure the noise and the response to a light
  before lowering it.
- Next: make an empty cell cheap to read in motion: the cell of twice the size at the same
  place, which the view had before it came closer, instead of `gatherLight` with its shadow
  rays.
- Evidence: a new cell was made to start from the light of the probes, counted for 4 or 8 frames.
  The error after a fast turn does not move (1.68 and 1.71 against 1.70 at the stop over 6 rooms),
  nor the cold start: new cells are not what lasts after a turn.
- Next: a light switched off still shows for up to 24 frames in cells no stamp reaches: measure it.
- Evidence: `gatherStamps` had its two stamps crossed: the frame of the lighting edit went to the
  placement half and the frame of the placements, with the intensity, to the lighting half. An
  edited light bounded a cell to 4 frames (`GatherCellMoved`) and a moved object to one
  (`GatherCellRelit`). Each now reads its own frame, and the intensity stays with the lighting.
- Evidence: Cove is brighter without the emissive lights pass (`-emissive-lights false`): mean
  29.8 against 31.6 codes at 60 frames. The reservoirs of the direct emissive light give less
  than the emission the gather finds along its own rays. Not explained: it may be part of the
  dark bias of Cove.
- The optional `radiancecache.glsl` is not a base for this: it stores outgoing light, returns it as
  incident light, and has no side in its key, so both faces of a thin wall share an entry. It
  cost 0.42 to 1.01 ms (std.prism.gi.004).
- Done when: most gather hits in a settled view trace no shadow ray, a moving box does not empty the
  table, and a light switched off leaves no visible light after 16 frames.
- Related: std.prism.gi.004, std.prism.gi.030, std.prism.gi.041, std.prism.gi.043

### std.prism.gi.030 — Limit a scene edit to the probes it touches

- Tags: #bug #optim #gpu #rendering #3d
- Evidence: by reading, `globalillumination.swg` hashes the bytes of all instances and materials,
  including texture indices and deforming instances that probes do not trace. One moving
  object then stamps the whole volume every frame:
  - all probes trace their 32 fixed rays again, and `limitSettledUpdates` never halves the budget;
  - `probeGuide` rejects all probes but those updated in the frame, so receivers near other probes
    lose the probe part of their ray guiding and the light moments that reduce its noise; the
    guiding by the gather's own history stays;
  - `probeschedule.comp` clears the probes kept outside the grid, which prevent popping when
    the camera returns;
  - the gather cache empties and the sheet history falls from eight frames to one.
- Evidence: any change to a light sets `lightingFrame`, which holds the history of every probe at
  0.3. One flickering torch makes the whole scene noisy. A moving or fading emissive mesh does the
  opposite: it counts as placement, so the old light fades slowly.
- Progress: The ray scene caches the existing placement hash while its geometry, material and
  instance records are unchanged. Probe views share the result, and a geometry publish,
  placement rebuild, material edit, texture replacement or scene reload invalidates it.
  In a Release microbenchmark of four views over 1,000,000 instances and 31,250 materials,
  the unchanged hash work fell from 44.8 ms median and 47.4 ms p95 to below 1 µs.
- Progress: Indexed blocks of 128 instance records let a sparse placement edit update only the
  affected parts of the probe hash. Geometry and material changes still update the signature, and
  a full placement build refreshes the instance blocks. In three paired Release runs with one
  moving instance out of 1,000,000, placement preparation and the hash fell from 10.2 ms median
  and 12.1 ms p95 to 2.2 µs and 2.5 µs. The first hash took 10.5 ms, up from 10.0 ms, and the block
  hashes use about 61 KiB of CPU memory.
- Next: remove deforming instances and texture indices from the hash, except the base color and
  opacity maps of masked and blended materials: these decide which triangles the fixed rays hit.
- Next: keep one stamp for geometry uploads and pass moved instances as a few boxes, old and new
  bounds together. Test them in the schedule against all active and kept probes, with a margin of
  three spacings: distance maps hold 2.5 cells and probes move by up to 0.45. Leave the guide, the
  kept probes, the gather cache and the sheet history on the geometry stamp.
- Next: give a local light the region of its range. Scale the restart after a change of the sun or
  the environment by the size of the change. Stamp the emission and transforms of emissive meshes
  as lighting, and restart only the probes whose signed `drift` (`probeupdate.comp`) confirms it.
  Do not use the excess for this: it has no sign, and std.prism.gi.001 measured that a history
  shortened by it fired on 20 to 40 % of the active probes of a settled scene.
- Done when: with a box moving in one room of Sponza, probes in the other rooms trace as many rays
  and show as little noise as in the static scene.
- Related: std.prism.gi.001, std.prism.gi.019, std.prism.gi.029

### std.prism.gi.031 — Keep the probe grids still while the camera moves

- Tags: #bug #rendering #3d
- Evidence: by reading, cascade 0 follows the median of 25 focus rays without smoothing and with
  a dead band of a quarter cell. A change of level changes the key of its 2,048 probes. Without
  emissive meshes, the spacing of cascade 1 also depends on that level in two cases: between levels
  0 and 1 in a room of at most 12 by 12 m whose scene spacing is 1 m, and between levels 1 and 2
  when the scene spacing is below 1 m. Both cascades then restart in one frame and leave the last
  one alone for several frames. In a scene wider than 12 m on both axes, such as Sponza, only
  cascade 0 restarts. std.prism.gi.008 measured there a level change two frames after
  a stop: 2.8 % of the pixels differ, against 0.017 % with the level frozen.
- Next: smooth the focus and bound its speed. Change a level only while the view moves, and one
  cascade at a time: keep the level that drives cascade 1 apart and update it once cascade 0 is
  warm. Keep a dead band: `adaptFocus` now coarsens when the wanted pitch passes 1.6 times the
  present one, and refines when it is at most half of it. A single limit on depth over spacing, such
  as 14, leaves no band: coarsening halves the ratio to 7, and refining is allowed again below 7.
  Two tests of `functional/probevolume.swg` expect both pitches to change in the same frame.
- Camera-centered grids at 0.5, 1 and 2 m left a dark band in std.prism.gi.008, and grids at 0.75, 1.5
  and 3 m did not. In std.prism.shadows.004, two 1 m grids on the same lattice were worse than a 1 m grid
  with a 1.5 m one. Keep the 1.5 m middle grid that `wideGrid` selects. These runs do not support a
  factor of 1.5 between all neighbors: the good grids of std.prism.gi.008 have a factor of 2.
- Done when: the Sponza travel and the Porch pan of std.prism.gi.008 show no change after the stop.
- Related: std.prism.gi.008, std.prism.shadows.004

### std.prism.gi.032 — Rotate each probe's rays by visit

- Tags: #optim #gpu #rendering #3d
- Evidence: `rayRotation` draws one white-noise rotation per frame for all probes, up to four sign
  patterns. At High a probe is visited every 6 frames, or 12 at rest, when all 6,144 probes are
  active. Inactive probes cost 32 rays instead of 128, so most scenes have shorter and uneven
  intervals. The noise of a probe follows the frame and neighbors share it.
- Next: offset one low-discrepancy rotation per probe by its grid key and advance it by visit, with
  an index the schedule writes once for the trace and both updates. Do not advance it by frame:
  the second R3 constant times 6 is 4.026, so the angle would turn by 9 degrees per visit and the
  noise would become a slow drift of about four seconds.
- Done when: the probe irradiance of a settled room varies less between frames at the same ray
  count, with no slow oscillation over ten seconds.
- Related: std.prism.gi.001, std.prism.gi.008

### std.prism.gi.033 — Spend the probe budget where light is still changing

- Tags: #bug #optim #gpu #rendering #3d
- Evidence: by reading, the schedule serves fresh probes, then probes with a high excess, then the
  rest. A probe that has not seen a lighting edit has no excess yet and waits in the last group.
  It charges 128 rays per probe although 32 fixed rays are skipped when placement is current. With
  `emissiveLights` off and emissive meshes in the scene, these 32 slots each trace a ray toward an
  emitter instead. An inactive probe with a current placement is charged 32 rays and traces none.
  `probeupdate.comp` averages distances with a fixed weight, so visibility keeps moving in a
  scene where nothing moves.
- Next: order probes as fresh, not updated since the edit, high excess, then the rest. The two-bit
  codes of `sharedClasses` have no value left for a fourth sweep, so widen them. Charge the rays
  really traced, and size the ray buffer by slots: `rayCapacity` now stops at the ray budget, while
  `probeRayBase` gives 128 rays to each probe that traces every ray. At 96 rays charged, 1,365
  probes fit the budget of 131,072 and need room for 174,720 rays. Update `ProbeVolume.scheduled`,
  the CPU statement of the same rule.
- Evidence: the cursor within each class cannot prevent starvation across classes. A
  16 × 8 × 16 grid scrolling one X cell per frame adds 128 fresh probes per cascade,
  while a 512-ray budget at 64 rays per probe serves eight. Already active cells can
  miss an edit for the duration of the scroll.
- Next: use a continuous scroll after a lighting edit to test reserved service or
  age promotion for active cells while fresh work still makes progress.
- Next: move all that the irradiance update writes to the probe data (the excess, and the two
  directional texels with their drift) out of the buffer that the distance update reads, to remove
  a false dependency. Moving the excess alone keeps the barrier.
- Next: after std.prism.gi.030, average distances as a plain mean, restart it on relocation or an edit,
  and stop the distance pass once it has settled. Let the relocation pass keep the count in the word
  the excess leaves. The only free word today is in the second directional texel, and the irradiance
  update sets it to zero at every visit.
- Next: Track active, newly exposed and sleeping probes and the oldest unvisited cell by
  cascade. With 6,144 fully active slots, nominal Low through UltraHigh budgets allow a visit to
  every slot in 24, 12, 6 and 3 frames at best. Compare first response, time to halve error and
  settled bias after a light edit and grid scroll at 30 and 60 Hz.
- Done when: a light edit reaches every active probe once before any probe is updated twice, and a
  settled scene runs no distance update.
- Related: std.prism.gi.001, std.prism.gi.030

### std.prism.gi.034 — Let the gather follow a slow change of light

- Tags: #bug #rendering #3d
- Evidence: in `temporal.comp`, the gather history settles at a weight of 0.0082 on quiet surfaces and
  0.0049 on noisy ones, or 121 and 203 frames. A change under about 5 % is not detected: a step of
  4 % still leaves at least a third of its error after 100 frames. The error after a camera stop
  falls slowly in the benchmark: from 3.47 to 2.40 codes in 80 frames in Ribbons, 3.76 to 3.24 in
  Salon.
- Next: compare the history with an estimate averaged over a longer window than the present one, and
  restore a true 1/N average when they drift apart. A lower instant threshold would follow ray
  noise. Check the rounding of the Rgba16F store, which can stall small steps.
- Evidence: a patch of the ceiling of ArcadeGlow, 30 pixels wide with a ragged edge, drifted to 7.6
  codes above its surroundings in 8 frames and stayed for 60. The response to a persistent change
  caused it: its burst (a weight of 0.22 for a few frames) kept the mean of those few frames, then
  the weight fell back to 1/64. With the response off the patch stays within 0.5 code.
- Evidence: the response now cuts the history to 16 frames (`GatherRestartLength`), which then goes
  on as a plain mean, and a noisy receiver no longer triggers it sooner. The patch peaks at 2.9
  codes and is gone after 25 frames. Still noise and the error after a camera stop are unchanged
  over 8 scenes (0.038 and 1.47 to 1.49).
- Evidence: tried on that patch without effect: a bound on each ray of 4 or 8 times the mean
  radiance of its receiver (the patch stays at 5.4 and 7.2, and UplinkSilver loses 3 codes,
  BounceLamp 5), a sector history of 4 or 8 frames instead of 1.5, no second probe in a tile
  (4.1), no control term from the probe moments (same noise and error: it can be removed), no
  cells, no luminance test in `probeSupport`.
- Next: no measure covers a light that changes in a still view. Add a lamp step to the benchmark
  before tuning the response again.
- Evidence: a step of the intensity of the indirect light from 1 to 0.4 in a still view (the one
  lighting change the work-area driver can make: `-step N -step-intensity X`), as the mean
  distance to the final image in codes after 1, 2, 4, 8, 16, 32, 64 and 128 frames: BounceLamp
  33.6, 33.5, 33.2, 32.4, 28.8, 15.6, 6.2, 2.5 of a change of 35.8, UplinkSilver 16.1, 16.0, 15.8,
  15.4, 13.2, 6.5, 2.6, 1.2 of 17.6. Nothing moved for 8 frames. The response needs the frames to
  lie on the same side of the history about ten times in a row, whatever the size of the change:
  its evidence is clamped at 0.44 deviation of the noise, so it is a test of signs.
- Evidence: that test also fired on the noise of the rays in a still view, and each false restart
  to 16 frames left a patch (std.prism.gi.042). With the response and the `change` weight off, two
  settled frames 50 apart differ by 0.21 code instead of 0.26, and 0.5 % of the pixels differ by
  more than one code instead of 1.1 %.
- Evidence: the history now takes the edit from the application. `GlobalIllumination.lightingAge`
  gives the frames since the lighting hash changed, which now covers the intensity too, and the
  gather history counts no more frames than that, or 8 (`GatherEditLength`, `editAge` in
  `temporal.comp`). The still threshold of the sign test rose from 0.86 to 0.97, sixteen frames in
  a row. The same step: BounceLamp 32.9, 31.4, 27.6, 20.9, 14.8, 9.8, 6.1, 2.9, UplinkSilver 15.4,
  14.5, 12.3, 8.8, 5.6, 3.5, 2.3, 1.3. Still frames 50 apart: 0.23 code, 0.8 % beyond one code.
  The error at the stop of a fast turn and the cold start are unchanged (1.88 against 1.92).
- Evidence: edits less than five frames apart are one animation (`LightingAnimationGap`): its
  frames keep their histories as before, since a history cut to 8 frames at every frame would
  never settle. No measure covers an animated light: the length a history should keep during one
  is not chosen.
- Evidence: the input of the history lags too. Without any history (`pc.blend` forced to one), the
  same step leaves 29.8, 23.1, 16.7, 12.2, 8.9, 6.4, 5.1, 4.4 of 37.9 in BounceLamp: 44 % after 4
  frames, 24 % after 16, and the mean level of the indirect view of UplinkSilver goes from 22.4 to
  10.0 by 19.4, 16.1, 14.2, 13.7, 13.1 over the first five frames, then 11.3 at 16. The probes,
  whose blend restarts at the edit, and the bounces read from cells of the frame before carry it.
- Evidence: tried and dropped: a test on the trend of the difference measured in units of its own
  noise, with restarts to 4, 6 or 16 frames (no faster than the stamp at 16 frames, and 1.2 to
  2.0 % of still pixels beyond one code); a history that is a plain mean up to its longest length;
  dropping the sector history of the gather probes at the edit (no change).
- Next: animate a light in the benchmark (a lamp that dims over 60 frames, one that moves), then
  choose the length of the history during an animation and at its end.
- Next: shorten the lag of the input: update first the probes a gather ray can reach after an edit,
  and let a cell that is `Relit` wait for its refresh instead of serving the light before the edit.
- Next: an edited material or a moved instance changes the light too and only dates the
  placements: the history does not hear of it. A moved object should restart the histories near
  it, not the whole view.
- Evidence: the GI intensity control now changes the displayed gain without changing the probe
  lighting age. The gather still uses that age for image history while blending light already scaled
  by the gain, so the recorded intensity-step response can regress with the transport left intact.
- Next: rerun the 1 to 0.4 gain step and date the image history independently of probe transport.
  Check the gather and reflected lit history, and verify that the pre-gain irradiance remains settled.
- Done when: a 4 % change of a lamp is 90 % complete after 32 frames and static noise does not rise.
- Related: std.prism.gi.004, std.prism.gi.008

### std.prism.gi.035 — Give the gather a ray budget per frame

- Tags: #optim #gpu #rendering #3d
- Evidence: by reading, `finalgather.comp` dispatches 32 lanes for every 16x16 tile, sky and empty
  slots included. It goes from two to three packets in motion, so a tile can reach 96 rays when a
  small GPU has the least time. `gatherplace.comp` duplicates a receiver when its squared
  variation passes 1e-6, about 0.1 % contrast, which is almost always.
  `gatherfilter.comp` gives a neighbor a weight of about 0.073, so neighbors hardly help.
- Next: append valid receivers in `gatherplace.comp`, dispatch them indirectly with four per
  group, and set a budget per frame. Store the tile and the slot with each receiver: the shader
  reads them from the group index today. Clear the atlas cells of empty slots in
  `gatherplace.comp`: `finalgather.comp` does it now, and without it old receivers stay in the
  atlas. Give the third packet to tiles with a short history or a high error.
- Next: raise the duplication threshold to a variation of 3 to 5 %, merge the rays of a duplicate into
  its twin, and raise the weight of compatible neighbors in the same change. Duplicates do lower
  noise today, by about 1.4 times on those tiles.
- Next: place no receiver on a pixel whose diffuse albedo is zero (full metal, unlit, black, full
  transmission): the forward pass multiplies its gathered light by zero, yet its tile traces 32
  to 96 rays. Bind the third color of the G-buffer to `gatherplace.comp` and test it beside the
  depth. A metal covers 10 to 40 % of the Uplink, Relay and Arcade rooms. The debug view of the
  indirect light will show holes there.
- Next: record a histogram of the tile error on the benchmark rooms before choosing how many rays a
  quiet tile loses. Test a larger control variate: the present 0.6 acts like a fifth of the best
  coefficient. Correct the ray counts documented in `screenspacesettings.swg`.
- Done when: the gather costs the same in motion as at rest within 20 %, and less than now on views
  with sky, at equal noise.
- Related: std.prism.gi.004, std.prism.gi.029

### std.prism.gi.036 — Keep small shapes and contacts in the gathered light

- Tags: #bug #optim #gpu #rendering #3d
- Evidence: by reading, `gatherfilter.comp` reduces the eight sectors of a receiver to one color
  before pixels read it, so a normal map cannot turn toward the light.
- Evidence: with the gather, the probe part is now `(1 - a) * multiBounceVisibility(ambientVisibility)`.
  ArcadeGlow goes from 9.45 to 9.11, ArcadeGold from 7.68 to 7.47, and the mean of 12 rooms from 5.99
  to 5.96. The same occlusion on the gathered part, whole or by half, gives no better mean.
- Next: run `gatherNeighborhood` once per half-resolution texel in its own pass instead of inside
  `temporal.comp`. With the time saved, keep a first-order directional result from the sectors
  and evaluate it with the normal of the pixel.
- Done when: a bumpy wall lit by one bounce shows its relief, contacts under 16 pixels stay dark, and
  the passes cost no more in total.
- Related: std.prism.gi.001, std.prism.gi.004

### std.prism.gi.037 — Filter texture and sky footprints consistently across ray paths

- Tags: #investigate #gpu #rendering #image #3d
- Next: Compare a grazing floor with a colored mip ramp in UV0 and UV2 across probe, gather,
  glossy and mirror hits. Record the resident base, selected level and shader time. Compare
  visibility-aware sky sampling on a rendered opening and record convergence and trace time.
- Evidence: Traced surface maps carry the projected ray footprint through their UV chart and
  affine mapping, including the independent tint and factor of diffuse transmission. The longest
  axis in resident texels selects the mip. Point and visibility samples use the first resident mip.
  Baked irradiance and triplanar projections use area for their mip estimates. The
  [sky footprint experiment](../bench/render-benchmark/reports/sky-footprint.md)
  compares 16 to 128 rays on 64- and 1,024-texel faces. With 128 rays, an angular mip and
  center-ray visibility retain 4.59% of the sun through a centered opening and leak 3.96% into
  one that hides the sun. The traced path keeps its base sky lookup.
- Done when: Against supersampled references, bound shimmer and mean radiance error for the
  floor and a small sun seen through an opening. No sky leak through the wall or loss of mirror
  detail. Compare nine-coefficient diffuse sky irradiance outside probe coverage with the
  current fallback and report trace time.
- Related: std.prism.gi.004, std.prism.gi.034, std.prism.materials.017

### std.prism.gi.038 — Match area-light bounces to equivalent emitting panels

- Tags: #test #validate #gpu #rendering #3d
- Next: Compare an analytic rectangle and disk to equal-radiance mesh emitters at indirectScale
  1. Sweep aspect ratio at fixed area, incidence, sidedness, range and near-contact distance.
  Measure direct raster, fog and indirect irradiance separately against integrated solid angle.
  Include points and tubes as candela controls.
- Evidence: TracedLight.from in rayscene.swg already converts nits to on-axis candela and
  carries area and twoSided. lamp in tracelights.swg samples the center with an equal-area disk
  approximation. Its near field can differ from raster LTC.
- Done when: A single-sided panel emits no rear contribution. Record error versus distance and
  aspect, agree with the mesh reference within declared bounds, keep point attenuation finite
  near contact and avoid counting area twice.
- Related: std.prism.gi.002, std.prism.shadows.022, std.prism.validation.030

### std.prism.gi.039 — Keep direct light in the screen bounce at Low and Medium

- Tags: #bug #rendering #3d
- Evidence: by reading, without the gather, `trace.comp` gives a diffuse screen hit only the probe
  irradiance of that point, which holds no direct sun or lamp. The result replaces the probe light
  of the receiver, so a wall beside a sunlit floor darkens. The opposite happens at an emitter:
  its zero reflectance alpha makes `resolve.comp` read the previous lit image, and ReSTIR adds the
  same light again.
- Next: add to the probe estimate only the direct light of the hit, from a history that holds direct
  light alone or by shading it with the reflectance of the G-buffer. Do not read the whole previous
  lit image: std.prism.gi.001 measured that its indirect light feeds back and darkens the arcades.
- Next: when ReSTIR runs, leave out the emission of a hit on an emitter. Unlit surfaces write the same
  zero alpha but are not ReSTIR lights: mark them apart, and keep the previous lit image for them.
- Done when: at Medium, the wall foot beside a sunlit floor brightens, and the surroundings of a lit
  screen keep their brightness when it leaves the view.
- Related: std.prism.gi.001, std.prism.gi.021

### std.prism.gi.040 — Cut the fixed cost of the lighting passes around the rays

- Tags: #optim #gpu #3d
- Evidence: on the Arc at 960x720, forward shading takes 2.2 to 4.1 ms in the rooms, and calls
  `sampleProbeLobes` (eight corners per cascade) at each full-resolution pixel. The histories of
  occlusion and gather take about 0.45 and 0.55 ms and repeat the same reprojection and weights.
  The guide of the half-resolution signals uses Rgba32F and the history lengths Rg32F.
- Next: time forward shading with a constant probe result to learn the share of the lookup. If it is
  large, evaluate the probe terms at half resolution and upsample them with the gather.
- Next: merge the occlusion and gather histories, with their constants in the view buffer. Expect 0.2
  to 0.35 ms. std.prism.gi.001 rejected a merge of three signals, measured on lavapipe only.
- Evidence: a reflection whose whole share the probes give traces no ray (`TracedProbeShare`). On a quiet
  machine this saved 1.8 ms in RelaySilver and 1.9 ms in ShadeWarm, but each pass still visits
  every tile: 0.40 ms of trace, 0.10 of resolve and 0.2 for each of the two histories.
- Next: build indirect lists of the tiles that trace reflections. Widen them by the reach of the
  resolve and the history, about five ray texels, and clear the history of the others. Build the
  lists of the screen reflections from their own roughness limit of 0.6.
- Next: store the guide as depth plus the 10:10:10 bits of the G-buffer in Rg32Uint, lengths in
  Rg16F, and the screen depth pyramid in R32F. Dispatch only the cells the view covers in the
  pyramid.
- Next, around the rays themselves, each checked by reading and not yet timed:
  - the hardware-only adaptive gather and refresh experiment on the fixed Bistro Scooter
    view at 1328 by 747 High gave no measured gain. The median gather was 9.04 ms with
    the general shader and 9.46 ms with the specialized shader. The gather is specialized
    for its compilation time alone. Profile the opaque forward shading, which took
    15.58 ms in the reference.
  - the emissive lighting tests `traceFrame.topAddress` in every
    `traceClosest` and `traceAny`, and compiles the software walk with its two stacks of 40 words
    beside the ray query. Compile it out of the pipelines of a frame that has a top level, as
    `PROBE_TRACES` does; the report measured 6.6 to 7.1 % on the probe trace. The frames before
    the first top level need the software variant ready, or that frame hitches;
  - one `rayQueryEXT` at module scope instead of one per call of `traceHardware`, and the opaque
    flag where no candidate is tested: a few lines each, gain unknown on this driver;
  - `traceSurface` fetches the tangent and the emissive map before knowing a caller reads them:
    the emissive lighting never reads the emission of its receiver;
  - `finalgather.comp` keeps the hit distance of each sector in shared memory behind a barrier,
    and in two more rows of the atlas. The alpha of each sector texel is a constant: store the
    distance there. The graph goldens record the atlas size.
- Done when: these passes cost 1 ms less in Porch and Cove at 960x720 with equal scores.
- Related: std.prism.gi.001, std.prism.044, std.prism.shaders.001

### std.prism.gi.041 — Trace one shadow ray per hit among many lights

- Tags: #optim #gpu #rendering #3d
- Next: Above two contributing lights compare a weighted reservoir of unshadowed contributions
  with exhaustive visibility. Compensate for selection probability, keep the sun separate and
  preserve the sampled sheet side. Keep the small loop for smooth reflections. Measure both
  full-list and spatially restricted candidates from std.prism.gi.157.
- Evidence: The primary budget excludes visibility queries. For 131,072 general probe hits and
  16 contributing lamps a single bounce could request 2,097,152 lamp visibility tests before
  other paths. At one hit, consecutive contributing lamps casting the same ray now share its
  visibility in the probes, final gather and traced reflections. In the
  [coincident-lamp fixture](../std/modules/prism/tests/cases/functional/shaderstages.traceprobes.swg),
  64 coincident points share one query. A farther lamp on that ray and a lamp in a different
  direction each keep their own visibility. The candidate scan still evaluates each lamp.
- Done when: GI with 64 lights costs within 30% of the two-light control with matched mean light
  and no additional settled noise. Report shadow rays, candidate selection time, variance and
  bias on moving blockers, foliage and glossy receivers.
- Related: std.prism.gi.029, std.prism.gi.157, std.prism.validation.029

### std.prism.gi.042 — Measure the stability of indirect light in the benchmark

- Tags: #optim #test #gpu #3d
- Evidence: `run.py gi-run` scores settled images. Its `results.json` holds the median and p95 of
  each GPU pass, the gather included, and `run.py compare --passes` compares them. It gives no
  lowest time, noise between frames, convergence after 8 and 32 frames, or error after a camera
  stop. The archive of `reports/quality-replay.md` has the convergence of four rooms only. The
  campaign of std.prism.gi.004 used a separate program for them, outside the repository.
- Next: score in `replay_quality.py` the frames that `prismbench -motion` saves while the camera
  moves, settled at the same pose, and after a stop. The `walk` program of the archive already
  records 401 frames of a moving camera with two stops.
- Next: print the lowest GPU time of each pass beside the median and p95 of `profileJson`.
- Next: compare two builds only with alternated runs on an idle machine, and use the fastest of three:
  the same image varied by a factor of two or more under load.
- Evidence: the benchmark applies the Khronos PBR Neutral curve, which is quadratic under 0.08
  (6.25 x squared). A sum or a difference of two captures means nothing until the curve and the
  sRGB encoding are undone. A light balance by quarters of the image, done this way, found the
  missing bounce of Cove (std.prism.gi.029).
- Next: add the mean scene light against the reference, after undoing the curve, to the report.
- Evidence: the mean over the image hid a flicker of its borders. The deviation of each pixel over
  16 still frames was 5.2 codes on the top row and 2.5 on the left column of ArcadeGlow against
  0.17 inside, and ten times the inside in Sponza. `previousRasterUV` sent these pixels up to a
  pixel out of the previous raster on the frames whose jitter points outward, and every history
  dropped them. It now keeps them on the border: 0.28 on the top row, 0.45 on the left column, and
  the mean change between frames falls from 0.028 to 0.024 over four rooms.
- Evidence: on ArcadeGlow at 320 x 188 in Vulkan Release on an RTX 4050 Laptop GPU, the
  diffuse diagnostic uses 24 x 14 block means and a common reference averaged over frames
  289 to 320 of two baseline runs. Adapting the cold gather blend to its local noise lowers
  the mean RGB error at frames 8, 16 and 32 from 2.266, 1.747 and 1.194 to 2.055, 1.639 and
  1.126 codes over two runs. First-frame variation across 100, 70, 85, 50, 100, 70 and 100 %
  averages 0.372 code with either shader. The mean error against the common reference at
  those transitions goes from 0.358 to 0.372 code. Interpolating the history state in the
  same footprint as radiance reduced the jumps slightly but increased the reference error
  further. [Vulkan regression](../std/modules/prism/tests/cases/integration/finalgather.scale.swg).
- Evidence: a shared ArcadeGlow tape compares Prism with NRD RELAX 4.18.0 in Vulkan Release. The
  filters are close at frame 16. RELAX has lower late pixel error and Prism has lower frame-to-frame
  variation through the six forced scale changes. GPU timestamps include each filter's passes and
  leave the shared rays outside the timed interval.
  [ArcadeGlow RELAX comparison](../bench/render-benchmark/reports/prism-nrd-relax-arcade-glow.md).
- Evidence: a later RTX 4050 Laptop Vulkan Release run feeds the same diffuse gather, depths and
  normals to both filters on ArcadeGlow, CourtyardPorch and UplinkSilver, with a camera move and
  six scale changes. The fixed-size settled mean luminance error against the shared raw average
  is 1.55, 2.41 and 1.60 codes in Prism and 0.82, 1.19 and 1.00 in RELAX. Through ArcadeGlow's
  scale changes, the luminance variation between reprojected images is 0.11 to 0.15 codes in
  Prism and 0.40 to 0.62 in RELAX. Stricter history matching by normal improves settled detail,
  while the variation on a stationary ArcadeGlow rises from 0.05 to 0.21 codes even when the new
  matching is limited to still pixels. A same-pixel history lookup after the camera stops has
  a similar trade-off. Keep the static variation and the first visible frame as separate scores
  when testing a reconstruction that retains converged details.
- Evidence: weighting the wide gather taps by local coverage reduces the late pixel error on
  that same capture from 2.444 to 2.233 RGB codes and the one-pixel gradient error from 0.767 to
  0.751. The mean jump at a scale change increases by 0.008 code. Using cubic reprojection instead
  produced conspicuous temporal variation on the settled view.
- Next: report the deviation per pixel beside the mean change, with the borders apart, and a map
  of it. A column that stays high is a silhouette along the border, as on the right of ArcadeGlow.
- Evidence: after a camera stop, more pixels are darker than the settled image than brighter:
  5.0 % against 1.8 % beyond 3 codes in ArcadeGlow, 4.5 % against 2.2 % in Ribbons, where the wall
  between the strips is mottled by the emissive light. In Sponza both are near 5 % and lie on
  edges.
- Evidence: after a turn of 60 degrees in 40 frames, the image at the stop differs from the settled
  one by 1.0 to 2.5 codes, and still by 0.5 to 1.3 after 16 frames. The gathered light and the
  ambient occlusion carry it, along silhouettes: 5.8 codes on edges against 1.2 and 0.1 on flat
  surfaces in Porch. The gathered light shows a dark line on one side of each column and a bright
  one on the other, and patches 40 pixels wide on the floor that entered the view.
- Evidence: on ArcadeGlow in Vulkan Release, the gather had at least 90 % coverage and hid a
  brighter world-probe estimate for 69 % of the dark outliers one frame after a pan and strafe.
  The median history length of the dark pixels was 28, so history length alone missed many of
  them. Keeping some of the probe light when recently moving receivers lose light reduces the
  wall pixels more than eight levels too dark from 2.58 to 1.02 % over the first ten frames after
  a 22-degree turn. A faster 40-degree turn goes from 3.21 to 1.53 %, with some more bright outliers.
  The mean gradient of the settled image stays within the spread of two baseline runs.
  [Camera-motion regression](../std/modules/prism/tests/cases/integration/finalgather.motion.swg).
- Evidence: the length of a history grows to its maximum during a motion whose weight averages
  about 15 frames. Bounding the length by the inverse of that weight, or by twice it, changes
  nothing after the stop (1.70 and 1.69 against 1.70): the histories of `temporal.comp` are not
  what settles slowly.
- Next: the debug views pass through the anti-aliasing too, and the lines along silhouettes look
  like its history rebuilding the edges. Measure the same turn without it before touching the
  gather for motion.
- Evidence: Sponza of the archived protocol runs in the same benchmark: error 5.66 against Cycles
  (reference engine 18.0), deviation 0.06 and p99 0.5. Its right curtain is the one large difference:
  green 18 codes against 1.1 in Cycles and 0.3 in the reference engine. Without the light scattered from behind
  the sheet it falls to 6.6. The west lamp hangs behind this curtain. The reference may ignore
  diffuse transmission: check how Blender imported the fabrics before changing Prism.
- Evidence: the lit shades of ShadeWarm and ShadeCool were the most unstable surfaces of the
  rooms: deviation 3.8 and 4.2 codes (p99 over 16 still frames), 11 % of the image beyond one
  code. The light behind a sheet was the plain sum of the probe rays of eight frames. Each cell
  now keeps a running mean over 32 frames of rays at its own rate (`sheetBlend`, folded by
  `probeschedule.comp`): deviation 0.8 code, 1.3 % beyond one code, frame-to-frame change 0.12 to
  0.02, error 3.4 to 3.2, and 1.6 to 1.5 at the stop of a fast turn. A reader fetches two tables
  instead of eight. RicePaper and Lanterns have no emitter and do not use these cells.
- Next: the mean follows a change of light behind a sheet in about 32 frames, against 8 before.
  Measure it once the benchmark can switch a lamp (std.prism.gi.034).
- Evidence: a still image drifts slowly, which the deviation over 16 consecutive frames (0.06 to
  0.17 code) does not show. Two settled frames differ by 0.2 to 0.4 code 50 frames apart and 0.3
  to 0.7 code 250 apart, in patches about 40 pixels wide: the size of a tile of the gather after
  its filter. Over BounceLamp, UplinkSilver, Porch and Cove between frames 750 and 1000: 0.26 code
  50 apart, 0.39 code 250 apart, 99th percentile 0.97, 1.1 % of the pixels beyond one code.
- Evidence: what does not cause it, each tried alone: the cells frozen after 140 frames (0.25), the
  probes frozen (0.27), twice the rays (0.25: the still history averages longer where the frames
  are noisier, so the settled drift hardly depends on the ray count), no history of the gather
  sectors (0.24), no jitter of the tile grid (0.33, worse), the anti-aliasing, the emissive
  lights, the traced reflections and the occlusion. A still history of 24 frames gives 0.72 and
  12.5 % beyond one code. The change detectors of the gather history were the one cause found
  (std.prism.gi.034): 0.21 without them, 0.23 as committed.
- Evidence: the gathered light of one frame, without history, deviates by 6.7 codes of 71 in
  BounceLamp and 4.6 of 22 in UplinkSilver over 64 frames. A mean over 33 pixels keeps 70 % of
  it: the noise is at the scale of a tile, not of a pixel. Consecutive frames correlate by 0.21
  to 0.27, and not beyond. Twice the rays multiply it by 0.67.
- Next: the remaining drift is that noise through a history of 140 to 200 frames. Lower the noise
  of a frame at the scale of a tile: a wider filter between the probes of neighbouring tiles
  where their receivers agree, rays drawn toward the sectors that carried light (the sector
  history only weights them today), or a reservoir per receiver.
- Evidence: the error at the stop of a fast turn splits in two. On edges 2.2 to 4.8 codes at the
  stop and 1.0 to 2.2 after 16 frames; without the anti-aliasing 1.7 to 3.9 and 0.7 to 1.5. On
  flat surfaces 0.8 to 1.7 then 0.45 to 0.9, with or without it. The anti-aliasing carries about
  half of the edge error, and the gather all of the flat one, in the same 40-pixel patches.
- Evidence: tried and not kept, a wider filter between tiles after motion (neighbour tiles at full
  weight while the recent motion `state.w` is high): the mean error at a stop went from 1.91 to
  1.76 codes, the pixels over 8 codes from 2.64 to 2.12 %, and the error on flat surfaces stayed
  at 1.70 against 1.66. A first trigger on the pixel history length never engaged, since that
  length stays at its maximum in motion.
- Next: the work-area driver also loads a scene as the viewer does (`-streamed true` for deferred
  mesh buffers and images, `-fallbacks true` for the fallback shaders, `-animate true` to play
  the first clip a sixtieth of a second a frame) and prints `View.virtualShadowStats` and
  `View.cookStats`; `prismbench` has none of the three. `tools/scopemcp.py`, `scopestats.py` and
  `scopeshot.py` drive `swagscope.exe --mcp` (open a file, run `prism.view.frameStats`,
  `prism.view.virtualShadows`, `prism.animation.set`, grab the window): the only way found to
  measure a scene as the application draws it.
- Next: the work area holds the measures to move into `prismbench`: `drift.py` (still frames 50
  and 250 apart after 600 frames), `turnsplit.py` (edges and flat surfaces at a stop), `step.py`
  (the step of std.prism.gi.034), `rawstat.py` (64 consecutive frames without history).
- Done when: the list of the 44 rooms is in the repository (only their number is written today, and
  Canopy is not among the 59 archived views), and one command compares two builds on them for
  error, bias, noise, response and time per pass.
- Related: std.prism.validation.001, std.prism.gi.004, std.prism.validation.002

- Evidence: ArcadeGlow Vulkan Release at 640 by 376, with the same gather ray schedule. World-guided
  directions and a same-plane consensus for dark outliers reduce the share of wall pixels more than
  eight levels too dark in the ten frames after a 22-degree pan from 2.43 to 2.13 %. Guiding alone
  measures 2.32 %. On the two lateral paths, the same threshold over the first twelve frames of
  visibility near the pillars goes from 4.74 to 4.31 % and from 6.18 to 5.51 %. The consensus lowers
  the strong bright outliers on those paths relative to guiding alone. Blending the world probe
  estimate in the material lowers the dark rate further after the pan and raises bright outliers
  during lateral motion. An opposing pair of taps is less reliable than three agreeing taps on the
  same plane on the return path.

### std.prism.gi.043 — Bring the best of current real-time global illumination to Prism

- Tags: #optim #design #gpu #rendering #3d
- Evidence: a study of published systems (December 2026) gives these costs for diffuse indirect light.
  No source gives a time on an Intel Arc. The Xbox Series S is the nearest machine.
  - A world cache shaded apart from the rays: 2.11 ms on Series S at 900p.
  - Surfels: 2.5 ms on Series X at 1440p.
  - Probes with a far field: 5.22 ms on Series S at 900p.
  - Screen probes with a surface cache: 4 ms at their high level and 8 ms at their highest on
    consoles at 1080p, with reflections and fog.
- Evidence: the systems under 3 ms share three rules. They do not shade inside the gather ray, they
  bound the length of the rays, and they trace about a quarter of a ray per pixel or less. Prism
  follows the third rule only.
- Order, by expected gain against cost, with the entry that holds each item:
  1. One lasting world cache of light, shaded apart from the rays within a budget:
     std.prism.gi.029.
  2. Cheaper rays on Xe: opaque first, no shared memory around ray queries: std.prism.gi.025, 125.
  3. A fixed ray budget, spent where the history is short or the light changes: std.prism.gi.033, 119, 120.
  4. A directional result read with the normal of the pixel, and short contacts: std.prism.gi.036.
  5. Noise made for the filter that follows it (FAST): no entry yet, test it in `sampleNoise`.
  6. A directional far field that ends the gather rays after a few meters. It can leak light into
     sealed rooms, so check `sky-sealed` first.
  7. Reservoirs of light samples per cache cell, after item 1: std.prism.gi.004.
  8. One probe cascade per frame: std.prism.gi.031, 118.
- Evidence: not retained: ReSTIR GI per pixel with a full denoiser, surfels, radiance cascades and
  distance field tracing. Each costs more than the budget of a small GPU or needs over 200 MB.
- Evidence: several of these presentations were read through extracts only. Measure a constant before
  using it.
- Sources: [World cache](https://www.advances.realtimerendering.com/s2025/content/SOUSA_SIGGRAPH_2025_Final.pdf),
  [Surfels](https://advances.realtimerendering.com/s2024/content/EA-GIBS2/Apers_Advances-s2024_Shipping-Dynamic-GI.pdf),
  [GI-1.0](https://ar5iv.labs.arxiv.org/html/2310.19855),
  [SHaRC](https://github.com/NVIDIA-RTX/SHARC/blob/main/docs/Integration.md),
  [kajiya](https://github.com/EmbarkStudios/kajiya/blob/main/docs/gi-overview.md),
  [FAST](https://media.contentapi.ea.com/content/dam/ea/seed/presentations/seed-id3-2024-spatio-temporal-sampling-paper.pdf),
  [Intel ray tracing guide](https://www.intel.com/content/www/us/en/developer/articles/guide/real-time-ray-tracing-in-games.html).
- Done when: the diffuse indirect light takes at most 4 ms at 960x720 on the Arc, and each item above is
  in Prism or rejected with its measure.
- Related: std.prism.gi.004

### std.prism.gi.044 — Fix the defects a reading audit found in the indirect light

- Tags: #bug #gpu #rendering #3d
- Evidence: five readers went through the shaders of the gather, its history, the probes and the
  emissive lighting, and a second reader checked each finding against the code. All 24 were
  confirmed by reading. Runtime results are recorded next to the corresponding findings.
- Leads, gather placement and trace:
  - `traceTriangleLight` normalized a zero edge when every vertex was at or under the receiver's
    horizon. In Vulkan Release on an RTX 4050 Laptop GPU, the integral returned NaN for both a
    triangle under the horizon and a coplanar one. Both now return zero, and `traceMeshIrradiance`
    rejects invalid weights before adding them to the resampling sum. The regression also covers
    an edge clipped at the receiver and a lit triangle above the horizon. See std.prism.gi.029 for
    the separate report of a missing emissive bounce in Cove.
  - `gatherprobe.glsl:13` and `:44`, `temporal.comp:182`: the plane distances of `planeSupport`,
    `probeSupport` and `gatherNeighborhood` use the normal-mapped G-buffer normal
    (`forward.frag:244`). On a mapped or smooth-shaded wall, points of the same plane reject each
    other from a tilt of 9 to 15 degrees: no sector history, no neighbour tile, and pixels given
    to the probes times the occlusion. Publish a geometric normal from the depth with each
    receiver and use it for the distances only.
  - `gatherprobe.glsl:47`: the radial weight of `probeSupport` is in world footprints while the
    receivers are spaced in pixels; at 75 degrees of incidence the old sectors keep 15 % in
    place of 50 %, and the vertical neighbours of `gatherfilter` weigh nothing. Measure the
    offset across the view ray.
  - `gatherplace.comp:127` and `:182`: a tile that keeps one receiver duplicates it, and the copy
    never matches its own sector history: half the rays of such tiles leave the history.
  - `gatherClaim` stamped every claimed cell as refreshed before admitting it to the queue. At
    1869 × 1100 in Vulkan Release on an RTX 4050 Laptop GPU, Sponza attempted 34,530 to 39,572
    claims in each of 84 measured frames against 32,768 slots. A refused claim now restores its
    old timestamp. The regression fills all but one slot and checks the admitted cell and the
    cell immediately after it.
  - `gatherScreenTrace` now initializes `diffuseTransmission` to zero when it returns a hit from
    the reflectance buffer. A Vulkan Release dispatch on the RTX 4050 Laptop GPU verified the
    accepted hit and its zero transmission. This path supplies the software gather and frames
    without a hardware acceleration structure.
- Leads, history (`temporal.comp`):
  - `:122` and `:400`: the gather and occlusion histories are read with the linear sampler at the
    jitter-shifted position every frame, with a depth test only: a recursive blur of 5 to 7
    pixels over 200 frames that crosses creases.
  - `:415`: in a still view a silhouette pixel loses its history once per jitter cycle (support
    of 0.25 or more), and the reset spreads into the surface.
  - `:503`: the share of the kernel on the surface divides the history length, so creases,
    silhouettes and thin parts never reach the long history.
- Leads, probes:
  - `probes.glsl:589`: the lookup goes black at full coverage when the probes that keep weight
    hold under 10 to 20 % of the cell. A candidate for the dark stains.
  - `probes.glsl:536`: the Chebyshev weight switches within less than the noise of the stored
    mean distance.
  - `probetrace.comp:158`: with the emissive pass on, each probe hit lights itself with one
    unbounded area sample.
  - `probeupdate.comp:188`: after a lighting edit the old light leaves the probes as 0.3/n.
- Leads, emissive reservoirs:
  - `restir.comp:543`: the spatial reuse counts empty, shadowed neighbour reservoirs in M: a
    dark, noisy fringe on the lit side of each shadow.
  - `restir.comp:412`: the luminance bound of the filter erases the history when the taps of the
    frame are dark, and is one deviation whatever the tap count.
  - `restir.comp:336`: in a still view the filter and the temporal reuse read the history of the
    same pixel only, so the jitter restarts the history of edge pixels.
  - `restir.swg:55`: the shadow rays of the emissive pass stop at clear panes while the gather
    drops the emission it finds behind them.
  - `raytrace.glsl:1127`: a shading normal that faces away from the eye zeroes the whole emitter
    light, diffuse included.
- Next: start with the NaN guard and the geometric normal for the plane distances, which touch
  the most pixels, and measure each on the 44 rooms with `drift.py` and the stop error
  (std.prism.gi.042) before keeping it.
- Done when: each lead is fixed with its measure or rejected with it.
- Related: std.prism.gi.029, std.prism.gi.034, std.prism.gi.042

### std.prism.gi.045 — Skip the emissive lighting where emitters do not matter

- Tags: #optim #gpu #rendering #3d
- Evidence: the emissive ReSTIR runs as soon as a surface emits (`renderer.lighting.swg`), at full
  render resolution, with a camera ray for metals and materials the G-buffer does not cover. On the
  Bistro at noon it costs 12.1 ms of samples and 2.5 ms of filtering, though the sun and the
  exposure probably make the garlands negligible (not checked in the debug view).
- Next: measure the share of the emissive term in the final image at noon, then skip the effect,
  or the tiles, whose emitted power at the frame's exposure falls under a threshold (a grid of
  the emitters' reach per tile), and offer a half-resolution mode. Separate sample, shade and
  filter kernels alone gave no repeatable frame-time gain in fixed-scale Bistro captures.
- Done when: the Bistro at noon spends under 2 ms on emissive lighting with no visible change, and
  the same scene at night keeps its garlands.
- Related: std.prism.gi.023

### std.prism.gi.047 — Preserve settled probe data when changing the ray budget

- Tags: #bug #optim #gpu #3d
- Evidence: `ProbeVolume.needsLayout` treats `rayBudget` as a layout field.
  Changing only the budget makes `GlobalIllumination.prepare` release
  the probe maps, relocation data, schedule, cache and pipelines. The
  cap affects scheduling and the capacity of the ray-result buffer.
- Next: change the budget on a settled volume and compare resource
  handles and atlases. Reuse the current ray buffer when it fits, and
  replace only the ray scratch resources when capacity must grow.
- Done when: a budget-only change respects the new dispatch cap while
  retaining probe lighting, positions and scheduling progress.
- Related: std.prism.gi.001, std.prism.gi.033

### std.prism.gi.050 — Ignore fully masked surfaces when focusing the probe grid

- Tags: #bug #rendering #3d
- Next: factor-only and vertex-alpha holes are rejected by the CPU
  rays. Compare a masked card whose texture alone cuts it out against
  a focus signal from the rendered depth, without a synchronous readback.
- Done when: a fully clipped quad does not change the focus or fine
  cascade placement and visible masked surfaces still contribute.
- Related: std.prism.gi.031

### std.prism.gi.099 — Keep radiance cache samples on compatible surfaces

- Tags: #bug #gpu #rendering #3d
- Evidence: the optional cache pools outgoing radiance from
  probe hits and traced reflection hits by half-meter position
  cell alone. Probe tracing then uses a cache hit as local
  incident light. A shaded face can inherit the outgoing
  radiance of a brightly lit face on the opposite side of an
  opaque partition in the same cell.
- Next: place a thin opaque divider within one cell, illuminate
  only one side and compare cache-on and cache-off results
  and a divider aligned to a cell boundary. Check surface
  compatibility and distinguish reusable diffuse incident
  light from view-dependent outgoing estimates.
- Done when: the divider blocks the cached light, nearby
  compatible receivers still reuse samples and the result
  stays stable as the divider crosses a cell boundary.
- Related: std.prism.gi.004, std.prism.gi.030

### std.prism.gi.100 — Keep reduced ReSTIR upsampling within material boundaries

- Tags: #bug #gpu #rendering #3d
- Evidence: the reduced emissive grid stores light after applying
  the coarse receiver's material response. Its forward upsample
  blends four taps after checking only distance. Coplanar red and
  green materials can borrow each other's color despite receiving
  the same light.
- Next: light adjacent red and green matte panels with one white
  emitter. Compare full resolution with a cap that halves the
  grid. Reapply the fine receiver's response or retain enough
  surface information to reject incompatible taps.
- Done when: the reduced grid preserves color and normal seams
  while uniform receivers still interpolate smoothly.
- Related: std.prism.gi.006, std.prism.gi.023

### std.prism.gi.101 — Preserve stationary ReSTIR reuse on a reduced grid

- Tags: #bug #gpu #rendering #3d
- Evidence: reduced ReSTIR reconstructs the receiver at the
  nearest full-resolution G-buffer sample. The history snap
  compares that sample's projection with the ideal reduced cell
  center. The sample offset can exceed the stationarity threshold
  at a fixed camera, and jitter can send a reservoir lookup into
  a neighboring cell.
- Next: hold the camera on a lit plane with a sharp shadow edge
  and force a 2:1 raster-to-grid ratio. Track selected history
  cells and filter weights across the jitter sequence. Account
  for the exact raster sample used for reconstruction.
- Done when: a still receiver retains stable history across
  jitter phases and moving receivers still reproject correctly.
- Related: std.prism.gi.023, std.prism.gi.100

### std.prism.gi.102 — Release sparse ReSTIR history when the light becomes black

- Tags: #bug #gpu #rendering #3d
- Evidence: the sparse color-change check skips signals at zero
  luminance. The luminance clamp still needs four taps, so a
  corner with one sample every other frame can keep a bright
  history after all of its current samples go black. At the
  mature 32-sample limit it retains about half its original
  light after 44 displayed frames.
- Next: let the camera settle on a rough receiver, then move an
  off-camera opaque blocker between it and the emitter. Compare
  corner and interior pixels and keep a control with intermittently
  dark stochastic samples.
- Done when: a persistent loss of light releases sparse history
  promptly without reacting to isolated dark samples.
- Related: std.prism.gi.023, std.prism.gi.044

### std.prism.gi.104 — Sample thin receivers across reduced ReSTIR grid phases

- Tags: #bug #gpu #rendering #3d
- Evidence: a grid at half width and height selects the same
  odd raster coordinates in every frame of a fixed view without
  jitter. A one-pixel bar on an even column can be absent from
  every ReSTIR sample. The forward pass then rejects the deeper
  background taps and adds no emissive light to the bar.
- Next: compare identical bars moved by one raster column at
  a 2:1 ratio, with a farther background and no camera jitter.
  Vary which native samples the grid covers or handle receivers
  that have no matching coarse sample.
- Done when: both alignments receive comparable emissive
  lighting without importing light from the background plane.
- Related: std.prism.gi.100, std.prism.gi.101

### std.prism.gi.107 — Validate transmitted targets in glossy-glass history

- Tags: #bug #rendering #3d
- Evidence: a reflected blend film supplies the history
  key and virtual hit position. The actual target is
  recorded only on paths without a film, even though its
  transmitted radiance is part of the composed signal.
  A moving bright object behind a fixed translucent film
  can leave the entire reflected history eligible for reuse.
- Next: reflect a moving bright panel through a fixed film
  of low opacity. Compare with the film removed and with
  the panel still. Validate changes in the transmitted
  contribution as well as the film.
- Done when: reflected movement discards stale transmitted
  light while stable layers retain compatible history.
- Related: std.prism.gi.024

### std.prism.gi.108 — Keep directional gather capacity for distinct faces in one cell

- Tags: #bug #gpu #rendering #3d
- Evidence: the world gather uses one spatial key per 24 cm
  cell and tries four entries. Incompatible fresh entries
  are preserved. A fifth surface with a different normal
  in that cell can repeatedly fail to publish while the
  other four continue refreshing.
- Next: supply five incompatible receiver directions in a
  single cell and measure cache hits by direction under
  repeated refresh. Preserve entries for compatible nearby
  normals across quantization boundaries while sharing
  writing capacity among different faces.
- Done when: every observed face can establish a guide and
  incompatible surfaces still keep separate histories.
- Related: std.prism.gi.029, std.prism.gi.099

### std.prism.gi.111 — Carry colored sky transmission into smooth probe reflections

- Tags: #bug #rendering #3d
- Evidence: a probe ray that reaches the sky through a thin
  sheet stores the tinted RGB and marks the direction open.
  The material shader uses that RGB for rough reflections,
  but at roughness up to 0.5 multiplies the prefiltered
  environment by the scalar open fraction. A white sky
  transmitted through a blue pane can therefore reappear
  white on a polished receiver.
- Next: use a white environment, a blue thin pane covering
  the reflected opening and an opaque metal receiver. Disable
  screen and traced reflections to isolate the probe fallback.
  Check both a smooth and rough lobe and a neutral-pane control.
- Done when: both reflection paths keep the transmitted tint
  while the smooth path preserves the environment's directional
  detail where the sky is clear.
- Related: std.prism.gi.024, std.prism.gi.037

### std.prism.gi.113 — Accumulate local probe bounces without subtracting rounded sky

- Tags: #bug #gpu #rendering #3d
- Evidence: `probeupdate.comp` reconstructs previous indirect
  light by subtracting the half-precision direct history from
  the half-precision total. Direct sky at 32,783 plus two
  units of local bounce rounds to 32,800, while the history
  rounds to 32,768. The second update sees 32 units of old
  bounce instead of two and writes part of the excess to Local.
- Next: run two identical updates on either side of a half
  rounding boundary below saturation. Store and blend the
  previous local bounce in its own range.
- Done when: the local layer holds the same weak bounce on both
  sides of the sky rounding threshold and still tracks real edits.
- Related: std.prism.gi.023

### std.prism.gi.117 — Keep traced placement tables within Vulkan storage ranges

- Tags: #bug #robustness #gpu #3d
- Evidence: `RayScene` binds ordered instances and top-level
  nodes as full-buffer storage descriptors. The 112-byte
  instance table alone exceeds a 128 MiB range at 1,198,373
  primitive placements, even if they all share one small
  mesh. The Vulkan descriptor helper checks buffer bounds and
  alignment before writing the full range.
- Next: inject a small storage range and cross it with repeated
  placements. Bound or page the instance and node tables and
  verify the lookups in both software and hardware tracing.
- Check: Sweep one below, at and above both the device instance limit and the 24-bit index capacity
  with injected limits. Include the 1,048,576 to 1,048,577 growth step where the native input
  allocation can double from 64 to 128 MiB. Track retired buffers and require explicit fallback
  before any index truncates.
- Done when: no trace binding exceeds the advertised range,
  and supported placements remain visible through the boundary
  in both traversal modes.

### std.prism.gi.121 — Distinguish parallel surfaces in the final gather cache

- Tags: #bug #gpu #rendering #3d
- Evidence: the surface cache groups hits by a world cell and
  quantized geometric and shading normals. Two nearby parallel
  sheets can have identical inputs to that lookup even when
  one sheet shadows the other. The cached irradiance from the
  lit sheet can then brighten the occluded receiver.
- Next: place two partially overlapping sheets with matching
  normals in one cell and illuminate only the upper one.
  Compare against uncached hits and a pair separated by a cell
  boundary. Check surface or plane compatibility at lookup.
- Done when: the two receivers retain their own irradiance
  in one cell and nearby samples on each sheet still reuse it.
- Related: std.prism.gi.034, std.prism.gi.099

### std.prism.gi.129 — Reproject glossy glass using its sampled reflection plane

- Tags: #bug #rendering #3d
- Evidence: a glossy glass ray reflects around its sampled
  microfacet normal, but temporal motion mirrors the recorded
  hit around the receiver's unsampled normal. At a 15-degree
  tilt, a central ray can get a laterally shifted virtual
  point and import neighboring history even on an axial dolly.
- Next: freeze a glossy sample on a flat pane reflecting a
  high-contrast edge, and dolly along the camera axis. Mirror
  its finite hit and sky direction consistently with the
  sampled plane and compare with a smooth pane.
- Done when: motion follows the sampled reflection without
  sliding along a stationary pane, and matching history
  still accumulates for both smooth and glossy finishes.

### std.prism.gi.133 — Refresh reflection history when a streamed proxy changes the hit

- Tags: #bug #rendering #3d #streaming
- Evidence: proxy publication advances the traced scene's
  geometry revision. The reflection edit age sees lights and
  environment only, while temporal acceptance follows the
  receiver's depth and motion. A stationary broad reflection
  can retain the old hit after an off-screen proxy changes
  what the traced rays see.
- Progress: hits on newly published proxies mark their contribution to the reflection
  history for each view. In a Vulkan software traversal test, the previous implementation
  kept the rough reflection blue with a 24-sample history after its rays saw a red proxy.
  With the publication mark it takes the new red radiance at one sample, while the
  neighboring blue reflection continues to 24 samples.
- Next: check withdrawal and silhouettes where the current ray now hits older geometry or
  the environment. Compare independent views that skip a publication and half-rate sampling.
- Done when: the history responds to a changed traced target
  and still accumulates on reflectors unaffected by the upload.
- Related: std.prism.gi.130

### std.prism.gi.137 — Accumulate transmission from multiple diffuse sheets in probe lighting

- Tags: #bug #rendering #3d
- Progress: both shadow traversals multiply diffuse sheet transmission
  along the ray. A recent-crossing table prevents triangles that share
  an edge from filtering the same crossing twice. An opaque blocker,
  or a sheet on a segment to an emitter, still stops the ray.
- Evidence: the Vulkan software and ray-query paths agree on individual
  sheets, both orders of two sheets, and two shared edges in one mesh.
  The combined tint is (0.16, 0.30, 0.09) in both orders, and the next
  unoccluded segment returns (1, 1, 1).
- Next: profile dense layers of filtered casters and exercise meshes
  with more than four interleaved shared-edge crossings.
- Done when: stacked sheets apply their combined transmission in
  either order, a single sheet keeps its current tint and an opaque
  blocker still stops all channels.
- Related: std.prism.gi.111, std.prism.shadows.001

### std.prism.gi.139 — Use the reconstructed hit when composing traced and screen reflections

- Tags: #bug #rendering #3d
- Evidence: the full-resolution compose suppresses SSR using the
  transmission marker of a raw traced cell. A reduced cell holds
  one selected receiver. Its marker can come from an adjacent
  surface whose ray passed through glass even when the current
  pixel's traced signal was reconstructed from compatible neighbors.
- Next: put two reflectors across one reduced cell, one reflecting
  through a tinted pane and the other reflecting a screen-visible
  pattern directly. Cycle the cell's sample phase and follow the
  transmission decision through reconstruction.
  First verify the active path in the current hybrid pipeline. Compare raw and reconstructed
  hit ownership at each phase. Retire this issue if the old suppression branch is gone and
  the paired-receiver test passes in both half and full resolution.
- Done when: the direct reflector retains its valid screen
  reflection in every phase and the glass path still suppresses
  an incompatible screen result.
- Related: std.prism.gi.133, std.prism.gi.138

### std.prism.gi.141 — Refresh glossy glass reflection history after a lighting edit

- Tags: #bug #rendering #3d
- Evidence: glossy glass history is gated by temporal continuity,
  camera cuts and geometry. It receives no light or environment edit
  age. After a sky intensity edit, old reflected radiance can remain
  inside the new neighborhood bounds and continue contributing.
- Progress: reflection age follows the bound environment. The glossy resolve starts from
  the new samples on the lighting edit and resumes reading its history on the next stable
  frame. A graph test checks both transitions after a change in environment intensity.
- Next: measure raw and resolved radiance through a fixed glossy pane against a fresh
  history on a native GPU.
- Done when: glass follows the new illumination promptly while
  unchanged illumination retains temporal convergence.
- Related: std.prism.gi.129

### std.prism.gi.143 — Reduce transparent metal reflection history when the view changes

- Tags: #bug #rendering #3d
- Evidence: the short-range reflection of a transparent conductor
  samples a view-dependent GGX lobe. Its history tests receiver
  identity, depth and signal type but omits the change in viewing
  direction. A nearby emissive highlight can linger after the center
  ray no longer sees it if neighboring samples keep its old peak valid.
- Next: move a camera along a stationary smooth metallic sheet
  reflecting a narrow nearby emitter. Measure raw and filtered
  radiance as the lobe leaves the emitter and compare with a
  stationary camera and a diffuse transparent receiver.
- Done when: reflected history shortens as the lobe changes and
  diffuse visibility keeps valid receiver-space history.
- Related: std.prism.gi.132, std.prism.gi.138

### std.prism.gi.146 — Cache probe hits before filtering the ray through glass

- Tags: #bug #gpu #rendering #3d
- Evidence: the probe cache used to store the ray's tinted RGB at the surface hit, letting
  a clear ray reuse the color of another ray's path. With two probes observing one white
  patch, the shared cell's green-to-red ratio rose from 0.562 to 0.9997 across 128 software
  rays. The deferred trace in the CPU shader device produced the same sums. The filtered
  ray kept transmission of 1, 0.125 and 0.25 across its channels.
- Progress: the cache pass observes local hit radiance first and applies the first-leg
  pane transmission to the result used by the probe blend. Deferred lighting contributes
  before either step. The extra ray storage costs 16 bytes per ray with the optional cache;
  the trace writes it only for scenes that can cross panes.
- Done when: the clear ray keeps the patch's local color and
  the ray through glass applies its path's tint once.
- Related: std.prism.gi.099

### std.prism.gi.148 — Use live view textures at traced material hits

- Tags: #bug #gpu #rendering #3d
- Evidence: a named view's material table held its sampled output bindings. Traced hits
  read a separate table, so a monitor's reflection kept the authored texture.
- Progress: traced base color and emission read live bindings from the current view's material
  table with the raster mapping and sRGB decoding. The graph declares the sampled inputs on both
  queues. On Vulkan, the bound mirror followed its producer from RGB (153, 18, 26) to (18, 153, 26)
  with screen-space reflections disabled. The baseline mirror and the unbound observer both
  returned the authored white.
- Next: repeat the probe graph on a device with a distinct compute queue and check animated feed
  history on glossy glass. Traced alpha coverage still follows the authored material.
- Done when: traced hits sample the correct producer frame
  and an unbound view keeps its original material.
- Related: std.prism.gi.130

### std.prism.gi.149 — Settle the probes within a few frames of a camera cut

- Tags: #bug #rendering #3d
- Evidence: in Bistro by day, a cut from the street of the `Parcours streaming` camera to the
  `Bistro - Scooter` view leaves the image too bright, then darkens it over more than 120 frames.
  The mean excess is 18 codes of 255 after 20 frames, 8.6 after 60, 3.2 after 120 and 0.4 after
  200. The excess lies on the windows, under the awnings and on contacts. It is not grain.
- Evidence: without `globalIllumination` the excess is 0.3 code. Without the gather it is 9.5
  codes and fades as slowly, so the probes carry it. A `hysteresis` of 0.97 gives 13.5, 6.7 and 2.7.
  A `rayBudget` of 524288 is worse: 35 codes for 120 frames.
- Evidence: a load shows the same. Under the Cycles rig, Bistro at High differs from Cycles by 4.9 to
  8.5 codes when 150 frames follow the last streamed page, and by 4.03 to 4.13 after 700. The excess of
  low frequencies falls from 0.22 to 0.52 stops to 0.10: most of it was light the probes traced while
  the scene was incomplete. A comparison with Cycles needs those 700 frames.
- Next: after such a cut, count per frame the fresh, placed and warm probes of each cascade and the
  changes of grid spacing, beside the coverage at the windows. Tell probes that arrive late from
  probes that start too bright, then fix that one.
- Done when: the same cut stays within 2 codes of the settled view after 20 frames, with no more noise
  at rest and an equal probe trace time.
- Related: std.prism.gi.008, std.prism.gi.001

### std.prism.gi.150 — Recover the light of a wall after a turn that the motion stabilization lost

- Tags: #bug #investigate #rendering #3d
- Evidence: the camera-motion regression (`finalgather.motion.swg`, ArcadeGlow, ten frames after a
  22-degree turn, RTX 4050) measured 1.01 % of the wall pixels more than eight levels too dark and
  5.1 % more than five too bright at `ff680fc4fd`, then 2.24 and 5.9 % at `34e28fe0a3`, the next
  change of Prism. It now measures 1.67 and 7.6 %, and its bounds were raised from 1.7 and 8 to 2.1
  and 9 because runs spread across them.
- Evidence: at 1640x964 the dark share is unchanged, 0.82 against 0.77 %, and the bright one doubled,
  8.3 against 4.0 %. Part of the difference at the 640x376 of the test is the full-rate signal that
  `MinSignalEdge` now gives small frames: at half rate the dark share is 1.40 %.
- Evidence: in `34e28fe0a3`, putting back `temporal.comp`, `taa.comp`, `finalgather.comp`,
  `probes.glsl` or the settings alone changes nothing; putting back ray tracing with the probe trace
  takes the dark share from 2.24 to 1.95 %.
- Next: at 1640x964, find which change made the bright share double, starting from the probe light
  kept for moving receivers, then lower both bounds.
- Done when: the bright share at 1640x964 is back near 4 % with the settled image as stable as now.
- Related: std.prism.gi.042

### std.prism.gi.151 — Bring the cost of indirect light at High to that of the reference engine

- Tags: #optim #gpu #rendering #3d
- Evidence: Bistro, 1328x747, Arc of the Core Ultra 9 185H, seconds 9 to 15 of the `Parcours` camera,
  same sun and sky, bloom, automatic exposure, fog and contact shadows off in both engines, three
  alternated runs. Prism High presents a frame every 56 to 70 ms; the reference engine
  at its high level every 29 to 35 ms in software and 34 ms in hardware, and at its highest 48 and 58 ms.
- Evidence: median GPU times in milliseconds. Prism gathers in 18.4 to 21.8 and updates its probes in
  6.8 to 10.2; the reference gathers in 4.6 to 5.6, its radiance cache included, and lights its surface cache
  in 1.0 to 1.2. Reflections are close: 8.5 to 9.1 against 6.8 to 8.9. The forward pass takes 9.0 to
  10.5; the base pass, the deferred lighting and the shadow projection of the reference take about 5.
- Evidence: the reflections of Prism High have the cost of the high level of the reference, half resolution and three
  samples, but its gather has that of the highest. Prism places four probes per tile of 16 pixels, about 16,100,
  with 16 to 24 rays each: 260,000 to 390,000 rays. The high level of the reference places one probe per tile of 32 pixels,
  about 1,000 and its adaptive ones, with 64 rays each: 65,000 rays and more. Its highest places one per
  tile of 16 pixels.
- Evidence: a probe that moves on screen now traces one packet of 8 rays instead of 2 or 3, two where
  a surface just appeared, and the filter shares the rays of its eight neighbors. Prism bench, 1280x720,
  before and after, median of the moving frames: 9.3 to 4.9 ms turning in Sponza, 5.5 to 3.7 travelling
  in it, 8.5 to 6.5 turning in Bistro, 11.1 to 6.1 on its `Parcours`. The error of a moving frame against
  its settled one changes by +2.5, +1.5, -1 and -1.5 %. Against Cycles, Bistro after 700 frames goes
  from 4.13 to 4.05 and Sponza from 5.695 to 5.700.
- Evidence: with one packet and the former filter, the error in motion rises by 23 % in Sponza. The
  history of the probes themselves is worth nothing there: without it the image is the same.
- Evidence: the world probes spend half their ray budget at rest, but each step of the grid gave a moving
  camera the full one, although the grid keeps most of its probes. They now spend a quarter while it moves.
  On `Parcours`, the median probe trace goes from 4.0 to 1.9 ms with an equal image in motion, and in Sponza
  from 3.1 to 2.7. The slowest frames keep their 6 ms: those that change the spacing of a cascade.
- Next: at High, trace fewer probes a frame and let the filter and the history share them.
  Compare against Cycles after 700 frames, and in motion on
  the same six seconds. Then end the rays of the gather in the world probes past a short distance.
- Done when: the gather and the probes of High take half as long on these six seconds, with an equal
  error against Cycles and no more noise in motion.
- Related: std.prism.gi.149

### std.prism.gi.152 — Keep newly visible surfaces as bright as settled ones during a turn

- Tags: #bug #rendering #3d
- Evidence: Sponza upper gallery, eye (-12, 6.3, 5), yaw 345 turning by -1.5 degrees a frame (also
  285 by +1.5), pitch 0, field of view 55, 1344x1184, render scale 0.5, High, `solar-hour 12`, Arc iGPU.
  Before spatial reconstruction the moving frames averaged 0.78 and 0.17 codes of 255 darker
  than the same poses at rest.
- Evidence: the first packet of a newly visible tile can dominate the upscaler history throughout
  a turn. Reducing the initial reconstruction weight alone leaves rectangular patches. Relying on
  the probe volume for longer than four frames darkens the vaults and the floor.
- Evidence: `salon-cove.glb`, camera 0, High, GI on, 960x540 at half scale, 64 warmup frames,
  32 frames turning by +1 degree each. On the left wall (x 30..179, y 160..409), frames 22, 23,
  30 and 31 used to average 4.6 codes darker than the same poses after 64 still frames.
  Interleaving the spatial taps and fading in the first sample bring the bias to +0.26 codes.
  At frame 30 the maximum contrast between columns 16 pixels apart drops from 6.13 to 0.83.
  The narrower strip under the cornice still shows patches in frames 6 and 7, where an
  adjacent column interrupts the plane used to borrow light.
- Evidence: over the two Sponza turns the mean absolute error drops from 3.21 to 3.05 codes.
  The mean of the GPU medians rises from 25.12 to 27.45 ms, including 3.99 to 4.39 ms for
  the screen probe passes. Repeat under stable load before attributing the full difference
  to the gather. The ten fixture paths average 5.77 ms in both versions.
- Evidence: on the same turn in `hall-pin.glb`, a rare hit on a small ceiling emitter lit
  an entire tile. Sampling the emitters explicitly reduces the mean absolute error in the
  leftmost 160 columns at frame 31 from 32.96 to 3.86 codes against the pose after 80 still frames.
- Local check only: on the Bistro exterior, Scooter camera at noon, same turn and resolution,
  red spots move across the leftmost 120 columns in both versions. Check the masonry at frames
  22 and 23 and the dark door at frames 30 and 31. The source remains unknown.
- Evidence: `duo-split.glb` and `dye-honey.glb`, camera 0, High, GI on, 960x540 at half
  scale, environment intensity 0, exposure 1. After 64 warmup and 12 still frames turn by
  +1 degree per frame. At frame 30 a bright rectangle enters on the left pillar. In x 1..11,
  y 190..217 the mean luminance exceeds the same pose after 64 still frames by 16.3 and
  11.6 codes of 255 respectively on `6545c5d1a5`, versus 17.0 and 12.0 on `5f7e38db83`.
  Immediately below it (y 222..249) the errors are +0.1 and -4.2 on `6545c5d1a5`.
- Evidence: same turn at exposure 6 on `uplink-gold.glb`. Vertical stripes cross the left
  wall at frames 22 and 23 in both versions. Average each column over y 180..319, then
  compare it to the mean of its neighbors 16 pixels to either side. Over x 24..91 the
  mean absolute difference at frame 22 is 1.38 codes in motion and 0.37 at rest on
  `6545c5d1a5`. The pattern is fainter on `relay-silver.glb` (0.75 and 0.51).
- At the entering edge, half the taps can fall outside the view and the other half across
  the pillar. Disabling screen diffuse alone brings the Duo Split rectangle to +0.25 codes,
  but raises the Uplink Gold frame error. Reorienting the existing four taps along the edge
  keeps two on the pillar. With the BT.709 weights of `finalgather.motion.swg`, the signed
  pillar errors change from +16.42 to -2.07 and +11.28 to -0.10. The wall contrast changes
  from 1.41 to 0.53 and 0.90 to 0.34 respectively. Some shading remains on the moving walls.
- Local check only: Bistro exterior at noon, Scooter, same turn and a lateral move of
  0.006 camera distances per frame. With deferred meshes the foliage on the right at travel
  frame 31 differs in shape from the settled pose. Mean error across both paths rose from
  7.30 to 8.58. With geometry loaded up front and textures streamed, it fell from 7.05 to
  6.71. Check mesh residency and detail changes on entry before attributing the difference
  to the gather. Both runs reported eight quiet frames before warmup.
- Regression: `shade-cool.glb`, camera 0, High, GI on, 960x540 at half scale, environment
  intensity 0, exposure 1. After 64 warmup and 12 still frames move right by 0.006 camera
  distances per frame. A bright patch enters at the upper right. In x 880..943, y 0..63
  the mean signed luminance error against each pose after 64 still frames (frames 6, 7,
  14, 15, 22, 23, 30, 31) rose from +2.61 on `6545c5d1a5` to +6.48 on `887513bce1`.
  Reversing the run order gave +2.48 and +7.30. At the top edge only one end of the long
  kernel fits. Retaining the compact grid until both ends fit brings the mean to +2.82.
- Fast turns can still leave the compact grid without support. On `duo-blue.glb` turn
  1 degree per frame with the same warmup as above. At frame 30 compare the top of
  the entering pillar (x 0..8, y 6..25) with the same face 24 rows lower, subtracting
  the settled gradient. Disabling screen diffuse removes the dark rectangle. Keeping
  the tangent taps when motion exceeds the nearest grid offset reduces the step from
  7.32 to 0.81 BT.709 levels and from 9.74 to 0.73 on a second run.
- On `dye-dense.glb` use the Shade Cool travel above. At frame 23 the top 64 rows
  beside the pillar alternate between dark and bright columns. Changing the cubic
  history filter alone leaves the stripes. Balancing the weights of centered and
  off-center phases on smooth tracked surfaces during translation reduces the average
  deviation from the two adjacent columns (x 888..898) from 3.28 to 0.59 levels.
  The second run gives 3.44 and 0.39. The motion test checks both local contrasts.
- Check repeatability on Hall Pin. On one rotation the image at frame 31 after 80 still
  frames differed by 6.24 codes from the same pose revisited after 64 still frames. The
  latter had isolated bright patches. Repeating the run gave 0.94 codes, against 0.95
  before the corner changes. The cause of the outlying reference is unknown.
- On Vulkan Lavapipe, replay `periscope-silver.glb` camera 0 at High and half scale with the
  same 32-frame turn and nine loading frames. For x 40..99, y 448..539, the mean absolute
  error at poses 22, 23 and 30 falls from 3.99, 3.55 and 3.09 to 2.60, 2.75 and 2.94 levels.
  Allow the environment-lit probes to support a small lighting deficit at a newly exposed
  corner, using the existing diffuse lighting weight and keeping the gather history.
  Eight frames after stopping, the error is 1.59 levels versus 1.62 before. Without environment
  light, the two Uplink Gold stripe peaks stay below one and the Duo Blue three-pose entering
  edge averages 2.98 levels versus 3.02 before. On Light Well Oculus Travel the same three
  poses average 3.18 levels over the whole view versus 3.21 before, and the entering edge
  averages 1.11 versus 1.10. The upper right region at pose 30 rises from 1.78 to 2.12 levels.
- Next: compare the first four frames of each receiver with the settled pose on both sides of
  the column. Separate missing plane support from error already present in the borrowed light.
  Check the first eight frames after stopping on `forge-mirror.glb` as well.
- Done when: both turns retain the settled brightness without tile-shaped patches, at no more GPU
  time and no higher error against Cycles.
- Related: std.prism.gi.042, std.prism.gi.150, std.prism.gi.153

### std.prism.gi.153 — Decide what the adaptive final gather is worth against the probe volume

- Tags: #optim #design #validate #rendering #3d
- Evidence: at the view of std.prism.gi.152 the final gather costs about 3.3 ms of GPU
  and changes the settled image by 4 to 5 codes of 255 per pixel on average.
- Next: render that view and two other Sponza views with Cycles, and compare the settled and moving
  frames with and without the gather against it.
- Done when: High keeps the gather because it is measurably closer to Cycles, or a cheaper and
  steadier signal replaces it.
- Related: std.prism.gi.151, std.prism.gi.152

### std.prism.gi.154 — Close the indirect light missing from a lit white room

- Tags: #bug #investigate #conformance #rendering #3d
- Evidence: in the global illumination fixtures, the indirect light of the white box is 0.91 of
  Cycles after 15 frames and 0.92 after 120. The overcast sky fixture reaches 0.95 to 0.96, the
  sunlit one 0.94 to 0.95 and the colored box 0.98 to 1.
- Evidence: on Lavapipe at 256 × 144 with one probe cascade, the lit side of `thin-divider`
  reaches 0.655, 0.668 and 0.669 of Mitsuba's indirect energy after 16, 64 and 120 frames.
  The archived Prism revision `c1935dbe4e` reached 0.667 after 64 frames with the same rig.
  At 120 frames, fixing the probe spacing at 0.75 m or 0.5 m changes the ratio to 0.989 or
  1.021. The isolated side stays dark in both cases. Check automatic probe placement and
  coverage before increasing the warm-up or the bounce depth.
- Evidence: a candidate that prevents the only cascade from refining past the scene's
  coverage recovers an indirect ratio of 0.998 at 64 frames and reduces FLIP from 0.109 to
  0.050. A darker interior corner lowers SSIM from 0.945 to 0.932 and PSNR from 25.85 to
  22.94 dB. Inspect the corner before adopting this placement change.
- Evidence: on a reduced `salon-cove` Turn (256 × 144, one cascade, 16,384 rays per frame),
  the initial pair had different load counts (12 and 9 frames) and measured moving-to-settled
  luminance errors of 3.02 and 3.22 levels. The warm repeat loaded in 9 frames on each build
  and produced identical captures throughout the path.
- Progress: An automatic single cascade in a compact scene now refines to a spacing that
  retains scene coverage. The finer placement is used for scenes without mesh emitters.
  On Lavapipe at 256 × 144, Thin Divider's lit room reaches 0.956, 1.008 and 1.019
  of Mitsuba's indirect energy at 16, 64 and 120 frames. The 64-frame FLIP falls from
  0.109 to 0.033, SSIM rises from 0.945 to 0.947 and the isolated room stays dark.
  Sky Aperture's overcast radiance error falls from 0.303 to 0.143. Its signed
  energy bias moves from −11.5% to +14.2%. Color Bleed's response error falls from
  0.292 to 0.226. In Hall Pin's 35-capture turn, the existing focused placement
  keeps moving error near 3.55 levels at the High budget. At an explicit 16,384 rays
  per frame, the moving error is 3.76 levels on both versions. Both pairs pass the
  motion thresholds on Lavapipe.
- Next: measure the white box with a longer path depth and a finer surface cache separately, to
  tell a lost bounce from coarse cached light.
- Next: Sweep proxy error and probe spacing separately at fixed exposure. Record irradiance
  before albedo and energy per bounce at walls, corners and a narrow opening at frames 15 and
  120 and after convergence. Guard the colored, sunlit and overcast rooms against a global gain
  correction.
- Done when: the white box is within 3 % of Cycles with no leak through the thin divider fixture.

### std.prism.gi.155 — The camera-motion test sees a stripe over its bound on uplink-gold

- Tags: #bug #rendering #3d
- Evidence: release 0.1.1202 (base `f4f42ef77a`, Windows, RTX 4050), `tool.py tests integrations -bc release --test-file finalgather.motion.swg`:
  `uplink-gold wall has a local stripe of` 1.057, 1.072 and 1.095 levels in three runs, for a bound of 1. One of them also read
  `duo-amber corner changes by 4.04 levels in the turn`. The release was published with this failure, at the owner's word; the
  test is unchanged.
- Evidence: the Lavapipe 26.1.6 High Turn captured the same camera poses 22 and 23 with the archived
  GLB. The local stripe peaks were 1.968 and 1.119 on `c1935dbe4e`, and 0.600 and 0.254 on
  revision `ccf11d4382`. The archived replay captured both poses before timing out
  during the settled views, so its load count is unavailable. The RTX 4050 check is still open.
- Next: find the change that took the stripe past the bound, starting from the gather sampling of `bc3763a152` and `3c8504a532`.
- Done when: the test passes on this GPU in ten runs, with the same bounds.
- Related: std.prism.gi.150

### std.prism.gi.156 — Preserve directionality in imported baked irradiance

- Tags: #feature #rendering #3d #import
- Evidence: Treatment Station binds ten directional atlases to 1,068 placements, including
  12 recovered single-chart placements and 889 recovered multi-chart placements. Overview
  increases from 31 to 69 placements with lightmaps. The 4.26 replay matches the reference
  on 107,052 triangle corners after render-vertex UV conversion. The importer also checks
  the UV density stored in the mesh package before binding a regenerated multi-chart set.
- Next: verify the 139 remaining placements whose aggregate density includes generated LODs
  with absent mesh buffers. Resolve the three placements that lack matching editor mesh
  sources. Verify the directional response against the world-space normal.
- Done when: Treatment Station uses its authored atlas regions and a directional fixture agrees
  in raster and traced views when its normal varies.

### std.prism.gi.157 — Measure light traversal at secondary hits outside the camera

- Tags: #optim #memory #gpu #rendering #3d
- Evidence: Probes, gather misses and reflection hits query a world-space hierarchy of finite
  ranges. Directional sources always visit their list. Unbounded lights are exhaustive by
  default. The probe setting `unboundedLightSamples` caps those visits on non-fixed rays.
  A shader fixture evaluates 7 of 65 separate unbounded lamps per hit, plus the same finite
  lamp and directional as the exact query. Averaging 512 draws gives an error of -1.59 on a
  summed radiance of 195. Fixed probes and the gather and reflection passes stay exhaustive
  for unbounded lamps.
  A Vulkan fixture with 10,002 sources visits at most 17 lamp records at its sampled hits, agrees
  with exhaustive linear radiance, and uses 251,968 bytes for the index. The index is reused
  across camera and radiance changes, so measure rebuilds on range and placement edits.
- Next: Measure node and lamp visits, update cost, memory, cache hits and nonzero contributions
  for probe, gather and reflection passes separately on physical GPUs. Compare a world grid and
  wider local bounds under moving edits, varied density and different receiver distributions.
  Measure where the exhaustive path is cheaper and where unbounded sources dominate.
- Done when: At fixed local density, expanding the world keeps shading cost near the local
  workload. Compare frame percentiles and overlap costs, retaining exhaustive linear radiance
  in memory fallbacks and before any stochastic selection.
- Related: std.prism.gi.041, std.prism.gi.027, std.prism.shadows.017, std.prism.validation.029

### std.prism.gi.158 — Keep diffuse occlusion from darkening a path twice

- Tags: #investigate #gpu #rendering #3d
- Next: Render a white corner, thin divider, furniture feet and grass under a uniform sky,
  direct light alone and indirect light alone. Toggle material AO, GTAO, traced occlusion,
  contact shadows and probe visibility separately and in pairs. Inspect the weights in
  renderer/shaders/lighting.swg.
- Evidence: Gather coverage, fallback visibility and material occlusion enter through different
  branches of the diffuse composition.
- Evidence: with the overcast `sky-aperture` rig, one cascade, 256 × 144 and 64 frames, enabling
  GTAO lowers the probe-lit indirect ratio to Mitsuba from 0.8853 to 0.8829. At floor samples
  within 0.16 m of the walls the mean display luminance drops from 42.37 to 41.29 levels.
  Adding contact shadows gives the same sky-only capture pixel for pixel.
- Done when: Measure energy before and after each visibility term against traced controls. No
  contact shadow darkens the sky-only case and the same obstruction is counted once along a
  given path. Check silhouettes and screen exits for both opaque and blended surfaces.
- Related: std.prism.gi.018, std.prism.validation.030

### std.prism.gi.159 — Compare moving reflection handoffs with an exhaustive trace

- Tags: #test #investigate #gpu #rendering #3d
- Next: Move a red emitter across a roughness ramp from 0.25 to 0.55 and through overlapping
  captures. Record the screen, scene, placed cube and sky weights and radiance separately.
  Repeat behind glass and across a second interface with a streamed proxy update.
  Hold receiver, camera and emitter still in turn. Evict and restore a capture during motion.
  Measure HDR error before Fresnel, FLIP at fixed exposure, frames to remove 90% of a step
  change and residual energy after a cut. Compare history enabled and reset at matched seeds.
- Evidence: The hybrid path fades near both current and previous raster edges, and transfers
  screen rays to the scene across the roughness cutoff when scene rays cover it. Three colored
  captures keep continuous, normalized coverage where the second strongest identity changes.
  The half and full-resolution presets still have different ray and spatial sample counts.
  Scene rays reflected by opaque surfaces now retain two clear interfaces, as in the final
  gather. The [moving-pane fixture](../std/modules/prism/tests/cases/integration/tracedreflections.panes.swg)
  moves the farther pane into and out of the reflection of an offscreen emitter. On lavapipe,
  the mean green output of a five-by-five patch is 243.68, 146.76, then 245.76 on an 8-bit
  scale. The previous trace returned 245.76 with the farther pane in place.
- Progress: Hybrid screen hits now fade to the scene when their reconstructed point is one
  to two projected pixels off the ray. In four frames of moving red bars against a blue wall,
  excess linear red above the silhouettes dropped 77% in the mirror and 86% on the polished
  floor at 640 × 360, relative to full scene tracing. The [silhouette test](../std/modules/prism/tests/cases/integration/tracedreflections.swg)
  checks that the reflected bar retains its color and does not extend into the blue wall.
  Median combined screen and scene tracing on lavapipe was 41.9 to 40.6 ms for the 640 × 360
  mirror and 184.5 to 186.4 ms for the 1280 × 720 polished floor (16 timed frames per version).
- The screen-space resolve now shortens history based on the reflected geometry's
  motion relative to the projected reflection footprint. In four matched 640 × 360 poses of the
  moving-bar replay at half reflection resolution with TAA disabled, mean absolute linear-luminance error
  in the mirror crop fell from 0.72 to 0.42 percentage points against the same poses after
  convergence. The stationary replay, the camera-pan control and the moving replay on a rougher
  floor kept identical output. The [Vulkan test](../std/modules/prism/tests/cases/integration/screenspace.swg)
  checks that the history receives reactive hits when the emitter moves and retains its behavior
  when only the camera pans.
- The temporal filter reads each hit distance once and skips the wide Gaussian for a
  narrow lobe. At 960 × 540 on Vulkan lavapipe, the moving mirror's median resolve time was
  10.82 to 11.08 ms, the temporal pass was 54.04 to 48.73 ms and the full frame was 139.52 to
  131.83 ms. The stationary mirror's full frame measured 138.64 to 136.24 ms, and the moving
  scene on the rougher floor measured 200.42 to 198.53 ms. Each comparison used 48 frames per
  variant in counterbalanced runs following warm-up.
- Done when: Check constant-radiance closure and edge continuity against a full trace. Report
  hits, rays per pixel, history rejection and recovery. No missing or doubled highlight at the
  screen boundary, capture handoff or roughness fade.
- Related: std.prism.gi.024, std.prism.gi.139, std.prism.gi.141

### std.prism.gi.160 — Check moving shadow and reflection sources during irradiance residency changes

- Tags: #test #validate #gpu #rendering #3d
- Next: Add a moving blocker while the keyed shadow channels and local reflection cubes
  change residency. Cross a baked-volume boundary and change the strongest pair of captures.
- Evidence: The [binding contract](../std/modules/prism/help/04-atmospheric-lighting.md#attach-an-irradiance-atlas)
  permits independent residency of directional and shadow textures. The functional fixture
  covers atlas-to-volume fallback and restoration of atlas, directional and keyed shadow data.
  The [functional fixture](../std/modules/prism/tests/cases/functional/authoredlighting.swg)
  evicts and restores a capture while a keyed shadow map leaves and re-enters residency. The
  [Vulkan capture fixture](../std/modules/prism/tests/cases/integration/reflectioncaptures.streaming.swg)
  lowers the cubemap budget from 144 to 120 and then zero bytes, and raises it to 144. The overlap
  changes from red and green to red to the environment, then matches its initial color. The
  multi-level cube keeps all its mips together during restoration.
- Done when: The moving shadows and reflection handoff remain coherent with the diffuse
  precedence across atlas islands. Log texture residency, mip changes, linear radiance jumps
  and fallback duration with a fully resident control.
- Related: std.prism.gi.156, std.prism.gi.007, std.prism.gi.159

### std.prism.gi.161 — Refit the software ray hierarchy for sparse placement changes

- Tags: #optim #gpu #rendering #3d
- Evidence: RayScene.place skips stable revisions but scans world slots after a revision. One
  changed primitive placement can rebuild the entire top-level BVH and reorder every record.
- Progress: Byte-identical placement bounds preserve the software hierarchy and leaf order.
  Rotating one symmetric cube among 1,000,000 placements reduced median CPU placement preparation
  from 498 to 89 ms and p95 from 614 to 112 ms in Release, avoiding 17.5 MiB of hierarchy uploads.
- Progress: With the same live set, changing at most one sixteenth of the boxes can refit the
  hierarchy and upload only changed nodes. A refit whose surface-area cost rises more than 40%
  above its last full build triggers a rebuild. A fixture translating one cube among 1,000,000
  placements measured 477 to 92 ms median and 623 to 125 ms p95, and at most 640 bytes of node
  updates. A Vulkan regression compares the complete uploaded hierarchy after several refits.
- Progress: A reverse leaf-order index keeps sparse instance edits in their existing GPU rows.
  The one-cube translation now uploads 112 instance bytes instead of 106.8 MiB at 1,000,000
  placements. The index takes 3.8 MiB. Three paired Release runs put median placement preparation
  at 107 ms before and 72 ms after. Dense changes still coalesce into one whole-table upload,
  and a baked-irradiance edit only updates its own table.
- Progress: A refit of at most 64 moved boxes visits only their leaves and shared ancestors.
  The one-cube translation visited 20 of 573,695 nodes at 1,000,000 placements, using a 2.2 MiB
  index of subtree ranges. Median placement preparation was 58 ms in Release; finding the moved
  boxes still scans the placements. Larger refits retain the bottom-up pass over all nodes.
- Progress: A bounded world-journal batch updates placement ranges directly when the live set,
  world lifetime and placement layout still match. Nonblended scenes with no traced emitters or
  baked bindings can keep this path through isolated transforms. Singular or newly traced slots,
  reused handles, a new world and lost journal history take the full scan. The one-cube move among
  1,000,000 placements took about 1 µs median in the placement microbenchmark, before shading or
  GPU work. One 32-bit range start per tracked world slot permits the lookup.
- Progress: An opaque receiver can move without rebuilding static mesh-light proposals.
  Changing the scene bounds recomputes emitter sparsity. With one fixed mesh emitter among 1,000,000 placements, receiver translation took
  57.6 ms before and 1.04 µs after in the CPU placement benchmark (median of three Release runs).
  Vulkan readback verifies that the light table and the updated hierarchy stay consistent.
- Progress: A transform with fixed baked bindings uses the journal path. If refitting requires a
  reorder, the binding indices follow their leaves. An independent binding revision preserves the
  full rebuild for binding edits. For one translated instance with one baked binding among
  1,000,000 placements, median CPU placement time fell from 57.6 ms to 1.03 µs in three Release
  runs. The Vulkan refit proof also reads back the binding table.
- Progress: A moved emitter updates its existing triangle proposals, rebuilding their weights while
  retaining proposal identities. The area reference still invalidates reservoirs after scaling.
  A mesh light translated among 1,000,000 placements took 59.5 ms before and 1.55 µs after in the
  CPU placement benchmark (median of three Release runs). Vulkan readback verifies the changed
  light rows.
- Next: Extend direct updates to changing baked bindings. Compare 1%, 10% and 100% motion with
  traversal cost on physical adapters.
- Done when: A single rigid edit on fixed topology avoids a full scan and upload. Compare hits,
  coverage seeds, emitter IDs and irradiance slots after holes, handle reuse and rebuild. Record CPU
  p95/p99, bytes and node visits to set the rebuild threshold.
- Related: std.prism.gi.117, std.prism.gi.162

### std.prism.gi.162 — Choose native TLAS updates by total frame cost

- Tags: #optim #gpu #rendering #3d
- Evidence: RayTracingScene.prepareFrame repacks ordered placements on revision changes.
  RayTracingScenePass records a build. At 1M placements a full rewrite of both paths with four
  entries per leaf models 183.1 MiB of logical inputs (112 + 64 bytes each plus 499,999 nodes of 32
  bytes).
- Next: Compare Vulkan builds with update-enabled structures on eligible stable layouts. Keep native
  custom indices coherent with software lookup. Force count, active state, BLAS address and capacity
  changes and validate rebuild decisions against Vulkan rules.
- Done when: Replay the motion matrix in std.prism.gi.161. Publish packing, upload, build and
  traversal times separately and combined, including p99 and peak memory. Require equivalent first
  hits across switches and zero validation errors.
- Related: std.prism.gi.015, std.prism.gi.161

### std.prism.gi.163 — Bound acceleration scratch and static BLAS memory

- Tags: #optim #memory #gpu #rendering #3d
- Evidence: The Vulkan structures retain scratch per allocation. Primitive builds also stage
  positions and triangle indices.
- Next: Compare thousands of small BLAS with spatial groups of matching opacity. Measure static
  compaction separately from scratch pooling. Recycle aligned regions only after GPU completion and
  keep simultaneous builds disjoint.
- Progress: Vulkan allocates ordinary build scratch when it first records a build. A native
  proxy batch packs aligned disjoint ranges into one temporary buffer and releases it after
  its fence. Pending and published proxies retain their structure storage. A later direct
  rebuild allocates its regular scratch at command preparation.
- Validation: Twelve 8,192-triangle BLAS on Lavapipe retain 864 fewer bytes with the driver's
  small native scratch requirement. With a diagnostic 2 MiB minimum scratch request per
  BLAS, resident allocation falls from 38.09 to 14.09 MiB and the 24 MiB workspace lives only
  during the batch. Native checks exercise rebuilding after retirement and publishing a batch
  whose members include a replaced proxy.
- Done when: Account for input, scratch, compacted and retired bytes through an eviction burst.
  In-flight TLAS references stay valid after relocation and cancellation. Report build and trace
  cost under a fixed host memory ceiling.
- Related: std.prism.gi.162, std.prism.streaming.097

### std.prism.gi.164 — Prevent a delayed proxy from blocking ready ray geometry

- Tags: #optim #gpu #rendering #3d
- Evidence: The former FIFO stopped at the first incomplete transfer or the first build
  that did not fit the rest of the batch.
- Progress: The scheduler examines at most 16 queue entries from the first blocked build.
  Fitting ready builds can start while deferred builds keep their order and an oversized
  oldest ready build can run alone. Queue entries retire only after the backend accepts
  recording. A functional replay checks the budget, retry and the lookahead bound.
  On Vulkan, two ready proxies publish ahead of a held upload. Replacing an accepted proxy
  while it records retires the old build and publishes the replacement on a later batch.
- Next: Replay mixed cell sizes during camera motion and compare publication delay and GPU
  time against FIFO, including a long-lived blocked upload.
- Done when: Ready jobs progress within the configured budget while the head waits. Report oldest
  age, p95 publish delay and GPU time. Cancel, replace and fail submissions without stale or partial
  publication.
- Related: std.prism.streaming.097, std.prism.streaming.098

### std.prism.gi.165 — Give the host a deadline for acceleration cache restoration

- Tags: #optim #gpu #rendering #3d
- Evidence: prepareTracedStructures can wait 20 ms for readiness before waiting for recording. The
  geometry key also includes source transforms.
- Next: Compare zero-wait, frame deadline and deterministic fixed-step modes at 60 and 120 Hz. Trace
  cache misses for transform-only edits, reordered primitives, coverage and driver changes. Measure
  whether separate BLAS reuse pays for address remapping.
- Done when: No restore join blocks a zero-wait interactive frame. Record time to first software and
  native image cold and warm. Reject incompatible caches and verify stable hits through handoff and
  device recreation.
- Related: std.prism.gi.015, std.prism.gi.162

### std.prism.gi.166 — Select a traced pose per effect for deforming meshes

- Tags: #feature #gpu #rendering #3d
- Evidence: Rigid rays omit deforming placements while other rays can see their rest pose.
- Next: Compare exclusion, rest pose and budgeted dynamic BLAS on a skinned character, morph target
  and wind-driven foliage. Move each off screen past a reflector, blocker and persistent probe.
  Expose pose age and policy to the host.
- Done when: Measure silhouette mismatch, missing shadow pixels, ghost duration and update cost
  against current-pose triangles. Enforce the budget and invalidate affected histories on policy
  changes.
- Related: std.prism.gi.133, std.prism.gi.162

### std.prism.gi.167 — Bound ray proxy error at contacts and cell transitions

- Tags: #test #validate #gpu #rendering #3d
- Evidence: RayScene scales proxy error by placement scale and the tracer guards nearby candidates.
- Next: Compare full triangles and proxies on thin walls, grazing contacts, mirrored and nonuniform
  scales, HLOD fades and origin shifts. Vary probe spacing independently of reflection roughness.
- Done when: Set per-effect error limits from leak pixels, missed contacts and linear radiance
  discontinuity before and after publication. Verify both traversals with identical rays and log the
  triangle cost of tighter limits.
- Related: std.prism.gi.133, std.prism.gi.159

### std.prism.gi.168 — Keep coverage and glass semantics while trace variants compile

- Tags: #optim #gpu #rendering #3d
- Evidence: TraceVariants.find can return a narrower pipeline after wider candidates fail,
  temporarily treating panes as solid.
- Next: Delay compilation when inserting a cutout hedge and then layered glass. Exercise each
  available pipeline subset per traversal. Compare an always-ready general shader with postponing
  publication until a compatible pipeline exists.
- Done when: Cold and warm runs agree on coverage, transmitted light and blocker IDs. Count degraded
  frames and verify history recovery on compile failure and retry. Record startup and steady-state
  cost.
- Related: std.prism.gi.015, std.prism.gi.146

### std.prism.gi.169 — Profile software traversal stacks and ray coherence

- Tags: #optim #gpu #rendering #3d
- Evidence: The binary builder uses twelve SAH bins on the longest axis. Two 40-entry u32 stacks
  represent 320 source bytes without establishing actual spill traffic.
- Next: Capture compiler and GPU counters for coherent shadows, diffuse probes and glossy
  reflections. Compare compact four-way nodes, direction sorting and specialization independently on
  Intel, AMD and NVIDIA where available.
- Done when: Report visits, triangles, alpha rejects, occupancy, spills and end-to-end p50/p95/p99
  including build and sort. Repeat three warmed runs of 600 frames, isolate cold starts and retain
  only gains above run variance with matching hits.
- Related: std.prism.gi.005, std.prism.gi.015, std.prism.gi.161

### std.prism.gi.170 — Stabilize ambient occlusion work across dynamic resolution changes

- Tags: #optim #gpu #rendering #3d
- Next: Sweep the internal short edge from 900 to 1024 and back, including aligned host sizes.
  Compare signalSize with fixed half rate and a continuous minimum grid with hysteresis. Check
  depth and motion mapping at odd dimensions.
- Evidence: MinSignalEdge is 480. High at 1920 × 958 schedules 1,839,360 AO cells versus 460,800
  at 1920 × 959. The nominal GTAO search drops from 44,144,640 to 11,059,200 positions before
  early exits.
- Progress: The half-rate occlusion preset bounds each axis between full and half rate, aiming
  for 480 samples in between. The horizon and traced estimators, guide and reconstruction agree
  on the same phased positions. At 1920 × 958 and 1920 × 959 the occlusion grid is 960 × 480 in
  both cases. Reflection scheduling still has its own sizing rule.
- Evidence: In a 1920 × 1080 camera replay stepping from 90% to 85%, scheduled AO cells go from
  419,904 to 391,680. Previously they rose to 1,498,176. On repeated 959/958-pixel steps the contact
  region changes by 0.34 display codes on average between implementations, and its mean
  interframe change is 1.01 codes in both. At 720 internal pixels the sampled contact crop
  differs by 0.74 codes on average. A Vulkan regression checks the grid and the visible corner
  in both directions across the threshold.
  Across four alternating 48-frame lavapipe runs, matched GPU frame indices at 90% put the
  median search at 50.36 to 51.62 ms. At 85% it fell from 163.44 to 46.33 ms and median
  whole-frame GPU time from 482.12 to 362.02 ms. GPU p99 over the matched sequence fell
  from 684.26 to 431.03 ms. The CPU-to-GPU completion clock covered every frame and its
  p99 fell from 663.14 to 440.49 ms.
- Done when: Reducing resolution does not increase scheduled AO work at fixed policy. Record GPU
  p99, reallocations, history resets, contact error and flicker in both directions. Verify the
  independent reflection grid remains unchanged.
- Related: std.prism.gi.171

### std.prism.gi.171 — Expose the effective occlusion estimator and its history transitions

- Tags: #test #validate #gpu #rendering #api #3d
- Next: Toggle the last other tracing pass, preview and pipeline readiness while traced AO stays
  requested. Exercise power other than one, a close wall, slats, a grazing camera and an offscreen
  blocker. Compare to converged cosine rays at matched radius.
- Evidence: The scene must already be prepared for another pass. GTAO caps projected radius at one
  third of the frame height and applies power. Traced visibility averages rays over the requested
  world radius. Switching estimators invalidates history.
- Done when: Report requested and actual estimator, fallback reason, effective radius and history
  reset per view. Specify power semantics and bound visibility error, bent-normal angle and
  recovery frames across switches.
- Related: std.prism.gi.170, std.prism.gi.175

### std.prism.gi.172 — Allocate hybrid reflection rays by measured contribution near the cutoff

- Tags: #optim #gpu #rendering #3d
- Next: Bin actual G-buffer roughness at 0.01 intervals from 0.25 to 0.55 on metal and dielectric
  ramps. Count screen accepts, scene candidates, executed rays, neighbor reuse, cache publications
  and final weights. Compare variance-aware tile budgets with the existing sampler, cache on and
  off.
- Evidence: At roughness 0.39 in High and UltraHigh, screenShare peaks at 0.028. The 0.1
  composition fade and full probe coverage leave a dielectric hybrid multiplier near 0.0336 before
  Fresnel. This does not account for reuse by neighbors or the cache.
- Done when: Against exhaustive tracing, retain offscreen detail, constant-radiance closure and
  probe convergence. Report critical-path GPU p50/p95/p99 and temporal error across three warmed
  runs, separating hardware and software traversal.
- Related: std.prism.gi.159, std.prism.gi.169, std.prism.gi.175

### std.prism.gi.173 — Fit the reflection miss list into the device storage range

- Tags: #optim #memory #gpu #rendering #3d
- Next: Measure live allocations during resizes and the extra image traffic during all-miss frames
  at full rate. Repeat the storage-range checks across Vulkan adapters.
- Evidence: The original miss list reserved 16 bytes per ray cell plus a 16-byte header regardless
  of actual misses. UHD needed about 126.56 MiB and 4096 × 2160 needed 135 MiB plus the header.
- Progress: The screen pass stores the exact direction in the existing RGBA32F ray image. The
  compact list holds only the 4-byte cell index. A full-rate 4096 × 2160 fixture now uses
  33.75 MiB plus the header, and the renderer checks the storage range before recording the passes.
  Stage tests check that each listed cell has a normalized ray direction. A Vulkan frame at
  512 × 256 completes with an injected 1 MiB storage range.
- Done when: Validate the range before binding. Preserve every eligible ray and its screen-tested
  direction or report a bounded fallback before recording. Measure peak live graph bytes, retired
  allocations, traffic and reconstruction time separately.
- Related: std.prism.gi.117, std.prism.gi.174

### std.prism.gi.174 — Reduce idle reflection invocations at the indirect dispatch boundary

- Tags: #optim #gpu #rendering #3d
- Progress: When the ray image exceeds one dispatch row, a final pass derives the smallest
  valid row count and balances the workgroups across those rows. Smaller images size one row
  during compaction. A validated Vulkan replay checks zero, one, the old row boundary and full
  UHD, counting each compacted cell exactly once.
- Evidence: At 4,194,241 misses the grid issues 4,194,304 lanes instead of 8,388,480. In a
  Lavapipe replay with 21 warm runs, the median for compaction, synchronization and an indirect
  index consumer was 32.3 ms before and 22.6 ms after. At 8,294,400 misses the medians were
  46.7 and 47.6 ms, within run variance.
- Next: Measure occupancy and full scene traversal on a physical GPU at the same boundaries.
- Done when: Check one visit per miss and no out-of-range access with GPU validation. Report
  issued lanes, occupancy and total compaction plus traversal time including synchronization. Keep
  a change only if its gain exceeds run variance.
- Related: std.prism.gi.172, std.prism.gi.173

### std.prism.gi.175 — Verify energy conservation across indirect lighting sources

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Render uniform radiance with unit visibility and zero emission. Vary material AO, GTAO,
  traced AO, diffuse gather, baked irradiance, local captures and probe coverage independently.
  Log diffuse and specular contributions before Fresnel and tone mapping.
- Evidence: lighting.swg uses different residual coverage rules for gathered and ordinary diffuse.
  Specular fills uncovered signal from mapped light, captures, probes or sky after reducing the
  traced share.
- Done when: Verify constant radiance within sampling uncertainty across roughness and capture
  boundaries. Compare masked corners against a converged reference and isolate duplicated
  attenuation or missing energy per source.
- Related: std.prism.gi.159, std.prism.gi.171, std.prism.gi.172

### std.prism.gi.176 — Check hybrid screen hit filtering at discontinuous depths

- Tags: #test #investigate #gpu #rendering #3d
- Progress: Hybrid hits keep the nearest-depth visibility test at a relative tolerance of 0.005.
  The base-level color now normalizes the contribution of the compatible depth taps. The shared
  history sampler retains the standalone SSR mip blend and coverage rules.
- Evidence: In a 16-frame 768 × 432 replay of moving red strips against a blue wall, excess
  linear red above the reflected strips fell from 0.288 to 0.033 points in the mirror and
  from 0.102 to 0.024 on the polished floor, against scene rays. In a separate 640 × 360
  camera move with the strips still, the mirror crop fell from 0.282 to 0.014 points. The
  compact miss counts match in every frame of the two 768 × 432 replays.
- Cost: Four paired software Vulkan runs at 768 × 432 timed 36 moving frames per variant.
  The median paired changes were +0.9% for both trace passes together and +0.6% for the whole
  frame. The corresponding p95 changes were −2.4% and −2.2%. Frame medians varied by
  −1.3% to +10.8% between pairs.
- Next: Measure decay as a hit is uncovered and compare wider reflection lobes against more
  exhaustive scene tracing at matched footprints and exposure.
- Done when: Measure cross-edge color leakage, rejected taps, extra scene rays and ghost duration.
  Check a support-weighted reconstruction against full scene tracing without losing intentional
  rough-lobe filtering.
- Related: std.prism.gi.139, std.prism.gi.159

### std.prism.gi.177 — Evaluate a shared distance field for sky occlusion and materials

- Tags: #research #gpu #rendering #3d
- Question: Can a bounded field retain off-screen sky occluders at a lower total cost
  than traced AO and also serve world-space material queries? Keep this optional.
- Evidence: Electric Dreams enables mesh distance fields. The sandstone cliff 03
  instance sets the base distance to 5 cm and the radius to 1.5 m. Its moss mask uses
  DistanceFieldApproxAO with intensity 0.5 and crevice intensity 0.3. It queries nearest
  surfaces at successive offsets along the normal. A filtered screen AO value cannot
  answer those queries. Earlier GI work flagged the memory cost of field tracing.
- Next: Cook a reusable local field for one static mesh. Test thin and open surfaces,
  instancing and nonuniform scales. Compare sky visibility under an overhang with GTAO
  and traced AO. Compare the material mask separately against the reference engine at 23 m.
  Only if justified, evaluate sparse camera-centered levels shared by both consumers.
  Update dirty regions near the camera first, slicing work by measured frame time and
  available memory. Track coverage and report missing material inputs during streaming.
- Done when: Decide whether to ship from measured quality, cold cook time, peak RAM,
  resident VRAM, GPU cost and p95/p99 frame times including updates. Check stationary
  convergence, off-screen occluders and teleports. Keep existing paths when cheaper.
- Related: app.scope.model.026

### std.prism.gi.178 — Read the probes less often than once per forward pixel

- Tags: #optim #gpu #rendering #3d
- Evidence: in the forest of `bench/render-benchmark/reports/fern.md` (section "Where the forward pass
  spends its time"), the probe gather of the ambient light takes 31 % of the forward pass, and the
  one of the light behind the leaves 9 %.
- Evidence: tried there and not kept, each compared frame by frame inside one process: reading the
  sheet cells first to skip the gather that they replace (0 %), taking the constants of the volume
  out of the loop over the probes (0 %), leaving out the second cascade when 1/256 or 1/64
  of the light remains (0 %), and drawing one cascade at random in the transitions (3 to 5 %, for noise).
- Next: gather the probes in a compute pass at half the resolution, and rebuild each pixel from the samples
  that share its plane and normal. Leaves are the hard case: their normals change from one pixel to the next.
- Done when: the forward pass and the new pass together take less time than the forward pass alone does, with
  no halo around leaves and trunks at rest and in motion. Otherwise record the result and close.
- Related: std.prism.shadows.006

### std.prism.gi.179 — Light the corners of a wall that a single probe sees

- Tags: #bug #rendering #3d
- Evidence: scanned corridor of `filesamples`, Medium, global illumination on, camera `GreenHallway_Shot_01`.
  The end wall stood past the middle grid and took its light from probes four meters apart, in a circle with black
  corners. The middle grid now widens to two meters and holds the wall. The circle fades, but the two upper
  corners stay dark in `Confidence`. The adaptive gather of High hides them.
- Evidence: other probes of the cell stand in the walls or above the ceiling. Near the edges, the depth bound and the
  fades on the facing and on the confidence take the light of the one that remains.
- Tried and not kept: looser thresholds for these three terms, tuned on this image alone. They need the partition
  scenes of the Vulkan integration `globalillumination.swg` to show that no light crosses a wall.
- Done when: the corners are lit in Medium, and the partition scenes show no new leak.

### std.prism.gi.180 — Explain why the traced visibility of whole walls changes between still frames

- Tags: #bug #rendering #3d
- Evidence: same scene and camera, `render.screenSpace.diffuse.finalGather` at `VisibilityError`. Between captures
  0.5 s apart, whole walls go from seen to blocked for the rays: up to 39 % of the pixels. The grids, the geometry
  revision and the placement count of the traced scene do not change meanwhile.
- Evidence: starting the rays at `ScreenView.rayStart` did not stop it. Each capture changes the aspect of the view
  for a few frames, which has not been ruled out as the cause.
- Next: capture at the size of the window, then compare the level of the drawn clusters with the error of the proxy
  that `Tracer.isGuarded` accepts.
- Done when: the cause is known, and a still view gives the same visibility at each frame.

### std.prism.gi.181 — Bring every session to the same indirect light beside small sunlit patches

- Tags: #bug #rendering #3d
- Evidence: scanned corridor of `filesamples`, yellow cameras `YellowHallway_Shot_03` and `Yellow_05`, still view at
  640 x 360. Soft patches of light and shadow stay on the walls and the floor, and change place from one session of the
  same program to the next: 5 codes of mean difference in High, 9 to 11 in Medium. The mean luminance of a view also
  moved from 81 to 89. Score this gap between sessions beside the noise of a still view: a frozen patch scores well there.
- Evidence: the noise of a still view gathers on the wall around the door, which few rays leave for the sunlit ground.
  The probes restarted 16 times during the load and never while the view was still, so streaming does not cause it.
  Dynamic resolution does not either: 0.72 code with it, 0.91 without.
- Tried and not kept: the limit on the light of one ray, which the gather has for mixed emitters, in every scene. At
  32 / Pi times the light of the probes it calms the picture but darkens it by 6 to 12 %, and the gap between
  sessions stays in High. At 128 / Pi the gap does not shrink either.
- Evidence: each screen probe kept its light in sectors turned by the normal of its own pixel, so the probes of one wall
  could hardly share it, and square patches stayed. The gather now uses screen probes: 8 by 8 directions
  of the world for each probe, one probe for 32 pixels (16 in Ultra) and up to three more where a tile holds several
  surfaces, rays aimed by the filtered light of the previous probes, three passes of filter, an irradiance in spherical
  harmonics, and a history of ten frames. The square patches are gone in Medium and in Ultra, still and in motion.
- Evidence: the limit on the light of one ray applies after the exposure. Applied before the meter, it took 30 %
  of the luminance of these views. It now reads the metered exposure of the previous frame.
- Evidence: a capture changes the aspect of the view and restarts the history of the screen, so the first frames of a
  captured sequence are those of a restart.
- Evidence: far probes on a grid of the world now keep the distant light from frame to frame, and a young cell takes up to
  four rays in each frame. In Medium, `YellowHallway_Shot_03` starts 4.5 codes from its settled image, 5 seconds after the
  camera arrives, and is within 1 code 60 frames later.
- Evidence: one frame in eight lost a tenth of the gathered light on every surface beside a sunlit patch. The inverse of the
  whole jittered transform misplaced surfaces by up to 2.5 mm, so that rays started behind their own surface. Positions now
  go through the view, and the test of `screenspace.swg` bounds the error in every phase of the jitter. A settled still view
  then changes by 0.3 code at most from frame to frame on `YellowHallway_Shot_02` and `YellowHallway_Shot_03`, in Medium.
- Evidence: surfaces rougher than 0.4 mirrored the probes of the world, which leak around walls. On the wall beside the window
  of `Yellow_05` in High they gave 95/81/43 where traced rays give 59/44/11. They now mirror the screen probes: four
  directions of the lobe read the filtered light of the probes, and the diffuse light takes over between 0.7 and 0.8 of
  roughness. The same point has 57/44/12. The spherical harmonics cannot give this light: around a grazing direction they
  read what is under the surface.
- Evidence: to compare with traced rays, raising `render.tracedReflections.maxRoughness` is not enough. The lighting drops
  the traced light of rough surfaces wherever the probes cover them, so the picture does not change.
- Remaining: wide and faint pools of light still move slowly on the floor.
- Next: compare two sessions of the same still view with the new gather.
- Done when: two sessions of a still view differ by no more than its own noise, at the same mean luminance.
