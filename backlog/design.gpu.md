# Portable compute and shader integration

The shared GPU architecture and its validation are documented in the [GPU design](../docs/design/gpu/README.md).

### design.gpu.012 — Run the same Swag computation on a CPU or GPU, including the Pixel image pipeline

- Tags: #feature #design #test #validate #robustness #concurrency #gpu #api #language #image
- Next: Start with the three cases below in `examples/scripts`. Keep the
  explicit gpu-compute.swgs as a low-level reference. Add the same 13 integers as one portable loop, then
  a windowless Pixel chain. Use shaders.swgs for explicit stages.
- Contract: an agent writes one algorithm. A reader sees the domain, mutations, equations and
  dependencies. Derive bindings, work sizes, transfers and synchronization when unambiguous. Keep
  explicit device commands available. Use a single placement policy across loops and Pixel. Auto must run
  on a machine without a GPU, Vulkan loader, driver, display or software Vulkan implementation. Cpu never
  probes Vulkan. Gpu requires hardware and reports failure instead of silently running a CPU
  implementation.
- Owners: [compiler](std.compiler.md), [parallel runtime](language.parallelism.md),
  [Pixel operations](std.pixel.md) and [codec stages](std.pixel.image.md).
- Phase 0: establish reference outputs and access counts in design.gpu.013. Start the Pixel inventory in
  std.pixel.059 immediately.
- Phase 2: complete signature and stage checks in std.compiler.132
  and use them for standalone and Canvas calls in design.gpu.014. Exercise the first Pixel filter without
  creating a window.
- Phase 3: implement the placement contract in language.parallelism.019 and dual compilation in
  std.compiler.133. Keep existing CPU programs working throughout. Phase 4: add logical grids in
  std.compiler.134 and resident passes in design.gpu.015. Exercise Coral and Fluid, then multi-stage
  Pixel work.
- Phase 5: use language.parallelism.020 to enable measured Auto placement after the failure and parity
  tests. Phase 6: extend reductions and algorithms in language.parallelism.021 and optimize in
  std.compiler.135. Carry Pixel through std.pixel.059 to std.pixel.064 and std.pixel.image.104, including
  less common formats and global operations.
- Validation across phases: use design.gpu.016 from the first runnable example. Keep runnable examples,
  coverage matrices, contract documentation and measurements in examples, module tests, docs/design/gpu
  and bench as entries close. Update the remaining references when deleting an entry.
- Done when: one source builds and runs headlessly on CPU alone and on GPU hosts, all six shader scenes
  still work on their supported devices, Pixel exposes the same image operations with selectable
  execution, and traces demonstrate the actual choices, copies and waits. Window presentation retains its
  separate device requirements.
- Related: design.gpu.013, design.gpu.014, design.gpu.015, design.gpu.016, language.parallelism.019,
  std.pixel.059

### design.gpu.013 — Give each Fluid output cell a single writer and measure the baseline

- Tags: #test #validate #concurrency #gpu #rendering
- Evidence: `a8d55dc0ec` passes the permanent Fluid fixture and six offscreen scenes under Vulkan
  validation on Windows 11 build 26300, Intel Iris Xe driver 32.0.101.5768 and NVIDIA RTX 4050 Laptop
  driver 32.0.15.5599. For a repeat, set `SWAG_TEST_FLUID_VULKAN=1`, `SWAG_TEST_FLUID_TRACE=1` and
  `SWAG_VULKAN_ADAPTER`, then run `swc test -f examples/scripts/shaders.swgs -bc release -e native`.
- Evidence: `44ecfef3f3` repeated both tests on the same adapters. The pressure test reported 24
  dispatches, 48 barriers and one host wait on both. NVIDIA also reported zero command-list copies,
  one submission and a 100,896 ns GPU timestamp for the Fluid fixture. Intel emitted no timestamp.
- Next: measure pressure with validation off and record the large frame and both iteration counts.
- The fixture counts writes and checks the five stencils on exact and partial workgroups, checks
  empty and narrow frame geometry, and reports the number of barriers before and between 24 pressure
  dispatches. Keep the SoftGpu run in headless validation. Use its counts for comparison when
  implementing design.gpu.015, independently of timing on Vulkan.
- Done when: both physical device classes agree with the CPU stencil and validation reports no
  errors. Record the baseline counters and hardware timing in the benchmark report.
- Related: design.gpu.015, std.compiler.134

### design.gpu.014 — Dispatch typed Swag functions without a window or manual resource bindings

- Tags: #feature #refactor #robustness #memory #gpu #api
- Evidence: typed output-only dispatch infers its extent. A named typed transform carries disjoint
  input and output descriptors. Failure-injection tests cover allocation, submission and readback.
- Next: run the current typed example on both hardware adapters and handle arguments beyond the push
  constant limit through a checked parameter buffer.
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
- Related: std.compiler.132, design.gpu.015, std.pixel.059

### design.gpu.015 — Schedule only dependent resources and retain intermediates across passes

- Tags: #optim #safety #robustness #memory #concurrency #gpu
- Next: Apply `Gpu.ComputeResourceTracker` to a windowless resident pipeline, beginning with
  the crop/resize/filter chain in `examples/scripts/pixel-compute.swgs`. Track versions and host
  observation before extending the existing whole-resource graphics-queue contract to subresources
  and multiple queues. Exercise resource aliases and the conservative fallback.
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
- Related: design.gpu.013, design.gpu.014, std.pixel.012, std.pixel.019, std.pixel.063

### design.gpu.016 — Explain placement and compare native CPU, SoftGpu and physical devices

- Tags: #feature #test #validate #robustness #gpu #tooling
- Evidence: Pixel batches report requested and actual target, reason, device, transfer bytes, dispatches,
  barriers, submissions, waits and pipeline activity. The image benchmark contains commands and the
  first native Windows inversion measurements.
- Next: include kernel source, device capabilities, per-resource barriers and the stage timing in a
  trace shared by the synchronous and resident paths. Expose runtime inspection through typed
  Core.Commands operations.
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
