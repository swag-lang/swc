# Prism frame graph and game engine integration

RenderWorld, entity synchronization, frame ownership, host scheduling, graph compilation, resource dependencies and parallel recording.

[Prism backlog](std.prism.md)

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
- Progress: `RenderViewClockSample.elapsedSince` computes the delays from a host's display and
  simulation samples in double precision. The fixed-step replay renders some simulation ticks
  twice at 120 Hz, skips draws in the slower views, and derives each duration from its previous
  submitted sample. Backward, nonfinite and overflowing durations are rejected.
  Batch rejection identifies the offending display or simulation clock and the view position
  before accepting a draw. The same views can be submitted after correcting the duration.
  If submission fails after preparing a view, its fog clock and drift retain the last
  successful draw. Retrying with the same simulation duration advances the clock once.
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
  Scheduling rejects missing, expired or foreign predecessor jobs before adding nodes.
  Reset invalidates old handles even after the host graph reuses their storage. A running or
  completed graph rejects new batches before changing its jobs or the preceding GPU reports.
  A host batch rejected at entry because a standalone frame owns the renderer also keeps the
  previous reports and their tickets intact for the caller to retire.
  A shared-executor fixture queues two independent host graphs ahead of the renderer's first
  child job. The second graph's busy rejection preserves its earlier report. The first graph
  submits on the executor, and the second submits when its caller retries after the first joins.
  Admission claims the renderer before querying the device or validating the views. A fixture
  pauses that query on one executor and starts a competing graph on another. The second graph
  preserves its prior report and tickets on rejection and succeeds after the first graph joins.
  The old implementation accepted the second batch during the paused preflight.
  A stopped device executor also rejects entry before recording and preserves previous
  tickets. The host can build the graph before starting the executor. A retry built in
  that order draws on the same thread as its pinned host predecessor.
  Guarded Core operations check job ownership and build before adding edges, changing
  job policies or waiting on a job.
  Repeated host predecessors share an edge when they link the same batch again. The batch
  still waits for each distinct producer and its children. The host fixture rejects a stale
  handle even when valid handles repeat around it.
- Evidence: Eight paired Release rounds measured 179,200 scheduled batches per version.
  With 512 predecessor entries from four producers, median build p95 fell from 8.04 to
  5.01 µs and run p95 fell from 4.00 to 0.14 µs per batch. Successor capacity across 16
  batches fell from 8,192 to 64 pointers. With four distinct predecessors, build p95 rose
  from 65 to 73 ns and run p95 stayed at 86 ns. The one-predecessor build stayed near 42 ns.
  At 512 distinct predecessors, run p50 was 3.81 to 3.83 µs and run p95 was 9.47 to 11.36 µs.
  An empty batch uses one completion job, which preserves predecessor ordering and lets
  dependent cleanup jobs run after cancellation without touching renderer state. It runs
  on the host pool even when the supplied device executor is stopped.
  A nonempty batch cancelled by the host while waiting for a predecessor clears its reports
  before the host's cleanup job runs. It issues no GPU work or view serial, and a retry on
  the same executor submits the next serial.
  A Vulkan fixture cancels a two-view batch immediately after the driver accepts a submission
  for its first view. A dependent cleanup observes a released renderer and an empty report for
  the skipped second view. The first view keeps its ticket, origin and known simulation tick
  zero. Retrying on the same executor issues the next view serial while the first view's ticket
  remains usable. Five Lavapipe rounds each with one and three workers pass with synchronization
  validation enabled.
- Evidence: One host graph chains two batches through a simulation update on the same
  renderer, reusing the report slice. The host saves the first report before the second
  batch starts. Both reports retain separate GPU tickets and the simulation tick and
  origin accepted by their batch. The recording device leaves both tickets pending.
  A cancelled third batch clears its own report, and the host can retire the two
  accepted reports in order after the graph joins. The tests repeat with one and three
  workers while other work occupies the pool. The Vulkan fixture inserts a host queue
  signal between the two rendering jobs on the shared executor. It checks ticket order
  and each view's traced submission serial over three rounds with synchronization validation.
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
- Evidence: The same replay captures partition readiness, submission, command recording and
  ticket observation on headless Vulkan. Two Release rounds on Lavapipe with validation
  enabled matched 1,440 ticks. The standalone and shared automatic p99s were 2.58 and
  4.51 ms for simulation, 1.06 and 1.28 ms for animation dispatch, and 23.68 and 26.40 ms
  for the CPU render tail. These are medians of run p99s on four logical CPUs.
- Next: repeat the captured game replay on a physical GPU with fixed and changing worker
  allowances under occupied host workers.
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
  that have no declared producer. Internal copy passes can import and return separate texture
  mips with independent tickets. Overlay sampling still imports the whole texture, and an
  import cannot overlap a whole texture and one of its mips in the same graph.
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
  A device that forwards fallible ticket polling can validate a pending producer without the
  separate ownership service. The graph submits a GPU wait, rejects unissued tickets, and
  propagates other polling errors before submitting any work. The graph reuses its last
  successful check per queue during compilation when several imports name the same ticket.
  Each resource still receives its acquire, and a different producer or a later compilation
  validates the ticket again.
- Evidence: Native preflight checks a local transfer ticket and rejects a foreign one with the
  same queue kind and timeline value. The rejected graph issues zero submissions. The original
  host upload remains readable when the caller retries with the local ticket. A recording-device
  case also rejects a first consumer on the compute queue when the host producer released the
  buffer to graphics.
- Evidence: A native fixture rejects the fourth batch after accepting work on the logical
  graphics and compute queues. The failed view report retains the latest accepted ticket
  for each queue. The host can pass both to a transfer submission and drain the accepted
  work with ViewSubmission.waitForUses. Polling still reports that the view output is
  incomplete. Ten runs with one and three workers pass Lavapipe synchronization validation
  with logical queues sharing a physical queue.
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
- Progress: An invalid read identifies the declaring pass and its input, even when a later
  pass writes that input. Excess record writes identify the pass, reservation and list before
  any record flush or GPU submission.
  An overlay that declares an access after adding another pass now fails before recording.
  The named error applies across scene, output and screen stages. A pass that uses an undeclared
  buffer or texture also fails before recording. The same renderer can draw the next valid frame.
  A pass handle from another declaration fails before recording even when the new pass reuses
  its index. The regression retries the frame with a pass from the current declaration.
  Buffer and texture references also expire with their overlay declaration. A two-view batch
  rejects a reference whose index was reused in the second view, keeps the first view's ticket,
  and submits the second view after the caller imports its inputs again.
- Done when: Reject undeclared writes, reads before production and dependency cycles with
  pass and resource names. Preserve external side effects through pruning, isolate bindings
  and produce the same composed pixels as explicit sequential passes. Document which graph
  owns each transition and the frame lifetime of handles given to an extension.
- Related: std.prism.frame.005, std.prism.frame.009, std.prism.189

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
  live accesses even when an older version is dead. The liveness fixture covers a diagnostic
  after a replacement and a read belonging to a discarded pass. A later diagnostic keeps the
  replacement as its producer. An earlier live reader keeps the earlier producer. When one
  pass replaces two outputs and reads only one previous version, only that producer chain
  remains live. The recording-device check covers both declaration orders and confirms that
  the other chain's transient input stays unbound.
  A complete overwrite also prunes a host-backed buffer's earlier writer and its input while
  preserving the host transfer ticket and the graphics acquire on the replacement. The partial
  write control keeps the earlier chain and lets its independent preparation submit first.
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

### std.prism.frame.011 — Evaluate reuse of compiled graph topology and transient placement

- Tags: #optim #design #test #memory #gpu #rendering #3d
- Next: Compare a placement-only cache with fresh placement, including format, sample, usage,
  device and queue compatibility. Rebind handles, tickets and history on each use. A
  one-entry CPU topology cache with exact declaration validation added work even at 100%
  hits. In a Release chain of 1,024 main passes, queue and liveness p95 rose from 19.58
  to 70.04 µs and the cache held 149 KiB. Changed queues, output dependencies and
  declared pass sequences missed as expected.
- Evidence: Caching only the ordered pass names also trades stable-frame CPU time for work on
  misses. In nine paired Release replays, 128 distinct stable names reduced list-layout p95
  from 7.10 to 3.78 µs with 6 KiB retained. Alternating the last name raised p95 from 7.20 to
  8.32 µs. At 1,024 distinct stable names, p95 fell from 154.90 to 42.65 µs with 48 KiB
  retained. A one-probe assignment using the previous declaration index saved no memory
  and raised alternating repeated-name p95 from 75.18 to 89.19 µs. All 32,400 samples per
  comparison kept the same pass keys and list counts.
- Progress: The per-frame pass-name table releases its slots after 64 consecutive layouts
  using at most one eighth of a table with 1,024 slots or more. A new large layout restarts
  that interval so nearby views can reuse the allocation.
- Evidence: Eight paired Release rounds on one EPYC 7763 logical CPU matched pass-key
  checksums and list counts across 42,752 layouts per version. After an isolated
  4,096-pass spike, the 16-pass control kept 1 KiB of name-table slots instead of 256 KiB.
  From layout 80 onward, list-layout p95 fell from 11.19 to 0.91 µs. A spike every 64
  layouts kept its table. With a spike every 128 layouts, rebuilding the table raised the
  next spike's median layout from 0.40 to 0.98 ms. At 1,024 stable distinct passes, p95
  rose from 105.56 to 118.38 µs. Timings are medians across the paired runs.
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
- Progress: Queue selection skips scanning declarations when both optional queues are supported.
  Eight paired Release runs compared this guard, declaration flags and a list of optional-queue
  passes. The 614,400 samples covered 12 to 1,024 passes and all four combinations of device
  support. Every assigned queue and live pass matched. With 64 graphics passes and both queues
  available, p95 through declaration, queue selection and pruning fell from 1.00 to 0.95 µs.
  With neither available it stayed near 1.01 µs. The indexed version raised p95 from 1.08 to
  1.28 µs with 64 passes on unavailable queues, including index construction. The guard adds
  no retained metadata.
- Progress: A graph with one command list records in place before submission. It now skips
  building the parallel recording order and allocating its two arrays on first use. Empty,
  in-place and parallel frames can alternate on the same graph.
- Evidence: Eight paired Release runs measured 921,600 layouts in blocks of 48. A single list
  of 64 items went from 79.6 to 57.9 ns at p95. One live pass among 16 declarations went from
  237.2 to 227.5 ns. Controls with 64 live passes went from 3.28 to 3.42 µs, and 128 split
  passes went from 19.03 to 18.84 µs. Deferring the first entry until a second pass needed it
  raised p95 in the 128-pass control from 19.23 to 24.80 µs.
- Progress: Graph submission allocates and writes per-pass tickets for waits on its own
  producers. External waits carry their issued tickets. Wait reduction runs at the passes
  that have wait entries. A fixture alternates graphics-only and cross-queue execution on one
  graph. A host transfer still splits the independent prefix from its consumer and creates no
  per-pass ticket storage.
- Evidence: Eight paired Release rounds on one pinned CPU matched batch boundaries, list ranges
  and waits across 614,400 runs of the submission planner per version, timed in blocks of 32. Without
  waits, the graphics-only p95 fell from 421 to 192 ns at 64 passes and from 2.41 to 0.80 µs
  at 256. At 64 passes on independent queues it fell from 510 to 331 ns. At 256 passes mixing
  internal and external waits, the p50 fell from 4.25 to 4.18 µs and the median paired p95
  rose 5.6%.
- Evidence: Eight paired Release rounds matched the same queue, list and wait sequences in
  737,280 planner runs per version. At 256 graphics passes with one external wait p95 fell
  from 1.93 to 0.87 µs. With an external wait every 16 passes it fell from 2.82 to 2.25 µs.
  The sparse wait-free control stayed near 313 ns. The flag set during barrier compilation
  kept the graph at 2,056 bytes on Linux x64.
- Done when: Publish hit rates, invalidation causes, bytes retained and p95 CPU cost for a
  stable camera, dynamic scale, camera cut, shader reload, reordered views and changed graph
  outputs. Compare against fresh compilation for hazards, live producers and pixels. Bound
  retained plans and reject reuse if validation or lookup erases the measured benefit.
- Related: std.prism.frame.005, std.prism.frame.009, std.prism.streaming.178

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
  Growing the runtime pool starts a fresh comparison for the larger effective allowance.
  A host that still requests the old allowance resumes the old probe. Each view retains one
  tuner per allowance actually used. A native Release check grows the pool from one to three
  worker threads during a probe and verifies separate reference costs.
- Evidence: On a four-CPU Release recording-device replay with competing work and the
  allowance changing every five frames, the 16,384-item p99 fell from 21.67–32.65 ms to
  13.80–20.36 ms across three 320-frame paired runs. Submissions fell by 8–14 percent.
  The 256-item median was 49–51 µs before and 51 µs after. At 4,096 items, p99 improved
  in two runs and rose in one. A scratch hard limit on recording concurrency reduced
  competing job latency but increased the rendering p99, so the allowance sizes the
  recording pieces and the host pool continues to schedule them.
- Progress: A recording worker claims the longest remaining piece when it starts. The
  priority uses command density over that piece's own range, including for passes with a
  hard maximum item count. Changes in ready-job order cannot move heavy pieces to the back.
- Evidence: Eight paired Release task-graph replays kept identical cuts and submitted the
  same ordered draws on a recording device with three workers. With zero to two competing
  jobs and the allowance changing every five frames, the heaviest piece's median start
  delay fell from 169.4 to 28.6 µs. The p99 through the end of recording fell from 2.68 to
  2.00 ms. Without competing jobs the median stayed near 0.53 ms and p99 rose from 2.80
  to 3.17 ms. These are medians of the eight 200-sample runs per mode.
- Progress: Frames whose measured passes are too small to vary their recording part count
  keep learning pass costs without advancing the host allowance's tuning epoch. A hard
  item limit that fixes the number of lists has the same behavior. The regression mixes
  both cases with adjustable passes and checks exact list sizes and draw order.
  The multiview test uses enough distinct draw items to train both tuners and verifies
  that one view can advance without changing the other view or the stand-alone renderer.
- Progress: A frame also skips the tuning observation when the smallest allowed recording
  duration would still produce no extra list beyond each pass's required count. The current
  allowance still sizes the lists and accepted frames keep learning pass costs. A regression
  interleaves a floor-limited frame with adjustable frames and checks both histories. A paired
  recording-device replay with one of three workers held matched simulation values, draw and
  list counts at all 3,600 ticks.
- Progress: A recording layout changes its pass's retained part count only after the graph
  submits successfully. A fixture plans four lists in a cancelled graph and a rejected
  submission. Its retry still uses the previous nine-list preference near the hysteresis
  threshold. An accepted hard item cap can require six lists while retaining the adaptive
  preference for four. Accepted draws keep their original order.
- Evidence: Cost-based cuts under a hard 512-item bound preserved order but raised recording
  p99 for the 256-item control with three available workers and competing jobs from 155 to
  322 µs. The 7,600-item p99 under the same load stayed near 1.88 ms. Keep equal spans for
  bounded passes.
- Evidence: The CPU recording-cost update visits only density buckets reached by each list.
  A whole pass contributes the same sample to every bucket. Across 96 paired Release updates
  with the same list timings and commands, the learned costs matched exactly. The p95 fell from
  18.1 to 10.8 µs for 192 whole passes, 26.3 to 12.9 µs for 432 mixed lists, and 475 to 123 µs
  for 6,688 split lists. These timings cover cost learning after submission.
- Evidence: The [changing-allowance replay](../bench/render-benchmark/host/README.md#changing-worker-allowance)
  cycles through one, two and the automatic allowance every five ticks. Eight Release rounds
  matched 28,800 samples on a three-worker pool. Whole-tick p99 for the changing mode was
  5.76 ms without held workers and 3.73 ms with one held worker. The fixed allowance of two
  recorded 3.47 and 2.33 ms under those conditions.
- Evidence: The [host partition trace](../bench/render-benchmark/host/README.md#view-preparation-trace)
  measures ready-to-start delay, the sum of partition work intervals and thread changes between
  animation and physics. Across 230,400 partitions in eight rounds, the changing-allowance mode
  had animation dispatch p95 of 650 µs without held workers and 772 µs with one held worker.
  Animation-to-physics thread changes were 7.8% and 3.8%, respectively.
- Evidence: The same replay summarizes command recording per view across 33,600 submissions.
  Hosted modes supplied 28,000 complete timed views and 84,000 timed lists. In the changing
  mode, recording dispatch p95 was 72.0 µs for the main view and 43.5 µs for the map without
  held workers. With one held worker, those times were 64.6 and 39.6 µs. The summary counts
  incomplete captures before computing latency percentiles from complete samples.
- Progress: An opt-in host graph records the runnable time of each scheduled command-list
  piece. The replay separates the largest dispatch interval from summed recording CPU time for
  each view. Two Release rounds with one of three workers held matched all 7,200 simulation
  ticks and timed 21,000 lists across 7,000 hosted views, with no dropped profiler jobs.
  For the changing allowance, the median run p95/p99 of the per-view maximum dispatch
  interval was 65.0/89.4 microseconds. The median run p95 for the summed recording
  time was 45.3 microseconds. The standalone control has no host dispatch samples.
- Evidence: The changing-allowance replay now reports each quota against its fixed mode at
  the exact same simulation ticks. Two Release rounds with one of three workers held matched
  7,200 ticks and supplied 400 ticks per mode and quota. Whole-tick p99 was 2.42 ms fixed and
  10.32 ms changing for allowance one, 9.73 and 4.25 ms for allowance two, and 3.26 and 3.41 ms
  for the automatic allowance. Values are medians of run p99s.
- Evidence: The host replay compares the final view's list estimates with measured recording
  and backend translation, grouped by view and pass. Across 7,200 recording-device ticks,
  14,400 lists had usable estimates. In the changing mode the forward pass's absolute error
  p95 was 19.0 µs for the main view and 2.2 µs for the map. On validation-enabled Lavapipe,
  720 output lists kept a zero estimate even though their recorded and translated work took
  a pooled median of 68.8 µs and p95 of 150.4 µs.
- Evidence: A scratch trial used the training model's one-unit cost to rank itemless passes.
  Across four paired Lavapipe rounds using one executable, all 2,880 output lists received a
  positive estimate and 125 ranked earlier. Standalone render-tail p95 was 16.24 and
  16.20 ms. Shared-background p95 improved from 18.22 to 16.34 ms. With the two-worker
  allowance, render-tail p95 rose from 15.58 to 16.18 ms and map recording dispatch p95
  rose from 57.8 to 85.0 µs. Simulation and draw totals matched in every mode.
- Done when: Report task counts, worker migrations, queue delay, useful recording time,
  native binds, total submissions, simulation p99 and missed refreshes. Preserve ordering
  and maxItems bounds. Accept a policy only if frame tails improve without penalizing small
  views or starving independent game jobs.
- Related: std.prism.014, std.prism.frame.004, std.prism.geometry.106

### std.prism.frame.013 — Start GPU work when a complete independent prefix is ready

- Tags: #optim #validate #robustness #concurrency #gpu #rendering #3d
- Next: Repeat caller-priority at a natural boundary on distinct physical graphics and compute
  queues under real pass work. Replay the overflow and cancellation cases on native queues before
  enabling early submission in the renderer.
- Evidence: A recording-device control keeps the accepted queue prefix pending during tail
  reservation overflow or explicit host cancellation. Only the prefix submits. A retry uses
  a fresh record buffer without waiting and leaves the prefix data intact. The original buffer
  becomes reusable after the prefix completes.
- Evidence: The [queue-boundary replay](../bench/render-benchmark/host/README.md#submitting-at-a-queue-boundary)
  matches 3,840 Vulkan frames with Compute and Graphics aliased to one native queue. With a
  20 ms tail and two existing submissions, concurrent early submission started the GPU before
  the tail on 67 of 320 frames. The caller recorded the tail in all 253 missed windows.
  Submitting the prefix first put the median GPU start at 0.13 ms versus 20.54 ms after a join,
  with the final GPU timestamp at 20.68 versus 21.04 ms. The graphics split uses an extra batch.
  A rejected-tail control waits for the accepted prefix and submits a fresh pair on the device.
  The native cancellation control keeps the prefix ticket and skips recording the dependent
  tail. It verifies the prior output bytes after the prefix retires and copies different bytes
  on a fresh pair of submissions on the same device. Four llvmpipe rounds validated 1,920
  timed frames and four cancellation/retry pairs without Vulkan synchronization messages.
  The new pairs added zero state mismatches on the shared queue family.
- Evidence: The native queue-boundary replay also records two entries into a tail list that
  reserved one. It verifies the reservation error after the prefix is accepted, drains that
  ticket, checks the previous output bytes and then submits a fresh pair. Four Lavapipe
  validation runs with one and three workers checked this recovery and 1,920 timed frames
  on a shared physical queue. The overflow and recovery added no state mismatches.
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
  An excessive total names the first live pass that crosses the limit, the total requested
  slots and the available limit before recorder jobs begin.
- Evidence: A fixture with 1,024 zero-record lists, one unused reservation and four split writers
  reserves 26 KiB and 26 descriptors, down from 4,116 KiB and 4,116 descriptors with fixed slots.
  It writes five records per split list and flushes 23 KiB. A separate fixture keeps the first
  buffer in flight after the second queue rejects its batch, then reuses it once complete.
- Evidence: Six paired Release replays with three workers tried reducing range metadata
  from 24 to 16 bytes per list. At 16,384 lists with four writers, the smaller range table
  saved 128 KiB and reduced warm initialization p95 from 11.14 to 7.26 microseconds.
  With 512 concurrent lists writing 32 records each, recording p95 rose from 1.26 to
  1.75 ms and the median rose from 284 to 333 microseconds. The payloads and flushes matched.
  Keep the existing layout for now.
- Evidence: The [record-layout replay](../bench/render-benchmark/host/README.md#sizing-cpu-graph-record-ranges)
  measures CPU metadata, payloads, flushes and frame timings. For four writers across 16,384
  lists, a compact range array with a list index used 65,632 bytes instead of 393,216 and
  reduced isolated setup p95 from 9.74 to 1.49 microseconds. Across 512 concurrent writers the
  full-graph recording p95 rose from 243.06 to 288.09 microseconds. Skipping ranges only when
  there were no writers also raised the recording tail of the dense control.
- Next: Measure recording CPU cost and peak descriptors under delayed retirement on coherent and
  noncoherent devices.
- Done when: Validate capacity before recording or provide a bounded overflow path. Report
  reserved versus written bytes, flush ranges, descriptor high-water mark and CPU cost.
  Check atom alignment, distinct concurrent writers and reuse only after all readers finish.
- Related: std.prism.frame.006, std.prism.frame.013, std.prism.streaming.166

### std.prism.frame.015 — Measure data locality and false sharing in frame jobs

- Tags: #optim #validate #memory #concurrency #3d
- Next: Repeat the placement and record cursor replays on hardware with cache, TLB and
  coherence counters. Keep the same placement handles, visible draws and edited slots.
- Progress: Large scattered draw-table journals collect retained slots in order using one
  bit per slot. With 8,192 edits, warm CPU refresh p95 fell from 4.37 to 2.44 ms at 131,072
  slots and from 4.05 to 3.44 ms at 524,288 slots. A regression verifies the ordered log
  and both CPU mirrors against the final world state. The placement replay kept the same
  visible draw identities for random and cell-ordered bounds access and canonical lookup.
- Evidence: A 144-byte draw record padded to 192 bytes would grow by one third. Adjacent
  values written by different workers warrant a coherence measurement before adding space.
- Evidence: A Release recording-device replay compared 8-byte recording times with
  64-byte aligned entries for 32, 128 and 512 lists. Twelve paired runs used two pool
  workers and the caller on three EPYC 7763 virtual CPUs. The recorded draw order matched.
  At 512 lists padding added 28 KiB. Median paired changes in whole-graph process CPU
  time were -7.2% with four uniform items per list and +15.4% with 16 uneven items
  per list. The 32- and 128-list changes stayed within 2%. Keep recording times compact.
  The host exposed no hardware CPU cycle event for a coherence comparison.
- Evidence: Six paired Release replays compared compact, aligned and local GraphRecords
  cursors. At 512 lists with 32 records each, recording p95 was 450, 295 and 281 µs. Alignment
  added 20 KiB of CPU metadata. With one record per list, the whole-frame p95 regressed in
  some layouts with each alternative. Keep the compact cursors that most passes use.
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
- Evidence: The same stage trace on headless Vulkan captured 240 two-view ticks. The map finished
  culling by main submission in every tick. With the automatic host allowance, map cull-to-entry
  took 2.26 ms at p50 and 6.65 ms at p99. Main submission to map entry took 20.6 µs at p50 and
  25.7 µs at p99. The figures are medians of two Lavapipe rounds and measure CPU stages.
- Evidence: The [view-family replay](../bench/render-benchmark/host/README.md#view-families)
  covers one, two, four and eight views at fixed total and fixed per-view pixel counts.
  Four Release rounds with three workers kept identical indexed work across independent
  views, a producer chain and a shared overlay. At eight views and fixed total pixels,
  99.6% or more of secondary culls ended before the preceding submission. The median of
  each batch's maximum cull-to-entry interval was 4.09 to 4.25 ms across the three modes,
  with 0.16 to 0.18 ms from the preceding submission to the next entry. The 1 MiB peak
  transient heap held across the sweep.
- Evidence: The native view-family replay matched 3,120 Lavapipe batches across both layouts
  and both case orders with three workers and synchronization validation. At eight views and
  fixed total pixels, all secondary culls finished before the preceding submission. Median
  batch time through CPU submission was 8.26 ms for independent views, 9.38 ms for a producer
  chain and 62.67 ms for a shared overlay. The corresponding ticket observation times were
  84.87, 81.85 and 82.16 ms. The immediately preceding submit-to-entry interval remained near
  20 to 28 microseconds in all three modes. Medians are taken across the two rounds.
- Evidence: An instrumented eight-view replay isolates the `frame wait` scope with no overlay,
  one shared no-op overlay and eight distinct copies of that overlay. Across 360 validated
  Lavapipe batches, each mode drew the same instances and kept each view's projection and
  ordered draw identities. The shared overlay took eight slots per batch and spent a median
  57.04 ms in frame-slot waits within a 68.22 ms batch. In 117 of the 120 shared batches, six
  views each waited at least 1 ms. The distinct overlays took one slot per batch, spent under
  1 microsecond in frame-slot waits at p95 and submitted in a median 8.73 ms. Ticket observation
  medians were 89.15 and 87.98 ms for shared and distinct overlays, respectively.
- Evidence: A single culling range can run inside its parent job. Five paired 32,768-slot
  Release replays preserved the same ordered draws and cut a one-worker, one-view case
  from three jobs to one (culling p95 315 to 231 microseconds). With eight views and a
  three-worker allowance, applying it across views raised culling p95 from 671 to 959
  microseconds. Four paired full-render runs restricted to a single view traded p95
  across the two viewport layouts (2.44 to 2.91 ms and 2.84 to 2.55 ms) at equal draws
  and transient heap size. Keep the existing scheduling path.
- Evidence: The accepted-view report fixture changes cameras across a three-view batch with a
  failed middle view. The submitted prefix advances its history, the failed view retries with
  a fresh history, and the skipped view uses its last submitted camera when drawn independently.
  The fixture checks the corresponding serials and queue tickets through both retries.
- Evidence: Fusing camera setup and culling for a hosted view was tested with 512 placements
  and one or three pool workers. Four paired Release rounds per worker count matched
  16,000 batch ticks across one, two, four and eight views, including chains and shared
  overlays. Indexed work, submission counts and peak heap bytes matched. With one worker
  and one view, fixed-total-pixel p95 fell from 374 to 308 µs. With eight views holding a
  shared overlay and fixed per-view pixels, it rose from 1.94 to 3.60 ms. Keep separate jobs.
- Evidence: Four paired Release rounds at each of one and three workers compared forward
  and reversed independent camera order. The 20,800 batches kept request and submission IDs
  associated with the same cameras, and matched 224 pairs of projections and ordered draw lists.
  At eight views with fixed total pixels, forward and reverse batch p95 were 7.81 and 5.27 ms
  with one worker and 4.90 and 5.19 ms with three. Both orders kept 24 lists and a 1 MiB heap.
- Evidence: The host cancellation fixture starts with two submitted camera histories. After
  cancelling at the first new submission, it retries in reverse order. The earlier view uses
  the projection accepted during cancellation. The skipped view uses its last submitted
  projection, and both views advance exactly one frame on retry.
  The Vulkan version also retries both cameras in reverse order. Each camera keeps its
  corresponding projection, request metadata and submission report. The accepted prefix
  ticket remains usable, and each retried view's profiler sample carries its own render serial
  and queue tickets.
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
  Deferred results keep the requested frame serial when the frame is unavailable. CPU cases
  cover a scene replacement between completion and collection, a late reply, and cancellation
  of a blocked caller. Vulkan checks a replaced borrowed frame and twelve unavailable owned
  picks, then completes the retained pick in each mode.
  A retained pick restores the renderer settings after recording, even when it submits
  no work or when the submission fails. The readback remains asynchronous.
- Progress: The owned worker stages at most eight picks at a time and drains unavailable
  requests within the original request limit before continuing. Publishing a result looks
  up its serial in the ordered queue. With 8,192 pending picks, five CPU replay rounds
  reduced initial staging p95 from 44.93 to 0.06 microseconds and scratch space from
  256 KiB to 256 bytes. A native replay completes a retained pick after twelve unavailable
  requests without a new frame request.
  Host polling and cancelling use the same serial search. With 8,192 requests, a paired
  Release replay lowered the p95 of polling a pending serial from 18.1 to 0.08 µs and
  cancelling the last serial from 13.4 to 0.08 µs. Ordered removal still keeps the queue
  in request order. The fixture takes a later completion while an earlier request remains
  pending and checks that a cancelled serial leaves the result untouched.
- Progress: A cancelled in-flight pick holds its copy ticket until the GPU completes it.
  The view then retires the copy without invalidating or reading its discarded pixel. The
  owned and borrowed checks queue another pick behind the cancelled one and preserve the
  later request's frame and result.
  The view rechecks a staged request before recording its tile and before reading its finished
  copy. Requests cancelled after staging issue no commands. A scene replacement makes a
  staged or submitted pick unavailable with its original frame serial. The recording device
  checks that the expired copy is retired without invalidating the pixel, and a fresh pick
  still records and completes. A borrowed Vulkan view retires a submitted and a queued pick
  after a scene replacement with all presentation slots held, without issuing another GPU
  submission. The cancellation call tells the host whether it removed a pending or completed
  request. Cancelling twice or after taking the result returns false.
- Progress: Pending picks use indexed slots linked in submission order. A removal reuses
  its slot without moving other requests. Completed replies stay available by serial and
  no longer pass through pending scans. The refill test cancels its previous boundary
  and reuses a slot while preserving the original request limit.
- Evidence: Six paired Release rounds matched the remaining order and results in 2,304
  removal batches and 576 steady queue windows. With 8,192 requests, scattered cancellation
  p95 per request fell from 13.58 to 0.039 microseconds and head cancellation fell from
  27.16 to 0.022 microseconds. Each value is the median run p95 for elapsed batch time
  divided by requests processed.
  At eight requests, steady cancel-and-replace p95 stayed near 0.07 microseconds while the
  combined collect, publish and take p95 rose from 0.048 to 0.063 microseconds in the scattered case.
- Progress: The pick indexes reclaim deleted hash slots at their existing capacity when
  deleted slots account for at least half the occupied slots. In a Release replay of
  65,536 turnovers with eight pending picks and four completed replies, both indexes
  stayed at 32 slots instead of growing to 131,072. The tests verify retained reply
  identity, request order and borrowed inputs surviving the compaction.
  Across four paired Release rounds, steady cancel-and-replace p95 per request went from
  0.060 to 0.085 microseconds at eight pending requests and from 0.089 to 0.104 at 8,192.
- Evidence: Two host threads compete to cancel or take the same completed request. Across
  1,920 attempts with one and three runtime workers, exactly one call consumed the request.
  The losing take leaves its caller's result intact. A duplicate reply cannot restore the
  serial, and a different completed request remains available throughout.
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
- Progress: A recording-device game loop advances simulation at 60 Hz with main-view
  presentation at 30, 60 or 120 Hz and a 10 Hz minimap. A pause in drawing fills the world
  hand-off queue. The resumed host applies every accepted packet and checks the actor,
  camera and origin revision against the applied tick. Each view consumes elapsed clocks
  from its last submitted draw. The presenter observes every submission serial once its
  ticket completes on the next host slice. The main view presents 29, 57 and 113 frames;
  the minimap presents 10 in each run.
- Evidence: The [extended host scheduling replay](../bench/render-benchmark/host/README.md#occupied-host-workers)
  held 0, 2 or 3 of four pool workers and matched 36,000 sampled ticks across five modes.
  Every view submission serial arrived once, and simulation and indexed draw totals matched.
  It reports CPU p50/p95/p99 after 120 warm-up ticks and 600 measured ticks per mode.
- Progress: `ViewStatus` counts requests replaced before rendering and reports the latest
  replaced serial. The borrowed-view fixture checks the count while the owner holds all frame
  slots and after a rendered request fails. An owned view also reports rendered frame copies
  skipped when a newer copy completes in the same poll. Scene changes expire old copies
  separately from this count. A separate count identifies published CPU images replaced before
  the host takes them. The owned Vulkan fixture holds one published image through another frame
  request and confirms that the host takes the newer serial.
- Progress: The per-view trace records the serial of each pending request replaced during
  capture and the serial that replaced it. The native borrowed replay checks a chain of
  two replacements with only the final request rendered. Capture metadata counts omitted
  replacement events at the recording limit.
- Progress: `ViewStatus` counts borrowed frame offers superseded when the presenter takes a
  newer serial. The exchange counts an older offer published late and records the highest
  superseded serial. The native presenter takes the third of three completed offers and
  accounts for both earlier offers separately from requests replaced before rendering.
- Progress: An image taken from an owned or borrowed view carries the simulation tick of the
  world packet it rendered, including a known tick zero. The completed status reports that
  request's tick as well. A view can draw the same tick again, and a world-only hand-off clears
  the tick. The native replay checks that a held frame keeps its tick across publication.
- Evidence: The [view retirement replay](../bench/render-benchmark/host/README.md#reconciling-view-requests-at-presentation)
  reconciles all 3,750 sampled request serials across steady and burst inputs at 30, 60 and
  120 Hz. Each burst run replaces 50 pending requests and skips 50 completed copies. At
  30 Hz, 250 published images are superseded before the presenter reads them, and all 300
  presenter wakes deliver an image. The maximum simulated request delay grows from one to
  three half-ticks. At 60 and 120 Hz the burst runs present 550 distinct images, with no
  unread image replacements. The recording device drives the copy timeline without waits.
- Evidence: The stalled view replay checks another 1,950 requests at 30, 60 and 120 Hz.
  It matches 600 captured replacement events to the originating requests, including two
  replacements in one status interval. All 150 chains end in a matching presentation
  notification. The newest request takes one simulated half-tick to present and the first
  request in its chain takes seven. At 30 Hz, 50 wakes keep the previous image.
- Progress: Each captured replacement carries the time of the replaced request when the
  request began within the capture. The presentation summary follows the chain to the final
  notification and reports the interval from the first request. A start outside the capture
  remains unavailable in the report.
  A native borrowed-view capture checks five replacement events. The complete presented
  chain measured 26.56 ms from its first request, one presented chain started before capture,
  and one rendered chain had no presentation. The report agrees for JSON and gzip.
- Progress: A capture records the consecutive requests retired by a terminal startup failure
  as one range. The presentation summary counts the failed requests and the replacement chains
  they ended. A CPU fixture replaces a pending request, retires the newest one at startup failure,
  then posts two more during the capture. A second capture sees only its single later rejection.
  Device loss has a separate range for requests retired without a published frame result.
  The Vulkan poll-loss capture records two such requests and one replacement chain. A fail
  during submission preserves the failing request's timestamps and records just the later
  request retired immediately after loss. The offline report also accepts a recorded draw
  whose result was never published.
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
- Progress: A CPU palette displaced by slot growth can serve another slot of the exact size.
  Three paired Release replays alternating 48- and 96-joint rigs reduced the logical source
  and mirror palettes from 72.75 to 54.50 MiB at 8,192 replacements. The source's reserved
  capacity stayed at 73 MiB. Combined allocation and relay p95 fell from 407 to 366 ms.
  Both relay snapshots preserve the existing weights until they receive the replacement.
- Next: Measure other rig-size distributions and reclaim unused backing capacity.
- Related: std.prism.frame.023, std.prism.frame.029

### std.prism.frame.029 — Bound sparse world storage and replication across game views

- Tags: #optim #test #memory #gpu #rendering #3d
- Next: Measure the remaining draw and GPU previous-transform tables with sparse high slots.
  Compare shared immutable catalogs, paged columns and stable indirection at 100k, 1M and
  10M slots where supported. Reclaim a hand-off packet's retained storage when the producer
  stops after publishing an empty world while an older packet is still in flight, without racing
  the reader or waiting for another publication.
- Evidence: At 1M slots the fresh log uses 16 MiB, draw and culling records about 168 MiB per
  full table and previous GPU transforms about 61 MiB per temporal view before headroom.
- Progress: Per-view CPU snapshots retain only the live transforms and generations of sparse
  worlds. They stay slot-indexed in dense worlds and free oversized dense allocations after
  retiring the tail. Five paired Release runs with one live slot out of a million reduced
  retained CPU snapshot storage from 68.78 MiB to 2.38 KiB per view after a motion update.
  Cold snapshots for four views took 2.73 ms versus 43.97 ms in the median. Four one-slot
  updates took 140 ns versus 90 ns. The Vulkan motion test reads the same moving cube and
  still-floor colors with dense slots and with the cube at a sparse high slot.
- Progress: A CPU world mirror grows its columns once for each received delta. Three paired
  Release runs adding 8,192 slots to four warm 131,072-slot mirrors reduced apply p95 from
  6.47 to 1.30 ms. At one million existing slots in a single warm mirror p95 fell from
  1.76 to 0.45 ms. The resulting slots, generations, transforms and ordered journals matched.
- Progress: The CPU hand-off reads a dense scattered delta in slot order, then emits its
  records, pose payload and journal in the original sequence. In four paired Release replays
  with 8,192 edited slots and 32,768 log entries, capture p95 fell from 6.09 to 3.51 ms at
  one million slots and from 5.13 to 4.35 ms at 131,072 slots. A 128-slot sparse edit at
  one million slots took 43.54 to 43.70 µs at p50 and 81.47 to 95.12 µs at p95 across 1,584
  warm observations per mode. The packet carried identical slot data.
- Progress: Ordered journals of up to eight entries and ordered dense journals group adjacent
  duplicates before copying each slot. Both mirrors receive the original journal, including
  removed tail slots.
- Evidence: Eight paired Release rounds matched the record and journal order in 23,040 packet
  captures. At one million slots, publication p95 for 8,192 ordered edits fell from 392 to
  260 µs. Four ordered edits fell from 0.23 to 0.18 µs. The scattered controls at that size
  took 3.97 to 4.31 µs for 128 edits and 625 to 688 µs for 8,192 edits.
- Evidence: The [sparse-world replay](../bench/render-benchmark/host/README.md#sparse-world-replication)
  verified 48 initial snapshots and 9,600 warmed deltas across one, two and four CPU mirrors.
  At one million slots and 128 live placements, each mirror held 217.23 MiB of slot columns
  and change ring. Cold publication medians were 82.58, 164.67 and 483.53 ms. The 128-edit
  warm publication p95 was 3.9, 7.6 and 17.4 µs, with receipt p95 of 2.8, 5.9 and 14.4 µs.
- Evidence: The [reader cadence replay](../bench/render-benchmark/host/README.md#sparse-mirror-reader-cadence)
  verified 4,096 warm publication attempts and 16 final catch-ups across four CPU mirrors.
  Readers polling every 1, 2, 4 and 8 source ticks reached peak ages of 0, 1, 5 and 13
  ticks. At one million slots, the eight-tick reader refused 96 of 128 attempts while its
  two packets were pending. The next accepted packets carried the omitted edits. All
  mirrors converged with exact journals, cursors and transforms.
- Progress: World bounds read only live placements in a world with holes. The bounds of
  a source and its mirror cover the same occupied slots even with gaps before and after the
  final live placement. A reserved world with zero live placements has empty bounds.
- Evidence: Six paired Release rounds matched the bounds in 32,256 CPU scans. At one million
  slots, scan p95 fell from 1.81 to 1.13 ms with 977 scattered placements and from 2.24 to
  1.05 ms with 62,500. With 937,500 live placements, p95 rose from 1.86 to 2.07 ms. A fully
  occupied world uses the dense scan.
- Done when: Report allocated versus live slots, per-stage copied bytes, simultaneous CPU and
  GPU peaks, p50/p95/p99 and input latency for 1, 2 and 4 views. Include cold transfer,
  sustained edits, stalls and recovery on physical GPUs. Compare IDs, histories and draws with
  serial extraction through compaction.
- Related: std.prism.frame.018, std.prism.frame.027, std.prism.frame.028,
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
  The retry and full resend apply the newer revision with their paired inputs. A relay that
  publishes or delivers a new frame from an already synchronized world inherits that world's
  revision when the producer omits it. Explicit zero still leaves the revision unspecified.
- Progress: The applied origin revision follows a world through its render-slot relay, even
  when only the revision changes. A delayed `ViewPick` and an exported `PickingBuffer` sample
  report the origin of the rendered frame. Vulkan checks a held frame against its earlier
  origin while a newer origin is already rendering. A missing snapshot returns zero.
- Progress: A view submission reports the origin revision of its accepted world, after
  host predecessors run. An accepted failure retains the revision; a skipped draw has none.
  Hosts can retain this metadata with the output tickets across later world publications.
  Delayed frame timings and trace events keep the same origin. A native host replay advances
  the world's revision before collecting the earlier view's timings and matches them to
  the accepted submission.
- Progress: `BorrowedViewFrame` also carries the origin revision of its rendered world.
  The host fixture publishes a newer revision before taking the previous frame, then matches
  both frames to their own pick results. `ViewStatus` carries the origin revision of its
  completed serial, and `View.takeFrame` can return the revision and serial of the same image.
  The owned fixture publishes a revision-only change and checks the replacement image and
  the earlier pick against their respective revisions.
- Evidence: Two views on one Vulkan device consume independent hand-offs from one source.
  The main view reaches tick three while the slow view's full queue rejects it. A draw of
  the slow view reports tick two and its matching origin. Retrying reaches tick three
  while the presenter still holds the frame tagged with tick zero.
- Evidence: A Vulkan host graph cancels a view after its world hand-off applied tick 101 and
  origin 9. The skipped report has neither identifier. A retry of that packet uses the next
  view serial and the paired tick and origin. After tick 102 and origin 10 reach the mirror,
  the delayed timings for the retry still carry tick 101, origin 9 and its submission tickets.
- Evidence: A blocked delivery cancelled before publication leaves the two queued frames
  available and publishes no third frame. Resuming and retrying pairs the new placement,
  camera, tick and origin. Cancelling after publication still lets the reader apply that
  packet. Twenty CPU runs with one and three workers covered both sides of publication.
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
- Evidence: A CPU fixture moves a placement and its host camera together across
  adjacent 128 m cells, from positions near zero through both signs of 1, 100 and
  1,000 km and at the signed grid limits. It repeats 1,000 round trips per position,
  preserving the instance handle and restoring the original transform exactly.
  Relative to a double-precision perspective reference, the maximum axis errors
  at 1 m were 0.00128 pixels in HD and 0.00255 in UHD. At 10 m they were
  0.000060 and 0.000119 pixels.
- Done when: Report projected error at 1 m and 10 m depth in HD and UHD, testing 0.1 pixel as a
  provisional near-field target. Verify negative floor division, IDs, contacts, motion and zero
  false culling rejects. Derive a shift threshold with hysteresis per camera family.
- Related: std.prism.frame.030, std.prism.geometry.081, std.prism.animation.025

### std.prism.frame.032 — Verify camera depth precision as catalog extent changes

- Tags: #test #investigate #rendering #api #3d
- Next: Compare floating-point depth precision as distant cells arrive with the camera held
  at ground level. Include cockpit geometry, orthographic maps and camera cuts. Compare the
  automatic planes with a fixed `nearClip` chosen by the host.
- Evidence: A CPU projection and f32 depth-storage model varies the catalog radius from
  4 m to 50 km over three ground-level camera distances. At the largest extent, the
  automatic plane clips a point 0.25 m away in both perspective and orthographic cameras.
  A 0.125 m near override preserves that point and separates a second point 1 cm behind it.
  At 10 km, the same pair shares a stored perspective depth in all three views and
  remains distinct in the orthographic views. The largest modeled reconstruction error
  at 10 km was 35.68 m in perspective and 1.03 mm in orthographic projection.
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
- Evidence: The [CPU depth replay](../bench/render-benchmark/depth-precision.py) models
  f32 perspective depth for 4,096 pairs 1 cm apart at each of 100 m, 1 km and 10 km.
  With a 0.125 m near plane, the direct reversed [0, 1] model separates every pair
  with finite and infinite far planes. The forward and reversed [-1, 1] models
  both collapse all pairs at 10 km. At that distance the maximum reconstruction
  error of finite forward depth is 35.60 m. It is 1.24 mm with finite direct
  reversed depth and 0.37 mm with infinite direct reversed depth. These results
  model projection and storage rounding in camera space.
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
- Progress: A rebase submits one range of disjoint CPU placement writes across visible grid
  cells once their combined work reaches 32,768 slots. It appends the journal in cell and
  placement order. Small grids and single cells use the existing per-cell paths.
- Evidence: In eight paired Release runs with three workers, movement and journal publication
  for 100 visible cells fell from 12.52 to 4.99 ms at 100k placements and from 130.66 to
  50.23 ms at one million placements. The million-placement p95 fell from 217.63 to 101.51 ms.
  The 10k median was 1.27 to 1.30 ms and the single-cell 100k median was 4.93 to 4.85 ms.
  An idle frame join and history restart were timed separately from the placement work.
- Evidence: Three paired Release runs with three workers tested skipping initialization of the
  ordered journal scratch. All 72 sampled shifts per layout preserved transforms, normal
  matrices, culling bounds and journal order. At one million placements across 100 cells,
  p50 rose from 46.17 to 48.92 ms and p95 rose from 54.55 to 60.64 ms. At 100k across 100
  cells, p50 rose from 4.88 to 5.58 ms and p95 fell from 8.98 to 8.06 ms. Keep the initialized
  scratch.
- Progress: The CPU placement writer passes its already computed determinant to matrix
  inversion. Four paired Release grid replays preserved transforms, inverse transposes,
  bounds and ordered journal entries. At one million placements across 100 cells, median
  movement fell from 50.94 to 46.37 ms and p95 fell from 64.96 to 60.90 ms. At 100k in one
  cell p95 fell from 9.45 to 5.91 ms, and at 100k across 100 cells p95 rose from 7.83 to
  8.59 ms. The 10k median stayed near 1.16 ms.
- Progress: Large multicell rebases use one temporary bit per candidate row to remember changed
  placements. Full groups of 64 rows publish through a contiguous write split at ring wrap.
  The ordered journal still skips unchanged placements and recycled handles. The per-row
  slot array drops from 4,000,000 bytes for a million placements to 128,000 bytes of masks
  for 100 cells, excluding the block descriptors in both versions.
- Evidence: Four paired Release rounds with three workers matched 960 sampled shifts across
  five dense and mixed cases. At one million placements across 100 cells, the median of run
  p50s fell from 40.69 to 38.31 ms and p95 from 54.09 to 48.70 ms. At 100k across 100 cells,
  dense p95 was 5.09 and 5.05 ms. With one in five placements already at the new offset,
  p95 fell from 4.39 to 3.78 ms. The 10k control remained near 1.04 ms at p50.
- Evidence: Routing a single large cell through that same batch was tested in isolation.
  Across six paired Release rounds per layout, 1,440 shifts kept the exact placement data
  and ordered journal. The 100k single-cell p95 fell from 5.32 to 5.02 ms. The unchanged
  million-placement multicell control measured 46.54 and 53.13 ms in the two binaries.
  Keep the existing single-cell writer pending a repeat on a quieter host.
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
- Evidence: A CPU coordinate replay places two cameras 1,000 km apart and repeats them at
  sea level and one million meters of elevation. At 1 m in UHD, 252 point pairs per axis
  are 2 mm apart. A shared grid origin collapses 236 horizontal pairs and 122 vertical
  pairs, with maximum errors of 18.14 and 59.62 pixels. Separate XZ origins preserve all
  horizontal pairs and bound horizontal error to 0.006 pixel. Subtracting a host vertical
  origin before rounding also preserves all vertical pairs, with 0.00002 pixel error.
  Release and DevMode report the same CPU projection results.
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
- Progress: CPU frustum extraction normalizes in wider precision when a finite camera
  matrix would overflow or underflow the intermediate single-precision plane. The
  accepted host projection stays unchanged and the narrow lens rejects off-axis boxes.
- Progress: An invalid host camera identifies its one-based view position in batch preflight.
  The fixture rejects a malformed pose, lens or clip range before submitting any work and
  retries both views after correcting the camera.
- Progress: View preparation keeps the view-projection product checked by camera validation.
  Validation passes the already computed determinant to the finite inverse check.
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
- Progress: The native cadence replay polls Vulkan tickets and uses their accepted simulation
  ticks for sample age. Three 60 Hz Lavapipe runs drew 361 secondary views, down from
  1,512 to 1,625 at full rate. The budgeted main view submitted 357 to 360 times and was
  at most two ticks old. Secondary feeds exceeded their age limits on 29 to 42 samples.
  The recording-device control kept its exact original counts.
- Evidence: The same replay skips seven host wakes, including the first three after a feed
  resumes. The recording device counts seven missed main refreshes and five ticks of maximum
  main sample age. Cadence admits 358 secondary draws instead of 1,645. Three native runs hold
  the same cadence draw count and only sample the resumed feed from after its camera cut.
- Evidence: With synchronized secondary refreshes and one available slot, earliest expiry
  reduces the recording-device map's oldest sample from 152 to 13 ticks, or to 16 with host
  gaps. Without gaps the map's stale time falls from 140 to 18 ticks while the four monitors
  together rise from 12 to 85. Both policies make every main submission at its host wake and
  preserve the one-tick main age, or five ticks with gaps. Three synchronization-validated
  llvmpipe runs reduce the map's oldest sample from 152 to 14 ticks. A fourth with host gaps
  reduces it to 16 ticks, with five ticks on the main view under both policies.
- Evidence: A 24-tick pause in secondary admissions keeps all 24 main draws on the
  recording device and 23 or 24 in two Vulkan software runs. When one slot returns,
  earliest expiry produces a fresh map sample in five ticks on the recording device
  and in five or six on Vulkan. Declaration order has no fresh map sample in the
  96 remaining ticks in those runs. All four preceding recording-device replay tables
  match with the pause option off.
- Evidence: With synchronized deadlines and a 24-tick pause, one slot per wake and two
  slots on alternate wakes each offer 336 slots and admit 316 secondary draws. Both
  keep all 360 main draws at one tick of maximum age on the recording device and in a
  synchronization-validated Vulkan run. The first fresh map sample takes five ticks
  with regular slots and six with alternate slots. The map draws fall from 28 to 26
  and stale samples rise from 39 to 50. With seven host gaps the two budgets offer 329
  and 330 slots, respectively. On Vulkan, the main age reaches five ticks in both cases
  and the map still takes five or six ticks to recover. All eight preceding
  recording-device control tables are identical with the burst option off.
- Evidence: Putting two slots on the same wake as the synchronized secondary deadlines
  lowers missed refreshes from 360 to 199 at the same 336 offered slots and 316 draws.
  One slot per wake misses 281. After the pause the aligned bursts recover the map in
  five ticks, the same as the regular schedule, while both burst schedules leave the
  map stale for 50 ticks. The recording device and a synchronization-validated Vulkan
  run agree on these counts. With skipped host wakes the results are 360 and 203 missed
  refreshes at 330 and 328 offered slots for the late and aligned bursts. The Vulkan
  map still recovers one tick sooner and both burst schedules keep main sample age
  within five ticks. All existing recording-device table rows match, and the new
  reports match between one and three workers.
- Evidence: A localized restoration replay distributes the same eight secondary slots across
  the first eight wakes after the long pause. The last fresh secondary sample arrives in three
  ticks with an early burst, five with regular slots and seven with a late burst. Both burst
  policies admit 313 secondary draws versus 316 with regular slots at 336 offered slots.
  Four synchronization-validated Lavapipe replays with and without skipped wakes agree on
  recovery. The main view's maximum age stays within two ticks without gaps and five with
  gaps. All twelve earlier recording-device configurations match their original tables.
- Next: Measure main-view residency, retained memory and probe recovery around pause and resume.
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
- Progress: Batch validation reports the consumer and producer positions for a self-read
  or forward dependency. A three-view cycle leaves all views skipped and issues no work.
  The same views can submit in producer order after the dependency is corrected.
- Evidence: A Vulkan host graph rejects a three-view loop after all three destinations
  change size. No native work is issued and all reports remain skipped. A retry in the
  same graph samples the completed previous root from the first view and keeps the two
  same-batch dependencies. The views receive consecutive render serials and increasing graphics tickets.
  The retry completes under Vulkan synchronization validation.
- Progress: Batch preflight verifies unique view and destination identities as it inserts them.
  A duplicate, self-read or forward read keeps its original diagnostic and issues zero work.
- Evidence: A Release recording-device replay compared 630,784 preflight calls across
  independent views and chains, from one to 512 views. A 31-view chain's median run p95 fell
  from 1.41 to 1.31 µs, and from 1.40 to 1.32 µs in the pinned replay. At 512 chained views
  the first p95 rose from 30.88 to 32.82 µs. The pinned control lowered p95 from 32.59 to
  28.59 µs and raised p99 from 93.13 to 95.67 µs. Both variants accepted and rejected the same
  inputs. The measurement covers preflight.
- Progress: A view with at most eight bindings checks its own slots in a short local list.
  Larger sets do one hash insertion per binding. Both paths report the same duplicate slot
  and invalid dependency errors. Eight paired Release rounds matched 262,144 preflight
  calls. At eight bindings per consumer in a 31-view chain, median run p95 fell from 4.44
  to 3.00 µs. After one view declared 4,096 bindings, the same p95 fell from 296 to 3.00 µs.
- Done when: Record peak live targets, actual view count, image age, rejected work and
  frame p99 per budget. Verify deterministic fallback on the first frame, during resize
  and after cancellation. No read-write alias or reuse before the final reader completes.
- Related: std.prism.frame.007, std.prism.frame.039, std.prism.frame.040

### std.prism.frame.045 — Resume a borrowed view promptly after its GPU submission completes

- Tags: #optim #investigate #gpu #rendering #3d
- Next: Trace submission, completion, host wake and presentation on the same clock.
  Compare a completion wake against polling once per host frame. Keep the last-write
  guard and release every borrowed image only after its final reader completes.
- Evidence: With Electric Dreams' BeechFern in Swag Scope, 252 of 700 host visits
  found the previous write still pending. The median first check was 12.7 ms after
  submission. A 15 ms GPU frame could take two host intervals to replace.
  Since then a borrowed view prepares a frame while the GPU draws the one before. With a
  moving camera in DerelictCorridor the interval went from 66 to 50 ms for a 44 ms GPU frame.
- Done when: Measure displayed intervals and input latency across the refresh
  boundary. Verify no busy waiting, blocked UI, stale frames or premature reuse.
