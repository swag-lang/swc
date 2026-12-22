# Prism post-processing and display

Exposure, tone mapping, camera effects, temporal upscaling, render scale and HDR output.

[Prism backlog](std.prism.md)

### std.prism.postprocess.001 — Expose and tone map high-contrast frames like a camera

- Evidence: a 1280x720 render of Sponza's noon atrium with the metered exposure
  clipped the sky and the sunlit floor nearly white and flattened the contrast between sun and
  shade: one global exposure over a histogram average cannot hold a sunlit court and shaded
  arcades at once.
- Evidence: at 1280x720 High on Intel Arc, local exposure strength 0.25 costs 0.031 ms median
  and 0.039 ms p95 in Sponza's clear noon atrium. Halo evaluation and afternoon views remain open.
  [Pixel cost report](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#solar-sky-fog-and-local-exposure)
- Next: compare local strengths on the noon and afternoon Sponza views with exposure compensation
  fixed; tune the bilateral radius and luminance range to preserve highlight and shadow detail
  without halos, then measure the pass on GPU. Add a color grading lookup table after AgX once the
  local operator meets that image and frame-time budget.
- Done when: the noon atrium keeps detail in the sky, the sunlit floor and the arcades in one
  frame without manual compensation, and the local operator does not halo along the arches.
- Related: std.prism.gi.001, std.prism.gi.002

### std.prism.postprocess.002 — Upscale frames temporally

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
- Next: repeat the lighting-pass comparison along the Sponza camera path on a GPU, measure
  temporal quality there, and measure the cost of the still-texel depth test of the upscaler,
  which gathers the previous depth of every still texel and searches the neighborhood of those
  next to a nearer surface.
- Done when: Sponza rendered at 67 % of 1280x720 and upscaled stays within an agreed FLIP of the
  native frame, thin geometry does not shimmer under a moving camera, the moving occluder leaves
  no trail, the reviewed CPU references pass, and the lighting cost falls with render resolution.
- Related: std.prism.gi.001, std.prism.026

### std.prism.postprocess.003 — Render camera effects like a physical camera

- Evidence: the frame ends with bloom, exposure and a tone curve; depth of field, motion blur and
  lens artifacts are missing, though the G-buffer already holds depth and motion.
- Next: gather-based depth of field with a physical aperture and focus distance (near and far
  fields at half resolution, bokeh by scatter-as-gather), reconstruction-filter motion blur
  (McGuire 2012) from the motion vectors and tiles of maximum motion, then optional chromatic
  aberration, vignetting and film grain, all after the anti-aliasing and before tone mapping.
- Done when: a moving camera and moving objects show depth of field and motion blur that match
  an offline camera reference at matching settings, without halos at depth edges.
- Related: std.prism.gi.001, std.prism.postprocess.001

### std.prism.postprocess.004 — Present to HDR displays through a wide-gamut color pipeline

- Evidence: frames are tone mapped to standard dynamic range sRGB; HDR displays and wide gamuts
  receive the same image.
- Next: present through an HDR10 (PQ, Rec. 2020) or scRGB swapchain where the display reports
  HDR, with a tone mapper that targets the display's peak luminance and an SDR path that stays as
  today; keep the working color space explicit (linear Rec. 709 today, Rec. 2020 as an option)
  and convert material colors at import.
- Done when: a scene presented on an HDR display shows highlights above SDR white without
  shifting mid-tones, and the SDR output is unchanged.
- Related: std.prism.postprocess.001, std.screen.005

### std.prism.postprocess.005 — Pick a render scale for a weak GPU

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

### std.prism.postprocess.006 — Keep fog sampling finite when the volume ends at the near plane

- Evidence: `declareFogColumns` accepts a fog far depth at or
  before the view's near plane. The opaque composition and
  forward transparent shader divide by `log(far / near)` before
  sampling the integrated volume. At near and far of one meter,
  depth at the near clip or the sky gives a zero denominator
  and a zero numerator.
- Next: test equal and reversed bounds, with the sky visible
  and an alpha-blended card. Handle the empty range before the
  slice lookup and define where the optional tail starts.
- Done when: both consumers use finite coordinates and agree
  on the fog contribution on either side of the near-depth limit.

### std.prism.postprocess.007 — Refresh fog extinction where a local volume changes

- Evidence: moving, changing or removing a local fog volume
  updates the world's lighting revision. The fog history uses
  view continuity and valid depth bounds. Its injection shader
  can reuse 92 percent of the reprojected extinction at the
  default blend even after the local density disappears.
- Next: move and remove an absorbing volume with a fixed
  camera and a persistent weak atmosphere. Compare extinction
  and integrated transmittance in the old and new footprints,
  and limit history rejection to affected froxels.
- Done when: edited fog leaves no stale extinction and
  unedited regions retain their temporal stability.

### std.prism.postprocess.008 — Select local fog volumes against the truncated view frustum

- Evidence: `uploadFogVolumes` checks distance to a
  camera-centered sphere and takes the nearest 32 volumes.
  Fog integration ends at a view-depth plane. With a 70-degree
  vertical field of view, 16:9 aspect and a 10-meter far
  depth, a 0.4-meter sphere at view position (8.5, 0, -8)
  is visible but rejected. Volumes behind the camera can also
  take every slot before a visible volume is considered.
- Next: test both arrangements. Reject only volumes whose
  bounds miss the truncated frustum before applying the
  upload limit.
- Done when: visible edge volumes are injected and
  off-frustum volumes cannot consume their budget.

### std.prism.postprocess.009 — Apply fog's horizon to surface rays and the sky

- Evidence: `VolumetricFogSettings.horizon` documents where
  the medium ends. The sky composition uses it as the end of
  the analytic tail, but opaque surfaces use their full ray
  length and alpha-blended surfaces use the full fragment
  distance once the tail is enabled.
- Next: compare equally colored opaque and blended cards
  at 10 and 40 meters and the sky through a uniform absorbing
  medium with a 5-meter volume and a 10-meter horizon.
  Bound the tail in world-space distance for all consumers.
- Done when: transmittance stops changing past the horizon
  along the same ray for the sky and both surface paths.

### std.prism.postprocess.010 — Keep ordinary fog drawing while virtual marking cooks

- Evidence: `fogReady` checks the whole pipeline set for the
  selected column layout, including the virtual-shadow fog
  marking stage. A view with classic shadows or shadows off
  never records that stage. Its in-scattering and extinction
  can be omitted while that unused pipeline remains pending.
- Next: hold only the virtual marking variant in a fogged
  room with classic shadows and all common fog stages ready.
  Gate marking separately and use a virtual-shadow view as
  the control for the stage that needs it.
- Done when: ordinary fog continues to draw, and the graph
  only uses the marking stage after adoption when virtual
  shadows call for it.

### std.prism.postprocess.011 — Keep optional post-processing stages off the frame's critical path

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

### std.prism.postprocess.012 — Reset metered exposure consistently when disabling it

- Evidence: the exposure reset is inside `PostProcess.declare`
  and the renderer skips that method when bloom and auto
  exposure are both off. A native Release test turned
  metering off for one frame and back on. With bloom still
  enabled, the next resolve was a first metered frame. With
  bloom also off, it kept the old metered-frame count and
  reused the previous exposure.
- Next: change scene luminance while metering is off, then
  reenable it with slow adaptation. Compare the first
  metered EV with and without bloom. Reset the metering
  state at the same transition in both cases.
- Done when: the first frame after reactivation follows the
  new measurement independently of the bloom setting.
