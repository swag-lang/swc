# Prism particle simulation and rendering

Emitters, CPU and GPU simulation, sprite and ribbon rendering, coverage budgets, smoke and spray.

[Prism backlog](std.prism.md) · [Particle API guide](../std/modules/prism/help/12-particles.md)

### std.prism.particles.001 — Resolve GPU sprite compatibility before committing a view

- Tags: #bug #robustness #gpu #rendering #3d
- Next: Trace the decision from GpuParticleSystem.isSupported to renderer.drawview.swg. Sweep
  internal size from 1920×1080 through 2,097,152 pixels to 1936×1089 and back with a live pool
  entering the frustum. Test neutral lighting, 1×/2×/4× MSAA, missing fragment int64 atomics,
  reduced storage limits and unavailable alpha or pane depth pipelines.
- Evidence: The device check tests ordered alpha at 1×1. The actual view needs one sample and 16
  bytes per internal pixel under the smaller of the descriptor limit and 32 MiB. Output and internal
  sizes can differ.
- Check: Repeat at 1440p and 4K output with a 1080p internal view, then switch only the internal
  size. Query required bytes and missing variants before recording. Retry the rejected view
  beside a valid one and assert exactly one simulation advance per host tick.
- Done when: Expose the selected composition path and reason per view before recording. Compatible
  requests never fail late. Unsupported requests receive a predictable early diagnostic or fallback.
  Dynamic resizing, pipeline readiness and a second camera preserve simulation time.
- Related: std.prism.materials.006, std.prism.validation.035

### std.prism.particles.002 — Draw resident sprites when ordered alpha is unavailable

- Tags: #feature #gpu #rendering #3d
- Next: Compare a GPU depth sort merged with transparent draws against weighted blending without
  fragment int64 atomics. Start with one moving sprite crossing two meshes. Include a pool on a
  compute-capable device currently rejected by the alpha check. Separate simulation capability from
  the draw contract.
- Done when: Keep the pool resident through mode changes without mandatory CPU readback or
  re-emission. Bound image error, lost layers and frame cost against depth-sorted fragments for
  smoke, sparks and glass. Document the MSAA and unsupported-device policies.
- Related: std.prism.particles.001, std.prism.materials.003

### std.prism.particles.003 — Decouple rear pane admission from unused pool slots

- Tags: #optim #gpu #rendering #3d
- Next: At 1280×720 use two overlapping six-index panes, one visible GPU sprite and no other blends.
  Compare capacities 32,766, 32,767 and 65,536. Try a conservative bounded draw count or GPU-driven
  pane selection. Repeat with CPU ribbons and a small coverage cap.
- Evidence: paneOverlap charges six indices per reserved slot. A 32,768-slot pool consumes all
  196,608 mixed indices before counting any glass.
- Done when: The same visible scene retains the same pane order across pool sizes when actual work
  fits. Verify overflow at the real geometry limit without synchronous counter reads. Test the
  separate mixed pixel limit at 1,048,576 and 1366×768.
- Related: std.prism.particles.001, std.prism.materials.042

### std.prism.particles.004 — Measure particle throughput independently of screen coverage

- Tags: #test #optim #validate #gpu #rendering #3d
- Next: Build a seeded benchmark in bench/render-benchmark. Separate simulation only, frozen
  rendering and end-to-end playback. Sweep 0, 64, 256, 1,024, 8,192, 32,768 and 65,536 live sprites
  at 0/1/10/100 percent turnover. Hold projected area fixed while varying count, then hold count
  fixed at 4–64 pixel widths. Vary emitter count and one, two and four views.
- Evidence: Cover 720p and 1080p internal grids and 1440p/4K outputs. Distinguish rejected
  configurations from timing results. Use the existing functional and integration particle fixtures
  as correctness controls.
- Done when: Publish warmed CPU and GPU crossover curves and first-use costs on integrated and
  discrete GPUs. Use five alternating runs of at least 1,000 frames per configuration with
  p50/p95/p99, peak bytes and a no-effect control. Separate upload, waits, culling, scan, shading,
  alpha and fog. Report sustained counts at 16.67 and 33.33 ms with internal size, output size and
  active path.
- Related: std.prism.026, std.prism.materials.006

### std.prism.particles.005 — Collect delayed particle telemetry without stalling presentation

- Tags: #optim #feature #tooling #gpu #3d
- Next: Compare disabled telemetry, readGpuParticleStats and a fence-tracked readback ring. Add
  frame and view identities. Separate spawn input, expiry within step, capacity rejection, invalid
  state, bounds, frustum, zero alpha, oversize and coverage rejection. Count actual raster work
  separately from submitted sprites.
- Evidence: gpuparticlestats.swg finishes frames, creates a readback buffer and waits for a 32-byte
  copy on demand. Visible sprites may still fail depth.
- Done when: Counters reconcile against a small CPU oracle across clear, slot reuse, skipped views
  and delayed completion. Expose snapshot age through prism.particles.viewStats. Bound overhead and
  avoid blocking when no sample is ready.
- Related: std.prism.particles.004

### std.prism.particles.006 — Keep drag and acceleration consistent across simulation rates

- Tags: #investigate #test #gpu #3d
- Next: Compare particles.swg and shaders/gpuparticles.swg with a double-precision constant-wind
  solution of dv/dt = a + k(wind − v). Start at rest, gravity −9.81 m/s², zero wind, k of 0, 1.2, 10
  and 30 per second. Run one second at 30/60/120 Hz and insert a 100 ms stall. Compare bounded
  substeps with analytic integration and its zero-drag limit.
- Evidence: Both paths apply acceleration before clamping drag times dt to one. A scalar model at
  k=30 predicts zero displacement at 30 Hz and −0.161 m at 60 Hz. The continuous reference gives
  −0.316 m.
- Done when: Record position and velocity error on CPU and GPU and define tolerances for variable
  wind, long pauses and large drag. Verify sprites and CPU volumes follow the chosen law, with
  bounded catch-up cost and a migration policy for authored effects.
- Related: std.prism.particles.004

### std.prism.particles.007 — Align lifetime boundaries and recycling on CPU and GPU

- Tags: #investigate #test #gpu #3d
- Next: Emit into a one-slot pool at time zero with lifetime 4/60 seconds. Advance by 1/60 and
  attempt a replacement at expiry. Compare CPU age accumulation with GPU remaining time. Repeat at
  30 and 120 Hz, exact and adjacent float values, zero time and lifetimes shorter than the step.
- Evidence: A scalar f32 reproduction predicts CPU expiry at step four and GPU expiry at step five.
  A nearly invisible survivor can still occupy the last slot. Verify natively.
- Done when: Define the order of aging, expiry, admission and first movement for both APIs. Check
  live identity, final radius, fade, rejection and reuse at each step. Cover bursts exceeding free
  space, oversized batches, clear and re-emission across 63/64/65 slots.
- Related: std.prism.particles.005, std.prism.particles.006

### std.prism.particles.008 — Preserve live effects across world origin shifts

- Tags: #feature #api #gpu #rendering #3d
- Next: Rebase a moving sprite, a puff and a trail at 100,000 and 1,000,000 world units. Translate
  resident positions, pending trail heads, previous footprints and authored bounds consistently with
  wind and two cameras. Include an in-flight draw.
- Evidence: The particle guide currently recommends clearing and re-emitting a GPU pool after an
  origin change.
- Done when: Against a local-coordinate replay, preserve identity, age, velocity, opacity, trail
  continuity and screen motion through repeated shifts. No spurious emission, stale fog or visible
  jump occurs within documented precision.
- Related: std.prism.particles.007, std.prism.animation.025

### std.prism.particles.009 — Stabilize coverage admission under saturation

- Tags: #investigate #test #gpu #rendering #3d
- Next: Inject rectangle costs of 60, 50 and 40 under a 100-pixel budget in every order. Track
  unique test IDs after repeated stationary positive-time steps across 63/64/65 and
  1,023/1,024/1,025 live slots. Compare stable compaction and per-emitter quotas with the current
  prefix.
- Evidence: The prefix spends 60 on order 60/50/40 and 100 on 60/40/50. Simulation slot assignment
  uses atomics. Actual reorder and flicker need hardware confirmation.
- Done when: Publish utilization, selected-ID churn and per-emitter starvation at fixed and changing
  camera positions. Define a repeatable policy for unchanged inputs. Never exceed the cap. Test
  individually oversized sprites, zero budget and consistent selections in all pane passes.
- Related: std.prism.particles.004, std.prism.particles.005

### std.prism.particles.010 — Scale particle budgets with output quality and camera importance

- Tags: #design #optim #gpu #rendering #3d
- Next: Replay a near spark and distant smoke across a dynamic scale sweep. Compare absolute
  internal pixels with a fraction of visible area, plus per-effect priority, hysteresis and a time
  budget shared across cameras. Account for CPU sprites, ribbons and repeated pane captures.
- Evidence: gpuParticleCoveragePixels charges a GPU rectangle once even across multiple panes. CPU
  geometry is outside that limit.
- Done when: Report error against unlimited rendering, cost overruns and transition frequency.
  Preserve priority effects without starving background emitters. Keep simulation and events
  independent of view-specific rejection.
- Related: std.prism.particles.009, std.prism.postprocess.030

### std.prism.particles.011 — Parallelize survivor allocation and coverage scans where profitable

- Tags: #optim #gpu #concurrency #3d
- Next: Profile stepGpuParticles, measureGpuParticleCoverage, prefixGpuParticleCoverage and
  compactGpuParticles. Compare per-group reservations and hierarchical scans with per-particle
  atomics. Include sparse survivors, fully occupied groups and rapidly changing admission.
- Evidence: Lane zero scans 64 local costs. A single invocation scans up to 1,024 group totals at
  current capacity. The no-budget path skips both scans.
- Done when: Report dispatch, synchronization, contention and occupancy separately on two GPU
  families. Match survivor identity, spawn order policy, saturated sums, indirect counts and
  coverage rejection through partial workgroups and maximum u32 budget.
- Related: std.prism.particles.004, std.prism.particles.009

### std.prism.particles.012 — Batch emitter updates and amortize spawn uploads

- Tags: #optim #concurrency #memory #gpu #3d
- Next: Measure one pool versus many small independent advance calls with equal total spawns. Trace
  validation, repacking, flushes, queue submissions and FrameRing reuse. Prototype one submission
  with disjoint emitter ranges and an opt-in device-generated spawn stream.
- Evidence: Each active advance submits a command list. Two default staging slots grow with burst
  size and their reuse can wait.
- Done when: Publish break-even batch sizes, staging peaks and p95 waits for bursts, sustained
  emission and several simulation steps per frame. Preserve per-emitter forces, first eligible spawn
  behavior and explicit clear, including delayed GPU completion.
- Related: std.prism.particles.004, std.prism.particles.007, std.prism.particles.011

### std.prism.particles.013 — Reduce CPU simulation and per-camera preparation work

- Tags: #optim #simd #concurrency #memory #3d
- Next: Instrument ParticleSystem.advance, view validation and prepareParticleDraws. Compare scalar
  compaction with SIMD blocks and jobs. Separate culling, ribbon scratch, depth-key sorting, mapping
  and flushes. Skip sorting only after proving all consumers of a captured pass tolerate reordering.
- Evidence: A sprite uses one 48-byte record and a segment uses three. A fully visible 65,536
  sprites plus 16 strips of 1,024 points submits about 5.25 MiB per view before capacity rounding.
- Done when: Publish time per live and visible item, steady allocations and bytes per view.
  Reproduce scalar order on sorted paths and match glass, mixed draws and tail results within fixed
  tolerances on capture paths.
- Related: std.prism.particles.004, std.prism.particles.007

### std.prism.particles.014 — Cull inactive pools and hidden emitter clusters conservatively

- Tags: #optim #gpu #rendering #3d
- Next: Compare empty, unknown, tight and oversized bounds in gpuParticleRegion. Run expiration
  without clear, growth, near-plane crossing and re-entry. Compare authored bounds with conservative
  motion envelopes and clustered depth-pyramid rejection for a shared pool.
- Evidence: An initialized pool with unknown bounds requests the full view. Expiration on the device
  alone does not clear the host initialization flag.
- Done when: Count unnecessary full-frame clears, resolves, draws and dispatches. Cull no visible
  billboard or trail against an uncropped reference in either camera. Verify stale depth, moving
  occluders and offscreen simulation continuity.
- Related: std.prism.particles.004, std.prism.particles.008, std.prism.streaming.105

### std.prism.particles.015 — Reduce overdraw for large soft particles

- Tags: #optim #validate #gpu #rendering #3d
- Next: Compare full-resolution quads with tile lists, tighter geometry and half-resolution smoke
  reconstructed against depth. Measure rasterized, depth-rejected, discarded and shaded fragments
  per tile. Test dense overlaps, thin sparks, moving opaque edges and intersecting glass.
- Evidence: 65,536 unclipped 32-pixel squares cover 32.36 equivalent 1080p screens per pass before
  depth or radial rejection. A 64-pixel side raises that estimate to 129.45.
- Done when: Find a per-size crossover including binning and composition. Bound halo width, lost
  opacity, HDR energy and motion residual. Keep small sharp features at full resolution and avoid
  seams as size changes.
- Related: std.prism.particles.004, std.prism.particles.010, std.prism.particles.014

### std.prism.particles.016 — Budget larger pools and multi-emitter residency

- Tags: #design #optim #memory #gpu #3d
- Next: Model states, upload rings, draw records, counters and prefix scratch against device limits
  and live occupancy. Prototype paged or segmented capacity for 128k, 256k and one million sprites
  only after checking dispatch, buffer, index and descriptor bounds. Include multiple independent
  emitter requests in one view.
- Evidence: One RenderView borrows one GPU pool capped at 65,536. Full capacity implies 8 MiB double
  state, up to 8 MiB default staging, 3 MiB draw records and 516 KiB optional scan scratch per
  active view for the latter two.
- Done when: Publish supported limits and measured breakpoints. Grow, shrink and recycle without
  invalidating in-flight views. Reject excess work before allocation or dispatch with a precise
  diagnostic. Demonstrate predictable behavior under memory pressure.
- Related: std.prism.particles.003, std.prism.particles.011, std.prism.particles.012,
  std.prism.particles.015

### std.prism.particles.017 — Bound color and transparency error in dense particle layers

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Capture raw fragments for 2, 8, 32, 64, 128 and 512 overlapping colored sprites and ribbons.
  Compare packAlphaLayer and the weighted tail with double-precision depth sorting. Reverse order,
  vary equal-depth colors, alpha, HDR exposure and tail weight formats.
- Evidence: The two closest samples use 24-bit depth, 11-bit square-root alpha and shared-exponent
  RGB. A scalar pack predicts (1024, 3, 1) becomes (1024, 0, 0). At maximum weight and brightness
  128 full-alpha tail terms can sum to 65,280 in one channel.
- Check: Add two black front layers at alpha 0.1 over red and blue layers at alpha 0.9 and depths
  0.98 and 0.99 on black. With the previous device-depth weights both hit the same floor.
  With encoded alpha, sorted linear RGB is about (0.729, 0, 0.073) versus (0.401, 0, 0.401)
  for that original weighting.
  Swap depths independently of submission order. Compare two and four retained layers at
  equal peak bytes on dense tiles and repeat with meshes interleaved with ribbons.
- Evidence: The weighted tail now falls off smoothly with view-space depth, keeping its previous
  weight range and making the result independent of the near clip. A Vulkan regression places two
  colored sprites behind two gray ones and checks perspective, orthographic and reverse submission.
  In an 832 by 468 Prism render with ten such overlaps at 1 to 20 meters, mean absolute RGB error
  within 32 pixels of each stack center falls from 24.5 to 10.6 display codes against the sorted
  MSAA replay. The comparison uses the same scene, exposure and camera.
- Cost: The weighting adds no storage or pass. Across six paired lavapipe runs (240 warmed frames
  per version), median alpha capture plus resolve is 27.18 to 27.50 ms and full-frame GPU time is
  40.60 to 41.17 ms.
- Done when: Report alpha, linear energy, hue and display error before and after refraction. Check
  finite results, weak channel loss and temporal stability under FP16 and FP32 accumulation. Define
  where additional precision or another path is required.
- Related: std.prism.particles.002, std.prism.materials.003, std.prism.validation.035

### std.prism.particles.018 — Choose sprite lighting by effect and projected size

- Tags: #optim #validate #gpu #rendering #3d
- Evidence: Scene lights give a round sprite the mean projected cosine of a sphere at its center,
  with a gradient toward the lamp across the visible disc. Local lights respect range and spot cone.
  The sprite derives the radial offset from its billboard coordinates and projection.
- Evidence: In a fixed-light orbit at 480 × 270, the green display value at the center of an isolated
  puff ranges from 20 to 160 before the change and stays at 79 afterward. At 90°, the updated
  green values 24 pixels either side of the center are 84 toward the light and 58 away from it.
  Native coverage checks perspective and orthographic orbits, spot cone and point range.
- Cost: Three paired Vulkan runs on lavapipe at 640 × 360 timed 90 warmed frames per variant
  with 344 overlapping sprites and one fixed directional light. The particle capture median
  went from 158.64 to 160.94 ms and p95 from 220.95 to 251.14 ms. Whole-frame median and p95
  went from 166.71 to 170.49 ms and 227.80 to 269.99 ms. The emissive-only control's frame
  median went from 136.82 to 80.76 ms across a separate set of paired runs.
- Next: Compare the contribution from environment and probes during the same orbit. Sweep
  0/1/8/9/16 local lights by projected size, move the ninth light through the rank cutoff and
  toggle shadows.
- Done when: Measure angular response, brightness jumps, silhouette contrast and GPU time by
  projected size. Define how emitters receive lighting versus illuminating nearby geometry. Preserve
  exposure, soft intersections and fog on each path.
- Related: std.prism.particles.004, std.prism.particles.015

### std.prism.particles.019 — Support textured sprites and interpolated flipbooks

- Tags: #feature #gpu #rendering #3d
- Next: Define atlas, pivot, rotation, stretch, frame range, playback rate, filtering and alpha
  convention in an emitter output. Start with one smoke atlas and a velocity-aligned spark. Compare
  premultiplied and additive outputs in CPU and GPU draws.
- Evidence: The current shader generates six corners with a squared radial profile and no
  per-particle texture coordinates beyond the procedural corners.
- Done when: Verify frame interpolation at wrap, atlas padding across mips, constant sprite
  compatibility, zero velocity and non-square bounds. Confirm culling, coverage estimates, fog,
  glass, bloom and cold pipeline behavior for each material family.
- Related: std.prism.particles.014, std.prism.particles.017, std.prism.particles.023,
  std.prism.materials.041

### std.prism.particles.020 — Instance mesh debris from particle state

- Tags: #feature #gpu #rendering #3d
- Next: Prototype mesh and material handles, orientation, angular velocity and scale for a debris
  emitter. Group visible instances by compatible mesh, LOD and material. Bound indirect counts and
  handle missing streamed geometry.
- Done when: Match a rigid-instance reference for transforms, normals, lighting and visibility.
  Report draw calls, bytes and timings versus equivalent sprites. Confirm previous transforms, LOD
  transitions, slot recycling and unsupported-device behavior.
- Related: std.prism.particles.016, std.prism.particles.023

### std.prism.particles.021 — Provide stable particle motion and history rejection

- Tags: #feature #gpu #rendering #3d
- Next: Retain previous sprite centers, size and orientation by stable identity across compaction.
  Compare dedicated velocity and confidence against the opaque-copy reactive mask for sparks, smoke,
  moving glass and trails over an independently moving background.
- Evidence: The current draw record lacks independent previous positions. Translucent pixels can
  inherit shutter motion from the opaque background.
- Done when: Measure reprojection error, trail decay and shutter coverage against integrated
  subframes. New, recycled, teleported and newly visible particles never inherit another particle’s
  history. Check two views with different update schedules and dynamic resolution.
- Related: std.prism.particles.007, std.prism.particles.009, std.prism.postprocess.026,
  std.prism.postprocess.037

### std.prism.particles.022 — Control opacity and extinction as an effect expands

- Tags: #design #test #rendering #3d
- Next: Integrate isolated sprite alpha and smooth volume density through a lifetime with
  radiusScale 1 and 3. Compare artistic linear fade with normalized area and volume options.
  Exercise independent radius, opacity, density and emission curves at zero and terminal age.
- Evidence: With radiusScale 3 the midpoint radius doubles while the central coefficient halves.
  Integrated alpha doubles at fixed projection and integrated smooth density quadruples before
  compositing.
- Done when: Give each mode an explicit invariant and verify the corresponding integral over time on
  CPU and GPU where supported. Preserve the existing appearance by default and avoid singular
  behavior at small radii.
- Related: std.prism.particles.006, std.prism.particles.023

### std.prism.particles.023 — Author reusable and reproducible emitter assets

- Tags: #feature #design #api #tooling #3d
- Next: Define a versioned emitter with seed, shape, rate accumulator, bursts, lifetime
  distributions, forces, normalized curves, exposed parameters and output references. Round-trip a
  smoke plume and a burst. Add named inspection, restart and preview controls using Core.Commands.
- Done when: Replay and seek the same seed at fixed simulation ticks with matching spawn sequences.
  Validate invalid curves and resource limits. Preview bounds, budgets and rejection reasons.
  Preserve external ParticleSpawn input and independent instances of one asset.
- Related: std.prism.particles.005, std.prism.particles.007

### std.prism.particles.024 — Resolve particle collisions against geometry

- Tags: #feature #design #gpu #3d
- Next: Build a swept plane and terrain reference for fast drops with radius, restitution, friction
  and kill or slide response. Compare GPU depth collisions with distance fields for offscreen and
  occluded contacts. Define which simulation input is authoritative when two cameras see the same
  pool.
- Done when: Bound tunneling, penetration and energy gain at 30/60/120 Hz and after stalls. Camera
  order cannot change shared authoritative state. Report event accuracy and timing for grazing,
  moving and missing colliders.
- Related: std.prism.particles.006, std.prism.particles.008

### std.prism.particles.025 — Emit bounded child effects from lifecycle events

- Tags: #feature #robustness #gpu #3d
- Next: Generate birth, hit and death records with stable parent identity and a deterministic seed.
  Consume the event stream once per simulation tick. Define overflow, maximum generation depth and
  limits on child requests before dispatch.
- Done when: Verify exactly one event per defined transition across slot reuse, multiple views and
  substeps. Cyclic assets remain bounded. Account for dropped requests and avoid a mandatory CPU
  round trip for GPU-only effects.
- Related: std.prism.particles.007, std.prism.particles.023, std.prism.particles.024

### std.prism.particles.026 — Keep ribbon shape stable through turns and uneven updates

- Tags: #feature #test #rendering #3d
- Evidence: ParticleTrail now retains a significant observed bend when a new head would
  replace the pending point and cut across the path. The corner keeps its original age and
  appearance. Straight runs use the configured spacing, with the same capacity and eviction.
- Evidence: At 900 × 506, two angular tracks sampled at the same cadence and 0.635 m spacing
  rose from 8.3% to 95.2% silhouette overlap (intersection over union at 80 display codes)
  against the render retaining every supplied head. The sparse tracks used 19 and 34 points
  together, compared with 146 points in the control.
- Evidence: Software Vulkan at 800 x 450, with 96 warmed frames per variant, measured
  a median GPU frame of 22.53 to 23.11 ms with two ribbons, and 37.02 to 62.11 ms
  in a stress scene with 48 overlapping ribbons. In that scene, the transparency passes
  rose from 26.71 to 43.67 ms as the tracks retained 456 to 816 points.
- Next: Compare the sampled path with arc-length resampling under larger or jittered updates;
  observed bends cannot recover motion between head updates. Exercise reversals, camera
  alignment and discontinuities, and verify midpoint sorting and UV stretch at crossings.
- Done when: Measure projected chord error, width, UV stretch, cracks, twist and retained lifetime
  under jittered steps. Bound inserts at 1,024 points per strip and 16,384 per view. A discontinuity
  starts a fresh strip.
- Related: std.prism.particles.013, std.prism.particles.021

### std.prism.particles.027 — Choose when to mask ribbon draws across glass panes

- Tags: #optim #validate #gpu #rendering #3d
- Next: Replay 0 to 512 ribbons at two widths with one and two cameras. Sweep 255/256/257 visible
  segments around MinPaneSegments. Compare pane tiles and masks with unmasked submission at 720p,
  native 1080p and dynamic scale. Record which pane paths actually ran.
- Evidence: At 640×400 with 512 ribbons the recorded llvmpipe median fell from 472 to 358 ms
  including mask work. The indirect GPU sprite draw sets visibilityDraw to zero. Hardware crossover
  remains open.
- Done when: Measure CPU preparation, upload, mask compute, vertex rejection and alpha p95 including
  transient memory on integrated and discrete GPUs. Preserve clipped silhouettes and order. Select a
  threshold from total cost on compatible views.
- Related: std.prism.particles.003, std.prism.particles.004, std.prism.particles.026

### std.prism.particles.028 — Retain dense trail histories on the GPU

- Tags: #optim #feature #memory #gpu #rendering #3d
- Next: Prototype a bounded ring of points per active head keyed by generation. Compare shared GPU
  history and per-view expansion with CPU segment uploads. Include expiration, a stationary pending
  head, origin shifts and two unrelated cameras.
- Done when: Report crossover by visible segments, history bytes and CPU submissions. Verify
  per-camera joins, taper, depth fade, pane masks and previous endpoints against the CPU strip.
  Prevent recycled heads from bridging disconnected paths.
- Related: std.prism.particles.016, std.prism.particles.026, std.prism.particles.027

### std.prism.particles.029 — Select smoke puffs by visible contribution without popping

- Tags: #optim #validate #gpu #rendering #3d
- Evidence: Particle admission estimates projected area and optical contribution, including
  extinction and emission. With eighteen candidates and sixteen slots, two distant emissive
  puffs now displace the faintest foreground puffs. The matched render equals the sixteen-puff
  control. The 8³ cell-block mask still uses sixteen puff bits and a separate history flag.
- Next: Compare hysteresis and merging for puffs with similar contribution. Cross 15/16/17/64
  candidate counts while moving the camera to measure residual churn.
- Done when: Track selection churn, integrated radiance and transmission across the cutoff. Bound
  cost per view and define fallback to sprites without double density. Preserve stale-footprint
  rejection when candidates disappear.
- Related: std.prism.particles.010, std.prism.postprocess.014

### std.prism.particles.030 — Validate particle extinction and dominant-light shadows

- Tags: #test #validate #gpu #rendering #3d
- Next: Render a smooth unit sphere with central extinction 1/m and no noise. Isolate direct
  transmission across the diameter. Sweep grid spacing, distance and one versus two depth samples.
  Compare particleTransmittance with dense integration as two lights exchange dominance.
- Evidence: The smooth envelope is squared. The dominant-light approximation tests selected volumes
  along a ray even when density evaluation benefits from cell masks.
- Done when: Converge toward optical depth 16/15 and transmission about 0.34415 in the central
  analytic case. Document error limits through noisy overlap, light changes, glass and water.
  Measure self-shadow cost separately from density injection.
- Related: std.prism.particles.029, std.prism.validation.027, std.prism.postprocess.020

### std.prism.particles.031 — Reduce fog history loss around moving puffs

- Tags: #optim #validate #gpu #rendering #3d
- Next: Count marked, occupied and history-rejected cells in particlefog.swg and foglight.swg with
  one small puff, overlapping bursts and an otherwise static fog bank. Compare smaller blocks and
  tighter old/new coverage including final disappearance.
- Done when: Measure injection time, mask memory, temporal variance and stale radiance against fresh
  frames at 30/60/120 Hz. Keep untouched fog stable and remove the final puff without a ghost or
  full-grid reset.
- Related: std.prism.particles.029, std.prism.particles.030

### std.prism.particles.032 — Choose smoke representations by projected error and cost

- Tags: #design #validate #gpu #rendering #3d
- Next: Render one plume as procedural puffs, interpolated six-way lit flipbooks and a textured
  volume. For close shots compare a bounded local fluid grid with the same source, wind and
  lighting. Include rotating backlight, glass and transitions through scene fog.
- Evidence: The present moving profile uses filtered procedural noise. Sustained advection,
  temperature and pressure effects need a separate cost study.
- Done when: Publish memory, update time, shading time, angular response and silhouette error at
  each distance. Define transitions, shadow quality and a lower-cost fallback that preserves phase,
  energy and single application of extinction.
- Related: std.prism.particles.018, std.prism.particles.019, std.prism.particles.030

### std.prism.particles.033 — Account for spray emission and water impacts end to end

- Tags: #test #validate #gpu #rendering #3d
- Next: Replay WaterSprayEmitter.spawn on the same wet crest and seed with fixed physics steps and
  30/60/120 Hz presentation. Vary storage from empty to sufficient. Trace rate integral, remainder,
  written drops, pool admission, ballistic trajectories, water re-entry and foam events.
- Evidence: The emitter caps the rate at 2,800 per second and can discard whole emissions above
  available storage before the sprite pool sees them. The [fixture replay](../bench/render-benchmark/water/README.md#cadence-comparison-on-a-fixture)
  distinguishes emitted, physically active and displayed drops.
- Done when: Reconcile every dropped or accepted request. Bound CPU/GPU trajectory differences and
  verify that deposition and child spray are not duplicated by catch-up steps or extra views. Report
  simulation and glass composition costs beside the water-only control.
- Related: std.prism.particles.006, std.prism.particles.025, std.prism.materials.018
