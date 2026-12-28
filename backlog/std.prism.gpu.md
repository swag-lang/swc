# Prism graphics backend and GPU abstraction

Device contracts, native execution, resource lifetime and presentation for a game host.

[Prism backlog](std.prism.md)

### std.prism.gpu.001 — Reject stale GPU handles after slot reuse

- Tags: #test #robustness #memory #gpu #api
- Next: In vulkan/resources.swg and idevice.swg, destroy A, force B into its slot and replay
  delayed lookup, update, bind and destroy operations for A. Exercise buffers, images, pipelines
  and descriptors, including creation failure and a command recorded before destruction.
- Evidence: Vulkan uses a live slot plus one as the handle. Deferred native destruction does not
  distinguish two occupants. The CPU device already uses a bounded generation.
- Done when: Specify ownership, generation wrap and exhaustion. Stale, foreign and wrong-kind
  handles fail without touching B on either device. Accepted GPU readers retain A until
  retirement. Check the cost and keep shader table indices separate from checked CPU identities.
- Related: std.prism.frame.007, std.prism.streaming.166

### std.prism.gpu.002 — Scope completion tickets to the issuing device lifetime

- Tags: #feature #test #robustness #concurrency #gpu #api
- Next: Issue equal queue values on two devices and again after recreation. Pass each old
  SubmitTicket to poll, wait, import, readback and target release. Define invalid, pending,
  complete, lost and foreign outcomes, including the empty ticket.
- Evidence: Queue and value alone can coincide across device lifetimes.
- Done when: A foreign or expired ticket cannot satisfy a dependency or block forever. Loss
  wakes waiters exactly once and delayed callbacks cannot free a new target. Repeat with logical
  queues sharing a timeline and with independent queues.
- Related: std.prism.057, std.prism.frame.005, std.prism.frame.007

### std.prism.gpu.003 — Keep tracked resource states consistent on failed submission

- Tags: #test #investigate #robustness #concurrency #gpu
- Next: Inject failures after recordList updates state, during native variant or view creation,
  at command buffer close and before each queue submission. Snapshot buffer access, image
  layouts, ownership, pending waits and reserved timeline values before each attempt.
- Evidence: Vulkan prepares tracked transitions before encoding finishes. Recycling a list alone
  does not demonstrate rollback.
- Done when: Unsubmitted work leaves no phantom state or unsignalled wait. Retain the accepted
  prefix and its resource leases after partial success. Verify the next dependent draw against a
  clean replay or return an explicit unusable device if recovery is unsafe.
- Related: std.prism.gpu.002, std.prism.frame.013, std.prism.057

### std.prism.gpu.004 — Enforce storage descriptor bounds at the device boundary

- Tags: #test #robustness #memory #gpu
- Next: In createBufferDescriptor resolve size zero to the remaining range. Check offset against
  length before subtraction, alignment, nonempty range and maxStorageBufferRange. Test explicit
  and whole ranges at limit minus one, limit and limit plus one, including near integer
  overflow.
- Evidence: The Vulkan path checks buffer bounds and alignment and can pass VK_WHOLE_SIZE. A
  valid allocation can exceed the descriptor range limit.
- Done when: Both portable tests with a small injected limit and native validation reject
  invalid slices before allocating an index or updating a set. Valid last-byte reads agree.
  Report the offending buffer, requested interval and effective limit to callers that need
  paging.
- Related: std.prism.geometry.078, std.prism.gi.117

### std.prism.gpu.005 — Validate indirect draws against enabled features and device limits

- Tags: #test #conformance #robustness #gpu #rendering
- Next: Trace CommandList through Vulkan commands.swg for indexed, plain and counted draws. Vary
  multiDrawIndirect, drawIndirectFirstInstance and drawIndirectCount independently. Check
  stride, offset, argument span, count buffer and the shadow culling bucket capacity.
- Evidence: The indirectCount capability groups three features. A base indirect draw can still
  carry several records.
- Done when: Test zero, one and both sides of maxDrawIndirectCount, GPU counts above capacity
  and nonzero firstInstance. Split only where draw IDs, instance offsets and visibility IDs
  survive, otherwise select a legal fallback or reject before submission. Compare shadows and
  picking with direct draws.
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

### std.prism.gpu.007 — Negotiate actual attachment combinations before pipeline creation

- Tags: #feature #test #gpu #rendering #api #image
- Next: Extend the supportedSamples probe to test concrete format, tiling, usage and sample
  combinations. Intersect color and depth support and check blend, filtering, storage, sampled
  depth and resolve requirements per pass.
- Evidence: General framebuffer sample masks cannot guarantee a particular attachment tuple.
- Done when: Exercise float HDR, integer visibility IDs, blended transparency and readable depth
  with requested 1x, 2x, 4x and 8x. Report effective settings or a precise refusal. Graph,
  attachments and pipeline keys agree after resize and fallback. Compare edges, depth and IDs
  with known supported configurations.
- Related: std.prism.gpu.008, std.prism.gpu.019

### std.prism.gpu.008 — Let the host choose a compatible adapter and inspect the negotiated profile

- Tags: #feature #design #gpu #api
- Next: Separate adapter enumeration from openDevice. Return a stable identity where available,
  presentation compatibility, queue families, features enabled versus available, limits and
  rejection reasons. Accept a host selection and a required versus optional profile.
- Evidence: Default Vulkan selection favors a suitable discrete GPU. Vulkan 1.3, dynamic
  rendering, synchronization2, timelines, descriptor indexing, host query reset and depth clip
  control constrain admission.
- Done when: Test reordered adapters, integrated only, headless, mismatched surface and missing
  feature cases. An explicit choice never silently changes adapter. Identify the first unmet
  requirement and report the active paths and shared physical queues to the game.
- Related: std.prism.frame.001, std.prism.gpu.007

### std.prism.gpu.009 — Remove concrete Vulkan type checks from portable Prism decisions

- Tags: #refactor #test #gpu #rendering #api
- Next: Wrap the same IDevice in a forwarding implementation including its optional services.
  Compare pipeline state, streaming, preparation, screen space, visibility, particles and traced
  scenes. Inventory every concrete cast and move dynamic front face, depth bias and other
  backend operations behind focused capabilities.
- Evidence: Prism branches on VulkanDevice even when callers supply an IDevice. Wrapping a
  supported device can change path selection.
- Done when: Direct and wrapped runs select identical passes, uploads, draws and images. Disable
  services one at a time and verify named fallback or rejection. Restrict native casts to
  explicit adapters and diagnostics, with a source check for new dependencies.
- Related: std.prism.011, std.prism.gpu.006, std.prism.gpu.008

### std.prism.gpu.010 — Serialize game and Prism submissions on each shared native queue

- Tags: #feature #test #concurrency #gpu #api
- Next: Give the game a shared IDevice with a single submission owner or an explicit delegation
  per native queue. Define who may enqueue, transition, wait, signal, present, drain and
  destroy. Route streaming, GUI and host calls through the same ordering mechanism.
- Evidence: Private Vulkan locks cannot serialize independent external queue calls. Sharing an
  IDevice does not imply support for adopting arbitrary native handles.
- Done when: Run upload, compute, two views and HUD concurrently on distinct queues and on
  aliased queues. Trace one owner per transition, monotone signals and final states returned to
  the host. Reject incompatible native imports. Stop with work outstanding without destroying
  borrowed objects or requiring another frame.
- Related: std.prism.frame.001, std.prism.frame.005, std.prism.frame.018, std.prism.gpu.002

### std.prism.gpu.011 — Bound CPU work when allocating resource slots

- Tags: #optim #memory #gpu
- Next: Count probes in vulkan/resources.swg for 1,000, 10,000 and 100,000 sequential
  allocations, random churn and sparse holes. Compare a free index stack plus append against the
  current scan with native allocation factored out.
- Evidence: Scanning a dense prefix from zero checks 49,995,000 occupied slots for 10,000 fresh
  allocations under that model.
- Done when: Publish probes, bytes and p95/p99 create and destroy time. Slot selection scales
  linearly in aggregate for a fresh burst. Failed creates return each slot exactly once,
  generations remain valid and trimming cannot revive old handles.
- Related: std.prism.gpu.001, std.prism.streaming.171

### std.prism.gpu.012 — Expose and budget usable bindless capacity per table

- Tags: #feature #test #memory #gpu #api
- Next: Report the aggregate, per-stage and per-type constraints used by Vulkan pipelines.swg,
  reserved zero, live, retired, free and peak counts. Compare equal shares with quotas derived
  from declared graph, material and host needs.
- Evidence: With aggregate 65,536, a 16,384 cap and no tighter limits, four tables allow 16,383
  usable entries each and five allow 13,106. Four simultaneous sets of 1,024 parts at four
  descriptors per part need 16,384 entries in one table.
- Done when: Test three to five tables with tiny and real limits and delayed readers. At
  capacity and one past it, admission either succeeds completely or returns a specific pressure
  result without partial publication, overwriting live entries or consuming the host reserve.
- Related: std.prism.frame.014, std.prism.streaming.178

### std.prism.gpu.013 — Batch descriptor reservation, collection and native writes

- Tags: #optim #test #memory #concurrency #gpu
- Next: Count takeIndex calls, collect(false), timeline samples, scanned retirement entries and
  vkUpdateDescriptorSets per graph buffer. Reserve a batch, sample once per physical queue,
  retry on pressure and group compatible writes. Inject failure mid-batch.
- Evidence: With no recycled indices, 1,024 parts times four fresh descriptors can trigger 4,096
  collections and 12,288 timeline reads on three queues. These are conditional counts.
- Done when: Compare cold, recycled and saturated runs with 1 to 4 views. Without pressure,
  reads scale with batches and queues. Show fewer driver calls and lower p99 CPU cost. Failed
  batches release unpublished slots and no descriptor changes under an outstanding reader.
- Related: std.prism.gpu.012, std.prism.frame.014

### std.prism.gpu.014 — Measure native command translation and remove avoidable lock contention

- Tags: #optim #concurrency #gpu
- Next: Instrument submitForPresentation, lockedVariant and passView separately from portable
  recording. Sweep 1,023, 1,024 and 1,025 commands over 1, 2, 4, 8 and 16 lists with busy game
  workers. Measure serial preparation, encodeLock hold and wait, variant search, creation and
  pool resets.
- Evidence: The parallel native path depends on list count and a command threshold. Variant
  lookup and pass view creation share a lock.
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
- Next: Delay an unrelated queue and compare current retirement against per-resource last-use
  values. Include indirect references through bindless tables, shared allocations, staging,
  views and commands recorded but not submitted.
- Evidence: Vulkan retirement snapshots submitted queue values conservatively. An unrelated long
  compute dispatch can extend resource lifetimes.
- Done when: Measure pinned bytes, retirement age, tracking CPU cost and peak heap usage.
  Require all real readers to finish, including on cancellation and partial submission. Retain a
  conservative path for untracked uses and demonstrate bounded reclamation with no subsequent
  render.
- Related: std.prism.streaming.028, std.prism.streaming.166, std.prism.gpu.003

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
- Evidence: An HDR intermediate does not establish HDR display output. The Windows D3D11
  composition bridge is distinct from a D3D12 renderer.
- Done when: Record actual format, transfer function, channel order, alpha convention and
  conversion owner. Verify one output transform within declared quantization tolerance, also
  after monitor change and resize. Report SDR fallback explicitly unless HDR negotiation,
  metadata and measured output are verified.
- Related: std.prism.postprocess.042, std.prism.gpu.007, std.prism.058

### std.prism.gpu.020 — Retain raw Vulkan validation diagnostics

- Tags: #test #validate #robustness #gpu
- Next: Capture message ID, severity, object names, layer version and unfiltered counts before
  the callback suppresses Loader Message and both aliases of VUID 06192. Reproduce the
  historical false positive on the affected layer and retest a current layer.
- Evidence: An unconditional filter can hide a new violation sharing an identifier.
- Done when: A callback fixture exposes every raw message. Scope any waiver to a demonstrated
  version and context with an expiry check. Fail validation runs on unexpected diagnostics,
  including synchronization and GPU-assisted checks where supported. Separate timing runs from
  instrumented runs.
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
- Done when: Publish p50/p95/p99 CPU critical path, locks, driver calls, whole GPU span,
  committed memory, presentation latency and slow frame traces. Record driver, clocks, thermals,
  enabled paths and unavailable counters. Set regression budgets from repeated runs on
  integrated and discrete hardware with equal image quality. Mark missing vendor and OS coverage
  explicitly.
- Related: std.prism.026, std.prism.044, std.prism.frame.018, std.prism.gpu.021

### std.prism.gpu.023 — Check the portability contract against Metal before expanding the API

- Tags: #design #investigate #gpu #rendering #api
- Next: Map one indexed textured pass, compute upload and aliased temporary to Metal argument
  buffers, residency declarations, command buffers, shared events, heaps and tile load/store
  actions. Compare with Vulkan portability enumeration and the D3D12 contract.
- Evidence: Portable lists still depend on conventions for bindings, shader translation,
  coordinates and synchronization.
- Done when: Document a decision per required operation with evidence from a minimal prototype
  on a named device family. Check shader reflection, constant layout, depth, orientation and
  image parity. Identify unsupported features and fallback costs without promising a production
  Metal backend.
- Related: std.prism.011, std.prism.030, std.prism.gpu.009, std.prism.shaders.102,
  std.prism.shaders.104
