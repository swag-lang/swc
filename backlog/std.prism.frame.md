# Prism frame graph and game engine integration

RenderWorld, entity synchronization, frame ownership, host scheduling, graph compilation, resource dependencies and parallel recording.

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
- Related: std.prism.frame.001, std.prism.196, std.prism.geometry.033, std.prism.frame.019,
  std.prism.frame.020, std.prism.frame.021, std.prism.frame.024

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

## RenderWorld and game entity synchronization

### std.prism.frame.019 — Carry baked irradiance bindings through incremental world transfers

- Tags: #test #conformance #gpu #rendering #3d
- Next: Publish a red atlas binding and keep a second slot alive. Replace the first occupant
  with an unbound instance, then show one with a green binding. Inspect source, mirror and two
  frame relays before forcing a full copy as a control.
- Evidence: RenderWorld updates irradianceSlots on placement and removal. SlotRecord and
  applySlot do not transfer that sparse binding explicitly.
- Done when: Verify zero clears, slot reuse, tail truncation and binding-only changes. Match
  DrawConstants, traced hits, resident textures and rendered color against full extraction.
  Measure sparse versus per-record transfer overhead.
- Related: std.prism.frame.002, std.prism.frame.020

### std.prism.frame.020 — Scope game entity references to a world lifetime

- Tags: #feature #test #robustness #api #3d
- Next: Wrap each InstanceHandle with the host world identity, extraction epoch and entity
  generation. Delay moves, removals and picks across two live worlds, clear, re-extraction and
  replacement of the same level.
- Evidence: clear empties generations. A slot and generation pair can recur after
  reconstruction. CullRecord packs only 24 generation bits.
- Done when: Reject obsolete commands before they reach a different entity. Resolve picks
  against the displayed revision. Test equal slot generations, dimensions and wind revisions
  across world switches and require no inherited motion vectors, history or selection.
- Related: std.prism.frame.002, std.prism.frame.017, std.prism.import.033

### std.prism.frame.021 — Deliver or cancel the final world update under reader pressure

- Tags: #feature #test #concurrency #api #3d
- Next: Occupy both readable packets, publish a final removal and pause simulation immediately
  after refusal. Track wanted and received ticks independently and retry without a new
  simulation step. Exercise detach, close and a slow minimap.
- Evidence: WorldHandoff.publish returns false under pressure and true on unchanged state. Each
  attached handoff has one reader.
- Done when: Observe the last update or an explicit cancellation without deadlock, spinning or
  extra simulation ticks. Distinguish received, rendered and presented revisions. Preserve
  borrowed inputs until their last reader exits.
- Related: std.prism.frame.001, std.prism.frame.002, std.prism.frame.007

### std.prism.frame.022 — Visit overlapping dirty subtrees once per refresh

- Tags: #optim #test #3d
- Next: Pass every node in a 10,000-node chain to RenderWorld.refresh in both orders. Compare
  minimal dirty roots against a flat forest and direct world matrices from the game.
- Evidence: Traversing every requested subtree yields 50,005,000 visits in that chain versus
  10,000 from its root.
- Done when: Visit each affected node once in parent-first order. Compare transforms,
  visibility, lights, joints and removals against full extraction for duplicate requests and
  simultaneous parent and child edits. Measure sparse and dense refresh time.
- Related: std.prism.frame.002, std.prism.frame.023

### std.prism.frame.023 — Limit deformation discovery to affected rigs

- Tags: #optim #memory #3d
- Next: Change one unrelated transform among 10,000 stationary rigs with 100 joints each.
  Instrument deformNodes and needsDeform. Compare reverse joint membership and explicit morph
  dirtiness against the current scan.
- Evidence: Even unchanged skins can require inspecting every joint to rule out pose changes.
- Done when: Match a serial pose and bounds reference for shared joints, hidden instances and
  weight-only edits. Report joint visits, index memory and crossover for dense animation. Retain
  the cheaper dense path where applicable.
- Related: std.prism.frame.022, std.prism.frame.027

### std.prism.frame.024 — Batch effective transform changes from the entity store

- Tags: #optim #test #concurrency #api #3d
- Next: Replay 100,000 unchanged transforms and then 1%, 10% and 100% real changes. Compare
  setTransform with a column batch that validates generations, resolves duplicate edits and
  commits one revision after disjoint jobs finish.
- Evidence: setTransform marks movement and logs placement even for identical input. placeItem
  compares matrices and streamed placements already batch revisions.
- Done when: No-op batches leave bounds, revisions, motion classification and shadow work
  unchanged. Check mirrored and singular transforms, removal races and teleport semantics.
  Report journal writes, atomics, throughput and p99 with simulation active.
- Related: std.prism.frame.020, std.prism.frame.025, std.prism.frame.026

### std.prism.frame.025 — Avoid repeated table updates from duplicate journal entries

- Tags: #optim #memory #gpu #3d
- Next: Replay five sweeps over 1,000 slots between transfers. Count log entries, unique
  records, DrawTable.refreshChanged and TemporalState.finish visits. Compare consumer-local
  deduplication and dense column copies.
- Evidence: The handoff deduplicates captured records but retains the ordered log. Five sweeps
  exceed a fresh 4,096-entry ring.
- Done when: Match serial results across wrap, growth, alternating mirrors and full recovery.
  Preserve cursors for independent readers. Report bytes and p99 versus edit density including
  repeated writes to one slot.
- Related: std.prism.frame.002, std.prism.frame.024, std.prism.frame.029

### std.prism.frame.026 — Retain valid shadow maps across unrelated world changes

- Tags: #optim #test #gpu #rendering #3d
- Next: Isolate color, fog, light, cutout, transform and caster removal updates in
  ViewWorlds.prepare. Trace dropRetainedShadows through actual redraws. Test a settled object
  returning to the static path after motion.
- Evidence: Receipt of a packet requests shadow invalidation. isMoving can retain the moving
  classification after a single edit.
- Done when: Compare with forced redraws in motion and at rest. No stale shadow survives
  visibility, wind, deformation or alpha changes. Show fewer redraws on unrelated changes with
  lower total frame cost.
- Related: std.prism.frame.024, std.prism.frame.028

### std.prism.frame.027 — Separate rigid motion from pose transfer and storage growth

- Tags: #optim #memory #concurrency #3d
- Next: Move 10,000 entities with unchanged poses of 100 joints and eight weights. Compare
  independent pose and transform revisions. Alternate small and large rigs in the same slots and
  track unused deformation ranges.
- Evidence: WorldChanges.addSlot copies all pose elements of each captured rig. This example
  carries about 46 MiB of pose data per packet. Larger reservations can append a new range.
- Done when: Rigid movement avoids redundant pose payload. Compare joint-only and weight-only
  updates, palette reuse and high-water memory after churn. Reject late writes to reused ranges
  and verify bounds and motion in both frame slots.
- Related: std.prism.frame.023, std.prism.frame.029

### std.prism.frame.028 — Avoid copying unchanged light tables through every relay

- Tags: #optim #memory #concurrency #rendering #3d
- Next: Move one object among 10,000 fixed lights. Count bytes in addTotals, apply and each
  ViewWorldSlot. Compare revision-gated tables, dirty ranges and immutable blocks.
- Evidence: Each produced packet copies light records and generations and the receiver copies
  them again.
- Done when: Unchanged lighting has bounded transfer cost independent of light count. Verify
  light-only changes, removals, fog, skipped publications and first use of every packet. Compare
  against full snapshots and measure p99 with four views.
- Related: std.prism.frame.002, std.prism.frame.026, std.prism.frame.029

### std.prism.frame.029 — Bound sparse world storage and replication across game views

- Tags: #optim #test #memory #gpu #rendering #3d
- Next: Extend bench/render-benchmark/activation/worldtable.swgs with a mock entity store at
  100k and 1M slots, then 10M where supported. Remove all but one high slot. Compare shared
  immutable catalogs, paged columns and stable indirection against current mirrors.
- Evidence: At 1M slots the fresh log uses 16 MiB, draw and culling records about 168 MiB per
  full table and previous GPU transforms about 61 MiB per temporal view before headroom.
- Done when: Report allocated versus live slots, per-stage copied bytes, simultaneous CPU and
  GPU peaks, p50/p95/p99 and input latency for 1, 2 and 4 views. Include cold transfer,
  sustained edits, stalls and recovery on physical GPUs. Compare IDs, histories and draws with
  serial extraction through compaction.
- Related: std.prism.frame.018, std.prism.frame.025, std.prism.frame.027, std.prism.frame.028,
  std.prism.streaming.166
