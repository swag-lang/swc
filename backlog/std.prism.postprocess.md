# Prism post-processing and display

Volumetric fog, exposure, tone mapping, camera effects, temporal upscaling, render scale and HDR output.

[Prism backlog](std.prism.md)

### std.prism.postprocess.001 — Expose and tone map high-contrast frames like a camera

- Tags: #feature #validate #gpu #rendering #image #3d
- Evidence: a 1280x720 render of Sponza's noon atrium with the metered exposure
  clipped the sky and the sunlit floor nearly white and flattened the contrast between sun and
  shade: one global exposure over a histogram average cannot hold a sunlit court and shaded
  arcades at once.
- Evidence: at 1280x720 High on Intel Arc, local exposure strength 0.25 costs 0.031 ms median
  and 0.039 ms p95 in Sponza's clear noon atrium. Halo evaluation and afternoon views remain open.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#solar-sky-fog-and-local-exposure)
- Evidence: a display-referred SDR `.cube` look blends with the tone-mapped scene before grain
  and display dithering. A 3D texture supplies one trilinear sample at texel-centered coordinates
  in the existing output pass. A cube test covers edge colors, channel order and blend strength.
- Evidence: With local strength 0.25, the Gaussian range weights and fallback to the global meter
  reduce the peak fringe on a matched two-stop edge from 1.74 to 0.23 display levels. The Vulkan
  painted-edge test bounds the fringe on both sides while preserving the local exposure controls.
  At 1080p on lavapipe, the local map median is 0.65 ms before and 0.63 ms after. The local map and
  output pass together have pooled medians of 31.1 and 27.0 ms across 44 frames per version, with
  variation between runs greater than the difference between medians.
- Next: Compare local strengths on the noon and afternoon Sponza views with exposure compensation
  fixed. Measure residual halos, contrast and GPU timing on a hardware device.
- Next: Save linear scene color, exposed HDR and display output on an interior-to-court walk.
  Sweep local strength 0, 0.125 and 0.25 with bloom off and on. Compare PBR Neutral, ACES and
  AgX at fixed input before enabling metering. Record clipped fraction, chroma shift, halo
  width, adaptation time and p95.
- Next: Include a face in shade, headlights and backlit foliage. Compare the 16-output-pixel grid
  and four-cell radius with a multiscale bilateral reference. Measure peak halo and width on both
  sides of each edge, EV drift on a fixed patch and time to recover after a cut. Exercise both
  localContrast and localStrength.
- Done when: the noon atrium keeps detail in the sky, the sunlit floor and the arcades in one
  frame without manual compensation, and the local operator does not halo along the arches.
- Related: std.prism.gi.001, std.prism.gi.002, std.prism.postprocess.031, std.prism.postprocess.032,
  std.prism.postprocess.040

### std.prism.postprocess.002 — Upscale frames temporally

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: the scene passes render at a render size bounded by a pixel budget per quality level,
  moved by dynamic resolution, and the temporal upscaler (`upscale.comp`) brings them to the
  output size before sharpening, post-processing and the screen overlays. Thin features lock
  every output texel they are the nearest sample of, so one lock spans a line across its width,
  as in FSR 2; in motion, a lock keeps only a history within the luminance of its feature and the
  neighborhood. A still texel drops its history when the previous depth around it shows a nearer
  surface and the nearest surface in front of it now moves. A reactive mask lowers the history
  where transparent draws change the scene and where the G-buffer pass marks the surface (the
  fourth channel of motion, 0.9 on a material that shows a view), in the upscaler and the
  temporal anti-aliasing alike.
- Evidence: against a frame supersampled twice, a fence of bars a few render texels wide at half
  size stays within 6 of 255 where the spatial upscale is near 19, and bars under one render
  texel within 4 where it is near 10. On lavapipe (2026-12-14), slanted thin bars measure 2.67
  with 1.17 of light beside them, bars sliding before a still camera 3.66 one jitter sequence
  after they stop, and a monitor whose feed jumps by half a stripe 11.9 upscaled and 7.8
  anti-aliased at full size.
- Evidence: on Intel Arc integrated graphics in Release, alternating the old and new upscale
  kernels on the same Sponza camera path at High quality (1724x1203 to 1920x1340, GI on)
  reduced the median reconstruction time from 3.20 to 2.70 ms. With sharpening the median
  went from 3.65 to 3.12 ms and p95 from 8.54 to 8.21 ms (192 samples per kernel). The shader
  reuses each row of the nine-tap Lanczos footprint and searches neighboring depths only on
  background texels. Over 112 matching fence frames at rest, in motion, during scale changes
  and after disocclusion, the mean RGB difference was 0.0053 on an 8-bit scale. Swag Capture
  recorded the moving Sponza and emissive-strength fixtures in the Release viewer.
- Evidence: at 67% linear scale on Intel Arc, the atrium's median forward pass cost fell 36–47%
  across two pairs; p95 varied and mean FLIP against the native frames was about 0.046.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#lighting-at-reduced-render-resolution)
- Evidence: both Linux Release CPU tests in `cpu.temporal.swg` pass at `ff680fc4fd` and fail
  at `aac9dd4e7e` with the same compiler and host. Four moving or settled captures differ.
  `upscale-5` changes 1,604 of 4,096 pixels beyond tolerance, with a maximum channel delta of
  122. The first TAA capture still matches. Review the intended image changes before refreshing
  the references.
- Validation: The pre-existing five Linux temporal references pass at 650b3dec3f with its
  pinned 1200 compiler. On current Prism, turning off only the linear-light coverage blend
  from std.prism.postprocess.042 in a scratch build restores all five images exactly.
  The current CPU references keep the linear-light result: partial-coverage edges brighten
  over the fixture's opaque black clear color, and every alpha value stays the same.
- A lateral move leaves the sky stationary in screen space, even as the foreground
  uncovers it. The upscaler kept thin-feature locks on the empty background. The
  residuals also changed the exposure of the visible objects. Release that history
  when the eye translates and all nine sky neighborhood samples agree in luminance.
  On tracked texture, give centered samples more weight than off-center phases.
- Reproduce with `pbr-material-gallery.glb`, default orbit, High, GI, 960x540 at half
  scale. After 64 warmup and 12 still frames, travel right 0.006 camera distances per
  frame. At frame 31 count pixels above 45 where the surrounding 13x13 pixels stay
  below 17 after 80 still frames. The count falls from 442 to zero. The change in
  mean luminance of the gray sphere (x 192..255, y 320..383) falls from 48.6 to 3.3
  levels. `finalgather.motion.swg` checks the trail and the brightness of this face.
- Local check only: `namaqualand.glb`, camera 0, noon, same path at 0.002 camera
  distances per frame to stay above the terrain. The trail count falls from 3,032
  to zero and the error eight frames after stopping from 7.72 to 2.67 levels.
  Fine texture still loses contrast during a fast turn at half resolution.
- Evidence: Reprojecting thin detail during a camera turn now fades recently missed locks and
  keeps more contrast in the cubic history sample where the lock is valid. In a matched fence
  pan, mean error against a 3x supersampled reference drops from 8.68 to 7.04 display levels at
  half scale, and from 7.21 to 6.65 at 67 percent scale. The pan regression in upscaling.swg
  compares five matching frames against the supersampled render.
  At 1080p and 67 percent scale under lavapipe, the temporal pass during the pan changes from
  132.9 to 134.1 ms median and from 164.0 to 168.1 ms at p95 across 36 samples per build.
- Evidence: 2027-01-02, RTX 4050 laptop, Release, at `356bcd312a`, Medium, 1920x1080, still default camera, two
  alternated runs of 120 samples each. Without the still-texel depth test (`ScreenView.isUncovered`), the temporal
  upscale takes 1.02 instead of 1.23 ms on Sponza and 0.66 instead of 0.74 on Bistro. The pass `bloom`, taken as a
  control, does not change. The fetches of the opaque scene cost nothing measurable. The search already reads its
  neighbors with four gathers. Skipping the test in frames where nothing moves would be exact but helps only
  those frames, so it was not done.
- Next: repeat the lighting-pass comparison along the Sponza camera path on a GPU, and measure
  temporal quality there.
- Next: Replay cpu.temporal.swg with matching compiler and backend at both revisions above and on
  current master. Locate the first divergent input, motion, depth rejection or history weight before
  accepting changed references. Preserve the thin-bar and sky translation controls.
- Done when: Sponza rendered at 67 % of 1280x720 and upscaled stays within an agreed FLIP of the
  native frame, thin geometry does not shimmer under a moving camera, the moving occluder leaves
  no trail, the reviewed CPU references pass, and the lighting cost falls with render resolution.
- Related: std.prism.gi.001, std.prism.026, std.prism.postprocess.022, std.prism.postprocess.025,
  std.prism.postprocess.026, std.prism.postprocess.027

### std.prism.postprocess.003 — Render camera effects like a physical camera

- Tags: #feature #gpu #rendering #3d
- Evidence: depth of field uses the opaque depth of the resolved view, a thin-lens circle of
  confusion, and separate half-resolution aperture gathers for the near and far fields. Its
  pixel tests exercise focus and aperture. On the center row of a 1552 × 1040 three-plane chart,
  the mean absolute error against a sampled thin lens is below three sRGB codes for the near
  chart, far chart and near edge. Fine silhouettes and HDR highlights still need a reference.
- Evidence: motion blur bounds shutter travel per tile and samples the visible HDR frame with depth
  rejection. The G-buffer supplies motion for opaque and masked draws; translucent draws share
  the motion behind them. Crossing motions and translucent surfaces still need reference scenes.
- Evidence: optional vignetting attenuates scene and bloom radiance by a cosine-fourth lens
  profile, with corner loss in stops and circular falloff in sensor pixels. Both tone-map
  shaders apply it in the existing output pass. A wide flat-field test checks the center,
  corners, equal-radius points and coverage.
- Evidence: on llvmpipe at 1001 × 561, the three-dial chart matches pixel for pixel in GLSL and
  Swag, both at zero and at two stops. Over 80 frames per setting and language, the median
  output pass on that chart goes from 4.68 to 5.00 ms in GLSL and from 5.30 to 5.23 ms in Swag.
- Evidence: lateral chromatic aberration magnifies red and blue in opposite directions around
  green. Both tone-map shaders take two bilinear taps in the existing output pass when enabled.
  The displacement is given in output pixels at the corners. A ramp and a cutout check subpixel
  sampling, radial direction and coverage on both backends.
- Evidence: on llvmpipe at 1001 × 561, the three-dial chart matches pixel for pixel in both
  languages at zero and at eight pixels of dispersion. Over 40 frames per setting and language,
  median output time goes from 5.53 to 8.90 ms in GLSL and from 5.91 to 9.15 ms in Swag.
- Evidence: procedural film grain varies with the frame index and tapers from midtones toward
  black and white. Both tone-map shaders apply it after the tone curve and transfer function,
  before display quantization. It uses no extra reads or passes. A flat-field test checks the
  mean, temporal variation and untouched coverage in both languages.
- Evidence: on llvmpipe at 1001 × 561, the three-dial chart matches pixel for pixel in GLSL and
  Swag with grain off and at 85 percent strength. Over 40 frames per setting and language,
  median output time goes from 4.21 to 5.15 ms in GLSL and from 5.25 to 5.45 ms in Swag.
- Next: compare fine silhouettes and HDR highlights against a thin-lens reference, compare the
  shutter to integrated subframes at moving silhouettes, and measure both effects on hardware.
- Next: Render shutter only, aperture only and both in renderer.drawview.swg order. Compare against
  a joint time and aperture integral on a backlit moving fence. Measure silhouette leakage where the
  second pass uses opaque depth after the first has spread color.
- Done when: a moving camera and moving objects match an offline camera at matching focus,
  aperture and shutter settings, including at depth edges, and each optical effect can be
  toggled independently.
- Related: std.prism.gi.001, std.prism.postprocess.001, std.prism.postprocess.021,
  std.prism.postprocess.037, std.prism.postprocess.038, std.prism.postprocess.039

### std.prism.postprocess.004 — Present to HDR displays through a wide-gamut color pipeline

- Tags: #feature #conformance #gpu #rendering #image #3d
- Evidence: frames are tone mapped to standard dynamic range sRGB; HDR displays and wide gamuts
  receive the same image.
- Evidence: the output pass supplies linear light when the SDR attachment is sRGB, so the
  attachment performs the transfer. Without the correction the neon fixture's clear color
  (4, 7, 11) was stored as (34, 46, 59). At 1280 x 720 the corrected sRGB capture differs
  from the RGBA8 control by at most one code per channel, with mean error 0.00033 codes.
  Over four alternating lavapipe runs of 28 timed frames at 1280 x 720, the sRGB output
  median went from 6.32 to 5.91 ms with bloom off and from 11.49 to 15.54 ms with bloom.
- Next: present through an HDR10 (PQ, Rec. 2020) or scRGB swapchain where the display reports
  HDR, with a tone mapper that targets the display's peak luminance and an SDR path that stays as
  today; keep the working color space explicit (linear Rec. 709 today, Rec. 2020 as an option)
  and convert material colors at import.
- Next: Use neutral and saturated ramps, a diffuse white card and a small bright emitter.
  Capture linear input and encoded output and measure display luminance, white point and gamut
  clipping on a supported screen. Check monitor switching and SDR fallback against a stored SDR
  control.
- Next: Define diffuse white, peak and UI luminance in nits. Verify transfer and primaries through
  surface negotiation, metadata, overlay composition, capture, hot-plug and recovery. Exercise
  10-bit SDR separately from PQ and test for double encoding.
- Done when: a scene presented on an HDR display shows highlights above SDR white without
  shifting mid-tones, and the SDR output is unchanged.
- Related: std.prism.postprocess.001, std.screen.005, std.prism.postprocess.040,
  std.prism.postprocess.041, std.prism.postprocess.042, std.prism.postprocess.043

### std.prism.postprocess.005 — Pick a render scale for a weak GPU

- Tags: #feature #optim #gpu #rendering #3d
- Evidence: in a warm Windows Bistro capture at the settled view, the graphics queue was busy
  for a median 37 ms per frame over 198 frames. The G-buffer pass averaged 6.9 ms and had the
  largest total, ahead of the forward pass at 5.2 ms and emissive samples at 4.3 ms. Measure the
  graphics pass at fixed render scales and separate raster work from barriers before changing it.
  A separate orbit capture started at 739×384 internal pixels for a 1478×768 output, the 0.5
  scale floor.
- Evidence: at High, `maxPixels` is 1920x1080 (`rendersettings.swg`), so Swag Scope rendered the
  Bistro exterior at its full 1280x800 on the integrated Arc, about 85 to 95 ms a frame at rest.
  About 70 ms of that frame scales with the pixels (forward, final gather, emissive samples, traced
  reflections, histories, anti-aliasing).
- Evidence: four alternating fixed-scale captures of the settled Bistro at High, with 1478×768
  output, gave median sums of GPU pass times of 48.2–48.3 ms at 739×384 and 70.2–86.2 ms at
  1109×576. At the larger size, `forward` averaged 13.0–14.2 ms, `emissive samples` 9.6–12.5 ms,
  `g-buffer` 9.5–12.0 ms, `adaptive final gather` 8.3–9.8 ms and `traced reflection trace`
  8.3–9.2 ms. The `forward` timing includes the visibility-buffer resolve, opaque draws and the
  background when enabled. The G-buffer averaged 10.2 ms in both 739×384 captures.
- Evidence: `FrameMeasure.of` takes GPU timings only. After four settling frames the controller
  requires three consecutive overruns, or eight with a one-step limit during rapid motion.
  Recovery takes six or twelve measurements per step. Every level targets `RenderSettings.targetFps`, 30 by
  default, which no level changes. The floors per axis are 50% for Low and High, and 60% for Medium
  and UltraHigh. Reference stays fixed. Each floor is relative to the preset's largest allowed render size.
- Evidence: two 51-second Bistro camera 2 runs in Scope Release at 1347 × 699, High,
  sampled every 250 ms, reached native size on 50 of 205 samples before the change and
  103 of 205 after. The minimum rose from 559 to 594 lines. GPU time sampled every 500 ms
  rose from a median 27.1 ms to 28.6 ms. These runs used the discrete GPU.
- Next: measure the Bistro exterior at High on the Arc, at rest and in motion, with the scale the
  controller settles on. At the former floor of 0.75 it saturated on the exterior view that Swag Scope
  opens, in a 1997×1139 window. At 0.5 (953×544) it still saturates, with about 46 ms of GPU time
  once every pass runs.
- Next: a crossed step changes the render size, and the histories at that size start over
  (`RenderGraph.isHistoryValid`): the final gather, the emissive lighting, the reflections and the
  fog converge again from one frame. Reproject them across a change of scale, or keep the
  histories at the largest render size, and measure the noise after a step.
- Next: classify the device (integrated, shared memory, `deviceLocal` heap size) only
  to start a weak one at its `minScale`, so the first frames do not wait for the controller.
- Next: Replay the same path at fixed output size with expensive output effects toggled
  independently. Fit the scale response before choosing a device-specific starting scale. Include a
  target that cannot be met at the minimum scale.
- Done when: the Bistro exterior at High on the Arc renders below its window size by default and
  holds a stated frame budget, a discrete GPU keeps its native resolution, and a step of the scale
  leaves no visible burst of noise.
- Related: std.prism.postprocess.002, std.prism.082, std.prism.postprocess.021,
  std.prism.postprocess.030

### std.prism.postprocess.014 — Respond to fast light and wind changes without persistent fog trails

- Tags: #feature #gpu #rendering #3d
- Next: Reverse the noise wind and cut the camera independently. Compare previousCell against
  fresh radiance and extinction. Evaluate motion compensation for advected noise and compare
  a moving directional shadow against fresh radiance.
- Evidence: foglight.swg reprojects the world position while the two noise octaves drift at
  different speeds. The blend floor uses a per-frame weight.
- Progress: An edit to the direct lights temporarily speeds up the scattering history where
  the incoming illumination changes enough to be visible. The extinction keeps its existing
  temporal weight. The faster response follows elapsed time and lasts briefly after motion stops.
- Evidence: In a 45-frame spotlight sweep at 640 × 360 and 60 Hz, mean linear luminance error in
  the beam region fell from 0.80 to 0.29 points against the current-only fog. In the crop at 300 ms,
  excess luminance fell from 0.88 to 0.22 points. A separate stationary replay matches pixel for
  pixel. During the sweep the fixed blue beam varies more, with average interframe luminance
  difference rising from 0.025 to 0.107 points in that region.
  After a lamp is extinguished, the Vulkan test retains 9.1 to 9.2% of its initial glow after
  67 ms at each of 30, 60 and 120 Hz. The disjoint lamp differs from its stationary control
  by at most 0.063 points of linear luminance.
  In four alternating lavapipe runs per scene at 960 × 540, median injection time was 47.88 to
  48.02 ms during the sweep and 39.38 to 38.22 ms at rest. Whole-frame medians were 108.12 to
  109.15 ms and 103.44 to 102.70 ms. These differences are within the spread between runs.
- Progress: A moved occluder also speeds up darkening where the existing local shadow sample
  accounts for the lost light. Other cells keep their normal blend. The shader uses the shadow
  sample it already reads and the same history volume.
- Evidence: In a 45-frame Vulkan replay at 720 × 405 and 60 Hz, mean absolute linear luminance
  error against current-frame fog in the amber beam's shadow fell from 1.835 to 0.073 points
  while the panel was closed and from 1.453 to 0.859 points over the full replay. The disjoint
  blue beam and a separate stationary replay match pixel for pixel.
  In a separate native test the residual glow at 67 ms fell from 81% to 12% of the initial
  drop. Four paired lavapipe runs per scene at 720 × 405 swapped the assigned CPU cores and
  measured 45 frames per run. Median paired changes for injection and the whole frame were
  −0.6% and +1.7% in motion, and −2.3% and +1.2% at rest. The motion injection pairs ranged
  from −5.3% to +25.2%.
- Progress: Reopening a local shadow can now accelerate the return of scattering where an
  atlas sample admits resolved direct light. The gain estimate discounts light very close to
  the cell and the falloff at spot-cone edges, where moving the sample inside the cell can
  create large changes. The response uses the existing atlas sample, history and edit timer.
- Evidence: In a 63-frame Vulkan replay at 720 by 405 and 60 Hz, mean absolute linear
  luminance error in the amber beam fell from 0.759 to 0.450 points over frames 28 to 51
  against current-frame fog. The control beam changes by 0.00014 points on average, and
  the separate stationary replay matches pixel for pixel.
  In the native regression, 80% to 48% of the expected gain is still missing after
  67 ms. The disjoint light agrees with its stationary control in both runs.
- Cost: On lavapipe, two paired 45-frame pans give an injection median of 78.48 to
  73.48 ms and p95 of 109.48 to 113.37 ms. Frame medians are 199.14 to 184.73 ms.
  In the stationary pair the injection median is 81.89 to 76.18 ms and frame median
  201.28 to 191.07 ms.
- Done when: Publish decay in milliseconds, residual radiance and stationary variance at 30, 60
  and 120 Hz. Equal elapsed times give comparable decay. A cut rejects stale light and a
  lighting-only change preserves stable extinction.
- Related: std.prism.validation.027

### std.prism.postprocess.015 — Bound per-view fog memory before allocating the grid

- Tags: #optim #memory #gpu #rendering #3d
- Progress: `VolumetricFogSettings.gridMemoryBudget` defaults to 256 MiB per view. Planning
  includes the two history images, the integrated volume, column depth and dilation, and an
  allowance for R32F extinction. It coarsens the tile while retaining the depth slice count.
  A constrained grid leaves ten percent headroom before restoring finer tiles, and the
  virtual shadow plan uses the effective tile. A two-view Vulkan test checks independent
  budgets and history invalidation on a grid change.
- Evidence: At an internal 3840 × 2160, UltraHigh keeps 128 slices and moves from 8 to 11 pixels
  per tile. The three RGBA16F volumes fall from 379.69 to 202.00 MiB. The total logical cost
  including optional textures is 236.19 MiB, or 472.37 MiB for two such views. High stays at
  16 pixels per tile and 64 slices.
- Next: Measure peak resident bytes during allocation pressure and dynamic resolution,
  including retired resources. Compare thin shafts and silhouette stability on physical GPUs.
- Done when: Report logical and peak resident bytes with one and two views, dynamic resolution
  and virtual shadows. Test allocation pressure and empty scenes. Target at least 30% less
  UltraHigh memory while preserving thin shafts and silhouette stability under the image checks.
- Related: std.prism.shaders.045, std.prism.validation.025, std.prism.validation.027

### std.prism.postprocess.016 — Select local fog volumes without sorting every candidate

- Tags: #optim #gpu #rendering #3d
- Progress: The CPU retains at most MaxFogVolumes candidates in a heap and computes the
  distance only for qualifying volumes. The 4,096-volume fixture matches a sorted reference
  before and after a move and removal, including world-slot ties.
- Next: Measure CPU p95 for sparse and overlapping fog, then compare boundary hysteresis and
  transmission against an all-shapes control.
- Related: std.prism.postprocess.017, std.prism.validation.025

### std.prism.postprocess.017 — Restrict local density evaluations to intersecting froxel blocks

- Tags: #optim #gpu #rendering #3d
- Progress: Injection and virtual shadow page marking share one mask per 8³ block for the
  retained local shapes. The masks use at most 127.5 KiB for the original 4K UltraHigh grid.
  Lists below four shapes and coverage above half of the grid use the direct loop. Release
  coverage checks projected sheared bounds across the near plane and beyond the camera's far plane.
- Next: Compare list construction plus injection with the direct loop across occupancy levels
  on a physical GPU. Count shape tests per active cell and compare virtual shadow marks with
  exhaustive extinction. At 4K UltraHigh the original grid has 16,588,800 cells, or 530,841,600
  potential shape tests per full evaluation with 32 volumes before visibility reductions.
- Done when: Randomized transforms and boundary cells match exhaustive extinction and shadow
  marks. Publish crossover by occupancy and keep the cheaper path for small lists. Account for
  list memory and particle emission separately.
- Related: std.prism.postprocess.016, std.prism.shaders.045, std.prism.validation.025

### std.prism.postprocess.018 — Reduce full-screen fog composition and injection cost

- Tags: #optim #validate #gpu #rendering #3d
- Next: Profile fogcompose.swg with and without the analytic tail, sky-only pixels and authored
  scattering. Compare reusing sky terms and combining compatible HDR work. For injection isolate
  noise, shadow reads, local light count and probe gathering. Keep transmission copy ordering
  intact.
- Evidence: The [Arc CSV](../bench/render-benchmark/reports/intel-arc-pixel-cost.csv) gives
  0.7232 ms composite and 0.6844 ms injection out of 1.5661 ms summed pass medians for
  sky-noon-fog at 720p High. Frame time varies independently.
- Done when: Report timestamps, bandwidth, active cells and total frame p95 on integrated and
  discrete GPUs. Select variants only where matched views improve cost with stable depth edges,
  transparent layers and MSAA coverage.
- Related: std.prism.validation.025, std.prism.shaders.045

### std.prism.postprocess.019 — Return scattered light consistently to fog-dimmed surfaces

- Tags: #feature #gpu #rendering #3d
- Next: Compare dimsSunlight on and off for a white receiver under a dense column, a window
  shaft and a cloudy valley. Separate direct attenuation, isotropic redistribution and sky or
  probe illumination. Test directional ambient against symmetric probe weights and local shadow
  transmission.
- Evidence: The height profile attenuates incident light. The cell shader approximates a further
  isotropic bounce. Surface dimming omits the corresponding scattered return and the sky
  fallback reads the mean coefficient.
- Evidence: In a crowded cluster, the final local-light slot goes to the strongest remaining
  pre-shadow scattered contribution at the cell. The shadow-read budget stays the same.
  At 960 x 540 with a limit of eight, an amber spot submitted after eight blue fills keeps its
  beam. On 32,754 pixels where the previous render differed by more than 20 codes in any channel,
  mean RGB error against the nine-light reference falls from 32.84 to 0.34 codes. A Vulkan
  test checks that putting the strong light first or last yields the same contribution. The
  three-light control is pixel-identical before and after the change.
- Cost: At 800 x 450 on lavapipe, four alternating runs of 24 measured frames give
  median fog injection times of 44.52 to 46.96 ms with three local lights, 58.92 to
  62.24 ms with nine lights for eight slots, and 88.53 to 95.18 ms with seventeen lights
  for sixteen slots. Whole-frame medians are 97.65 to 102.02, 126.50 to 126.07, and
  181.57 to 183.78 ms respectively, with substantial run-to-run variation.
- Next: Match surface and shaft contributions to an exhaustive reference over a lake and through
  foliage. Measure several competing shafts, fog shadow coverage and flicker during admission
  changes. Earlier local slots still follow cluster order.
- Done when: Compare direct and diffuse energy against reference rays for pure absorption and
  varying albedo and anisotropy. A zero-density layer preserves the receiver. Avoid adding the
  same bounce through probes and ambient fog. Measure extra samples and cost.
- Related: std.prism.atmosphere.011, std.prism.validation.027

### std.prism.postprocess.020 — Compose air, local fog and transparent paths once per segment

- Tags: #feature #gpu #rendering #3d
- Next: Trace a camera across maxDistance past a tree, spot beam, glass pane and lake. Separate
  background air from additional density. For disjoint segments compose L₁ + T₁ × L₂ and T₁ ×
  T₂. For overlap compare integrating combined coefficients with a bounded approximation.
  Account for fog already in the transmission copy.
- Evidence: The distant tail keeps the height profile without local shadows or noise. The opaque
  composite precedes transmission sampling. At range 120 the last logarithmic slice spans about
  8.33 units High and 4.24 UltraHigh. The grid and its analytic continuation now read the same
  directional fog scattering gain. The horizon fixture checks opaque and blended receivers
  against uniform extinction with gains of zero, 0.5 and 1.5.
- Evidence: Fifteen matched 832 × 468 Vulkan frames of a moving camera on a foggy viaduct
  reduce mean absolute display RGB error from 29.44 to 1.67 codes against a 65 m grid
  reference. Both compared renders use an 18 m grid and exclude the amber light from fog
  scattering. Five frames with the default scattering gain match pixel for pixel.
- Cost: At 640 × 360 on Lavapipe, six paired runs of 36 warmed frames give a fog composite
  median of 10.61 to 10.35 ms and p95 of 15.97 to 17.50 ms. Whole-frame median is
  156.77 to 152.42 ms. The runs use default gain, one worker per variant on alternating
  pinned cores and skip readback. Composite medians by replay range from 9.47 to 13.96 ms.
- Done when: Glass reflections, refraction, water, sky, blended and opaque surfaces match
  independent path-length controls. No duplicate attenuation or unattenuated reflection occurs.
  Bound the transition error as shadows and noise end at the grid edge and verify air-only and
  fog-only modes.
- Related: std.prism.atmosphere.005, std.prism.materials.019,
  std.prism.validation.024, std.prism.validation.027

### std.prism.postprocess.021 — Measure the post-processing critical path per view

- Tags: #optim #test #validate #gpu #rendering #3d
- Next: Trace the passes from reconstruction through screen overlays in renderer.drawview.swg.
  Record CPU recording, GPU timestamps, barriers, overlap, presentation and readback separately. Fix
  Sponza output at 720p, 1080p, 1440p and 4K. Sweep 100, 77, 67 and 50 percent internal scale before
  dynamic resolution.
- Evidence: In the [Arc CSV](../bench/render-benchmark/reports/intel-arc-pixel-cost.csv) the seven
  finishing pass medians sum to 1.54–1.78 ms native and 1.64–1.77 ms at 67 percent in the paired
  scale cases. Sums omit overlap and frame correlation.
- Done when: Publish five alternating warmed runs of at least 1,000 frames per variant on integrated
  and discrete GPUs. Report p50, p95 and p99 for each pass and the actual frame span, cold first use
  and one versus two views. Separate an effects-off control, each effect alone and the complete
  stack.
- Related: std.prism.026

### std.prism.postprocess.022 — Compare temporal output against aligned sequence references

- Tags: #test #validate #gpu #image #rendering #3d
- Next: Replay a deterministic pan, rotation, stop, disocclusion, cut and scale change. Save
  pre-resolve HDR, reconstructed color, jitter, velocity, depth, reactive mask, lock weights, EV and
  encoded output. Match the shutter, exposure and sample positions of a supersampled reference.
- Evidence: Fixed still images can hide lost contrast during a turn and trails after stopping.
- Done when: Fix tolerances by scene before comparing native TAA, spatial and temporal
  reconstruction. Report SDR FLIP and SSIM, motion-compensated residual on persistent surfaces,
  trail lifetime on revealed pixels and slanted-edge contrast. Locate failures by frame and pass.
- Related: std.prism.postprocess.021, std.prism.validation.035

### std.prism.postprocess.023 — Bound committed post-processing memory across views and resizes

- Tags: #optim #memory #gpu #robustness #rendering #3d
- Next: Trace graph resource lifetimes, aliasing, allocation peaks and retained history banks. Open
  two 4K views, hide one, resize repeatedly through odd sizes and 8K, then release both. Run with
  bloom, shutter and defocus separately and together under a constrained heap.
- Progress: A resized view retains replaced history images through the latest accepted work on
  each queue. The graph polls those tickets before allocating replacements and after submission.
  It can release a completed size on the resize frame and keeps images across arbitrarily long
  in-flight gaps without waiting for later frames.
- Validation: With two 4K RGBA16F history pairs on Lavapipe, resizing one to 2049×1153 drops
  live allocation from 257.19 to 166.89 MiB after the resize completes. The previous behavior
  used 293.45 MiB at that point, retaining both replaced 4K images. Recording tests hold two
  queues across four further frames and release only after both old tickets complete.
- Progress: Vulkan collects completed native allocations before the graph creates the smaller
  history. Under a 160 MiB heap budget the old behavior refused the first replacement image
  with 146.56 MiB allocated. The completed 4K case now resizes to 2049×1153 with 56.27 MiB
  allocated, and three repeated round trips leave both the allocation peak and denial count unchanged.
- Evidence: At 3840×2160 one RGBA16F surface is 63.28 MiB. Logical DoF resources total 159.44 MiB
  and shutter resources 63.53 MiB before lifetime reuse. These sizes do not establish peak
  residency.
- Done when: Document per-device and per-view budgets and fallback order. Show peak and retained
  bytes including in-flight frames. Repeated cycles plateau, retired views release their resources
  and allocation failure leaves a usable view.
- Related: std.prism.postprocess.021, std.prism.postprocess.015

### std.prism.postprocess.024 — Reduce the storage cost of temporal reconstruction histories

- Tags: #optim #memory #gpu #validate #rendering #3d
- Progress: Each metadata bank stores weight, lock lifetime and reactivity in RGBA8 and the
  lifetime-weighted linear luminance in R16F. Two UNORM channels preserve 16-bit weight precision
  across the bilinear filter. The shader skips the luminance read if the sampled lifetime is zero.
  At 4K the two metadata banks shrink from 126.56 to 94.92 MiB of texels. Including color, the
  histories shrink from 253.13 to 221.48 MiB at 4K and from 1,012.50 to 885.94 MiB at 8K.
- Validation: A reproducible 36-image SDR/HDR sequence combines camera turns, a moving alpha
  panel, thin features and exposure changes. Against matched 3x supersampled frames, mean RGB
  error on a 255-level scale rises from 6.4374 to 6.4396 in SDR and from 14.2832 to 14.2874 in HDR.
  99% of channel samples differ from the original history by at most one level in both sequences.
  The single-RGBA8 trial lost more thin-feature contrast. On Lavapipe at 1080p, four alternating
  runs of 40 frames put the median temporal pass at 144.02 to 126.62 ms and p95 at 203.73 to
  185.48 ms. These timings describe the software driver. The texel sizes exclude allocator slack.
- Next: Measure committed bytes, read bandwidth and the timing crossover on physical GPUs and
  wider scene sequences including foliage.
- Done when: Publish savings and the measured crossover per device. Preserve lock expiry, rejection
  and thin-line contrast within sequence tolerances. Verify history reset on format change, camera
  cut, resize and missed view.
- Related: std.prism.postprocess.022, std.prism.postprocess.023

### std.prism.postprocess.025 — Preserve subpixel detail at extreme render ratios

- Tags: #optim #investigate #gpu #image #rendering #3d
- Next: Plot phase coverage of temporal.swg on wires, text, fences and a rotating leafy canopy at
  1920×1080, 1280×720 and 960×540 into 4K. Compare the current centered Halton sequence, alternative
  phase limits and a quality floor at equal GPU budgets.
- Evidence: The requested cycle is eight times the pixel ratio rounded up. At 960×540 into 4K the
  64-phase cap halves the nominal 128 phases to four internal samples per output pixel on average
  per cycle.
- Evidence: Filling all 64 strata of the capped cycle with a reordered Sobol sequence improved
  a horizontal camera pan over vertical wires but increased error on horizontal wires in a
  diagonal turn. Keep the centered Halton sequence and measure additional camera paths before
  changing the order.
- Progress: During a camera rotation, the upscaler broadens the confidence footprint below
  the render scale where the jitter cycle reaches its cap. It reuses the same samples and history.
- Evidence: In a 192 × 108 to 768 × 432 Vulkan replay, mean display RGB error against a 3×
  reference fell by 5.1–7.1% over the turning frames in the three wire panels. Consecutive-frame
  differences after stopping fell by 23–26%. The 40-frame stationary control at 25% scale and
  the 40-frame camera turn at 50% scale match their baselines pixel for pixel.
  The separate 480 × 270 fence regression measures 11.63 to 11.10 display levels against
  its 3× reference at 25% scale.
- Cost: In four paired lavapipe runs of 40 frames at 25% scale, median paired changes were
  −2.7% in temporal upscaling and +0.2% for the whole frame. The paired p95 changes were −6.1%
  and −6.0%. Two paired 50% runs had median-time changes of +1.6% for temporal upscaling and
  +2.5% for the frame. The 25% frame medians varied from −21.5% to +11.8% between pairs.
- Evidence: native TAA now uses the upscaler's depth and motion test on contrasted receivers
  uncovered by moving foreground geometry. The moving-bar Vulkan fixture keeps its original
  per-phase limit and measures mean contrast 0.3770 in fast motion against 0.3789 at rest.
  In a matched 24-frame grille move at 1.5 pixels a frame and 960 x 540, the lowest contrast
  ratio against the 3x supersampled frames rises from 65.3% to 84.7%. Mean linear luminance
  error falls from 17.44 to 7.19 points, with signed mean error changing from +4.37 to -7.12
  points. The stationary grille and matched camera pan compare pixel for pixel.
  In four alternating lavapipe runs of 36 timed frames per case, the TAA median goes from
  32.67 to 36.62 ms while the grille moves and from 24.59 to 26.20 ms at rest. The whole-frame
  medians are 77.95 to 88.99 ms and 74.12 to 73.91 ms, respectively.
- Done when: Record coverage holes, frames to converge, shimmer, edge contrast and GPU time at rest
  and during fast turns. Choose phase and minimum-size rules that also bound latency after a scale
  step.
- Related: std.prism.postprocess.022, std.prism.postprocess.030

### std.prism.postprocess.026 — Reject stale translucent and emissive history without erasing fine detail

- Tags: #investigate #validate #gpu #image #rendering #3d
- Next: Compare separate composition confidence and translucent motion on moving glass,
  particles, animated displays, water and specular flashes. Move the opaque backdrop independently
  and replay layers with similar mask strengths before and after the move.
- Evidence: A relative fall in a weak mask now discounts stale history only where neighboring
  history samples also covered the pixel. On a backlit grille with an 18%-opaque moving pane,
  the mean linear luminance loss in its wake on the first frame falls from 4.61 to 1.78 percentage
  points with 75% internal resolution and from 2.63 to 1.38 points in native TAA. On the sixth
  upscaled frame it falls from 3.59 to 1.19 points. Across seven stationary reference frames, the
  maximum difference is one sRGB code value.
- Cost: The departure test samples the existing mask history. At 720p on lavapipe, the median
  anti-aliasing pass takes 63.3 to 56.7 ms at native resolution and the temporal upscale pass takes
  60.6 to 59.5 ms at 75% internal resolution, across 18 timed frames per version. The median full
  frame at 75% varies from 105.7 to 109.0 ms.
- Evidence: when the last transparent draw leaves a native TAA view, the previous mask
  identifies pixels that need a fresh jitter-corrected sample. With linear-light presentation,
  the departing box fixture's linear red was 0.60446 against a fresh reference of 0.62957.
  It now matches 0.62957 at the same tolerance. A separate 960 x 540 grille replay shows
  a first-frame luminance deficit of 1.025 to 0.016 percentage points and an eight-frame
  RMS error of 4.71 to 4.15 points. The stationary frames match their baseline pixel for pixel.
  In four alternating 28-frame lavapipe runs, the native TAA median was 39.15 to 42.78 ms,
  with the two updated run medians at 39.40 and 47.35 ms.
- Evidence: Native TAA packs the reactive strength and signed RGB change into one four-byte
  history texel. The chroma estimate is centered over the jittered neighborhood,
  and a stationary display can release stale color at stable coverage. Color direction separates
  a palette change from the strength fluctuation of a steady tint.
- Evidence: After an orange/cyan feed inversion at fixed opacity, the first 896 × 504 frame's
  mean RGB error against the stabilized reference falls from 52.11 to 19.83 display codes in the
  pattern. On frame eight it falls from 19.18 to 6.08 codes. The steady control differs by less
  than 0.25 codes on average across the full frame for the sampled jitter phases.
- Cost: Three paired Vulkan runs on lavapipe at 896 × 504 measured 96 warmed frames per variant.
  On the switching display, median TAA time went from 60.57 to 57.06 ms and p95 from 74.09 to
  78.68 ms. Frame median and p95 went from 110.41 to 110.15 ms and 151.58 to 149.15 ms. On the
  steady display, the TAA median went from 47.33 to 54.69 ms and frame median from 97.48 to
  107.96 ms. Native mask storage is four bytes per texel.
- Evidence: The temporal upscaler compares jitter-centered tint with a neighborhood from its
  resolved history on a stationary backdrop. The full current footprint has to support a color
  reversal before it discounts accumulated color. In the 896 × 504 replay at 75% render scale,
  mean RGB error after the palette change falls from 86.97 to 71.61 display codes on frame one
  and from 57.27 to 25.91 on frame eight. The steady control differs by less than 0.03 codes on
  average across the full frame for the sampled jitter phases. The rejection uses four gated
  history samples and the existing images.
- Cost: Three paired Vulkan runs on lavapipe at 896 × 504 and 75% render scale measured 96
  warmed frames per variant. On the switching display, median upscale time went from
  72.53 to 83.02 ms and p95 from 95.66 to 107.29 ms. Full-frame median and p95 went from
  112.40 to 131.40 ms and from 147.13 to 190.28 ms. On the steady display, frame median
  went from 114.36 to 121.27 ms.
- Done when: Bound residual after disappearance and contrast loss while present for both paths. Test
  skipped views, camera cuts and animated materials with a stationary mesh. Report the cost and
  storage of additional inputs.
- Related: std.prism.postprocess.022, std.prism.validation.035

### std.prism.postprocess.027 — Separate lighting trails from final reconstruction trails

- Tags: #test #investigate #gpu #rendering #3d
- Next: Replay a moving light and occluder across contact shadows, foliage, glossy water and two fog
  volumes. Disable one history at a time for AO, diffuse, reflections, fog and final reconstruction.
  Compare the first affected pixel before and after each resolve.
- Evidence: The final resolve can accumulate a signal that has already been temporally filtered
  upstream.
- Evidence: Canopy Single at 960 x 540, High, half resolution and a 32-frame turn on Vulkan
  Lavapipe. Each replay produced 35 images. From the archive to the renderer before this change,
  moving error rose from 2.01 to 2.14 levels with the gather and from 1.64 to 1.76 levels
  with the gather disabled. With spatial upscaling it was 1.794 and 1.795 respectively.
  The temporal variation was 2.31 and 2.48 with temporal upscaling, versus 1.99 and 1.98
  with spatial upscaling.
- Evidence: Limiting cubic overshoot in rotation brings moving error to 2.00 levels, variation
  to 2.29 and the error eight frames after stopping from 1.43 to 1.34. The nine Vulkan
  upscaling cases include a turning fence at half and quarter resolution.
  On the newer renderer, poses 22, 23 and 30 give 2.34 to 2.16 levels on Canopy Single.
  Periscope Silver averages 2.10 levels on both versions over those poses, with the
  lower-left crop rising by 0.14 to 0.34 levels and the stop-eight error falling from
  1.61 to 1.58.
- Done when: Attribute each residual to a pass and give its decay at 30, 60 and 120 Hz. Check fog
  entering glass, reflected sky and silhouette edges against a fresh frame. Keep an all-history-off
  control and record the cost of each ablation.
- Related: std.prism.postprocess.014, std.prism.postprocess.020, std.prism.postprocess.022,
  std.prism.gi.008, std.prism.validation.027

### std.prism.postprocess.028 — Select a spatial reconstruction fallback at equal cost

- Tags: #optim #validate #gpu #image #rendering #3d
- Evidence: Spatial upscaling interpolates along a diagonal when the two sides continue in
  the neighboring texels. Elsewhere it keeps the bounded Lanczos-2 reconstruction. A fixture
  checks both diagonal directions, premultiplied edge coverage and an isolated bright texel.
- Evidence: In a 12-frame Vulkan pan at 832 by 468, with 50% internal scale, mean RGB error
  over the three panels falls from 3.69 to 3.14 display levels against a linear-resampled 3×
  replay. The shallow blue diagonals improve from 4.37 to 3.41. At 67% scale the same panel
  region goes from 2.50 to 2.30, and a narrow-stroke variant at 50% goes from 3.60 to 3.07.
  An eight-frame pan at 831 by 467 and 57% scale goes from 3.04 to 2.76 in the panel region.
- Cost: Three paired Lavapipe runs with 48 warmed frames each measure a spatial pass median
  of 10.89 to 10.14 ms and a GPU frame median of 36.77 to 33.01 ms. A confirmed diagonal uses
  eight texel reads. A rejected candidate can read four support texels before the sixteen-tap
  filter. No additional pass or image is needed.
- Next: Compare with bilinear on scene UI, HDR edges and alpha cutouts, and measure dense fine
  detail on hardware. Include native TAA followed by spatial upscale and history-free first frames.
- Done when: Publish time, ringing, edge spread, coverage and texture contrast for even and odd
  targets. Choose a fallback per device capability and verify a clean transition when temporal
  history becomes available.
- Related: std.prism.postprocess.022, std.prism.postprocess.025

### std.prism.postprocess.029 — Reduce sharpening traffic without sharpening away camera blur

- Tags: #optim #validate #gpu #image #rendering #3d
- Next: Measure the standalone RCAS and output-overlay copy on integrated and discrete GPUs.
  For shutter blur, use the surviving stationary contribution to control sharpening in both the
  shutter-only path and when shutter blur and aperture are combined. Check temporal confidence
  after reconstruction and consider fusion on paths that share bloom and metering inputs.
- Evidence: The standalone pass can read five RGBA16F texels and write one per output pixel,
  or 23.89 GB/s at 4K60 before caching. The aperture composite already has sharp and blurred
  contributions separately, so a view with depth of field alone needs no standalone filter.
  Output overlays still need a writable target.
- Done when: Report hardware traffic and frame span on both GPU classes. Keep flat HDR fields
  and alpha exact. Bound ringing, shadow noise and change in the shutter profile. Preserve
  overlay order and the signal consumed by the histogram and bloom.
- Related: std.prism.postprocess.021, std.prism.postprocess.022, std.prism.postprocess.037,
  std.prism.postprocess.038

### std.prism.postprocess.030 — Account for output-size work in dynamic resolution

- Tags: #optim #test #gpu #rendering #3d
- Progress: dynamic resolution budgets the measured graphics-queue time of temporal upscale,
  sharpen and output separately from scene pixels. A 96-frame replay with three-frame timing
  delay reduced missed deadlines from 28 to 7 at both 16.6 and 33.3 ms. Manual scale and the
  timing-only controller keep their existing behavior.
- Next: replay measured scale sweeps and compare transient workloads, render-graph changes
  and output resizes. Measure detail during rapid motion at the same deadline.
- Evidence: For a modeled 24 ms frame including 12 ms fixed, the continuous square-root prediction
  of 0.832 yields 20.3 ms instead of 16.6. The idealized fixed-cost model needs 0.619 before
  snapping.
- Done when: Compare missed deadlines, oscillations, recovery time and detail at 16.6 and 33.3 ms.
  When fixed work alone exceeds target, expose the condition and evaluate a bounded optional-effect
  fallback. Preserve manual scale and fixed reference behavior.
- Related: std.prism.postprocess.021, std.prism.postprocess.025

### std.prism.postprocess.031 — Reduce exposure jumps at histogram bin boundaries

- Tags: #investigate #test #gpu #image #rendering #3d
- Progress: Preserve the weighted mean log luminance inside each of the 64 bins.
  Each workgroup packs the count and offset into one shared atomic per texel and reduces
  them separately into eight global stripes totaling 4 KiB. Percentiles and adaptation keep their existing controls.
- Evidence: The Vulkan flat-field regression crosses the boundary between luminances 1.190 and
  1.195. The old output jumps by over one display code. The revised meter tracks the continuous
  exposure within 0.006 EV and adjacent output samples stay within one display code.
- Cost: On lavapipe at 1080p, the exposure pass goes from 3.94 to 4.32 ms median and
  11.30 to 12.53 ms at p95 across 80 timed frames per version on the test scene.
- Next: Measure the remaining percentile error in high-contrast architecture and compare
  the histogram cost on integrated and discrete GPUs.
- Related: std.prism.postprocess.001, std.prism.postprocess.021

### std.prism.postprocess.032 — Keep adaptation predictable across cuts, views and manual exposure

- Tags: #test #design #gpu #image #rendering #3d
- Next: Step between daylight, a dark tunnel and black at 30, 60 and 120 Hz with dropped frames.
  Alternate two views, pause one and toggle manual metering, exposure compensation and grading.
  Compare wall-clock and fixed-frame paths in exposureConstants.
- Evidence: At speed 2 the reference takes 1.151 and 1.498 seconds respectively. Manual exposure
  preserves global color and shadow grading and the film curve at the same exposure value. Local
  exposure is driven by metering.
- The exposure resolve now meters immediately when the existing screen-space camera cut
  detector signals a cut. The next continuous frame resumes timed adaptation, and views that
  have no cut flag continue to use their existing exposure timing.
- Evidence: In a fixed 720 by 405 Vulkan replay, a bright-to-dark cut first differed from
  a fresh dark view by 73.73 mean RGB8 codes, and the reverse cut by 158.15 codes. Both
  now match pixel for pixel. A 42-frame control without cut detection also matches its
  previous output pixel for pixel. The native regression checks both directions, the first
  subsequent adaptation step and the independently metered control view.
- Cost: On lavapipe, two pairs of 60-frame cut replays measure a median exposure pass of
  3.13 to 3.06 ms and a median frame time of 264.42 to 270.83 ms. A stationary replay
  measures 3.12 to 3.17 ms for exposure and 274.60 to 272.44 ms for the frame. The resolve
  reads the existing one-texel cut flag in the existing dispatch.
- Done when: Verify independent EV states, percentile limits, black-frame hold and first-frame
  initialization. Define reset versus adaptation on cuts. Check time to 90 and 95 percent against
  the exponential reference, including speed zero.
- Related: std.prism.postprocess.001, std.prism.postprocess.031, std.prism.088

### std.prism.postprocess.033 — Avoid excess source filtering on odd-sized windows

- Tags: #optim #validate #gpu #rendering #3d
- Next: Measure the fixed-tap shader on hardware and check texture activity during live resizes.
  Compare shared-footprint reduction again if it can save GPU time across several odd parities.
- Progress: An odd source uses a fragment variant with fixed loop bounds for its parity. The
  general filter remains active on even extents, one-pixel axes and while the odd pipeline cooks.
- Validation: In 33 alternating warmed Lavapipe pairs at 3840×2160, 3841×2160, 3840×2161 and
  3841×2161, isolated source medians in milliseconds were 51.51 → 48.05, 82.01 → 67.76,
  85.17 → 69.33 and 105.18 → 84.86. For the last size, p95 fell from 133.56 to 99.16 ms.
  Output texels were bit-identical at all four sizes and four smaller extents using dark fields,
  repeated highlights and HDR corner impulses. A gated cook also preserved the exact filter
  output through both odd axes and one-pixel inputs, without a blocking pipeline compile.
  A tiled compute prototype improved only the both-odd case in the same software driver.
- Evidence: The current full-size cases use 13, 18, 18 and 25 bilinear samples per reduced texel
  respectively. Logical samples rise from 26.96 to 51.84 million across these sizes.
- Done when: Publish GPU time, instructions and texture activity for all four parities. Match border
  impulses, constant HDR energy, histogram weights and subpixel highlight motion against a CPU
  filter before adopting the faster path.
- Related: std.prism.postprocess.021, std.prism.shaders.002

### std.prism.postprocess.034 — Reduce the cost of metering when bloom is disabled

- Tags: #optim #gpu #image #rendering #3d
- Progress: With bloom and local correction off, the histogram meters even-sized frames
  directly. Each 16 × 16 group shares its filter samples and preserves the half-float input
  to the histogram. Odd frames, bloom and local correction still use the raster source. A
  pending pipeline also keeps that source until the direct pipeline can be adopted.
- Validation: In alternating warmed Lavapipe runs, median and p95 for the source plus
  exposure passes dropped from 20.32/36.86 to 15.96/32.77 ms at 1920 × 1080 and from
  67.36/106.12 to 49.89/89.02 ms at 3840 × 2160 (80 samples per path and size).
  The source removed 4,147,200 and 16,588,800 bytes of transient resources respectively.
  Peak live bytes fell by the same amount at 1080p and held at 110,592,000 at 4K.
  The synthetic frame shifted by less than 0.000005 EV. The Vulkan test gates compilation
  and moves an HDR impulse across tile and frame boundaries. Both paths stay within
  0.0005 EV and one 8-bit channel code at each step. The 4K whole-frame p95 varied between
  runs on the software driver.
- Next: Repeat on hardware. Include the local grid and final lookup at strengths 0.125 and
  0.25, and compare percentile distribution and halos as highlights move.
- Done when: Report total GPU cost and peak bytes with and without bloom. Verify the percentile
  distribution, EV trajectory and halo tolerances against the existing filter. Keep a single source
  when both consumers benefit.
- Related: std.prism.postprocess.001, std.prism.postprocess.021, std.prism.postprocess.031,
  std.prism.postprocess.033

### std.prism.postprocess.035 — Fit bloom dispatches and storage to device limits

- Tags: #optim #robustness #memory #gpu #rendering #3d
- Next: Check the six-level chain against maxStorageBufferRange, descriptor limits and allocation
  budget before creation. Exercise a 128 MiB limit, odd 8K targets and level counts down to one.
  Compare split ranges, texture mips and grouped downsampling once raw levels repeat.
- Progress: The planner checks the largest workgroup grid and the storage range before declaring
  bloom. When the combined range is too large, the final upsample writes a separate buffer while
  the smaller levels keep their existing layout. If the half-size output itself exceeds the
  range or grid, the quarter-size level is the output. The planner retains as many smaller
  levels as fit, and metering continues if even the quarter-size level cannot run.
- Validation: At 7681×4321, Lavapipe accepts 42.18 MiB and 126.56 MiB bindings under a 128 MiB
  limit. The total bloom storage remains 168.74 MiB with one extra buffer descriptor. A uniform
  HDR input matches the expected sum within 0.0002 at both corners. At 131×131, the original
  89,360-byte binding fails under a 67,600-byte limit. The separate output and the unbounded
  chain produce identical bloom floats and displayed pixels. The 48-byte shader push layout
  is unchanged. At 7681×4321 under a 64 MiB limit, the quarter-size plan uses 42.15 MiB in total
  and retains five downsampled levels. Both corners match the expected HDR sum within 0.0002.
  At 131×131, the quarter-size chain and a single downsample under an exact 16 KiB limit match
  the half-size result for a uniform field. The multi-level fallback also brightens a small
  highlight, and metering alone produces identical pixels when the limit is one byte lower.
- Evidence: At 7680×4320 six levels need about 168.71 MiB in the vec4 buffer. Five down and five up
  dispatches introduce nine internal barriers before the output transition.
- Done when: No oversized binding or invalid dispatch reaches the driver. Document fallback and peak
  memory. Measure barrier and dispatch cost, and check summed HDR precision and level energy under
  each representation.
- Related: std.prism.postprocess.023, std.prism.postprocess.033, std.prism.shaders.002

### std.prism.postprocess.036 — Keep bloom spread stable across resolution and motion

- Tags: #validate #design #gpu #image #rendering #3d
- Evidence: Between 1080p and 2160p, the pyramid shifts weight from its finest level to one
  coarser level in proportion to the change in log2 height. The 1080p sign render is identical.
  In Vulkan captures of a fixed HDR impulse at intensity 0.025, the 60–110 equivalent 1080p pixel
  ring held 28 percent of the 1080p halo energy at 2160p before the change, and 100 percent after.
  At 1440p it improves from 66 to 86 percent. A painted-impulse test checks energy and angular
  spread at all three heights.
  The added 30 by 16 level costs 7.5 KiB at 3840 by 2160. The regular shader handles the unweighted
  steps. In an alternating lavapipe run, the bloom pass median went from 21.1 to 19.8 ms at 1080p
  and from 98.5 to 79.5 ms at 2160p, with substantial run-to-run variation (12 frames per build
  at each height).
- Evidence: Below 1080 lines, the same weighted passes transfer part of the coarsest level to
  the finest one. The adjustment fades as the coarsest level approaches thumbnail size. At
  540p, the mean linear RGB error of the orange sign's halo against the reduced 1080p view
  falls from 0.305 to 0.152 percentage points in the crop, with the no-bloom views subtracted
  at each resolution. The 1080p render matches pixel for pixel. Painted impulses at 540p and 720p
  preserve energy and keep the angular tail within the existing resolution tolerances.
- Cost: At 960 by 540, six paired Lavapipe replays with 144 warmed frames per version measure
  a bloom median of 13.81 to 13.93 ms and p95 of 23.14 to 22.48 ms. The reduced spread uses
  the existing number of levels, dispatches and images.
- Next: Measure peak flicker and dark-field lift on moving emitters crossing the image edge.
  A wider replay isolates halo radiance from emitters outside the narrow bloom source.
  Compare fields of view and reproduce the timing on hardware.
- Done when: Moving emitters retain a stable angular halo through resizes and camera motion, and
  measurements bound energy near the edges at every preset.
- Related: std.prism.postprocess.022, std.prism.postprocess.035

### std.prism.postprocess.037 — Preserve shutter travel and opposing motion at high resolution

- Tags: #feature #validate #gpu #image #rendering #3d
- Next: Compare diagonal and opposing bars, a wheel, particles and a transparent pane against
  integrated reference subframes at other shutter angles. Measure the 8K case on hardware.
- Evidence: The shutter radius budget grows with the long edge from 20 to 48 pixels through 4K.
  At 4K, a 180-degree shutter during a lateral camera move of five percent of the frame width
  measures a 48.4-pixel half-span against 48.0 pixels from 48 integrated Prism subframes. The
  wider search reaches stationary receivers three tiles away. The 3–24 taps per pixel leave
  visible steps on long paths, and the half-span is capped at 48 pixels beyond 4K. Translucent
  pixels share the velocity behind them.
- Evidence: On lavapipe, the combined bounds and reconstruction median changes by +6.4% at 4K
  and −7.6% at 1080p for the 180-degree shutter. At 4K with a 45-degree shutter, it changes
  by −2.7%. Each median uses ten timed frames per version over two interleaved runs.
- Evidence: The bounds store the strongest horizontal and vertical spans in the existing tile
  texture. At a crossing, the reconstruction samples both directions at each shutter instant
  and lets the closer valid donor cover the farther one. In a 1920 × 1080 fixture with an amber
  and cyan bar and a 180-degree shutter, mean linear RGB error in the central 90 × 90 region
  falls from 3.51 to 1.44 percentage points against 48 integrated, unblurred Prism renders.
  The short tap budget still leaves steps at the intersection.
- Cost: On lavapipe, the median for the two blur passes is 81.00 to 86.53 ms in the
  crossing and 77.67 to 79.06 ms with only one bar moving at 1080p (32 measured frames
  per version and scene). A 4K camera pan measures 1576.44 to 1592.60 ms (18 frames per
  version). The one-bar and 4K pan renders match before and after, pixel for pixel.
  Long single-path sweeps now stagger tap positions when a shutter stratum spans more
  than one output pixel. Compatible lateral receivers combine complementary phases in
  2 KiB of workgroup memory. The shared estimate requires matching packed source color,
  depth and motion. The workgroup stores color only where a phase estimate changes it.
  Two moving pixels with the same color, depth and motion can use 18 taps each for longer
  sweeps. The existing limit for independent reconstruction is 24 color taps per pixel.
  In a 3,840 × 512 Vulkan pan across thin lights with a 180-degree shutter, mean absolute
  linear RGB error in the light panel falls from 0.292 to 0.161 percentage points against
  96 integrated Prism subframes. RMS error falls from 0.737 to 0.416 points. The emitter
  regression checks that the reconstructed trail fills the gaps between old tap positions.
  In two alternating lavapipe runs per variant at 3840 × 2160 with ten timed frames each,
  median reconstruction goes from 1,403 to 1,378 ms and p95 from 1,531 to 1,660 ms.
  Whole GPU frame medians go from 3,886 to 4,069 ms, with paired medians of 3,749 to
  3,856 ms and 4,199 to 4,131 ms. The 1280 × 720, 45-degree shutter control matches
  pixel for pixel.
- Done when: Measure path length, double edges, depth leakage and p95 at 1080p, 4K and 8K. State a
  quality budget for clipping travel. Check no-history, cut, sky rotation and invalid projection
  fallbacks.
- Related: std.prism.postprocess.003, std.prism.postprocess.022, std.prism.postprocess.026

### std.prism.postprocess.038 — Scale the circle of confusion with output height

- Tags: #feature #validate #gpu #image #rendering #3d
- Evidence: At 4K with a 50 mm lens at f/1.8 focused at two meters, the equivalent radius of a
  light at 59.9 m grows from 24.6 to 31.3 output pixels. Its thin-lens radius is 31.0 pixels.
  The matched 1080p capture is identical. The existing background gather now supports up to 16
  half-resolution pixels; it loads the extra tile ring only for wide background bokeh and skips
  tiles outside the disk. Foreground gathers retain their 12-pixel bound.
- Cost: On lavapipe at 4K, the median bokeh pass takes 171.3 to 256.9 ms and the three depth-of-field
  passes take 501.6 to 583.0 ms across ten timed frames per version. The wider gather requires
  additional workgroup storage and no additional frame textures or passes.
- Progress: The prefilter uses direct depth texels at native size without jitter and writes
  layer color only when it has coverage. A fully single-layer 4K frame skips 15.82 MiB of
  half-resolution color stores. The composite derives its exact bilinear weights from pixel parity.
- Validation: 32 captures at 961×541 and 779×2160 match byte for byte, across far highlights
  and a foreground focus pull. Four alternating UHD runs on Lavapipe capture 24 timed frames per
  build in each scene. The median for all three passes is 548.5 to 525.0 ms in the far scene and
  538.5 to 496.5 ms in the mixed scene. Individual run medians span 471.5 to 653.3 ms.
- Next: Measure radial energy and radius error against integrated lens samples at 1440p and 8K,
  and profile strongly defocused foreground and background separately on hardware.
- Done when: Large apertures retain their intended spread within a measured time and memory
  budget. Verify orthographic, invalid focus, disabled and unsupported-depth fallbacks.
- Related: std.prism.postprocess.003, std.prism.postprocess.023

### std.prism.postprocess.039 — Keep foreground coverage and highlights through focus transitions

- Tags: #validate #test #gpu #image #rendering #3d
- Next: Track a focus pull across hair, a fence over a bright sign, glass and small HDR emitters.
  Inspect near and far gathers, the coarse aperture guide and the final composite where radii cross
  8 to 10 half-resolution pixels. Compare opaque depth, MSAA and reduced internal size. Check
  sharp background detail behind oblique foreground silhouettes and where only one side of the
  background is visible.
- Evidence: Near bokeh now gathers foreground opacity around its own footprint, independently of
  the lighting moments. At 720p, a 50 mm lens at f/1.4 focused at two meters reduces the peak
  blue-channel loss when a foreground lamp turns on from 4.3 to 2.4 percentage points on a cyan
  backdrop. Across focus distances of 1.6, 1.8 and 2.0 meters, the previous losses above 2.5
  points disappear. The aperture reference integrates 80 displaced Prism views.
- Evidence: Matching focused samples across a blurred foreground silhouette reduce mean linear
  RGB error on the hidden marks of the 720p panel by 15.5% at 1.8 meters and 20.0% at 2.0 meters,
  measured against the aperture references. With focus at 1.6 meters the panel is defocused and
  the matched capture is identical. The narrower reconstruction uses the existing tile guide
  and falls back to the disk gather where the focused samples lack support.
- Cost: The coverage guide uses one additional RGBA16F texel per 16 by 16 output tile. With the
  wide foreground in view, lavapipe's median for the three depth-of-field passes is 60.9 to
  63.9 ms at 720p and 135.3 to 122.9 ms at 1080p across 14 frames per version. The variation
  across the runs is larger than these differences.
- Cost: The paired search reuses the tile guide to skip blocks without a focused donor. For the
  same panel, the three-pass median on lavapipe changes from 82.8 to 85.3 ms at 720p with focus
  at 1.8 meters and from 60.6 to 61.1 ms with focus at 2.0 meters. At 1080p and 2.0 meters it
  changes from 140.0 to 128.8 ms. Each comparison uses 14 timed frames per version.
- Evidence: The narrow far gather now blends its sparse tap sets around the 3- and 6-pixel
  half-resolution thresholds, reusing shared taps. In a matched 832 by 468 Prism focus pull across
  small HDR lamps, normalized linear RGB variation between adjacent frames falls from 0.83 to 0.39
  and from 0.94 to 0.36 at those crossings. A Vulkan regression exercises both thresholds with a
  0.05-pixel radius change and verifies that the highlight still contributes to both frames.
- Cost: The blend fetches the union only in the two transition bands and uses at most 24 taps.
  Across six paired lavapipe runs (198 sweep frames per version), the median for the three
  depth-of-field passes is 85.8 to 89.2 ms and the full-frame median is 142.2 to 149.2 ms. With
  focus held in the second band, the three-pass median is 84.1 to 85.2 ms across 102 frames per
  version. The blend adds no pass or texture.
- Done when: Bound energy loss, silhouette bleed, temporal popping and foreground coverage error
  across the entire frame against an aperture integral. Record errors on newly revealed background
  separately from the in-focus plane.
- Related: std.prism.postprocess.003, std.prism.postprocess.022, std.prism.postprocess.038

### std.prism.postprocess.040 — Validate tone curves and grading against explicit reference transforms

- Tags: #test #conformance #image #gpu #rendering #3d
- Next: Freeze exposure and compare tonemap.swg against Khronos PBR Neutral, a pinned AgX
  configuration with default and Punchy looks and the documented Stephen Hill ACES fit. Measure the
  fit separately against a named ACES output transform. Include neutral ramps, skin, saturated
  primaries and high-intensity sweeps.
- Evidence: The fitted ACES and polynomial AgX paths need separate tolerances from full reference
  color pipelines.
- Done when: Publish reference versions, white point, exposure and display transfer. Bound hue
  shift, gray tracking, clipping and near-black error per mode. Verify finite output and neutral
  grade behavior with manual and automatic exposure and with the film override.
- Related: std.prism.postprocess.001, std.prism.postprocess.004, std.prism.postprocess.032

### std.prism.postprocess.041 — Define LUT domains for SDR looks and HDR grading

- Tags: #design #validate #gpu #image #rendering #3d
- Next: Exercise identity, channel permutation and saturated .cube tables at 17, 33 and 65 samples
  per axis. Compare texel-centered trilinear and tetrahedral interpolation at the boundaries and in
  dark ramps. Specify a separate scene-log shaper and placement for HDR grading.
- Evidence: colorlut.swg accepts unit-domain 3D tables of size 2–65. presentScene samples after sRGB
  encoding and before grain.
- Done when: Zero strength and identity preserve controls within declared precision. Measure
  interpolation error, memory and time. Reject unsupported domains explicitly and preserve existing
  display-referred SDR looks through view changes and reload.
- Related: std.prism.postprocess.004, std.prism.postprocess.040

### std.prism.postprocess.042 — Define coverage and overlay composition through presentation

- Tags: #design #test #image #gpu #rendering #3d
- Next: Compare display-space and linear-light composition for white hair over black, translucent
  colored edges and exported cutouts reimported over two backgrounds. Trace premultiplication and
  transfer through tone mapping, bloom, LUT and readback. Toggle identical markers in output and
  screen overlays.
- Progress: presentScene composites partial coverage over opaque clear colors in linear display light.
  The output triangle decodes the clear color per vertex. A fullscreen shader test checks that
  fifty percent white over black gives 188 out of 255 instead of 128 and exercises transparent clear
  colors as a control. On a 960 × 540 translucent leaf, mean absolute RGB error against the same
  scene with an opaque mesh backdrop of the same color falls from 45.29 to 0.02 codes (126,465 leaf
  pixels). The transparent clear-color capture matches before and after.
  The CPU 4× MSAA gallery golden also records linear composition. It changes 183 RGB
  pixels and preserves alpha throughout. Display-space composition reproduces the old golden.
  The nine debug overlay and four scene mark images also use the linear-light result.
  Disabling only linear coverage reproduces all 13 previous references. The new references
  preserve alpha in every pixel and record the brighter partially covered lines and shapes.
  In 24 timed frames per version at 1080p on lavapipe, median output time was 12.10 to 12.16 ms on
  the leaf and 16.12 to 16.87 ms with an additional fullscreen translucent pane. Whole frames
  took 44.97 to 44.09 ms and 75.05 to 75.59 ms, respectively.
- Done when: Document the contract for display, screenshots and transparent export. Assert expected
  alpha and edge values at zero, partial and full coverage. Check that overlays intended as UI do
  not contaminate metering, bloom or HDR scene luminance.
- Related: std.prism.postprocess.004, std.prism.postprocess.032, std.prism.postprocess.041

### std.prism.postprocess.043 — Control quantization noise and grain on display gradients

- Tags: #test #validate #gpu #image #rendering #3d
- Next: Capture static and animated ramps with grain isolated. Include near-black gradients,
  repeated frame phases and intermediate alpha. Compare fixed triangular noise with blue-noise
  alternatives and inspect the signal after video encoding.
- Evidence: The output uses fixed dither and a separate animated grain phase. Bloom on the
  visible clear color uses fixed stochastic rounding to its two neighboring display codes.
  At 1280 x 720 the dark orange halo crop's RMS error against the floating render falls from
  0.156 to 0.072 RGB codes after averaging 5 x 5 blocks. The RGBA8 frame with bloom off,
  RGBA8 transparent-clear frame and floating capture match their baseline bytes.
  The Vulkan test verifies the mean of a fractional display code in RGBA8, RGB10A2 and RGBA32F.
  In four alternating runs of 28 timed frames at 1280 x 720 on lavapipe, the RGBA8 output
  median went from 11.25 to 14.55 ms with bloom and from 5.82 to 5.09 ms at zero bloom.
  Whole-frame medians with bloom were 139.39 and 151.86 ms. The two baseline output runs
  with bloom had medians of 10.87 and 14.66 ms.
- Done when: Report mean bias, code histogram, spectral peaks, banding and frame differences before
  and after video encoding. Verify reproducibility with a fixed phase, correct quantization step per
  target and no unintended double transfer.
- Related: std.prism.postprocess.004, std.prism.postprocess.040, std.prism.postprocess.042

### std.prism.postprocess.044 — Keep lens falloff and dispersion aligned with the optical center

- Tags: #test #validate #image #gpu #rendering #3d
- Evidence: Vignette and dispersion follow the principal point of the unjittered perspective or
  orthographic projection. On a wide shifted flat field, opposing patches differ by less than
  one display code. Centered lenses and disabled optics match their prior output pixel for pixel.
- Next: Measure corner loss in stops with a cropped lens and compare bloom over partial coverage.
  Measure the incremental output cost on integrated and discrete GPUs.
- Done when: Crops retain the lens center and partial coverage shows no dark fringe in the
  combined bloom and optics path.
- Related: std.prism.postprocess.003, std.prism.postprocess.042, std.prism.025

### std.prism.postprocess.045 — Match the dark areas of an imported editor view

- Tags: #bug #gpu #rendering #image
- Evidence: DerelictCorridor, textured direct light without shadows, each view cropped to the same field as the
  reference capture. The darkest 40% of the picture is 2 times brighter than in it on camera 20, 1.7 times on
  camera 26, and 1.1 to 1.6 times on most others, while bright areas stay within 10%. Camera 20
  lacks the darkening toward the edges; camera 26 has a gray haze around the window and lifted cracks in the rubble.
  The Scope viewport was wider than the reference one, which weakens the vignette inside the crop.
- Next: Capture both renderers at the same aspect ratio, then disable the vignette, the bloom, the fog and the
  local exposure in turn, in both, on cameras 20, 26, 23 and 8.
- Done when: The dark areas of these cameras are within 10% of the reference with the imported settings alone.
- Related: std.prism.postprocess.040, std.prism.postprocess.044
