# Prism graphics backend and GPU abstraction

Device contracts, native execution, resource lifetime and presentation for a game host.

[Prism backlog](std.prism.md)

### std.prism.gpu.005 — Select legal indirect draws for reduced device profiles

- Tags: #test #conformance #robustness #gpu #rendering
- Evidence: Vulkan validates zero and single draws, multi-draw support, argument and count
  ranges, and the maximum record count. A native test reads a GPU count above the recorded
  maximum. GPU-produced arguments can still carry nonzero firstInstance on single draws.
- Progress: DeviceFeatures reports the enabled first-instance feature independently of counted
  draws. Virtual shadow pages take their casters from the CPU lists when indirect arguments
  cannot name a nonzero first instance. Native tests keep the GPU page buckets when only counted
  draws are disabled. They compare the reduced profile with CPU caster lists pixel for pixel.
  A Lavapipe replay with the Vulkan feature disabled at device creation also keeps regular shadow
  buckets and camera culling working.
- Progress: Gated page commands split compatible runs at the device's indirect record limit.
  Vulkan validation renders an eight-record run at a two-record limit and matches the unbounded
  image pixel for pixel. The recording test checks offsets for a run with a one-record remainder.
- Next: Exercise GPU-produced counted cluster buckets above the physical limit and validate
  visibility and picking identifiers at the split or fallback boundary.
- Done when: Devices without the first-instance feature either select a legal producer or reject
  incompatible workloads before submission. Split only where draw IDs, instance offsets and
  visibility IDs survive. Compare shadow and picking results with direct draws.
- Related: std.prism.gpu.008, std.prism.geometry.001

### std.prism.gpu.006 — Match shader variant requirements to enabled device features

- Tags: #test #conformance #gpu #rendering
- Next: Reflect capabilities and descriptor access from the final SPIR-V for baked and runtime
  variants. Start with divergent storage buffer indices in adjacent fragments. Mask storage
  buffer nonuniform indexing independently of sampled image support.
- Evidence: Vulkan device creation enables shaderStorageBufferArrayNonUniformIndexing
  conditionally.
- Done when: Compatible variants render distinct per-lane sentinels. An incompatible module
  selects a verified equivalent or names the missing feature before pipeline creation. Include
  enabled features in variant admission on warm cache hits and after device changes.
- Related: std.prism.030, std.prism.gpu.009, std.prism.shaders.096, std.prism.shaders.101

### std.prism.gpu.008 — Let the host choose a compatible adapter and inspect the negotiated profile

- Tags: #feature #design #gpu #api
- Progress: `VulkanDevice.adapters` inspects headless adapters before opening a device. Each
  entry reports its Vulkan UUID, API version, classification, first missing prerequisite,
  available queue families in driver order, physical limits and raw Vulkan 1.0, 1.2 and 1.3
  feature support. Discovery reads the same versioned feature records as startup admission.
  The fixture compares the physical flags to a direct query and checks the corresponding
  enabled integer, indirect-draw and sampler capabilities on the logical device.
  `VulkanDevice.queueFamily` reports the active family for each submission kind,
  including kinds sharing a native queue.
  A supplied UUID selects exactly that adapter regardless of the driver enumeration order.
  `Prism.openDevice`, `View.open` and `View.start` forward the exact selection through startup.
  An unknown UUID reaches the synchronous error or asynchronous view failure without selecting
  the default device. Hosts can require dedicated compute or transfer families. Headless
  discovery and startup identify the same missing queue requirement for an exact adapter.
  Hosts can also require shader 64-bit integers, buffer or shared 64-bit atomics and indirect
  draw counts. Discovery and startup check the complete capability and report the same first
  unmet requirement. The default profile continues to enable these capabilities where available.
- Progress: `VulkanDevice.adaptersForWindow` runs the startup presentation checks for a host
  XCB or Win32 window before opening a logical device. The result carries both headless and
  window requirements. The XCB fixture compares discovery with the adapter selected at startup.
- Progress: Headless and window discovery accept `VulkanDeviceOptions` and apply its hardware,
  queue and core requirements. The Lavapipe fixtures report the hardware prerequisite for
  the software adapter both headless and on XCB. Selecting its UUID with the same requirement
  produces the typed `NoHardwareDevice` startup error.
- Progress: Discovery lists each adapter's advertised device extensions and specification
  revisions. An opened device lists the names enabled at creation. The native fixture compares
  the advertised facts with the physical query and checks that every enabled name is available.
  An owned or borrowed view returns a snapshot of its selected adapter, queue families,
  enabled extensions and device capabilities after startup. A failed startup leaves it empty.
- Progress: An automatic selection ranks compatible adapters by the number of requested
  optional core capabilities they support. Discrete adapters win ties, with driver order
  resolving equal ranks. An exact UUID selection still applies only the admission requirements.
  The ranking test checks that incomplete atomic or indirect features earn no preference.
  The generic Prism device opener and both owned view startup paths forward the same preferences.
- Progress: Adapter discovery and device creation report extension feature bits separately
  for depth clip control, mesh and task shaders, acceleration structures, ray queries and
  swapchain maintenance. The native fixture compares discovery with direct physical queries
  and checks that opening with ray queries disabled keeps those logical-device bits clear.
  `View.deviceProfile()` and the `prism.view.deviceProfile` command also return the enabled
  extension bits. The startup fixture compares owned and borrowed views with the selected
  Vulkan device. A view whose device failed to open keeps every extension bit clear.
  `View.status()` and the `prism.view.status` command preserve typed Vulkan startup
  errors, including the missing feature or available API version when supplied. The
  unknown-UUID startup reports `NoAdapterId` alongside its existing failure message.
  A terminal startup failure also retires the newest queued frame request and immediately
  completes later requests with the same error and absent frame timestamps. The CPU fixture
  covers both orderings and the Vulkan adapter replay checks an actual asynchronous rejection.
- Evidence: Default Vulkan selection favors a suitable discrete GPU. Vulkan 1.3, dynamic
  rendering, synchronization2, timelines, descriptor indexing, host query reset and depth clip
  control constrain admission.
- Done when: Test reordered adapters, integrated only, headless, mismatched surface and missing
  feature cases. An explicit choice never silently changes adapter. Identify the first unmet
  requirement and report the active paths and shared physical queues to the game.
- Related: std.prism.frame.001, std.prism.gpu.007

### std.prism.gpu.009 — Remove concrete Vulkan type checks from portable Prism decisions

- Tags: #refactor #test #gpu #rendering #api
- Progress: Render targets negotiate sample counts and custom resolves through an
  optional device interface. CPU and Vulkan devices offer their existing target policies.
  Camera preparation and scene target creation both use the same capability. A recording
  device exercises a sampled-depth limit of one sample under a four-sample request.
  The camera and graph agree on the effective count. A Vulkan fixture compares the
  capability's result with the target created under format-specific limits.
- Progress: `DeviceFeatures` reports dynamic front face and depth bias independently. Indexed
  and mesh material draws choose shared mirrored pipelines from the winding capability, and
  shadow pipelines choose recorded or baked bias from the bias capability. A recording-device
  test alternates baked winding and dynamic winding and checks the pipeline handle and draw
  flag. A separate fixture enables dynamic bias while retaining baked winding and checks the
  bias in the recorded shadow pass.
- Progress: Target readback uses the portable submission polling service when the device offers
  it. The CPU implementation validates ticket ownership through the same service as its wait.
  A readback fixture accepts the ticket on its issuer and reports a typed error on a foreign
  device without consuming the slot.
  A native view submission reports the same pending, completed and terminal results through
  Vulkan and a wrapper forwarding the polling service. A wrapper with only `IDevice` keeps
  the pending result false after loss and returns the terminal error through its wait. All
  three paths continue to recognize the completion known before loss.
- Progress: Fixed pipeline warmup uses optional `Gpu.IPipelinePreparation`. A Vulkan
  device and a forwarding implementation queue the same number of startup jobs. Omitting the
  service or disabling warmup keeps synchronous creation.
- Progress: `Gpu.IPipelineAdoption` lets a forwarding device adopt ready graphics and compute
  pipelines for optional post-processing. A frame draws while both pipelines are queued with
  paused Vulkan lanes, then adopts them after the lanes resume. With the service absent or
  disabled, creation remains synchronous. The three paths produce the same output once ready.
- Progress: Screen-space effect preparation uses the same adoption service for fog,
  final gather, and optional traced occlusion and shadows. A native fog replay checks that
  a forwarding device draws while its pipelines are pending, enables both the compute
  and graphics passes after adoption, and matches synchronous fog pass selection.
- Progress: A scene of resident primitives can recover specialized visibility passes through
  the same adoption service. The ordinary forward shading continues while classification is
  pending, and supported compute rasterization waits for its own compute and graphics stages.
- Next: Extend the forwarding replay to deferred material work, streaming,
  cluster traversal, particles and traced scenes. Move the remaining portable choices behind focused
  capabilities and verify the fallbacks when each is absent.
- Evidence: Prism branches on VulkanDevice even when callers supply an IDevice. Wrapping a
  supported device can change path selection.
- Done when: Direct and wrapped runs select identical passes, uploads, draws and images. Disable
  services one at a time and verify named fallback or rejection. Restrict native casts to
  explicit adapters and diagnostics, with a source check for new dependencies.
- Related: std.prism.gpu.006, std.prism.gpu.008

### std.prism.gpu.010 — Serialize game and Prism submissions on each shared native queue

- Tags: #feature #test #concurrency #gpu #api
- Next: Give the game a shared IDevice with a single submission owner or an explicit delegation
  per native queue. Define who may enqueue, transition, wait, signal, present, drain and
  destroy. Route streaming, GUI and host calls through the same ordering mechanism.
- Evidence: Vulkan allocates each timeline signal under the same lock as its native
  submission. The shared IDevice path uses a submission owner. Native handles
  owned outside that path still need an explicit delegation contract.
- Progress: A headless host uses one executor for transfer and compute submissions, two Prism
  views and the host's final graphics submission. Three rounds check monotone tickets and
  wait for completion without another view. Lavapipe exposes one native queue for the
  three roles, and the replay passes with no validation diagnostics. A forwarding device traces
  each public submission to verify the executor thread. Tickets increase on each native
  timeline even when different queue roles share a family, including across replay rounds.
  A pinned drain waits for the last host ticket without submitting another batch.
- Evidence: Two host graphs share one Vulkan executor and each owns its renderer. Both
  graphs issue a host queue signal before either view submits. Cancelling the first graph
  after its accepted view preserves that report and skips its next batch. The second graph
  remains live and publishes a view and a host signal after cancellation. An executor job
  then drains both accepted reports without submitting more work. The Vulkan trace checks
  owner thread and native timeline order with synchronization validation enabled. Ten
  Lavapipe runs at each of one and three workers pass on a shared native queue.
- Done when: Run upload, compute, two views and HUD concurrently on distinct queues and on
  aliased queues. Trace one owner per transition, monotone signals and final states returned to
  the host. Reject incompatible native imports. Stop with work outstanding without destroying
  borrowed objects or requiring another frame.
- Related: std.prism.frame.001, std.prism.frame.005, std.prism.frame.018, std.prism.gpu.002

### std.prism.gpu.012 — Expose and budget usable bindless capacity per table

- Tags: #feature #test #memory #gpu #api
- Progress: `VulkanDevice.descriptorStats` reports the aggregate and per-type limits, reserved
  zero, live, retiring, free and peak occupied entries without polling. A table constrained by its
  per-type limit leaves the rest of its share to the other tables. With aggregate 65,536 and five
  tables capped at 16,384, limiting samplers to 1,024 raises each other table from 13,107 to 16,128
  entries. The lavapipe test fills 4,096 buffer indices, observes the retired index while its reader
  is held, and reuses it with a new identity after completion. A graph record batch now reports the
  descriptor shortage before allocating its buffer. A two-slot request with one free index keeps
  that index free and the peak at 16,382. The next one-slot request succeeds. A batch that would
  exceed the free and retiring entries together makes no timeline query. Scene uploads check
  their eager color, data and sampler bindings before preparing geometry. A two-entry replacement
  leaves the last free entry in each table available for an exact-fit scene.
- Next: Compare with quotas derived from declared graph, material and host needs. Extend admission
  to streamed material bindings and exercise a host reserve. Four simultaneous sets of 1,024
  parts at four descriptors per part need 16,384 usable entries in one table.
- Done when: Test three to five tables with tiny and real limits and delayed readers. At
  capacity and one past it, admission either succeeds completely or returns a specific pressure
  result without partial publication, overwriting live entries or consuming the host reserve.
- Related: std.prism.frame.014, std.prism.streaming.178

### std.prism.gpu.013 — Batch descriptor reservation, collection and native writes

- Tags: #optim #test #memory #concurrency #gpu
- Progress: An allocation polls for retired entries only when the requested table has indices
  awaiting retirement and no free index. It keeps immediate reuse once the queue reaches the last
  reader. A full table refuses a new descriptor while the reader is outstanding.
- Validation: 64 paired native samples per build on Lavapipe reserve 4,096 buffer descriptors
  with 4,096 timeline polls before the change and zero after it. The fresh median falls from
  374 to 212 microseconds. With 512 unrelated sampler indices held by a diagnostic timeline
  delay, the median falls from 10.35 to 0.20 ms and p95 from 12.42 to
  0.94 ms. Recycled indices take 119 to 123 microseconds at the median with zero polls.
- Next: Measure batches with pending entries in the same table and group compatible native
  writes. Inject failure mid-batch and measure 1 to 4 real views.
- Evidence: With no recycled indices, 1,024 parts times four fresh descriptors can trigger 4,096
  collections and 12,288 timeline reads on three queues. These are conditional counts.
- Done when: Compare cold, recycled and saturated runs with 1 to 4 views. Without pressure,
  reads scale with batches and queues. Show fewer driver calls and lower p99 CPU cost. Failed
  batches release unpublished slots and no descriptor changes under an outstanding reader.
- Related: std.prism.gpu.012, std.prism.frame.014

### std.prism.gpu.014 — Measure native command translation and remove avoidable lock contention

- Tags: #optim #concurrency #gpu
- Progress: A pipeline publishes its first prebuilt attachment variant with its shader
  modules. The matching color formats, sample count and depth mode can bind without
  taking the encoder lock. Other formats still share one lookup and creation and carry
  through shader replacement and retirement.
- Validation: A Lavapipe replay alternates pipeline bindings across one to sixteen lists
  at 1,023, 1,024, 1,025 and 8,192 commands. In 240 warmed samples per build at each
  setting, median submit time at 8,192 commands fell from 338 to 283 µs for four lists and
  from 346 to 301 µs for eight. Their p95 fell from 965 to 754 µs and 800 to 677 µs.
  Near the parallel threshold, median changes ranged from −9 to +5 µs. A Vulkan test
  shares an initially missing attachment variant among concurrent lists and checks both
  formats after cold creation and reuse.
- Evidence: A lavapipe encoding replay compares the existing counter layout with six packed
  counters per list and a cache-line-aligned variant. It records scissor commands on 4, 16
  and 64 lists with three workers and 200 warmed submissions per configuration. In four
  paired runs the packed layout raised submit p95 by 21–32 percent in three configurations.
  With two competing CPU jobs, the aligned layout changed submit p95 by +10, +20, −10 and
  −12 percent for 4×512, 16×128, 16×512 and 64×32 commands per list. The 16×128 p99 rose
  by 103 percent. Changes are medians of paired runs.
- Progress: The [native encoding replay](../bench/render-benchmark/host/README.md#native-command-translation-with-occupied-workers)
  records CPU submit duration, time before translation, translation span and longest list
  with zero, one or two of three workers held. Four paired llvmpipe runs captured 43,200
  samples and a synchronization-validation run checked another 3,600. At 8,192 commands
  in four lists, the current threshold reduced median submit time from 633 to 415 µs with
  all workers available and 617 to 486 µs with two held. The corresponding p95s were
  921 to 928 µs and 781 to 908 µs. Sixteen lists and two held workers raised p99 from
  956 to 1,126 µs while reducing the median from 644 to 600 µs.
- Evidence: Skipping the ordering sort for equal-size lists kept the original reverse-index
  tie break. Across eight Release pairs, the order-only median at 16 lists fell from 71 to
  7 ns with equal sizes and rose from 73 to 83 ns with a longer last list. In 115,200 paired
  llvmpipe submit samples with 4, 16 or 64 lists, CPU submit tails varied with the shape and
  worker load. At 8,192 commands in 64 equal-size lists, median submit time fell from 753 to
  631 µs with all workers available. With two held, median run p95 rose from 1,180 to 1,331 µs
  and p99 rose from 1,551 to 2,309 µs. Both variants passed 7,200 combined samples with
  synchronization validation enabled and half the commands assigned to the first list.
  Keep the existing sort.
- Next: Measure pass-view lookup and creation, native translation and pool resets during
  a representative frame replay with competing game workers and physical Vulkan hardware.
- Done when: Compare pre-resolved views and indexed variants with the baseline, and per-worker
  versus per-list pools. Select the policy by end-to-end p95/p99 and retained memory. Check
  ordering, single creation per key, failure cleanup and matching captures at every boundary.
- Related: std.prism.014, std.prism.021, std.prism.frame.012, std.prism.streaming.145

### std.prism.gpu.015 — Narrow Vulkan waits and visibility barriers where dependencies allow

- Tags: #optim #test #concurrency #gpu
- Next: Trace submitStream and graphics, compute and transfer handoffs to the first real
  consumer. Classify ALL_COMMANDS waits, ownership transfers and final host visibility barriers
  separately from CPU waits. Test precise stage and access masks with a conservative fallback
  for unknown imports.
- Evidence: Broad waits can serialize independent work. A GPU barrier for host visibility alone
  does not prove a CPU stall.
- Done when: Verify write to indirect, texture sampling, readback and alias reuse with
  synchronization validation on shared and separate queue families. Compare overlap, bubbles,
  total GPU time and host frame p99. Keep narrower scopes only when correct and useful under
  simulation load.
- Related: std.prism.044, std.prism.streaming.109, std.prism.frame.005

### std.prism.gpu.016 — Retire resources after their actual final queue uses

- Tags: #optim #test #memory #concurrency #gpu
- Progress: An implicit upload's staging retires at the graphics submission that copies it.
  The chunk stays occupied through a refused or incomplete graphics submission. A Vulkan
  test holds graphics behind a semaphore and keeps an unrelated queue timeline incomplete.
  The staging is held while graphics waits, and the next 8 MiB upload reuses the same chunk
  once graphics completes. Previously the incomplete unrelated queue pinned the first chunk
  and forced a second 8 MiB chunk. The copied bytes match after reuse.
- Next: Track final uses of resources shared across queues and compare retention under
  delayed unrelated work. Include bindless tables, shared allocations, views and
  commands recorded but not submitted.
- Evidence: Vulkan retires private target readbacks after the last graphics copy.
  Resources without exclusive ownership still wait for the submitted queue snapshot.
- Done when: Measure pinned bytes, retirement age, tracking CPU cost and peak heap usage.
  Require all real readers to finish, including on cancellation and partial submission. Retain a
  conservative path for untracked uses and demonstrate bounded reclamation with no subsequent
  render.
- Related: std.prism.streaming.166

### std.prism.gpu.017 — Choose dynamic buffer placement by actual upload and reuse cost

- Tags: #optim #memory #gpu #streaming
- Next: Replay transform, skinning and material updates on unified and discrete memory. Compare
  direct mapped reads, staging to local memory and a ticketed ring across small sparse edits,
  full rewrites and repeated reads by multiple views.
- Evidence: A cheaper CPU write can increase GPU fetch traffic or keep upload pages busy longer.
- Done when: Report dirty and copied bytes, flush alignment, ring occupancy, stalls, heap
  pressure and GPU consumption time. Check noncoherent flushes, wraparound and delayed readers.
  Select a measured crossover per memory class or document why one policy suffices.
- Related: std.prism.streaming.168, std.prism.streaming.171, std.prism.gpu.016

### std.prism.gpu.018 — Keep editor views and game composition on the GPU

- Tags: #optim #test #gpu #rendering #api #image
- Next: Trace target export through HUD, editor preview and capture. Compare sampled targets
  with explicit asynchronous region and full-frame copies. Bound the readback ring and define
  skip or backpressure behavior with a slow consumer.
- Evidence: One tightly packed UHD RGBA8 copy carries 31.64 MiB per frame or 1.85 GiB/s at 60 Hz
  before padding and conversion.
- Done when: Normal GPU composition issues no host pixel copy. Opt-in copies preserve view,
  serial, row pitch, orientation and color across resize, cancellation and reuse. Report bytes,
  CPU wait and delivery latency at 60 and 120 Hz, with no overwrite of a leased slot.
- Related: std.prism.frame.017, std.prism.058, std.prism.gpu.010

### std.prism.gpu.019 — Verify output encoding on every presentation path

- Tags: #test #validate #gpu #rendering #linux #windows #image
- Next: Follow a linear ramp, saturated patches, alpha edges and a mid-gray HUD through Linux
  XCB FIFO UNORM with nonlinear sRGB color space and Windows shared BGRA8 DirectComposition.
  Capture before export and at the compositor where observable.
- Evidence: An HDR intermediate does not establish HDR display output.
- Done when: Record actual format, transfer function, channel order, alpha convention and
  conversion owner. Verify one output transform within declared quantization tolerance, also
  after monitor change and resize. Report SDR fallback explicitly unless HDR negotiation,
  metadata and measured output are verified.
- Related: std.prism.postprocess.042, std.prism.gpu.007, std.prism.058

### std.prism.gpu.020 — Retain raw Vulkan validation diagnostics

- Tags: #test #validate #robustness #gpu
- Progress: `VulkanDevice.validationReport` owns copies of the latest 64 messenger warnings and
  errors, including message IDs, severity, type, object names and the layer version. Counts include
  waived messages and those no longer retained. Both aliases of VUID 06192 and loader diagnostics
  reach the callback fixture. The split-pass waiver matches the issuing thread, queue and exact
  resumed command buffer, and expires at layer 1.4.329. Truncated diagnostics retain complete
  UTF-8 characters. A snapshot holds its text and object names after transient inputs are cleared
  and the live log replaces its oldest entry. The report retains queue and command-buffer labels
  in callback order under separate bounds. A native messenger test submits a labeled diagnostic
  and checks that the device report retains both labels.
  The device-loss report captures this bounded diagnostic history alongside the flight log.
  It includes waived messages and identifies truncated entries. Two devices sharing a cache
  retain diagnostic histories from their own callbacks. Messages carry the recorder's
  monotonic tick and host thread. The native fixture checks that the debug callback records a
  timestamp inside the submitting call and identifies that thread.
- Progress: Headless device opening can copy its startup validation report to the caller
  before a failed attempt releases the device. A loader fixture emits a diagnostic during
  `vkCreateInstance` and returns the original `NoDriver` startup error. The caller retains the
  diagnostic's text, ID, severity and timestamp after cleanup and through a later attempt.
  An owned `Prism.View` publishes that snapshot with its startup result. The host can read
  `startupValidationReport()` after the background worker fails and keep the messages after
  closing the view. A native run with a missing Vulkan driver manifest retains the loader's
  diagnostic while the view retires its outstanding frame requests with `NoDriver`.
- Evidence: Two threads concurrently post 96 labeled Vulkan messenger diagnostics while
  the host snapshots the same device. The final report keeps 64 records, insertion order
  and each writer's identity. The earlier 16-record snapshot retains its text and labels
  after the ring wraps. The cumulative count agrees with the device's unexpected count.
- Evidence: The encoding suite on lavapipe reproduces eight known reports with layer 1.4.309 and
  none with 1.4.363. The four-part serial and parallel encodings match the unsplit pass pixel for
  pixel. At 1.4.363 the GPU and Prism encoding suites also pass synchronization validation.
- Evidence: The opt-in `integration.renderer.vulkan.gpu_assisted` test checks the two
  `WARNING-Setting-Limit-Adjusted` setup reports and fails on every additional raw message
  through serial and parallel split-pass
  encoding, submission and readback. The Prism test guide records the reference driver and
  the layer settings for a separate, untimed run.
- Related: std.prism.030, std.prism.057

### std.prism.gpu.021 — Prove backend paths contribute to the rendered result

- Tags: #test #validate #gpu #rendering #image
- Next: Pair CPU reference scenes with Vulkan output and add a negative control for each
  optional path. Start with a visible ray occluder, change its transform, disable tracing and
  compare the affected pixels, hit IDs and intermediate output before temporal filtering.
- Evidence: A historical Arc run reported hardware ray work but an image identical to GI off.
  Dispatch and timing alone cannot establish visible contribution.
- Done when: Detect an intentionally disconnected output. Record selected path and fallback,
  exact IDs and coverage, depth and linear color tolerances and moving sequences. Use a hardware
  reference for unsupported CPU features and separate concurrency validation from deterministic
  image checks.
- Related: std.prism.validation.006, std.prism.gpu.009, std.softgpu.020

### std.prism.gpu.022 — Establish reproducible backend budgets under game load

- Tags: #optim #test #gpu #rendering #linux #windows #3d
- Next: Extend the minimal game loop with fixed camera and simulation inputs. Alternate A/B/B/A
  at 1080p and UHD with 1, 2 and 4 views, offscreen and presented, dedicated and collapsed
  queues. Isolate first use and streaming bursts from steady state with 120 warmup and at least
  600 measured frames per variant.
- Evidence: A shorter GPU pass can coincide with a longer frame when submission or simulation
  becomes critical.
- Progress: The [paired host replay](../bench/render-benchmark/host/README.md#paired-submission-comparison)
  runs caller, executor, executor and caller controls with matching mode order within each pair.
  Each run warms for 120 ticks and measures 600 ticks per mode. It checks simulation and indexed
  work by tick, counts changed submission totals and reports paired whole-tick differences.
  One recording-device block with one of three workers held matched 7,200 ticks and kept the
  batch counts equal. Standalone p95 was 2.27 and 3.02 ms across the two arms of this block.
  A headless Lavapipe block with no workers held matched another 6,000 ticks with equal
  batch counts and no synchronization diagnostics. The automatic-allowance p95 through
  CPU graph join was 17.38 ms on the caller and 19.47 ms on the executor. The standalone
  control measured 17.94 and 19.71 ms in the same block.
- Evidence: A second headless Lavapipe block matched 6,000 ticks with synchronization
  validation enabled, three pool workers, two Lavapipe workers and equal batch counts.
  The paired report separated 1,000 main-only and 200 main-and-map ticks per mode.
  With the automatic allowance, the executor changed the median last-submit-to-join
  interval by +49.3 µs and +56.6 µs respectively. The full commit-to-ticket-observation
  changes were +382.4 µs and +441.6 µs. The standalone control's full interval changed by
  +32.8 µs and −168.2 µs. Each value is the median of the two pair medians.
- Done when: Publish p50/p95/p99 CPU critical path, locks, driver calls, whole GPU span,
  committed memory, presentation latency and slow frame traces. Record driver, clocks, thermals,
  enabled paths and unavailable counters. Set regression budgets from repeated runs on
  integrated and discrete hardware with equal image quality. Mark missing vendor and OS coverage
  explicitly.
- Related: std.prism.026, std.prism.044, std.prism.frame.018, std.prism.gpu.021
