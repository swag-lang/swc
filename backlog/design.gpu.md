# Portable compute and shader integration

The shared GPU architecture and its validation are documented in the [GPU design](../docs/design/gpu/README.md).

### design.gpu.012 — Run the same Swag computation on a CPU or GPU, including the Pixel image pipeline

- Tags: #feature #design #test #validate #robustness #concurrency #gpu #api #language #image
- Evidence: `examples/scripts` has the explicit, typed, portable and resident 13-value examples,
  a headless Pixel chain and the six-scene shader showcase. The compiler emits guarded scalar and
  SIMD maps, grids, volumes and checked reductions. Proven Auto rectangular maps account for one
  or two input transfers and reuse a device by scope. Pixel tracks implemented operation, format,
  alpha and codec cases in [its coverage matrix](../std/modules/pixel/tests/image-processing-coverage.md).
- Next: Verify newer fixtures on Iris Xe and RTX 4050 Laptop, including the owned BC6H transfer
  fix. Qualify support with device capabilities. Complete the remaining Pixel operations and codec
  stages, expand resident scheduling and measure cold and warm useful work before changing defaults.
- Contract: an agent writes one algorithm. A reader sees the domain, mutations, equations and
  dependencies. Derive bindings, work sizes, transfers and synchronization when unambiguous. Keep
  explicit device commands available. Use a single placement policy across loops and Pixel. Auto must run
  on a machine without a GPU, Vulkan loader, driver, display or software Vulkan implementation. Cpu never
  probes Vulkan. Gpu requires hardware and reports failure instead of silently running a CPU
  implementation.
- Owners: [compiler](std.compiler.md), [parallel runtime](language.parallelism.md),
  [Pixel operations](std.pixel.md) and [codec stages](std.pixel.image.md).
- Phase 0: the Fluid stencil fixture and [physical baseline](../bench/parallel-compute-benchmark/README.md)
  establish reference outputs and access counts. Use the Pixel image-processing coverage inventory.
- Phase 2: complete signature and stage checks in std.compiler.132
  and use them for standalone and Canvas calls in design.gpu.014. Exercise the first Pixel filter without
  creating a window.
- Phase 3: implement the placement contract in language.parallelism.019 and dual compilation in
  std.compiler.133. Keep existing CPU programs working throughout. Phase 4: add logical grids in
  std.compiler.134 and resident passes in design.gpu.015. Exercise Coral and Fluid, then multi-stage
  Pixel work.
- Phase 5: use language.parallelism.020 to enable measured Auto placement after the failure and parity
  tests. Phase 6: extend reductions and algorithms in language.parallelism.021 and optimize in
  std.compiler.135. Carry Pixel through std.pixel.060 to std.pixel.064 and std.pixel.image.104, including
  less common formats and global operations.
- Validation across phases: use design.gpu.016 from the first runnable example. Keep runnable examples,
  coverage matrices, contract documentation and measurements in examples, module tests, docs/design/gpu
  and bench as entries close. Update the remaining references when deleting an entry.
- Done when: one source builds and runs headlessly on CPU alone and on GPU hosts, all six shader scenes
  still work on their supported devices, Pixel exposes the same image operations with selectable
  execution, and traces demonstrate the actual choices, copies and waits. Window presentation retains its
  separate device requirements.
- Related: design.gpu.014, design.gpu.015, design.gpu.016, language.parallelism.019,
  std.pixel.064

### design.gpu.014 — Dispatch typed Swag functions without a window or manual resource bindings

- Tags: #feature #refactor #robustness #memory #gpu #api
- Evidence: typed output-only dispatch infers its extent. A named typed transform carries disjoint
  input and output descriptors. The named synchronous helpers automatically stage arguments over the
  device push limit in read-only storage. One- and two-input transforms and in-place dispatch are
  covered by the same test. The tests verify resource cleanup on parameter descriptor exhaustion,
  the raw API's size check, pipeline reuse and traced parameter bytes.
- Named Canvas dispatch can infer the extent of one non-atomic whole output, using the current
  shader resource manifest and the Canvas allocation shape. Explicit extents still support
  subviews, scatter and reduction. The descriptor index resolves within the current Canvas.
  Both named overloads use the compiler-generated storage variant above the push limit. Canvas
  snapshots arguments into mapped storage for the lifetime of the recorded list. The device
  retires storage behind accepted submissions. Vulkan software verifies repeated abandoned
  recordings, replay and replacement before a previous wait without a resource leak.
- Next: verify typed examples and parameter-buffer tests on both adapters.
- Accept a named function at dispatch and draw. Infer the domain only from a unique logical output. Keep
  explicit extents for shine, whose star count differs from the output pixels. Generate parameter
  packing, typed views, descriptor allocation, uploads, workgroup rounding and pipeline reuse. Use a
  read-only parameter buffer when generated arguments exceed the device push budget, preserving explicit
  shader layouts.
- Use CommandList, queue tickets and the existing stores. Key reuse by code, specialization, device and
  layout. Return host data after the required wait and invalidation. Retire temporary resources after
  their last ticket. Clean up partial allocations, failed pipeline creation and submission. Never close a
  borrowed device.
- Done when: the 13-value example computes 100 + 3*i through a typed call on CpuDevice and VulkanDevice
  without manual bindings, barriers or mapping. Repeated calls reuse pipelines. Failure injection leaves
  no live handles or premature frees. Canvas uses the same service and still supports explicit commands.
- Related: std.compiler.132, design.gpu.015

### design.gpu.015 — Schedule only dependent resources and retain intermediates across passes

- Tags: #optim #safety #robustness #memory #concurrency #gpu
- Evidence: `Gpu.ResidentCompute` records bounded windowless passes with declared whole-resource
  dependencies on a borrowed device. An asynchronous submission returns a ticket to retire explicitly.
  `observeBuffer` publishes host bytes after one copy and wait. SoftGpu and Vulkan validation cover
  alternating buffers, aliases, host updates between batches, failed dispatch and readback, and device
  reuse after closing the recorder.
  The typed two-buffer form derives descriptors, the output extent and dependency barriers.
  Its example uses one upload, an intermediate and one host observation. The recorder owns the
  allocations and rejects foreign, stale or aliased bindings before recording.
  Typed range observations copy only the requested elements. Quiescent typed updates replace a
  range without changing neighboring data. Software Vulkan verifies odd byte offsets and device-
  scoped tickets. An empty observation retires pending work without a transfer. The typed
  `observePair` range overload copies two source ranges to one readback buffer and publishes
  them after one submit and wait. They may overlap in the same source buffer. In that case the
  tracker transitions the resource once in each direction. Host destinations must be disjoint.
  `ResidentCompute.bindMip` supplies checked storage descriptors and access declarations for one
  mip across all of its layers, faces and slices. The tracker verifies the shader bindings and
  orders hazards at mip scope. Whole-resource declarations keep conservative behavior. SoftGpu
  and Vulkan software show three mip transitions replacing four whole-texture transitions for
  write mip0, read mip1, write mip0, with identical texels and one copy, submission and wait.
- Coral shares the rendered reaction recorder with an offscreen fixture for independent 1,
  23 and 24 iteration runs. SoftGpu matches native half samples bit for bit. Software Vulkan
  stays within propagated floating-point and half-store bounds. Each run records one batch
  submit and wait with no intermediate copies, plus one distinct terminal texture observation.
  The same offscreen fixture passed on Iris Xe and RTX 4050 Laptop at `ca2f473c23`, with 1, 23
  and 24 dispatches and 2, 46 and 48 texture transitions. Each run uploaded 38,880 bytes once and
  observed 38,880 terminal bytes. The Vulkan validation runs reported clean completion.
- Layer-scoped storage views of 2D arrays restrict shader access on Vulkan and SoftGpu.
  `bindLayer` exposes one layer as `Swag.Shader.image2D` with local coordinates. The tracker
  orders hazards at layer scope and restores pending writes before promoting to mip or whole
  texture scope. A three-pass fixture uses three scoped transitions where whole-resource
  ordering uses four. `Swag.Shader.image2DArray` supports local layer coordinates and view
  extents in named shaders. `Gpu.createStorageTextureLayers` exposes restricted views through
  the optional `IStorageTextureLayers` interface. `ResidentCompute.bindLayerRange` tracks
  identical and disjoint intervals precisely. Partially overlapping ranges promote the
  dependency to the entire mip before recording the pass. Named dispatch checks reflected
  image dimensions against restricted views before recording barriers. Tests preserve earlier
  passes and support manually supplied metadata whose dimension is `Unknown`.
- Next: verify the layer fixtures on both physical adapters before extending queue ownership
  tracking.
- Track last writer, outstanding readers, state, queue and subresource or byte range. Order RAW, WAR and
  WAW hazards, state changes and ownership transfers with release, wait and acquire. Merge compatible
  reads. Use conservative scope for unknown bindless indices. A mutable argument may also read, as in
  splash. Account for aliases, imported state, host writes and descriptor reuse.
- Introduce a bounded recording scope with logical versions and explicit host observation points.
  Preserve synchronous public calls. Swap versions without copying. Pool temporaries only across disjoint
  lifetimes. Keep borrowed inputs alive through completion. Prepare resize replacements before exchanging
  when memory permits. Use device clear for zero initialization and omit it only on proven complete
  overwrite.
- Done when: Coral and Fluid match CPU references after 1, 23 and 24 iterations. No intermediate host
  copies or waits occur between dependent passes, pressure touches no unrelated ink resources, and Vulkan
  validation stays clean through resize, allocation failure, aliasing and queue changes. Test readback
  and host modification between batches.
- Related: design.gpu.014, std.pixel.012, std.pixel.019, std.pixel.063

### design.gpu.016 — Explain placement and compare native CPU, SoftGpu and physical devices

- Tags: #feature #test #validate #robustness #gpu #tooling
- Evidence: Pixel batches report requested and actual target, reason, device, transfer bytes, dispatches,
  barriers, submissions, waits and pipeline activity. Named synchronous dispatch identifies the
  shader's source, adapter, stage and per-call transfer and command counts. Eligible portable loops
  expose their cost choice and typed fallback error through `Swag.traceParallelPlacement`. The image
  benchmark includes native Windows inversion and resident-chain measurements.
- The shared `Gpu.ComputeCommandTrace` owns adapter identity and capabilities, recorded shader
  source including the actual parameter variant, per-resource barriers, buffer copy byte ranges and
  command counts. Details are bounded with explicit omission counts. SoftGpu and Vulkan software
  checks distinguish dependencies from unrelated reads and verify that pipeline reuse preserves each
  dispatch's source. A resident observation transitions directly from shader write to copy source,
  reducing the tested three-kernel readback from seven to six barriers with one copy and wait.
- `ComputeContext` and `ResidentCompute` can opt in to device timing with `measureGpu: true` and
  a trace. Two queries bracket the existing Vulkan submission. The duration is read after the
  usual wait and uses the actual graphics queue's timestamp width and period. The trace separates
  unsupported, pending and unmeasurable cases. Tests cover wraparound, cleanup on failure and
  Vulkan software execution. Default submissions emit no timestamp commands.
- `ResidentCompute.observePair` copies two typed resident outputs into one readback, waits once
  and publishes both host slices after validating the mapped size. Distinct resource states and
  adjacent mixed-size ranges are covered on SoftGpu and Vulkan software, including an odd-byte
  destination offset and rollback after a failed submission.
- `bench/parallel-compute-benchmark/resident.py` measures synchronous and resident runs of the
  same stencil in fresh processes. It reports cold and warm p50 and p95, queue intervals, peak
  driver allocation and command counts. The separate validation run verifies output and checks
  the device identity. At 8,193 elements and eight passes on software Vulkan, the resident path
  used one copy, submission and wait. The synchronous path used eight of each.
- Next: expose trace inspection and timing through typed Core.Commands operations and record
  measured durations on integrated and discrete hardware.
- For deterministic fixtures compare native CPU with SoftGpu running the emitted SPIR-V and with physical
  Vulkan. Report first differing index or pixel, channel, inputs, expected and actual values, tolerance
  and seed. Never report a software ICD as hardware. Keep no-driver tests mandatory in the normal
  functional suite and physical runs separately identifiable.
- Benchmark serial CPU, native pool, hardware including transfers and resident chains. Record cold and warm
  median and p95 to usable output, peak allocation and transfer counts on integrated and discrete devices
  under bench. Include a tiny fill, Coral, Fluid and a Pixel resize/filter/histogram. Use validation
  layers separately from timing.
- Done when: a test can assert why a loop stayed on CPU, force a mismatch and locate its source, verify
  the actual device for every stage, and reproduce results from documented commands on Linux and Windows.
  Missing hardware is reported explicitly.
- Related: language.parallelism.020, std.compiler.133, std.pixel.064
