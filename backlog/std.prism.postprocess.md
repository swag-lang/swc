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
- Next: compare local strengths on the noon and afternoon Sponza views with exposure compensation
  fixed; tune the bilateral radius and luminance range to preserve highlight and shadow detail
  without halos, then measure the pass on GPU.
- Next: Save linear scene color, exposed HDR and display output on an interior-to-court walk.
  Sweep local strength 0, 0.125 and 0.25 with bloom off and on. Compare PBR Neutral, ACES and
  AgX at fixed input before enabling metering. Record clipped fraction, chroma shift, halo
  width, adaptation time and p95.
- Done when: the noon atrium keeps detail in the sky, the sunlit floor and the arcades in one
  frame without manual compensation, and the local operator does not halo along the arches.
- Related: std.prism.gi.001, std.prism.gi.002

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
- Next: repeat the lighting-pass comparison along the Sponza camera path on a GPU, measure
  temporal quality there, and measure the cost of the still-texel depth test of the upscaler,
  which gathers the previous depth of every still texel and searches the neighborhood of those
  next to a nearer surface.
- Done when: Sponza rendered at 67 % of 1280x720 and upscaled stays within an agreed FLIP of the
  native frame, thin geometry does not shimmer under a moving camera, the moving occluder leaves
  no trail, the reviewed CPU references pass, and the lighting cost falls with render resolution.
- Related: std.prism.gi.001, std.prism.026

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
- Done when: a moving camera and moving objects match an offline camera at matching focus,
  aperture and shutter settings, including at depth edges, and each optical effect can be
  toggled independently.
- Related: std.prism.gi.001, std.prism.postprocess.001

### std.prism.postprocess.004 — Present to HDR displays through a wide-gamut color pipeline

- Tags: #feature #conformance #gpu #rendering #image #3d
- Evidence: frames are tone mapped to standard dynamic range sRGB; HDR displays and wide gamuts
  receive the same image.
- Next: present through an HDR10 (PQ, Rec. 2020) or scRGB swapchain where the display reports
  HDR, with a tone mapper that targets the display's peak luminance and an SDR path that stays as
  today; keep the working color space explicit (linear Rec. 709 today, Rec. 2020 as an option)
  and convert material colors at import.
- Next: Use neutral and saturated ramps, a diffuse white card and a small bright emitter.
  Capture linear input and encoded output and measure display luminance, white point and gamut
  clipping on a supported screen. Check monitor switching and SDR fallback against a stored SDR
  control.
- Done when: a scene presented on an HDR display shows highlights above SDR white without
  shifting mid-tones, and the SDR output is unchanged.
- Related: std.prism.postprocess.001, std.screen.005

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
  Recovery takes six or twelve measurements per step. Low and Medium target 60 fps with
  floors of 50% and 60% per axis. High and UltraHigh target 30 fps with floors of 50% and 60%.
  Reference stays fixed. Each floor is relative to the preset's largest allowed render size.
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
- Next: let the host give its own `targetMs`. A viewer such as Swag Scope may aim at 33 ms where a
  game aims at 16.6. Classify the device (integrated, shared memory, `deviceLocal` heap size) only
  to start a weak one at its `minScale`, so the first frames do not wait for the controller.
- Done when: the Bistro exterior at High on the Arc renders below its window size by default and
  holds a stated frame budget, a discrete GPU keeps its native resolution, and a step of the scale
  leaves no visible burst of noise.
- Related: std.prism.postprocess.002, std.prism.082

### std.prism.postprocess.007 — Refresh fog extinction where a local volume changes

- Tags: #bug #gpu #rendering #3d
- Next: Move, resize and remove an absorbing volume with a fixed camera and persistent weak
  atmosphere. Compare both footprints to a fresh render. Invalidate changed cells in
  foglight.swg independently of the light history and keep the particle rejection mask.
- Evidence: With fully accepted history the old share decays as (1 − blend)^n. High at 0.08
  takes 36 frames to fall below 5%, UltraHigh at 0.04 takes 74. These bounds describe the filter
  with unit history weight.
- Done when: At 30, 60 and 120 Hz the edited region reaches the fresh transmission within 0.01
  in two frames. Check unchanged-region variance against a stationary control with a proposed 5%
  allowance. Repeat with overlapping volumes.
- Related: std.prism.postprocess.014, std.prism.validation.027

### std.prism.postprocess.009 — Apply fog's horizon to surface rays and the sky

- Tags: #bug #gpu #rendering #3d
- Next: Use uniform absorption 0.1 per unit, no noise, near 0.1, maxDistance 5 and horizon 10.
  Compare sky, opaque and blended cards at 10 and 40. Share a world-ray endpoint for
  fogcompose.swg and blended.swg, including authored in-scattering in fogtail.swg.
- Evidence: With integration starting at 0.1, the axial sky gives exp(−0.99) ≈ 0.372 while the
  surface at 40 gives exp(−3.99) ≈ 0.0185. Both surface paths already extend past the grid.
- Done when: Along a common ray, all three stop accumulating at the same endpoint within 0.01
  absolute transmission. Check corners, orthographic views, surfaces inside the grid and horizon
  zero. Define behavior for a horizon shorter than the grid.
- Related: std.prism.postprocess.013, std.prism.validation.027

### std.prism.postprocess.011 — Keep optional post-processing stages off the frame's critical path

- Tags: #bug #optim #robustness #gpu #startup #3d
- Evidence: the first bloom or auto-exposure frame creates
  every post-processing pipeline synchronously, including
  metering and local exposure when those settings are off.
  In a native Release test using a recording device, turning
  on bloom with auto exposure off attempted to create
  `exposure.local.comp`; refusing only that pipeline aborted
  the frame. Vulkan creation can wait for an in-flight build
  or compile a missed pipeline on the caller.
- Next: block just local exposure with bloom requested and
  test the inverse with metering enabled and bloom off.
  Adopt only the requested stages when ready and keep the
  previous output path available during preparation.
- Done when: an unused or pending stage cannot delay or
  abort presentation and each optional effect becomes
  available once the stages it uses are ready.

### std.prism.postprocess.013 — Keep near-camera fog independent of the distant grid limit

- Tags: #bug #gpu #rendering #3d
- Next: Vary maxDistance from 120 to 500 and 1,000 with a fixed near plane of 0.1 and cards at
  1, 5 and 10. Define the integration origin for each projection. Compare an explicit first
  segment with redistributed logarithmic slices, including local density around the camera.
- Evidence: FogSlices.of in fog.swg starts at max(near, far × 0.01). Integration skips the
  preceding segment. At range 120 and extinction 0.05 the axial transmission at 1.2 is 1 instead
  of about 0.942 from the eye.
- Done when: Uniform absorption agrees with Beer–Lambert within 0.01 for fixed visible distances
  throughout the sweep. Check the first slice on either side, off-axis rays, glass, opaque and
  blended surfaces and an eye inside a smoke volume.
- Related: std.prism.postprocess.009, std.prism.validation.027

### std.prism.postprocess.014 — Respond to fast light and wind changes without persistent fog trails

- Tags: #feature #gpu #rendering #3d
- Next: Pulse a local light, move an occluder, reverse the noise wind and cut the camera
  independently. Compare previousCell against fresh radiance and extinction. Evaluate time-based
  filter weights, local rejection and motion compensation for advected noise.
- Evidence: foglight.swg reprojects the world position while the two noise octaves drift at
  different speeds. The blend floor uses a per-frame weight.
- Done when: Publish decay in milliseconds, residual radiance and stationary variance at 30, 60
  and 120 Hz. Equal elapsed times give comparable decay. A cut rejects stale light and a
  lighting-only change preserves stable extinction.
- Related: std.prism.postprocess.007, std.prism.validation.027

### std.prism.postprocess.015 — Bound per-view fog memory before allocating the grid

- Tags: #optim #memory #gpu #rendering #3d
- Next: Account for both history images, integrated volume, column textures and optional R32F
  density in volumetricfog.swg. Compare a 12-pixel tile with 96 slices against 8 with 128 at 4K.
  Fit grid dimensions to a byte budget with hysteresis and safe history transitions.
- Evidence: Three RGBA16F volumes cost 24 bytes per cell. At internal 3840 × 2160 this gives
  47.46 MiB High and 379.69 MiB UltraHigh before a possible 63.28 MiB density grid. Depth
  rejection leaves dimensions unchanged.
- Done when: Report logical and peak resident bytes with one and two views, dynamic resolution
  and virtual shadows. Test allocation pressure and empty scenes. Target at least 30% less
  UltraHigh memory while preserving thin shafts and silhouette stability under the image checks.
- Related: std.prism.shaders.045, std.prism.validation.025, std.prism.validation.027

### std.prism.postprocess.016 — Select local fog volumes without sorting every candidate

- Tags: #optim #gpu #rendering #3d
- Next: Instrument uploadFogVolumes with 32, 256 and 4,096 sparse and overlapping shapes.
  Compare a spatial query and bounded selection against the distance sort. Define stable tie
  breaking, hysteresis and overflow handling when more than 32 volumes contribute.
- Evidence: The CPU scans records, sorts qualifying bounds by distance and retains at most
  MaxFogVolumes. Volumetric particles have a separate limit of 16.
- Done when: Record visited records, selected and omitted shapes, CPU p95 and transmission error
  versus an all-shapes control. Crossing the selection boundary avoids abrupt density jumps.
  Moving and deleting handles leaves no stale contribution.
- Related: std.prism.postprocess.007, std.prism.postprocess.017, std.prism.validation.025

### std.prism.postprocess.017 — Restrict local density evaluations to intersecting froxel blocks

- Tags: #optim #gpu #rendering #3d
- Next: Use the particle 8³ block masks as a starting point for conservative box and sphere
  lists. Count shape tests per active cell. Compare list construction plus injection with a
  direct loop for sparse and fully overlapping shapes. Include page marking and a bounded
  overflow path.
- Evidence: volumeExtinction in foglight.swg tests every retained shape. One evaluation in all
  16,588,800 UltraHigh 4K cells with 32 shapes implies 530,841,600 tests before visibility
  reductions.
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
- Next: With High and UltraHigh compare 8, 9, 16 and 17 overlapping local lights, including a
  dominant spot moved from first to last in the input list. Match surface and shaft
  contributions to an exhaustive reference over a lake and through foliage. Record omitted
  energy and flicker during admission changes.
- Done when: Compare direct and diffuse energy against reference rays for pure absorption and
  varying albedo and anisotropy. A zero-density layer preserves the receiver. Avoid adding the
  same bounce through probes and ambient fog. Measure extra samples and cost.
- Related: std.prism.gi.116, std.prism.atmosphere.011, std.prism.validation.027

### std.prism.postprocess.020 — Compose air, local fog and transparent paths once per segment

- Tags: #feature #gpu #rendering #3d
- Next: Trace a camera across maxDistance past a tree, spot beam, glass pane and lake. Separate
  background air from additional density. For disjoint segments compose L₁ + T₁ × L₂ and T₁ ×
  T₂. For overlap compare integrating combined coefficients with a bounded approximation.
  Account for fog already in the transmission copy.
- Evidence: The distant tail keeps the height profile without local shadows or noise. The opaque
  composite precedes transmission sampling. At range 120 the last logarithmic slice spans about
  8.33 units High and 4.24 UltraHigh.
- Done when: Glass reflections, refraction, water, sky, blended and opaque surfaces match
  independent path-length controls. No duplicate attenuation or unattenuated reflection occurs.
  Bound the transition error as shadows and noise end at the grid edge and verify air-only and
  fog-only modes.
- Related: std.prism.atmosphere.005, std.prism.postprocess.009, std.prism.materials.019,
  std.prism.validation.024, std.prism.validation.027
