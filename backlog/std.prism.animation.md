# Prism animation and crowds

Clip playback, locomotion, bulk movement, pose evaluation, deformation and crowd rendering.

[Prism backlog](std.prism.md)

### std.prism.animation.001 — Compare identical animation work across worker counts

- Tags: #bug #test #optim #concurrency #3d
- Next: Build two fresh worlds in tests/cases/stress/animation.swg. Give both the same warmup and 30
  steps at 1/60 s. Drive Animator with one and N workers, settling and recasting shadows once per
  step. Time the per-instance API separately.
- Evidence: The serial loop calls instance.evaluate without advancing time. The eight-joint cube
  moves along Y while the test checks X and Z of a joint against global bounds. The expected moving
  versus frozen counts for vertex zero are 30,000 and zero.
- Done when: Check player times, poses, weights, placements and per-instance bounds every frame.
  Require equal results across worker counts and detect a deliberately frozen control. Report
  barrier time and speedup on an idle host.
- Related: std.prism.025

### std.prism.animation.002 — Measure the critical path from animation to presentation

- Tags: #test #optim #validate #concurrency #gpu #rendering #3d
- Next: Extend bench/render-benchmark/scale/prismscale.swg with separate timers for sampling, blend,
  hierarchy, bounds, world writes, settle, tree updates, upload, compute and each draw pass. Count
  resident, evaluated, visible and drawn actors, unique poses, bytes and peak memory.
- Evidence: The [Arc scale report](../bench/render-benchmark/reports/intel-arc-scale.md) uses 24
  joints and 576 triangles per Fox. Sweep 100 to 100,000 Fox and 1 to 10,000 actors with 120 joints
  and 52 targets in stages under a memory cap.
- Done when: Publish warmed alternating runs on integrated and discrete GPUs with CPU/GPU overlap,
  median, p95 and p99 over at least 1,000 frames per run. Compare 720p historical settings with
  1080p and 4K including shadows, motion, one and two views. Separate synchronous readback. Record
  first budget or device limit reached.
- Related: std.prism.animation.001, std.prism.026

### std.prism.animation.003 — Check deformed vertices and motion over whole clips

- Tags: #test #validate #conformance #gpu #rendering #3d
- Next: Add a double-precision reference for STEP, linear and cubic tracks with uneven keys, morph
  before skin and final inverse binds. Compare CPU fallback, compute palettes and raster output at
  keys, between keys, across wraps and after a seek.
- Evidence: In skin-eight-influences-animated.gltf vertex zero at 0.5 s should be (1, 0.0625, -0.5)
  locally. Keeping only the first four weights and renormalizing moves it by 1.5625 units.
- Done when: All eight animation corpus scenes have fixed-camera sequence comparisons with the glTF
  Sample Viewer, documented tolerances for position, normal, silhouette and motion, and per-frame
  containment of every deformed vertex. Distinguish reference normal defects from engine errors.
- Related: std.prism.animation.001, std.prism.025

### std.prism.animation.004 — Define stable blending for widely separated rotations

- Tags: #investigate #design #test #3d
- Next: Permute three equal-weight Z rotations of 0, +150 and -150 degrees in AnimationInstance.
  Repeat with negated quaternions, unequal weights, partial rest coverage and a continuous weight
  sweep through ties.
- Evidence: instance.swg chooses the hemisphere against the running sum. A scalar model gives
  +125.264 and -125.264 degrees for opposite orders of the last two samples. Reproduce in native
  code.
- Done when: Specify ordered layers versus symmetric blending. Test the chosen contract under player
  reordering, q versus -q and near-antipodal transitions. Compare a deterministic reference
  hemisphere and weighted quaternion mean for continuity before choosing.
- Related: std.prism.animation.003

### std.prism.animation.005 — Batch rigid transforms without redundant placement changes

- Tags: #optim #feature #api #concurrency #3d
- Next: Extend the existing host transform replay to 10,000 through one million placements and
  compare scalar writes, scene refresh and batch publication across clustered and scattered edits.
- Evidence: setTransform skips unchanged matrices. setTransforms publishes one placement and
  depth revision for effective edits and resolves duplicate and stale handles. The host replay
  measures 32,768 bodies at several dirty densities; see
  [Publishing transforms from simulation](../bench/render-benchmark/host/README.md#publishing-transforms-from-simulation).
- Done when: Compare 10,000 to one million placements at 0, 1, 10 and 100 percent changes, clustered
  and scattered. Unchanged batches leave revision and motion untouched. Changed batches match
  ordered scalar placement, picking, depth, normals, history and shadow invalidation with one
  publication.
- Related: std.prism.animation.002, std.prism.streaming.105

### std.prism.animation.006 — Bound spatial index work during mass movement

- Tags: #optim #validate #rendering #3d
- Next: Instrument InstanceTree refits, rebuilds, dirty coverage, surface area and traversal visits
  for a marching group, dispersion, teleports and visibility churn. Compare current rebuild triggers
  with partial refits.
- Done when: Publish update plus traversal p95 and peak scratch versus a full rebuild. Verify
  queries, culling and shadow candidates against brute force after every movement and slot reuse.
- Related: std.prism.animation.005

### std.prism.animation.007 — Reuse paused poses and isolate root motion from local evaluation

- Tags: #optim #test #3d
- Next: Measure multi-player poses, property-only tracks and root motion. Move one actor among
  99 percent idle copies and separate local pose, world placement and property invalidation.
- Evidence: A single unchanged player now reuses its sampled pose, adding 16 bytes per instance;
  animated-pose writes still restore external deformation edits. Eight paired single-core runs
  of 1,000 eight-joint actors on a Xeon 8573C reduced the median paused update from 0.995 to
  0.536 ms. Six paired
  runs at 10,000 actors measured 9.52 to 5.05 ms paused and 9.78 to 9.91 ms in active playback;
  the rest control was noisy. The still-pose write cache depends on world.placementRevision.
- Done when: Steady copies skip unchanged pose work even when a neighbor moves. Resume, rebinding,
  external edits, changed weights and root-only motion match forced evaluation including previous
  transforms.
- Related: std.prism.animation.002, std.prism.animation.005

### std.prism.animation.008 — Share identical local poses across copies

- Tags: #optim #memory #concurrency #3d
- Next: Group copies by rig, clip times, weights, rest data, masks and overrides. Compare one, 32
  and N phases with different roots. Share local palettes only where the mesh-relative transforms
  agree.
- Done when: Evaluation counts follow distinct poses for compatible copies. Independent placements,
  properties, bounds and previous poses survive group changes, negative scales and detachment.
  Measure lookup overhead when every pose differs.
- Related: std.prism.animation.007, std.prism.animation.012

### std.prism.animation.009 — Reuse key searches and measure compressed track sampling

- Tags: #optim #memory #validate #3d
- Next: Count binary searches in sampling.swg per distinct time grid. Try a cursor per sampling
  context with binary fallback for seeks, reverse and wrap. Compare raw tracks with an ACL-style
  compressed clip on long sparse and dense clips.
- Done when: Publish decode time, bytes and maximum joint endpoint, angular and facial error against
  raw clips. Preserve STEP boundaries, cubic tangent scaling and independent playback of a shared
  rig. Gate lossy encoding on stated tolerances.
- Related: std.prism.animation.002, std.prism.animation.003

### std.prism.animation.010 — Vectorize hierarchy and joint pose evaluation

- Tags: #optim #simd #memory #3d
- Next: Profile local times parent and joint times inverse mesh in instance.swg. Compare full
  matrices with affine 3 by 4 and structure-of-arrays SIMD across homogeneous copies. Include ragged
  tails and mixed skeleton sizes.
- Done when: Report time per node and joint, live bytes, cache misses and allocations for 24 and 120
  joints. Check inherited shear, negative scale, translated roots and scalar fallback against the
  pose oracle.
- Related: std.prism.animation.002, std.prism.animation.003

### std.prism.animation.011 — Balance heterogeneous Animator jobs and reduce serial settling

- Tags: #optim #concurrency #3d
- Next: Trace worker completion, barrier wait, settle and recastShadows in animator.swg. Sweep
  batches of 4 to 64 around the default 16 with one to four players, faces and rigid props. Compare
  estimated work against contiguous actor counts.
- Done when: Show the p95 crossover for small and mixed crowds from one worker to all cores.
  Preserve disjoint writes, deterministic input-order side effects and allocation-free steady
  frames. Include bursts of visibility changes.
- Related: std.prism.animation.001, std.prism.animation.002, std.prism.animation.012

### std.prism.animation.012 — Give animated copies explicit property ownership

- Tags: #design #feature #api #rendering #3d
- Next: Reverse two instances with different emission and opacity tracks in one world. Specify
  shared last-writer order and opt-in per-copy overrides. Exercise KHR_animation_pointer, attached
  lights, animated cameras and visibility toggles through detach and reattach.
- Evidence: Animator.settle applies material changes in input order to shared scene materials.
- Done when: Private properties survive job reorder and slot reuse. Shared properties follow
  documented order. Verify shader selection, shadows, optics and light transforms against
  single-copy controls, including imported FBX, USD and Blender clips.
- Related: std.prism.import.020, std.prism.025

### std.prism.animation.013 — Recycle abandoned deformation ranges under rig churn

- Tags: #optim #memory #gpu #3d
- Next: Instrument reserveDeformation, deformationData and uploadFrame. Reuse 10,000 slots with 24,
  64, 120, 200 then 24 joints, remove 90 percent and repeat. Compare size-class reuse and fence-safe
  compaction.
- Evidence: Appending on growth can retain 195.84 MB for 11.52 MB live in this model without
  clearing the world. Measure actual capacity and submitted bytes separately.
- Done when: Bound retained bytes against a documented live-set budget across repeats. Check current
  and previous indices through relocation, in-flight views, growth and slot reuse. Reject or
  partition ranges beyond storage and index limits before allocating.
- Related: std.prism.animation.002

### std.prism.animation.014 — Upload only changed joint poses and morph weights

- Tags: #optim #gpu #memory #3d
- Next: Track dirty ranges per rotating bank in renderer/world/deformation.swg. Separate input poses
  from completed palettes or version both. Compare partial writes, coalescing and full replacement
  at 0 to 100 percent changes.
- Evidence: uploadFrame writes the entire slice. At 48 bytes per joint plus 16 per four weights
  rounded up, 10,000 placements with 120 joints and 52 weights imply 59.68 MB per frame before
  command records.
- Done when: An unchanged frame avoids redundant pose uploads. Compare final matrices and motion
  with full uploads through three frames in flight, pauses, changed skins, CPU fallback and shared
  views. Never apply inverse binds twice.
- Related: std.prism.animation.013, std.prism.animation.007

### std.prism.animation.015 — Choose GPU palette work distribution by rig size

- Tags: #optim #gpu #validate #3d
- Next: Compare the 64-thread group per instance in jointpalette.swg with 32 threads and flattened
  work across palettes. Sweep 8, 24, 64, 65, 120 and 256 joints with mixed sizes and empty ranges.
- Evidence: A 24-joint rig uses 24 of 64 logical lanes in the first iteration. This ratio alone
  cannot predict occupancy.
- Done when: Report GPU timestamps, active lanes, dispatch overhead and device occupancy separately.
  Match setJointMatrices and setJointPoses for every joint, including tails and split dispatches.
  Select by measured total cost.
- Related: std.prism.animation.014, std.prism.animation.003

### std.prism.animation.016 — Pack skin influences without losing authored motion

- Tags: #optim #gpu #memory #conformance #3d
- Next: Compare Float4 joint and weight groups against 8/16-bit indices and normalized 8/16-bit
  weights for 4, 8, 12 and 16 influences. Exercise joint index boundaries, ties, tiny weights and
  zero total weight. Trace retained mass through import/skinweights.swg.
- Done when: Measure bytes fetched, vertex time, maximum positional and angular errors after
  renormalization across extreme poses. Preserve extra influence sets and provide a precise fallback
  for out-of-range indices or errors above tolerance.
- Related: std.prism.animation.003, std.prism.import.007

### std.prism.animation.017 — Preserve volume and tangent frames on twisting limbs

- Tags: #feature #validate #gpu #rendering #3d
- Next: Use the method and blend weights from std.prism.import.005 to compare linear,
  dual-quaternion and blended kernels on 90 to 180 degree twists. Check morph normals, mirrored
  tangent handedness, shear, near-zero determinants and nonuniform scales.
- Evidence: For two equally weighted rigid joints in pure axial twist the linear blend radius scales
  by the absolute cosine of half the angle. At 120 degrees half the radius remains.
- Done when: Match native authoring references within specified radius, normal and silhouette
  tolerances. Retain glTF linear skinning by default. Test affine fallback and method transitions in
  depth, lighting, velocity and shadow passes.
- Related: std.prism.animation.003, std.prism.import.005

### std.prism.animation.018 — Find when a compute skin cache beats repeated vertex work

- Tags: #optim #validate #gpu #memory #rendering #3d
- Next: Count actual deformation invocations in depth, color, velocity, shadows, secondary views and
  ray geometry. Compare direct vertex deformation with one compute output per distinct pose, mesh
  and LOD under a fixed byte budget.
- Done when: Publish the pass-count crossover including writes, reads, synchronization, previous
  vertices and eviction on two GPU classes. Match direct output after LOD changes, memory pressure
  and cache misses. Keep a direct path for low reuse.
- Related: std.prism.animation.002, std.prism.animation.014, std.prism.gi.028

### std.prism.animation.019 — Skip inactive facial targets without clipping signed weights

- Tags: #optim #gpu #rendering #3d
- Next: In deformedvertex.swg compare the dense loop to compact index and weight lists for current
  and previous poses. Sweep 0, 1, 4, 16 and 52 active targets with negative, greater-than-one and
  tiny corrective weights.
- Evidence: The zero-weight branch skips deltas after visiting each target. At one invocation per
  vertex a 60,000 vertex face with 52 targets implies 3.12 million checks per evaluation.
- Done when: Record list construction, transfer and GPU cost by density. Select the crossover and
  match dense positions, normals, tangents and motion as targets enter and leave either list.
- Related: std.prism.animation.003, std.prism.animation.014

### std.prism.animation.020 — Reduce dense morph storage for localized expressions

- Tags: #optim #gpu #memory #validate #3d
- Next: Measure nonzero blocks per target and attribute in renderer/world/deformation.swg. Compare
  separate streams, sparse facial blocks, FP16 and signed per-target quantization. Include one
  tangent-only target among position targets.
- Evidence: Dense storage uses the union of attributes across all targets rounded to 1,024 vec4
  elements. Position, normal and tangent deltas require 142.83 MiB at 60,000 by 52 and 585.94 MiB at
  100,000 by 128 per primitive.
- Done when: Publish storage, decode, upload and peak temporary bytes plus lip, eyelid, silhouette
  and highlight error against dense data. Check storage range limits, empty blocks, instanced
  sharing and fallback on unsupported devices.
- Related: std.prism.animation.019, std.prism.import.010

### std.prism.animation.021 — Tighten conservative bounds for combined morphs and skins

- Tags: #optim #test #rendering #3d
- Next: Compare AnimationRig jointBoxes and AnimationInstance.poseMesh with per-joint target bounds,
  block envelopes and a vertex reduction. Stress long limbs, facial correctives, rigid submeshes,
  negative weights and mirrored roots.
- Evidence: Meshes with targets bypass tightBoxes. The full morphed box is transformed by every
  joint.
- Done when: Require zero deformed vertices outside their instance bounds across sampled clips and
  extreme supported weights. Report projected area inflation, false positives, excess shadow pages
  and CPU/GPU cost against full vertex bounds.
- Related: std.prism.animation.003, std.prism.animation.006, std.prism.streaming.105

### std.prism.animation.022 — Keep cached shadows consistent with deformation-only changes

- Tags: #test #validate #gpu #rendering #3d
- Next: Compare joint and alpha-cutoff animation with a fresh classic and virtual render while the
  caster is outside the main view. Isolate the first pose change from sustained motion, where
  the page budget and existing slot feedback can determine when stale depths are replaced.
- Evidence: Pose changes with a fixed root invalidate virtual shadow pages together, including
  coarse levels. Moving slots keep the cached depths of static casters. Placement changes still
  use staggered coarse updates. A native test compares a fixed-root morph during playback with
  its settled shadow at the same pose.
- Evidence: In fifteen 768 × 432 Vulkan views of a morphing sculpture, the mean number of pixels
  differing by more than twelve display codes from the corresponding settled pose drops from
  5,528 to 658. The classic shadow captures match their settled reference pixel for pixel.
- Cost: At 640 × 360 on Lavapipe, six paired no-readback runs of 24 warmed animation frames
  give virtual shadow median GPU time of 9.42 to 41.93 ms and p95 of 86.70 to 82.50 ms.
  Whole-frame median rises from 152.56 to 177.74 ms. In four paired held-pose runs of
  16 warmed frames, the shadow median is 1.29 to 1.31 ms and frame median 140.96 to
  141.43 ms. The virtual page budgets are identical on both builds.
- Done when: Old silhouettes clear and new ones appear on the same frame as the reference. Record
  pages invalidated and redrawn for each edit and for the stationary control. Repeat with a recycled
  slot and a skipped view.
- Related: std.prism.animation.021, std.prism.streaming.105,
  std.prism.gi.028

### std.prism.animation.023 — Keep clip phase accurate during long and reversed playback

- Tags: #investigate #test #3d
- Next: Compare AnimationPlayer.advance against an absolute double clock and integer ticks over one
  hour at fixed and jittered steps. Include negative speed, multi-wrap deltas, zero duration, pause,
  endpoint hold and seeks.
- Evidence: A scalar f32 model at 60 Hz predicts about -44.4 ms circular error for a 60 second cycle
  after one hour.
- Done when: Specify maximum phase error for synchronized playback, reproduce the drift natively and
  verify the selected clock against that limit without missed or duplicated loop crossings.
- Related: std.prism.animation.003

### std.prism.animation.024 — Extract continuous root displacement and yaw

- Tags: #feature #design #api #3d
- Next: Define a per-clip motion node and axes. Integrate translation and rotation over crossed
  cycles in both directions. Separate the returned entity delta from the remaining local pose.
  Specify behavior for fades, teleports, seeks and network corrections.
- Done when: Compare distance and yaw against an analytic trajectory over 100 cycles split into
  unequal steps. Applying the delta once reproduces the authored path without a double transform,
  wrap jump or spurious teleport velocity.
- Related: std.prism.animation.023, std.prism.animation.007

### std.prism.animation.025 — Preserve small joint motion far from the origin

- Tags: #investigate #test #rendering #3d
- Next: Move a hand and face by millimeters at 0, 100,000 and 1,000,000 world units. Compare
  poseMesh world times inverse mesh with mesh-relative evaluation and origin rebasing. Exercise
  parent transforms and two views.
- Evidence: At 1,000,000 the f32 spacing is 0.0625 world unit. Measure cancellation in the actual
  transform chain.
- Done when: Bound local endpoint, normal and motion-vector error against double precision before
  and after an origin shift. Record where a relative or higher precision representation is
  necessary.
- Related: std.prism.animation.010, std.prism.animation.024

### std.prism.animation.026 — Layer masked and additive motion over a base clip

- Tags: #feature #design #api #3d
- Next: Define reference pose, mask propagation and composition order for an upper-body action over
  walking. Include additive rotations, scale, morph weights, missing channels and a zero-weight
  layer.
- Done when: Unaffected joints reproduce the base clip, a zero delta is neutral and full masks match
  explicit reference transforms. Test interrupted fades, partial rest coverage and deterministic
  evaluation across workers.
- Related: std.prism.animation.004, std.prism.animation.008

### std.prism.animation.027 — Synchronize footfall markers and animation events

- Tags: #feature #test #api #3d
- Next: Author walk and run clips with unequal lengths and left/right markers. Define phase matching
  and event ownership across fades, forward and reverse wraps, skipped visual ticks and seeks.
- Done when: Replay the same simulation timeline with different render rates. Event identity, order
  and count match the reference and contact phase remains within a declared tolerance through speed
  changes.
- Related: std.prism.animation.023, std.prism.animation.024

### std.prism.animation.028 — Stabilize planted feet on uneven terrain

- Tags: #feature #validate #3d
- Next: Compare authored gait with a contact-driven two-bone IK solve on stairs, slopes and a moving
  platform. Limit reach and joint angles and blend pelvis correction at contact boundaries.
- Done when: Publish planted-foot drift, ground penetration, joint-limit violations and solve cost
  versus uncorrected playback. Verify release without snapping after lost ground, teleports and LOD
  transitions.
- Related: std.prism.animation.024, std.prism.animation.027

### std.prism.animation.029 — Retarget motion across differing skeleton proportions

- Tags: #feature #design #conformance #3d
- Next: Map rest axes, bone lengths, twist chains and missing optional joints between two imported
  humanoids. Define root scale and diagnostics for ambiguous mappings.
- Done when: Compare end-effector paths, facing and foot contact against a reference retarget.
  Identity mapping preserves the source and incomplete rigs produce a documented fallback without
  invalid transforms.
- Related: std.prism.animation.024, std.prism.animation.028, std.prism.import.007

### std.prism.animation.030 — Allocate a bounded pose update budget across views

- Tags: #optim #design #rendering #3d
- Next: Rank actors by projected error and importance across cameras, shadows and reflections.
  Stagger distant updates, interpolate visual poses and keep simulation events independent. Include
  sudden reveals, occlusion and competing views.
- Done when: Plot p95 CPU time, worst update age, pose error and motion discontinuity against full
  rate at several budgets. Bound starvation and verify hysteresis, immediate hero promotion and
  correct previous poses after a missed update.
- Related: std.prism.animation.002, std.prism.animation.008, std.prism.animation.027

### std.prism.animation.031 — Evaluate crowd clips and hierarchies on the GPU

- Tags: #optim #feature #gpu #memory #3d
- Next: Prototype resident sampled bone clips and a level-ordered local hierarchy kernel. Compare
  both against CPU evaluation and shared poses for independent phase, speed, two-clip fades and
  reduced skeletons. Count dispatches, barriers and state uploads.
- Done when: Publish actor and phase-count crossovers, memory per clip and endpoint error including
  interpolation at loops. Demonstrate conservative visibility, previous pose and CPU event parity
  without a per-frame GPU readback. Fall back for unsupported channels.
- Related: std.prism.animation.008, std.prism.animation.015, std.prism.animation.030

### std.prism.animation.032 — Choose distant crowd representations by projected error

- Tags: #optim #validate #gpu #rendering #3d
- Next: Compare reduced meshes and bones, baked vertex animation textures and directional impostors
  on the same moving crowd. Sweep distance, camera orbit, gait variation and light direction. Budget
  resident bytes per clip and visible actor.
- Done when: Report silhouette, velocity, phase, shadow and lighting errors plus GPU time and
  bandwidth against full rigs. Set transition thresholds and hysteresis from measured curves. Verify
  promotion, reversal and missing-stream fallback without phase resets.
- Related: std.prism.animation.030, std.prism.animation.031, std.prism.animation.022
