# Prism frame graph and game engine integration

RenderWorld, entity synchronization, frame ownership, host scheduling, graph compilation, resource dependencies and parallel recording.

[Prism backlog](std.prism.md)

### std.prism.frame.001 — Let a game host submit a frame on its own device

- Tags: #feature #design #concurrency #gpu #rendering #api #3d
- Next: Trace an accepted request through a partial native submission when the host stops
  sending requests, including the terminal failure and work the host can still retire.
- Evidence: Renderer.render returns after CPU submission. The overlap callback of renderPrepared
  is internal and may run on a later call. View.request updates the latest wanted frame.
- Progress: Renderer.renderViews assigns a serial on acceptance and reports each draw's final
  CPU status and issued graph tickets. The host can poll output with ViewSubmission.pollReady
  and retire partial work with waitForUses without another render request. Tests distinguish
  skipped, failed and submitted draws in a batch and verify typed Vulkan device loss on poll.
  Scheduled batches initialize reports after their predecessors, including when a predecessor
  cancels the batch. A host graph checks that reusing a slice preserves the first batch's
  report until it is consumed and leaves the cancelled batch with no serial or GPU tickets.
  A rejected schedule preserves the tickets the host still needs from the preceding batch.
  A headless Vulkan host submits the latest of two queued requests and takes one borrowed
  frame with that serial. A subsequent accepted failure reports its serial and error in
  View.status without publishing an image. View.takeFrame returns zero for completions
  that supply no CPU image, including a borrowed frame or a failed readback.
- Done when: A host submits and observes a frame without a Prism-owned window or calls into
  renderer internals. Every accepted serial has one terminal outcome even when no later frame
  arrives. Retain the standalone and synchronous paths with matching output.
- Related: std.prism.058, std.prism.frame.005, std.prism.frame.007

### std.prism.frame.003 — Drive visual time independently of simulation and presentation rate

- Tags: #design #test #rendering #api #3d
- Next: Supply tick number, simulation time, interpolation fraction, elapsed display time
  and camera discontinuities from a fixed-step host. Assign clocks to poses, particles, water,
  wind, fog, exposure, temporal resolve, LOD fades and streaming deadlines. Render the same
  tick twice, skip a view and catch up several simulation steps before one display.
- Evidence: FramePacing.Fixed uses 1/60 s and also changes dynamic resolution and streaming
  limits. RenderView.waterTime and RenderWorld wind updates have separate inputs.
- Progress: RenderViewTiming supplies two elapsed times for each host view. Display time
  drives metered exposure and duration-based LOD fades. Simulation time drives fog drift.
  The functional replay matches exposure, fade progress and fog drift at 30, 60 and 120 Hz,
  including skipped views, slow simulation and a pause. Vulkan confirms that a paused view
  can adapt its exposure beside another view that holds its exposure and fog.
- Done when: At 30, 60 and 120 Hz, matched simulation samples agree within documented
  tolerances. Pause and slow motion preserve the chosen UI and streaming behavior. No effect
  advances twice for a second camera. Previous transforms follow each view's last valid frame.
- Related: std.prism.058, std.prism.088, std.prism.streaming.172

### std.prism.frame.004 — Compose Prism jobs with the host task graph

- Tags: #feature #design #concurrency #api #3d
- Progress: `Renderer.scheduleViews` accepts host prerequisites, priority, a worker allowance
  and a device executor. It adds preparation, culling, recording and submission to the
  host graph. The synchronous entry point uses the same jobs. Cancelling during
  recording drops the unsubmitted virtual shadow-page capture and keeps already issued
  tickets. A view returns its state in the successful submission job, so late cancellation
  preserves its history and skips the next view. Batch completion restores incomplete views.
  Scheduling rejects missing or foreign predecessor jobs before adding nodes to the host graph.
- Evidence: animation and physics supply real predecessors. A test completes with one
  occupied pool worker and a device executor, cancels a recording, then draws again.
  The two Vulkan outputs match synchronous rendering byte for byte. Across eight paired
  recording-device runs with two views, the median of run p50s was 209 to 225 microseconds
  for one instance and 1,636 to 1,625 microseconds for 8,192 instances.
- Progress: the [host scheduling replay](../bench/render-benchmark/host/README.md) runs
  partitioned animation and physics with independent route jobs and two view cadences.
  It compares synchronous rendering with hosted worker allowances and background
  priority. Each sampled tick checks simulation totals and recorded indexed instances.
- Evidence: Eight Release rounds of the host replay on an EPYC 7763 with three pool
  workers kept the same indexed instance and simulation totals. An allowance of two
  reduced whole-tick p99 from 7.63 to 4.60 ms and simulation p99 from 4.70 to
  2.10 ms compared with synchronous rendering on the shared runtime.
- Next: measure simulation p99, runnable delay and render tail in a captured game replay
  with those same comparisons.
- Done when: one worker, a saturated pool and cancellation during nested recording
  complete without a circular wait, with device affinity and failures preserved. The
  game replay reports its scheduling and frame costs with the shared runtime.
- Related: std.core.064, std.core.069, std.prism.frame.001, std.prism.frame.012

### std.prism.frame.005 — Carry GPU dependencies across the host and Prism boundary

- Tags: #feature #test #validate #robustness #concurrency #gpu #rendering #api #3d
- Next: Define imports and exports with resource identity, range, aspect, initial and final
  usage, queue ownership and completion tickets. Exercise a host transfer into a buffer,
  a Prism acceleration build, a compute reader and a host overwrite on the next frame.
  Repeat with depth and color on different schedules and independent mips.
- Evidence: The graph takes the first consuming queue as the initial queue for resources
  that have no declared producer. The overlay handoff covers whole allocations. Independent
  image subresources need their own import and release contract.
- Progress: Within one execution, repeated imports of a physical handle share the same state and
  queue dependencies. Conflicting state or lifetime declarations fail before submission. A
  recording-device regression checks that a compute write reaches the graphics reader through
  a second buffer import. Vulkan integration covers multi-view, particles, fog, shadows and water.
  The graph tracks each target's color and depth queues and restores their states after their
  individual last uses. A graphics depth reader no longer waits for an unrelated compute color
  reader, and a pooled target remains unavailable to graphics while its color is on compute.
  OverlayGraph.importBufferAfter accepts a producer ticket after the host releases the whole
  buffer to graphics. The first live graphics reader waits on that ticket and acquires the
  buffer. A recording-device check holds the transfer queue and verifies that the preceding
  graphics batch has no wait. Vulkan copies the uploaded words back and rejects a foreign
  ticket before submission. OverlayGraph.importTextureAfter and sample carry the same producer
  dependency for the whole texture. The Vulkan overlay samples two independently uploaded mips.
  The recording device verifies a whole-texture acquire, the transition to shader read and
  independent submission before that wait. Repeated imports also agree on tickets issued by
  portable backends without a device identifier. Ownership acquires and subsequent state
  transitions are separate barrier batches. Buffer and texture imports can request a release
  to the producer queue even when their reader is pruned. An internal compute reader hands the
  resource back through graphics, whose ViewSubmission ticket covers the release. Vulkan
  verifies two host writes and readbacks through the same buffer, and a texture overwrite that
  changes one mip while the following view still reads the other.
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
- Progress: A lease from another exchange cannot publish, cancel or release a slot, even when
  both views use the same device. The native multi-view test holds both old targets across a
  resize, observes a new target for the resized view and returns every lease before teardown.
  The borrowed view polls the graphics timeline without blocking and propagates device loss to
  its owner. An injected Vulkan error verifies this path, including a completed older submission
  while the latest host submission is still pending. On device loss the borrowed view
  completes queued frame requests with the failure, resolves pending picks as unavailable
  and retires later requests immediately. The native fixture checks both queued and later
  requests. A functional worker test verifies that a blocking pick wakes before teardown.
- Progress: A graph that fails during allocation or submission retires its own pooled resources
  and the current view's history images. It reports accepted tickets and keeps their upload
  records alive. On Lavapipe, a real accepted graphics prefix followed by an injected native
  submission failure previously left a write-after-write hazard on retry. The retry now renders
  with clean storage and passes synchronization validation. A recording test holds the accepted
  queue and checks that the new frame proceeds without waiting on the CPU.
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
- Evidence: an idle catalog can overlap preparation. Active demand or pending service blocks it
  at the frame boundary. A byte comparison of RenderSettings and thinShadows also gate entry.
  Late publication may change the inputs of a job still recording.
- Measurement: on a recording-device replay with 16,385 placements, a ready visible cell
  kept early preparation at 0 of 96 frames per run. An idle catalog admitted all 96.
  A prototype admitted all 96 frames in a tone-mapper edit replay with streaming disabled.
  Median p95 handover across six runs rose from 3.33 to 3.96 ms, so the prototype was discarded.
- Done when: Show a shorter p95 handover at fixed memory allowance. Match serial output
  with a late page eviction, pipeline replacement, pose update and filtered caster resize.
  Delay a reader and prove the prior version stays valid. Report extra bytes in flight.
- Related: std.prism.frame.002, std.prism.188, std.prism.streaming.172

### std.prism.frame.009 — Eliminate provably overwritten render graph outputs

- Tags: #optim #test #gpu #rendering #3d
- Progress: An explicitly full resource write ends the need for the earlier contents. The reverse
  graph walk still visits reads in the same pass, observable earlier reads, and exported histories.
  Partial and load-preserving writes keep their earlier producers. Transient lifetimes follow the
  live accesses even when an older version is dead.
- Evidence: A 1920 × 1080 motion-vector debug frame with bloom kept its output but dropped three
  passes and 14.5 MiB of summed transient allocations with exposure off. With exposure on, it
  dropped three passes and 10.7 MiB while retaining global meter updates. Earlier passes still
  set peak live bytes in both cases.
- Next: Test independent writes to mips and layers, and measure costs on a physical GPU before
  teaching the graph to track replacements at subresource granularity.
- Done when: Remove the dead producer and its otherwise unused inputs only in the full
  replacement case. Check live-pass lists, alias lifetimes, synchronization and pixels
  against an unpruned graph. Retain all required external effects and diagnostic reads.
- Related: std.prism.frame.006, std.prism.frame.011

### std.prism.frame.010 — Index repeated pass names and learned recording costs

- Tags: #optim #test #3d
- Progress: GraphBalance advances one next key per exact pass name and indexes retained costs
  by key. Dead declarations still count toward the ordinal. Expiration compacts the costs in one
  sweep and keeps the remaining samples. A 1,024-pass fixture covers keys and expiry together.
- Evidence: A Release fixture alternating two layouts, with repeated names and dead passes,
  measured a median of 1,510 to 31 µs and a p95 of 1,893 to 90 µs at 1,024 passes. At 512
  passes the median fell from 363 to 14 µs. At 16 passes both medians were 0.47 µs. These
  are the medians of three runs of GraphBalance.begin and costOf, with matching cost indices.
- Evidence: Retained costs are now scanned only when the earliest possible expiry arrives.
  In a pinned Release replay alternating 96-pass and 24-pass graphs on a recording device,
  median per-frame compilation fell from 7.23 to 6.59 µs with 512 retained costs and from
  9.35 to 6.81 µs with 2,048. At 64 retained costs with 32-pass and 16-pass graphs it fell
  from 2.85 to 2.75 µs. Results cover 32 warmed batches of 300 frames per variant in interleaved
  runs. The same pass keys select the same costs and command-list counts.
- Progress: An interval below the clock resolution no longer initializes a pass cost to zero
  or pulls a learned estimate toward zero. The first two measured intervals still seed the
  cost from the faster one.
- Progress: Each logical view keeps its own learned command density, timing and part counts.
  A view starts with its own samples and expires them on its own graph executions. The main
  view and minimap still use the same graph compilation workspace.
- Evidence: Eight paired Release recording-device replays alternated groups of main and minimap
  frames over 8,192 placements. Median error for the minimap forward pass fell from 582% to
  zero for command counts and from 611% to 21% for recorded CPU time. The 280 sampled compiles
  requested 6.9 KiB across five growth requests in each run, before and after the change.
- Next: Measure absolute compile cost and retained cost storage on a live editor view family
  that alternates its main view and minimap.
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
- Progress: Lifetime analysis adds each transient at its first live use and subtracts it after
  its last live pass. Peak accounting follows the declared bindings and release lists, including
  lifetimes that span otherwise independent passes. It uses no extra allocation.
- Evidence: In a Release chain with culled side passes and placement disabled, three paired runs
  of 80 timed samples measured median `layoutMemory` times of 18.1 to 2.9 µs at 128 passes,
  508 to 11.6 µs at 512, and 7.85 ms to 50.0 µs at 2,048. At 2,048, the p95 fell from
  23.8 ms to 69.9 µs. Both versions reported the same peak of 768 bytes at each size.
- Progress: Heap placement sorts its resources by size and first use, then inserts each placed
  range into an offset-ordered list once. The next resource searches that list for its first
  aligned gap, using only live ranges that overlap its lifetime.
- Evidence: In a Release recording-device replay with 60 warmed samples per path, median
  placement at 2,048 resources fell from 14.45 to 2.97 ms with fully overlapping lifetimes,
  12.62 to 5.41 ms with short staggered lifetimes, and 96.55 to 3.38 ms with long staggered
  lifetimes. The long-lifetime p95 fell from 229.10 to 4.98 ms. Offsets and heap extents
  matched at 128, 512 and 2,048 resources for all three layouts. A graph test checks reuse
  at offset zero and two adjacent placements in the gap before a higher live range.
- Evidence: beginExecution still compiles each execution. Existing pools and memory requirement
  caches reuse allocations and descriptions. The profiler measures six child phases under
  `compile graph`, including queue selection and pruning separately from binding and barriers.
  In the 8,192-body host recording replay with three workers, median compilation was 4.60 µs
  for the main view and 7.03 µs for the secondary view, with p95 of 5.83 and 8.61 µs.
  Combined binding and barrier planning took 1.12 and 2.28 µs in the median. Queue selection
  and pruning each took less than 0.25 µs in the median for either view.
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
- Progress: GraphTuner keeps separate reference and probe samples for each effective
  host worker allowance. Returning to an allowance resumes its measurement using the same
  view's pass cost estimates. A regression changes allowances partway through an
  epoch and preserves both the timing samples and the bounded command ordering.
  Each logical view keeps its own reference and probe epochs, including when a minimap
  runs at a different cadence. A host batch leaves the standalone renderer's samples intact.
- Evidence: On a four-CPU Release recording-device replay with competing work and the
  allowance changing every five frames, the 16,384-item p99 fell from 21.67–32.65 ms to
  13.80–20.36 ms across three 320-frame paired runs. Submissions fell by 8–14 percent.
  The 256-item median was 49–51 µs before and 51 µs after. At 4,096 items, p99 improved
  in two runs and rose in one. A scratch hard limit on recording concurrency reduced
  competing job latency but increased the rendering p99, so the allowance sizes the
  recording pieces and the host pool continues to schedule them.
- Done when: Report task counts, worker migrations, queue delay, useful recording time,
  native binds, total submissions, simulation p99 and missed refreshes. Preserve ordering
  and maxItems bounds. Accept a policy only if frame tails improve without penalizing small
  views or starving independent game jobs.
- Related: std.prism.014, std.prism.frame.004, std.prism.geometry.106

### std.prism.frame.013 — Start GPU work when a complete independent prefix is ready

- Tags: #optim #validate #robustness #concurrency #gpu #rendering #3d
- Next: Compare using an existing cross-queue batch boundary with a single added graphics
  submission. Measure which recorder occupies the submitting thread when the prefix misses
  its window. Test record overflow, rejected submission and cancellation with a live prefix.
- Evidence: A borrowed Vulkan view alternating an immediate screen pass and a 20 ms recorder
  delay is reproducible with `integration.renderer.vulkan.earlyprefix`. In five paired
  warm Lavapipe runs, the delayed case prepared its first list 25 µs after compiling and
  started GPU work 21.10 ms after compiling. A scratch split on the single graphics queue
  moved the median GPU start to 0.60 ms and the last GPU pass from 24.09 to 21.11 ms.
  The GPU extent grew from 3.00 to 20.30 ms, including the idle gap before the screen pass.
  The median of per-run p95 GPU starts remained 21.14 ms with the split, versus 22.33 ms
  with the join. The immediate case added 0.16 ms of CPU submission time in the median
  and changed from one submission to two, with similar GPU start. Use the existing join
  in production while testing when a split pays off.
- Evidence: The [replay report](../tools/std/prism/profile/README.md#replay-a-delayed-screen-pass)
  drains pending profiler results before capture stops. A three-worker lavapipe run retained
  15 calibrated frames per delay. In the delayed group, the first list was ready after a
  median of 25.6 µs and GPU work started after 21.02 ms, always after the tail completed.
  The submitting thread recorded the delayed overlay on five of 15 frames.
- Done when: Quantify idle time removed, extra submissions, CPU overhead and full GPU span.
  Preserve draw order, query pairing and resource lifetimes on one and multiple queues.
  Inject an error after the prefix and retire its resources without publishing incomplete
  histories. Retain the single submission path where it wins.
- Related: std.prism.044, std.prism.frame.007, std.prism.frame.014

### std.prism.frame.014 — Size graph records and descriptor reservations by declared use

- Tags: #optim #test #robustness #memory #gpu #3d
- Progress: Graph passes declare records per list. The graph allocates records only for live
  writers, flushes the envelope of slots written, and rejects an excess write before submitting.
  If submission fails after accepting a batch, its ticket still protects the upload buffer.
- Evidence: A fixture with 1,024 zero-record lists, one unused reservation and four split writers
  reserves 26 KiB and 26 descriptors, down from 4,116 KiB and 4,116 descriptors with fixed slots.
  It writes five records per split list and flushes 23 KiB. A separate fixture keeps the first
  buffer in flight after the second queue rejects its batch, then reuses it once complete.
- Next: Measure recording CPU cost and peak descriptors under delayed retirement on coherent and
  noncoherent devices.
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
- Evidence: A Release recording-device replay compared 8-byte recording times with
  64-byte aligned entries for 32, 128 and 512 lists. Twelve paired runs used two pool
  workers and the caller on three EPYC 7763 virtual CPUs. The recorded draw order matched.
  At 512 lists padding added 28 KiB. Median paired changes in whole-graph process CPU
  time were -7.2% with four uniform items per list and +15.4% with 16 uneven items
  per list. The 32- and 128-list changes stayed within 2%. Keep recording times compact.
  The host exposed no hardware CPU cycle event for a coherence comparison.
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
- Progress: draws in one view reuse ready camera pipeline selections for the same primitive
  and draw variant. With 16,385 placements and eight independent recording-device views,
  two paired Release runs reduced host p50 from 15.0–15.9 ms to 7.8–8.8 ms. With alternating
  winding it fell from 24.6–25.7 ms to 11.8–12.7 ms. The same 1 MiB transient heap served each batch.
- Evidence: The [host preparation trace](../bench/render-benchmark/host/README.md#view-preparation-trace)
  records camera setup, culling, view entry and submission on one clock, using each view's
  submission serial. In the 8,192-body recording replay with three workers, the second view
  finished culling before the first submitted on 23 or 24 of 24 two-view ticks in each mode.
  Median cull-to-entry time for the second view ranged from 0.58 to 0.80 ms. The interval
  includes the serialized handoff to the second view's shared renderer work.
- Done when: Show preparation overlap and lower elapsed batch time at bounded peak bytes.
  Compare depth, exposure, velocity, LOD, shadows and deformation with serial rendering
  after skipping a view, a camera cut and cancellation. Verify a repeated HUD remains safe
  and the last valid history belongs to the correct camera.
- Related: std.prism.088, std.prism.189, std.prism.frame.002

### std.prism.frame.017 — Return a game pick for the requested displayed frame asynchronously

- Tags: #feature #test #gpu #rendering #api #3d
- Next: Compare retained picks after an LOD or residency change. Keep synchronous
  renderPicking available to tools.
- Evidence: Renderer.renderPicking waits for GPU readback. The latest requested frame can
  differ from the one the player clicked.
- Progress: A shared auto-reset event could wake a blocking caller whose pick still depended on a
  later reply. Blocking picks now get one completion per request. A regression queues two calls,
  answers the later request first and cancels the earlier one. A borrowed view's owner returns
  unavailable for an uncached blocking pick and can still queue it for the next owner step.
  A borrowed view now submits the tile and its readback, retaining the candidate generations.
  A later owner step publishes the result after the ticket completes. The native regression
  checks that the submitting step leaves the result pending, and that a resize and slot reuse
  retain the picked frame's dimensions and identity.
  Split frames retain their camera pane with the published snapshot. After a layout change,
  a deferred pick still crops to the presented frame's pane. A layout without a camera pane
  has no pickable pixels.
  The owned worker also waits for pick copies through its existing graphics notifier. Vulkan
  tests retire consecutive queued picks with no new frame request. Each view holds at most one
  pick readback while it waits on the GPU.
  A headless host test retains the displayed pick and its instance while it accepts the last
  of two newer requests. The replaced serial is unavailable, and a pick on the new frame
  uses the new placement. Taking a ready result after a scene change consumes an unavailable
  result, as does a pick completed after its scene was replaced.
- Done when: No simulation or recording job waits for a pick. Compare depth and identity
  with synchronous reference samples of that frame, including mirrored and masked objects.
  Report an explicit unavailable or cancelled result for expired snapshots. Bound outstanding
  readbacks and release leases during shutdown.
- Related: std.prism.geometry.035, std.prism.frame.007, std.prism.088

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
- Related: std.prism.frame.002

### std.prism.frame.021 — Deliver or cancel the final world update under reader pressure

- Tags: #feature #test #concurrency #api #3d
- Progress: WorldHandoff.deliver waits for the reader to apply the final state even when both
  packets are occupied. Detaching or closing the view cancels the wait; callers can also
  cancel a standalone reader. Concurrency fixtures check receipt after a final removal and
  cancellation during back pressure.
  WorldHandoff.deliverFrame uses the same wait for the final paired world and view inputs.
  A two-thread fixture checks the final tick, camera and placement after draining two older
  packets. Cancelling the producer's wait leaves an already published final tick readable.
- Progress: a recording-device minimap test queues two older ticks and replaces its render
  mirror while the final delta waits. Receipt requires a full resend and happens before any
  render submission. The presenter sees the final serial once, after its graphics ticket
  completes, without another producer update.
- Next: Measure receipt, rendering and presentation separately in a native host minimap
  while the simulation is stopped, with and without replacing the render mirror.
- Related: std.prism.frame.001, std.prism.frame.002, std.prism.frame.007

### std.prism.frame.023 — Limit deformation discovery to affected rigs

- Tags: #optim #memory #3d
- Progress: A reverse joint index selects affected rigs. Dense edits retain the scan that
  stops at the first changed joint. A 10,000-rig fixture with one million joint dependencies
  leaves every rig untouched on an unrelated refresh and matches the expected shared pose
  after sparse and dense joint edits. Hidden rigs and independent morph edits remain covered.
- Next: Measure the index memory and the crossover between sparse and dense animation on the
  game replay. Compare explicit morph dirtiness on scenes with many animated weights.
- Related: std.prism.frame.027

### std.prism.frame.024 — Batch effective transform changes from the entity store

- Tags: #optim #test #concurrency #api #3d
- Progress: RenderWorld.setTransform skips identical matrices. A 100,000-write replay now
  leaves the journal, revisions and motion state intact and publishes no packet. Ten effective
  changes among a thousand slots, each repeated once, carry ten records, including mirrored
  and singular placements.
- Evidence: `RenderWorld.setTransforms` validates generations and applies the last live edit
  per slot. Workers publish one journal range and one placement and depth revision after
  disjoint updates finish. Tests cover stale handles, no-op duplicates, mirrored and singular
  placements, teleports and journal wrap.
- Evidence: In a four-CPU Release replay of 32,768 slots with two competing jobs, the dense
  column changed p50 from 3.93 to 2.06 ms and p99 from 8.99 to 5.32 ms. With only 1% of a
  full column changing, p50 was 0.23 to 0.31 ms and p99 was 0.59 to 0.91 ms. The replay
  included 1%, 10% and 100% changes with and without duplicates, 384 timed frames per case.
- Evidence: Eight paired Release runs compared full and dirty-only columns on four logical
  CPUs. Requiring 4,096 edits before checking for parallel work, down from 32,768, moved
  the 4,260-edit dirty column's p50 from 0.84 to 0.52 ms and p99 from 1.50 to 0.81 ms
  with two competing jobs. An 8,192-edit dirty column moved from 1.18 to 0.75 ms p50
  and 1.76 to 1.16 ms p99. An 8,192-row full column with 82 changes still runs serially
  after selection, with p50 moving from 79 to 85 microseconds. The two column forms
  preserve the same placements and publish one journal entry per effective change.
- Next: Measure the cost of producing the dirty column inside a live game simulation,
  including its frame-to-frame change density and worker contention.
- Done when: No-op batches leave bounds, revisions, motion classification and shadow work
  unchanged. Check mirrored and singular transforms, removal races and teleport semantics.
  Report journal writes, atomics, throughput and p99 with simulation active.
- Related: std.prism.frame.025, std.prism.frame.026

### std.prism.frame.025 — Avoid repeated table updates from duplicate journal entries

- Tags: #optim #memory #gpu #3d
- Next: Replay five sweeps over 1,000 slots between transfers. Count log entries, unique
  records, DrawTable.refreshChanged and TemporalState.finish visits. Compare consumer-local
  deduplication and dense column copies.
- Evidence: The handoff deduplicates captured records but retains the ordered log. Five sweeps
  exceed a fresh 4,096-entry ring.
- Progress: Readers append the retained journal in at most two contiguous runs. Wrap and duplicate
  order are preserved for independent cursors and deltas. Three paired Release runs reduced the
  median for 32,768 entries from 34.4 to 2.66 µs and the p95 from 62.0 to 2.77 µs. At 262,144
  entries the median fell from 298 to 39.8 µs. The one-entry median stayed at 0.030 µs.
  Mirror replay copies the same runs and keeps the existing full-recovery behavior when a delta
  outgrows the mirror's ring. At 32,768 entries, the replay median fell from 20.4 to 2.93 µs
  and the p95 from 34.7 to 2.97 µs across three paired Release runs.
  Temporal snapshots collect large edit sets with one bit per retained slot and copy each affected
  transform and generation in slot order. On 131,072 slots with 65,536 edits to 16,384 slots,
  three paired Release runs measured 896 to 183 µs median and 1,145 to 260 µs p95. With 4,096
  distinct edits, the medians were 52.9 and 53.6 µs. Draw-table refresh remains separate work.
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
- Progress: Pose writes carry a separate change-log stamp. Moving 10,000 placements with 100
  joints and eight weights copies no pose rows across either relay, down from about 46 MiB per
  packet. Editing one pose carries its 302 records and preserves the other palettes.
- Next: Alternate small and large rigs across slots and measure unused ranges and high-water
  memory. Reclaim ranges with safe reuse and verify bounds and motion across both frame slots.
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
- Next: Measure the remaining draw and GPU previous-transform tables with sparse high slots.
  Compare shared immutable catalogs, paged columns and stable indirection at 100k, 1M and
  10M slots where supported.
- Evidence: At 1M slots the fresh log uses 16 MiB, draw and culling records about 168 MiB per
  full table and previous GPU transforms about 61 MiB per temporal view before headroom.
- Progress: Per-view CPU snapshots retain only the live transforms and generations of sparse
  worlds. They stay slot-indexed in dense worlds and free oversized dense allocations after
  retiring the tail. Five paired Release runs with one live slot out of a million reduced
  retained CPU snapshot storage from 68.78 MiB to 2.38 KiB per view after a motion update.
  Cold snapshots for four views took 2.73 ms versus 43.97 ms in the median. Four one-slot
  updates took 140 ns versus 90 ns. The Vulkan motion test reads the same moving cube and
  still-floor colors with dense slots and with the cube at a sparse high slot.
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
- Evidence: A valid terrain coordinate can overflow the signed scatter grid after multiplication
  by 16. The sequential terrain and scatter updates leave the terrain changed on that error.
- Progress: The grouped TerrainStreaming.setGridOrigin validates every participating grid before
  mutating any of them, then rebases terrain and followers under one history reset. Tests cover
  both signed edges, an unaligned follower and a duplicate streamer. A rejected request preserves
  the placements, wind origin and view histories. Vulkan restores identical terrain and scatter
  pixels after shifting the shared origin while a frame is in flight.
- Progress: `WorldHandoff.publishFrame` and `deliverFrame` carry the host's origin revision with
  the same packet as its world, views and simulation tick. The snapshot keeps its last applied
  revision when a full queue rejects a publication or a replacement mirror discards a delta.
  The retry and full resend apply the newer revision with their paired inputs.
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
- Progress: A shared rebase publishes one placement and depth revision after moving the cells.
  The change journal still carries each moved slot in order. Across 63 warm replays per variant,
  the CPU median falls from 1.29 to 1.22 ms at 10k, 13.16 to 12.38 ms at 100k, and 135.39 to
  124.89 ms at one million placements. The million-placement p95 stays around 190 ms in that
  replay. Large cells also move disjoint placements on the shared workers and publish their
  journal in placement order. With three workers in 63 warm replays per variant, a million
  placements drop from 129.51 to 42.31 ms median and from 177.54 to 53.67 ms p95. A journal-wrap
  test preserves the exact transforms and bounds and skips unchanged and recycled slots.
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
  history on a grid change by default.
- Progress: The host can preserve exposure during a coordinate-only rebase. The meter and its
  clock carry forward while spatial histories restart. Vulkan verifies continued adaptation
  beside a camera cut with immediate metering, and a default rebase still resets the meter.
- Done when: Check velocity, luminance, disocclusion, cascade stability, LOD transitions and
  time to reconverge. Avoid inherited history after a cut and invalid occlusion reuse. Quantify
  any full resets still required.
- Related: std.prism.frame.003, std.prism.frame.016, std.prism.frame.030, std.prism.frame.034

### std.prism.frame.036 — Keep world-anchored effects continuous across rebases

- Tags: #test #validate #gpu #rendering #image #3d
- Next: Translate by 128 m at fixed time with terrain seams, anchored foliage, waves, ribbons,
  clouds, fog, probes and a traced occluder. Repeat while paused before advanceWind and while a
  shallow-water update is pending.
- Evidence: Wind phases use absolute coordinates. Before anchoring water phases, a 128 m shift
  spanned whole 3.2 m cycles but fractional 1.47 m cycles.
- Progress: The water pass anchors ocean snapping, Gerstner waves, spectrum sampling, surface
  detail and caustics to the streamed world's absolute origin. Vulkan checks those phases and
  the resulting surface pixels on a lake and an ocean, near the origin and near a signed cell
  boundary. The replay holds animation time fixed and moves the camera and local water geometry
  together.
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
- Progress: An explicit camera bounds its projected LOD error along both viewport axes.
  Resizing from 48 × 64 to 192 × 64 with a fixed shifted, rolled lens preserves the authored
  transform and moves the fixture to its finer level when horizontal error exceeds the
  threshold. Perspective and orthographic lenses both use the larger scale. The Vulkan
  resize test preserves jittered rendering and reconstructs picks within 0.25 pixel at both
  output sizes with finite and infinite perspective.
- Next: Measure motion vectors during output resize with shifted lenses, and exercise
  cluster LOD and world overlays under a rolled host camera.
- Done when: Compare projected corners and interior points against the authored matrices
  within 0.25 pixel without jitter in a local fixture. Verify culling, picking, LOD, depth
  reconstruction, shadows, fog and motion vectors under jitter and resolution changes.
- Related: std.prism.frame.032, std.prism.frame.037

### std.prism.frame.039 — Preflight scene-dependent GPU particle and glass composition

- Tags: #design #test #robustness #gpu #rendering #api #3d
- Progress: Batch preflight validates the views and GPU sprite prerequisites before issuing
  any draw. The scene check reads each particle view's culled primitives and applies the same
  pane rule as the draw partition. A Vulkan chain of three sampled views rejects visible blended
  glass in the middle view with all reports skipped, then submits all three when the glass is
  outside that camera. Optional submission records still report backend errors after submission.
- Progress: When a compatible view needs an alpha capture or pane depth material pipeline,
  draw preparation waits for that cook. A cold Vulkan fixture covers both required variants
  after their ordinary material draws have warmed. Other views keep the deferred pipeline path.
- Next: Measure the first-use wait and prewarm required variants when the exact material and
  attachment keys are known.
- Related: std.prism.frame.007, std.prism.frame.016, std.prism.particles.001

### std.prism.frame.040 — Budget secondary views by cadence and output age

- Tags: #optim #memory #gpu #rendering #3d
- Progress: The [host cadence replay](../bench/render-benchmark/host/README.md#secondary-view-cadence)
  runs a 60 Hz main view, four staggered 15 Hz monitors and a 5 Hz map for 360 ticks. Secondary
  slots go to visible feeds in order of when their output expires. One feed pauses for 120
  ticks and restarts its view history after a camera cut. The presenter samples its new
  output on the following tick once the submission is ready.
- Evidence: With one simulated tick of completion delay, cadence reduces secondary draws
  from 1,680 to 361. The main view makes all 360 submissions and its sample age stays at
  one tick after the first output. Across secondary feeds, six refreshes miss their intended
  tick and nine visible samples exceed their maximum age.
- Next: Replay actual GPU completion and measure main-view residency, retained memory and
  probe recovery around pause and resume.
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
