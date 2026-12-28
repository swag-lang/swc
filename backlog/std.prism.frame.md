# Prism frame graph and game engine integration

Frame ownership, host scheduling, graph compilation, resource dependencies and parallel recording.

[Prism backlog](std.prism.md)

### std.prism.frame.001 — Let a game host submit a frame on its own device

- Tags: #feature #design #concurrency #gpu #rendering #api #3d
- Next: Specify a public submission contract around Renderer, RenderWorld and RenderView.
  Start with one host-owned IDevice, target and presenter. Expose acceptance, render serial,
  CPU completion, output readiness, last GPU uses and failure. Define callback thread, polling,
  submission ordering and the result of a request replaced before acceptance.
- Evidence: Renderer.render returns after CPU submission. The overlap callback of renderPrepared
  is internal and may run on a later call. View.request updates the latest wanted frame.
- Done when: A host submits and observes a frame without a Prism-owned window or calls into
  renderer internals. Every accepted serial has one terminal outcome even when no later frame
  arrives. Retain the standalone and synchronous paths with matching output.
- Related: std.prism.058, std.prism.frame.005, std.prism.frame.007

### std.prism.frame.002 — Publish a consistent render snapshot from a changing game world

- Tags: #feature #test #memory #concurrency #rendering #api #3d
- Next: Use WorldHandoff to publish generation-tagged placement deltas from a mock entity
  store. Pair each received world revision with owned or leased camera, material, light,
  water, particle, trail and overlay inputs. Delay the reader until publication returns false,
  overflow the change log, remove an entity and reuse its slot before the next receipt.
- Evidence: WorldHandoff circulates three packets and can recover by copying the full world.
  A copied RenderView still borrows slices and device objects from the caller.
- Done when: Compare each accepted snapshot with a serial extraction at the same tick.
  No mixed generations, missed removals or stale picks occur. Document when the game may
  overwrite CPU inputs and when each GPU allocation may be reused. Bound storage under
  sustained producer pressure and measure full-copy frequency and bytes per tick.
- Related: std.prism.frame.001, std.prism.196, std.prism.geometry.033

### std.prism.frame.003 — Drive visual time independently of simulation and presentation rate

- Tags: #design #test #rendering #api #3d
- Next: Supply tick number, simulation time, interpolation fraction, elapsed display time
  and camera discontinuities from a fixed-step host. Assign clocks to poses, particles, water,
  wind, fog, exposure, temporal resolve, LOD fades and streaming deadlines. Render the same
  tick twice, skip a view and catch up several simulation steps before one display.
- Evidence: FramePacing.Fixed uses 1/60 s and also changes dynamic resolution and streaming
  limits. RenderView.waterTime and RenderWorld wind updates have separate inputs.
- Done when: At 30, 60 and 120 Hz, matched simulation samples agree within documented
  tolerances. Pause and slow motion preserve the chosen UI and streaming behavior. No effect
  advances twice for a second camera. Previous transforms follow each view's last valid frame.
- Related: std.prism.058, std.prism.088, std.prism.geometry.033, std.prism.streaming.172

### std.prism.frame.004 — Compose Prism jobs with the host task graph

- Tags: #feature #design #concurrency #api #3d
- Next: Attach extraction, camera preparation, culling, recording and submission to a host
  Core.Threading.TaskGraph. Accept prerequisites, a worker allowance, priority and the
  device executor. Run animation and physics as real predecessors and independent work
  alongside Prism. Use the shared runtime and expose any missing primitive to Core.
- Evidence: FrameJobs already pins device work. The recording tuner estimates capacity
  from Swag.workerCount() plus one, even when other game work occupies those workers.
- Done when: One worker, a saturated pool and cancellation during nested recording all
  complete without a circular wait. Preserve device affinity and propagate errors to the
  parent. Report simulation p99, runnable delay, render tail time and scheduling overhead
  against standalone execution. No private scheduler or extra worker pool is needed.
- Related: std.core.064, std.core.069, std.prism.frame.001, std.prism.frame.012

### std.prism.frame.005 — Carry GPU dependencies across the host and Prism boundary

- Tags: #feature #test #validate #robustness #concurrency #gpu #rendering #api #3d
- Next: Define imports and exports with resource identity, range, aspect, initial and final
  usage, queue ownership and completion tickets. Exercise a host transfer into a buffer,
  a Prism acceleration build, a compute reader and a host overwrite on the next frame.
  Repeat with depth and color on different schedules and independent mips.
- Evidence: RenderGraph.transition takes the first consuming queue as the initial queue.
  Dependencies on producers outside this execution need an explicit handoff.
- Done when: Single-queue and distinct-family runs match under Vulkan synchronization
  validation. Cover concurrent and exclusive sharing, several last readers, cancelled
  imports and a resource imported twice. An unrelated buffer continues without a global
  wait. The host can consume outputs using only the portable contract.
- Related: std.prism.044, std.prism.streaming.109, std.prism.frame.001

### std.prism.frame.006 — Declare host passes and their observable outputs

- Tags: #feature #design #robustness #gpu #rendering #api #3d
- Next: Embed Prism as one operation in a host graph, then test a depth reader after opaque
  drawing, a scene-color effect before tone mapping and UI after resolve. Extend the overlay
  contract only where the experiments require additional texture, buffer or dependency
  declarations. Define side effects, permitted insertion points and view ownership.
- Evidence: OverlayGraph exposes buffer imports, draw stages and compute. The renderer's
  graph is internal and the device owner submits its lists.
- Done when: Reject undeclared writes, reads before production and dependency cycles with
  pass and resource names. Preserve external side effects through pruning, isolate bindings
  and produce the same composed pixels as explicit sequential passes. Document which graph
  owns each transition and the frame lifetime of handles given to an extension.
- Related: std.prism.frame.005, std.prism.frame.009, std.prism.189

### std.prism.frame.007 — Retire host frames through cancellation, resize and device loss

- Tags: #test #robustness #memory #concurrency #gpu #rendering #3d
- Next: Exercise ViewTargetExchange with a presenter holding a target over several paints.
  Exhaust the slots, cancel before recording, fail after one queue submits, resize and
  switch scenes while the old target is still borrowed. Stop requests before draining.
- Evidence: The exchange uses a graphics ticket and a lease. An asynchronous frame can
  finish its CPU work while external readers still hold the output.
- Done when: Trace reservation, publication, borrowing, final use and release per generation.
  Unsubmitted work frees its inputs, partial submissions retire against every issued ticket
  and failed frames publish no partial history. Device loss wakes waiters with an error.
  A stale lease cannot release a replacement target. Teardown succeeds without another draw.
- Related: std.prism.057, std.prism.088, std.prism.frame.001, std.prism.frame.005

### std.prism.frame.008 — Extend early frame preparation to stable streamed inputs

- Tags: #optim #test #memory #concurrency #rendering #3d #streaming
- Next: Compare no streaming, idle loaders and sustained page traffic on one trajectory.
  Cross with thin shadows and a change to an unrelated setting. Record every rejection
  of preparesEarly and each wait at handover. Version the draw tables, material bindings
  and read-only settings actually needed during preparation. Keep the serialized fallback.
- Evidence: preparesEarly checks both streaming objects, thinShadows and a byte comparison
  of RenderSettings. Late publication may change the inputs of a job still recording.
- Done when: Show a shorter p95 handover at fixed memory allowance. Match serial output
  with a late page eviction, pipeline replacement, pose update and filtered caster resize.
  Delay a reader and prove the prior version stays valid. Report extra bytes in flight.
- Related: std.prism.frame.002, std.prism.188, std.prism.streaming.172

### std.prism.frame.009 — Eliminate provably overwritten render graph outputs

- Tags: #optim #test #gpu #rendering #3d
- Next: In rendergraph.swg create two full writes of one imported target with no intervening
  read. Compare with blending, a partial viewport, load-preserving writes, a different mip,
  an exported history and a side-effect-only pass. Model a proven full replacement as a new
  version and walk dependencies from the versions that escape.
- Evidence: cullPasses starts with imported resources and current histories needed. Tracking
  need at resource level can retain earlier writes whose complete result gets replaced.
- Done when: Remove the dead producer and its otherwise unused inputs only in the full
  replacement case. Check live-pass lists, alias lifetimes, synchronization and pixels
  against an unpruned graph. Retain all required external effects and diagnostic reads.
- Related: std.prism.frame.006, std.prism.frame.011

### std.prism.frame.010 — Index repeated pass names and learned recording costs

- Tags: #optim #test #3d
- Next: Profile GraphBalance.begin and costOf with 64, 128, 256, 512 and 1,024 passes.
  Mix unique names, repeated cascades, dead passes and conditional insertions. Compare an
  occurrence counter and indexed stable keys with the current scans. Include small graphs.
- Evidence: Counting earlier names visits 130,816 pairs at 512 declarations. Looking up
  512 distinct live keys in a table of those keys takes 131,328 sequential visits in total.
  These are loop counts before measuring CPU time.
- Done when: Publish elapsed compilation cost, allocations and lookup work. Preserve key
  identity and expiration through removal and reinsertion. Check prediction error when
  alternating a minimap and a main view. Keep the simpler path where indexing costs more.
- Related: std.prism.014, std.prism.frame.012

### std.prism.frame.011 — Evaluate reuse of compiled graph topology and transient placement

- Tags: #optim #design #test #memory #gpu #rendering #3d
- Next: Time queue selection, pruning, lifetime analysis, placeHeap, barrier generation
  and list layout separately. Compare full compilation with cached topology and a separate
  placement cache keyed by compatible requirements. Include formats, samples, usage,
  device capabilities and queue constraints. Rebind handles, tickets and history each run.
- Evidence: beginExecution recompiles each execution. Existing pools and memory requirement
  caches reuse allocations and descriptions. Placement still compares each resource with
  earlier placements in its group and orders overlapping spans.
- Done when: Publish hit rates, invalidation causes, bytes retained and p95 CPU cost for a
  stable camera, dynamic scale, camera cut, shader reload, reordered views and changed graph
  outputs. Compare against fresh compilation for hazards, live producers and pixels. Bound
  retained plans and reject reuse if validation or lookup erases the measured benefit.
- Related: std.prism.frame.005, std.prism.frame.009, std.prism.frame.010, std.prism.streaming.178

### std.prism.frame.012 — Balance recording against the workers actually available to the game

- Tags: #optim #validate #concurrency #gpu #3d
- Next: Compare GraphTuner with a host-supplied concurrency allowance and a serial control
  during bursts of physics, animation and asset work. Vary worker availability midway
  through a 12-observation epoch. Measure prediction error per pass and delay until the
  last piece finishes. Compare cuts at instance-run boundaries with equal-cost cuts.
- Evidence: Two 12-observation epochs span 400 ms at 60 Hz with one eligible observation
  per frame. A change of load or view can span only part of that comparison.
- Done when: Report task counts, worker migrations, queue delay, useful recording time,
  native binds, total submissions, simulation p99 and missed refreshes. Preserve ordering
  and maxItems bounds. Accept a policy only if frame tails improve without penalizing small
  views or starving independent game jobs.
- Related: std.prism.014, std.prism.frame.004, std.prism.geometry.106

### std.prism.frame.013 — Start GPU work when a complete independent prefix is ready

- Tags: #optim #validate #robustness #concurrency #gpu #rendering #3d
- Next: Delay a late independent post-process recorder in renderer.drawview.swg. Trace
  compile end, first ready list, final recorder, first submit and GPU start. If this leaves
  the GPU idle, compare one bounded early submission with the existing all-pieces join.
  Include required waits, signals and flushes for the prefix.
- Evidence: Every recording piece precedes the device submission job. Dependencies within
  submit can let an independent prefix run only once that job has started.
- Done when: Quantify idle time removed, extra submissions, CPU overhead and full GPU span.
  Preserve draw order, query pairing and resource lifetimes on one and multiple queues.
  Inject an error after the prefix and retire its resources without publishing incomplete
  histories. Retain the single submission path where it wins.
- Related: std.prism.044, std.prism.frame.007, std.prism.frame.014

### std.prism.frame.014 — Size graph records and descriptor reservations by declared use

- Tags: #optim #test #robustness #memory #gpu #3d
- Next: Instrument GraphRecords.begin, write and flush. Sweep 64 to 1,024 parts with zero,
  one, four and five requested records per part on coherent and noncoherent memory. Test
  sparse writers and delayed retirement. Compare exact declared counts with fixed slots.
- Evidence: When records are enabled, four 1,024-byte slots per part reserve 4 MiB and
  4,096 descriptor entries for 1,024 parts. The flush covers the reserved range. A fifth
  write in one part can panic.
- Done when: Validate capacity before recording or provide a bounded overflow path. Report
  reserved versus written bytes, flush ranges, descriptor high-water mark and CPU cost.
  Check atom alignment, distinct concurrent writers and reuse only after all readers finish.
- Related: std.prism.frame.006, std.prism.frame.013, std.prism.streaming.166

### std.prism.frame.015 — Measure data locality and false sharing in frame jobs

- Tags: #optim #validate #memory #concurrency #3d
- Next: Compare random and cell-ordered placement access at identical visibility and dirty
  counts. Profile RenderWorld bounds, DrawTable refresh, sorted draw lookup and adjacent
  GraphRecords counts and per-list timings. Compare local accumulation and selective padding
  with the compact layout. Keep entity handles stable throughout the experiment.
- Evidence: A 144-byte draw record padded to 192 bytes would grow by one third. Adjacent
  values written by different workers warrant a coherence measurement before adding space.
- Done when: Report cycles per visible item, bandwidth, working set, available L1/L2/LLC,
  TLB and coherence counters, migrations and end-to-end frame cost. Separate cold and warm
  runs. Preserve draw identities and accept changes only with a measured benefit at a
  documented memory cost on the target CPUs.
- Related: std.prism.196, std.prism.geometry.105, std.prism.frame.012

### std.prism.frame.016 — Prepare independent views concurrently without losing history

- Tags: #optim #test #memory #concurrency #gpu #rendering #3d
- Next: Compare two independent cameras, a 10 Hz minimap, a monitor sampling a producer
  and two mirrors reading previous-frame targets. Trace cull-to-demand joins, the previous
  leave to next enter edge and frame slot waits. Isolate per-view scratch and use read-only
  shared tables. Retain producer order for true dependencies and define cycle handling.
- Evidence: renderViews schedules camera work independently but serializes entry through
  the previous submission. Repeated overlays also disable the shared frame slot.
- Done when: Show preparation overlap and lower elapsed batch time at bounded peak bytes.
  Compare depth, exposure, velocity, LOD, shadows and deformation with serial rendering
  after skipping a view, a camera cut and cancellation. Verify a repeated HUD remains safe
  and the last valid history belongs to the correct camera.
- Related: std.prism.088, std.prism.189, std.prism.frame.002, std.prism.geometry.033

### std.prism.frame.017 — Return a game pick for the requested displayed frame asynchronously

- Tags: #feature #test #gpu #rendering #api #3d
- Next: Tie a deferred request to presented serial, view, pixel extent and entity generation.
  Reuse the view's snapshot and readback machinery. Delay completion across a resize, LOD
  transition, slot reuse and replacement of a pending View.request. Keep synchronous
  renderPicking available to tools.
- Evidence: Renderer.renderPicking waits for GPU readback. The latest requested frame can
  differ from the one the player clicked.
- Done when: No simulation or recording job waits for a pick. Compare depth and identity
  with synchronous reference samples of that frame, including mirrored and masked objects.
  Report an explicit unavailable or cancelled result for expired snapshots. Bound outstanding
  readbacks and release leases during shutdown.
- Related: std.prism.geometry.022, std.prism.geometry.035, std.prism.geometry.067,
  std.prism.frame.007

### std.prism.frame.018 — Exercise Prism inside a minimal game loop

- Tags: #test #validate #memory #concurrency #gpu #rendering #3d #streaming
- Next: Build a host fixture on one device with 60 Hz simulation, variable presentation,
  incremental entity publication, a main view, a 10 Hz minimap and shared HUD. Stream a
  dense cell, teleport, then change scene while the presenter holds an output. Run the
  standalone renderer as a matched control with identical inputs and packs.
- Done when: Correlate inputs through presentation and explain each dropped serial, wait
  and resource owner. Compare 30/60/120 Hz with 0/50/90% competing worker load, single and
  multiple queue families and integrated and discrete GPUs. Separate cold starts from
  A/B/B/A runs with 120 warm-up and at least 600 measured frames per variant. Report CPU
  and GPU p50/p95/p99, input latency, missed refreshes, allocation count after warm-up,
  peak simultaneous bytes and shutdown balance. Reconcile coverage, motion, picks and
  temporal output against the same presented sequence. Require no stale handles or deadlock.
- Related: std.prism.026, std.prism.058, std.prism.frame.001, std.prism.frame.003,
  std.prism.frame.004, std.prism.frame.016, std.prism.frame.017, std.prism.streaming.179
