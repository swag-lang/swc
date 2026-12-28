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
- Check: Hold all three exchange slots with distinct graphics tickets. Return completions
  out of publication order where allowed and verify take selects the newest completed serial.
  Resize while an old presenter holds a lease. Reject stale generations on release.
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
- Check: Sweep 1, 2, 4 and 8 views first at equal total pixels, then at equal per-view size.
  Compare independent branches with a chain, reverse independent inputs and repeat with a
  shared overlay. Separate queue overlap from CPU submission order. Record CPU and GPU
  p50/p95/p99, descriptor churn, shadow redraws, persistent histories and transient peaks.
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
- Progress: Incremental packets carry the baked binding and clear it on removal, unbound
  reuse and tail truncation. Binding-only edits reach both relays and the draw table. The
  red/green atlas fixture renders the same pixels after incremental transfer and full extraction.
- Next: Verify resident texture demand and traced hits with the same relays on native Vulkan.
  Measure sparse versus per-record transfer overhead.
- Related: std.prism.frame.002, std.prism.frame.020

### std.prism.frame.020 — Scope game entity references to a world lifetime

- Tags: #feature #test #robustness #api #3d
- Progress: InstanceReference pairs the handle with a world lifetime that survives hand-off
  relays and change-ring resets. Independent worlds, copies and re-extraction reject the old
  reference even when the slot and generation match. Picking records the reference at capture,
  and reusing a view for another world restarts its histories.
- Next: Run the same delayed references through a host command queue and presented-frame picks.
  Exercise CullRecord's 24-bit generation field at wrap.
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
- Progress: RenderWorld.setTransform skips identical matrices. A 100,000-write replay now
  leaves the journal, revisions and motion state intact and publishes no packet. Ten effective
  changes among a thousand slots, each repeated once, carry ten records, including mirrored
  and singular placements.
- Next: Compare 1%, 10% and 100% real changes with a column batch that validates generations,
  resolves duplicate edits and commits one revision after disjoint jobs finish.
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
- Progress: The frame checks the received world's caster inputs before planning shadow draws.
  Fog and light color changes retain identical tiles through alternating mirrors. A moved
  caster redraws on the frame that receives the new placement and matches a forced redraw.
- Next: Measure the remaining invalidation from material updates and settle moved casters
  back to the static path. Compare cutout and caster removal cases on native Vulkan.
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

### std.prism.frame.028 — Reduce lighting copies when only fog or a few lights change

- Tags: #optim #memory #concurrency #rendering #3d
- Progress: Direct lights and fog have separate revisions. Placement-only and fog-only edits
  copy no light records in a 10,000-light fixture across two relays. Two edits to one light
  copy one record and generation per hop. The bounded light journal recovers with a light
  table after wrap and resumes incremental transfer on the next edit.
- Next: Measure copied bytes and p99 with four relays under sustained sparse and dense edits.
- Done when: Fog-only edits carry no light records, sparse light edits carry work proportional
  to the changes, and full copies recover after dropped publications. Compare bytes and p99
  against full snapshots and check removals and first use of every packet.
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

## Large worlds, origin changes and depth precision

### std.prism.frame.030 — Commit one validated origin revision across the game and renderer

- Tags: #feature #test #robustness #concurrency #api #3d #streaming
- Next: Preflight terrain, scatter, HLOD and host coordinates before changing any controller.
  Use 128 m terrain and 8 m scatter at terrain X 134217727 then 134217728. Repeat at the
  negative edge and with a nondividing width.
- Evidence: TerrainStreaming.setGridOrigin and setScatterOrigin update separately. A valid
  terrain coordinate can overflow the signed scatter grid after multiplication by 16.
- Done when: Reject invalid changes without modifying any participant. Publish camera, actors,
  lights, physics, effects and cells under one epoch. Convert or discard delayed picks and
  uploads by their source epoch. Test failure, cancellation and WorldHandoff saturation.
- Related: std.prism.frame.002, std.prism.frame.017, std.prism.geometry.074

### std.prism.frame.031 — Measure projected precision throughout a continuous origin shift

- Tags: #test #validate #rendering #3d
- Next: Extend the worldstreaming integration test to translate the camera and world together.
  Replay at positive and negative 1 km, 100 km, 1000 km and extreme signed cells. Compare with a
  local double-precision reference and repeat 1000 round trips.
- Evidence: StreamCell.offset subtracts integer coordinates first. Absolute f32 input at 1000 km
  already loses a 1 cm movement before conversion.
- Done when: Report projected error at 1 m and 10 m depth in HD and UHD, testing 0.1 pixel as a
  provisional near-field target. Verify negative floor division, IDs, contacts, motion and zero
  false culling rejects. Derive a shift threshold with hysteresis per camera family.
- Related: std.prism.frame.030, std.prism.geometry.081, std.prism.animation.025

### std.prism.frame.032 — Verify camera depth precision as catalog extent changes

- Tags: #test #investigate #rendering #api #3d
- Next: Compare floating-point depth precision as distant cells arrive with the camera held
  at ground level. Include cockpit geometry, orthographic maps and camera cuts. Compare the
  automatic planes with a fixed `nearClip` chosen by the host.
- Done when: Measure relevant near-object visibility and distant depth flicker during zoom
  and streaming transitions against fixed reference planes.
- Related: std.prism.frame.031, std.prism.frame.033

### std.prism.frame.033 — Evaluate direct reversed floating point depth end to end

- Tags: #design #test #validate #gpu #rendering #3d
- Next: Prototype a zero-to-one reversed D32F projection for one view. Compare finite and
  infinite perspective with current clip control. Measure reconstructed depth and separation of
  adjacent surfaces at 100 m, 1 km and 10 km before selecting a default.
- Evidence: The current Vulkan clip control uses negativeOneToOne. Several effects derive
  distances from the projection and assume a specific clear value.
- Done when: Validate clears, compare operations, MSAA resolve, bias, Hi-Z reduction,
  visibility, picking, water, fog, particles and screen-space reconstruction. Declare the shadow
  convention separately. Publish CPU and GPU cost, false rejects and depth error against a
  double reference.
- Related: std.prism.frame.032, std.prism.030, std.prism.gpu.007

### std.prism.frame.034 — Bound the cost of shifting a dense visible grid

- Tags: #optim #memory #concurrency #gpu #rendering #3d #streaming
- Next: Separate finishFrames joins and callbacks from prepared-cell invalidation, setTransform
  work, hierarchy maintenance and upload. Compare batched origin translation with a cell-offset
  table at 10k, 100k and 1M placements.
- Evidence: setGridOrigin revisits visible grid placements. Full draw and culling rows represent
  about 168 MiB per million slots before extra copies.
- Done when: Compare against an identical camera path without rebasing. Report p50/p95/p99 and
  worst shift, bytes, shader indirections and preparation work. Preserve handles, in-flight
  readers and resident pages. Confirm a static caster remains static after shifting.
- Related: std.prism.frame.024, std.prism.frame.026, std.prism.frame.029, std.prism.frame.030

### std.prism.frame.035 — Preserve compatible histories through coordinate changes

- Tags: #optim #test #gpu #rendering #image #3d
- Next: Replay continuous travel and teleportation separately. Record previous and current
  origins in each view. Compare restart with translating previous matrices and retaining
  exposure where compatible. Include a stationary second view.
- Evidence: RenderViewState.restart clears temporal state, exposure, level fades and occlusion
  history on a grid change.
- Done when: Check velocity, luminance, disocclusion, cascade stability, LOD transitions and
  time to reconverge. Avoid inherited history after a cut and invalid occlusion reuse. Quantify
  any full resets still required.
- Related: std.prism.frame.003, std.prism.frame.016, std.prism.frame.030, std.prism.frame.034

### std.prism.frame.036 — Keep world-anchored effects continuous across rebases

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Translate by 128 m at fixed time with terrain seams, anchored foliage, waves, ribbons,
  clouds, fog, probes and a traced occluder. Repeat while paused before advanceWind and while a
  shallow-water update is pending.
- Evidence: Wind phases use absolute coordinates. The water pass derives phases from the snapped
  center. A 128 m shift spans whole 3.2 m cycles but fractional 1.47 m cycles before UV
  compensation.
- Done when: Compare corresponding absolute points against a local replay. Verify wave height,
  flow phase, shoreline, vegetation pose, noise, hit positions, lighting and particle lifetime.
  Explain discontinuities per system before changing phase conventions.
- Related: std.prism.frame.030, std.prism.frame.035, std.prism.particles.008

### std.prism.frame.037 — Support distant view families and large vertical offsets

- Tags: #design #test #memory #gpu #rendering #api #3d
- Next: Render two simultaneous cameras separated by 1000 km and repeat with a large Y offset.
  Compare independent local renders with per-view cell offsets, camera-relative transforms and
  selective high and low components.
- Evidence: WorldCell addresses X and Z only. A shared origin cannot guarantee fine local detail
  for both remote cameras.
- Done when: Specify which catalogs, instance tables and histories can be shared. Verify
  mirrored views, minimaps, editor picking and elevation against local references. Report memory
  per view, projected error and additional shader or upload time.
- Related: std.prism.frame.016, std.prism.frame.029, std.prism.frame.031, std.prism.frame.034

### std.prism.frame.038 — Render an explicit host camera without losing its projection

- Tags: #feature #gpu #rendering #api #3d
- Progress: RenderCamera accepts a rigid host pose and a shifted perspective or orthographic
  projection, including infinite perspective. Prism keeps the authored aspect, validates the
  matrices before batch submission, and reconstructs picks from the unjittered transform.
  Release fixtures cover rolled and vertical views, portrait output, off-axis light clusters
  and shadow planning, and Vulkan perspective with jitter and fog.
- Next: Measure corner and motion-vector accuracy during output resize with shifted lenses,
  and exercise cluster LOD and world overlays under a rolled host camera.
- Done when: Compare projected corners and interior points against the authored matrices
  within 0.25 pixel without jitter in a local fixture. Verify culling, picking, LOD, depth
  reconstruction, shadows, fog and motion vectors under jitter and resolution changes.
- Related: std.prism.frame.032, std.prism.frame.037

### std.prism.frame.039 — Preflight scene-dependent GPU particle and glass composition

- Tags: #design #test #robustness #gpu #rendering #api #3d
- Progress: Batch preflight validates the views and GPU sprite prerequisites before issuing
  any draw. Optional per-view submission records report the accepted queues and the outcome
  when a backend error stops a later view.
- Next: Determine during batch planning whether each view can compose its visible GPU sprites
  with its transparent surfaces and glass partitions. Share that decision with draw preparation.
- Evidence: The ordered-alpha requirement is validated from the view settings and internal
  resolution. Whether the visible glass and blend draws support the needed alpha stages still
  depends on the draw plan.
- Done when: In a chain A feeding B feeding C, unsupported glass composition in B submits
  none of the views. Compare the plan and the draw for visible and culled glass.
- Related: std.prism.frame.007, std.prism.frame.016, std.prism.particles.001

### std.prism.frame.040 — Budget secondary views by cadence and output age

- Tags: #optim #memory #gpu #rendering #3d
- Next: Replay a 60 Hz main camera, four staggered 15 Hz monitors and a 5 Hz map. Suspend
  one feed for 120 frames, then cut to a different room. Compare full-rate rendering with
  deadlines, visibility priorities and explicit maximum ages per consumer.
- Evidence: View histories, occlusion and exposure persist by handle. Streaming aggregates
  camera demand and caller-bound textures exclude static shadow atlas retention.
- Done when: Report missed deadlines, sampled image age, main-view residency and LOD changes,
  bytes retained and probe recovery. Define history reset and memory reclamation for paused
  feeds. A dormant view cannot indefinitely evict visible main-camera assets.
- Related: std.prism.frame.016, std.prism.gi.149

### std.prism.frame.041 — Distinguish display feeds from linear scene captures

- Tags: #feature #gpu #rendering #api #3d
- Next: Define linear HDR capture before tone mapping with pre-exposure, depth convention
  and validity alongside sampled RGBA8 display feeds. Render patches at 0.18, 1, 4 and 16
  through opposing camera exposures. Check overlapping display rectangles and odd sizes.
- Evidence: ViewTexture accepts sampled RGBA8 in BaseColor or Emissive. Decoding sRGB
  cannot recover highlights lost during display mapping.
- Done when: Preserve linear ratios within format tolerance, apply display mapping once
  and reject incompatible bindings before recording. Verify raster and traced consumers
  and restore bindings after failed draws. Measure copy traffic and descriptor lifetime.
- Related: std.prism.frame.039, std.prism.gi.148

### std.prism.frame.042 — Render a clipped planar mirror from a reflected camera

- Tags: #feature #gpu #rendering #3d
- Next: Reflect the camera basis and position, correct winding and tangent parity and
  compare oblique projection with clip distances. Project the capture into the mirror
  aperture at grazing angles. Put a blocker between the virtual camera and plane.
- Done when: Compare asymmetric text, normal maps and moving objects with a reflected
  scene reference. No wrong-side geometry, edge leakage or temporal trail after a cut.
  Report shaded pixels, extra shadow cost and GPU time against a full auxiliary view.
- Related: std.prism.frame.038, std.prism.frame.041, std.prism.frame.044

### std.prism.frame.043 — Transport a camera and depth through linked portals

- Tags: #feature #gpu #rendering #3d
- Next: Define entry and exit frame orientation, crop the child frustum to the aperture,
  clip at the exit and composite with depth or stencil. Test a rotated exit, foreground
  occluder, moving object straddling the opening and camera crossing the plane.
- Done when: Pixels outside the aperture match a control. Verify inside depth, occlusion,
  projected landmarks, picking and history continuity or explicit reset at crossing.
  Compare cropped and full captures for seams and GPU cost.
- Related: std.prism.frame.038, std.prism.frame.041, std.prism.frame.044

### std.prism.frame.044 — Bound recursive captures and break view feedback cycles

- Tags: #design #test #memory #gpu #rendering #3d
- Next: Schedule leaves before parents and use separate completed generations for feedback.
  Cap depth, view count, pixels and time independently. Rank openings by visible contribution
  with hysteresis. Test opposing mirrors and two visible portals per level to depth four.
- Evidence: That binary tree has 31 views even when halving both dimensions per level keeps
  total pixels below twice the root. Same-batch consumers can only read earlier outputs.
- Done when: Record peak live targets, actual view count, image age, rejected work and
  frame p99 per budget. Verify deterministic fallback on the first frame, during resize
  and after cancellation. No read-write alias or reuse before the final reader completes.
- Related: std.prism.frame.007, std.prism.frame.039, std.prism.frame.040
