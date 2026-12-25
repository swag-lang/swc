# `Prism.SoftGpu`

`SoftGpu` lives in `std/prism`, under `src/device/cpu/softgpu/` (it began as the `std/softgpu`
module and was merged into Prism, whose software device is its only client). It is a CPU SPIR-V interpreter, image sampler, rasterizer and output merger. Its
math operations use `Core.Math`. The module design lives in
[docs/design/softgpu/README.md](../docs/design/softgpu/README.md).

### std.softgpu.001 — Run the module tests on Windows

- Tags: #test #validate #windows
- Evidence: texture, raster and SPIR-V outputs have only been validated on Linux.
- Next: run the SoftGpu tests of Prism (`tests/cases/functional/softgpu/`) in Release on Windows and compare its recorded outputs.
- Done when: every result matches or a configuration-specific difference is explained and fixed.
- Related: std.compiler.085

### std.softgpu.002 — Support the remaining SPIR-V features

- Tags: #bug #feature #conformance #gpu
- Evidence: some constructs are refused with a message that names them: images of 64-bit integers, a
  matrix reached through a selected pointer, whose stride is lost, `OpPtrDiff` on device addresses,
  and atomic operations on floats. Two are accepted and wrong: an input attachment reads the texel at
  its offset instead of the one of the pixel, and a texel buffer reads whatever texture the bindings
  give, because `IBindings` has no view of a buffer with a format. Specialization constants keep their
  defaults, because no interface gives them values. The remaining widths have their own entry:
  std.softgpu.016.
- Next: refuse input attachments and texel buffers, or give them a contract with the bindings. Prism
  uses neither.
- Done when: supported SPIR-V constructs have exact-answer tests and unsupported ones are reported
  clearly.

### std.softgpu.004 — Close the texture format and sampling gaps

- Tags: #feature #test #conformance #rendering #image
- Evidence: ASTC covers 4x4 LDR only, invalid blocks and non-LDR void extents return magenta,
  signed BC6H differs from one decoder on a small number of texels, and Dref gather has one fixture.
- Next: add other ASTC block sizes and HDR, compare signed BC6H with a second decoder, and test
  Dref gather directly.
- Done when: every advertised format and sampling mode has a reference test.

### std.softgpu.005 — Complete the raster state

- Tags: #feature #conformance #rendering
- Evidence: Raster has no dual-source blending, logic operations, `gl_PointCoord`, polygon modes
  other than fill, or line stippling and smoothing; depth bias assumes a 32-bit float attachment,
  and two- and eight-sample configurations have only a coverage-mask test.
- Next: add each missing state with a focused result test.
- Done when: supported raster state has exact-answer coverage and unsupported state is explicit.

### std.softgpu.006 — Make the interpreter and raster faster

- Tags: #optim #simd #rendering
- Evidence: the frames of `tests/cases/integration/cpuexplore.swg`, with the checks of the shaders off
  (`PRISM_CPU_UNCHECKED`), show what real shaders cost. Program counter samples (Linux, Release) give:
  - `Machine.exec` 45%, spread over its instructions: the largest part is the fetch and the jump, 7% of the
    whole, then `FMul` 3%, `Copy` 3%, `Select`, `FAdd`, `BrCond` and the buffer loads 2% each;
  - the moves of the phis 5% and the extended instructions 8%, without the math functions;
  - the sampling of images about a quarter, in a score of functions of 1 to 3% each: the plan of a
    cube sample, the read and the blend of texels, and the texture and the sampler, which each lane
    resolves again for each instruction (2 to 3%);
  - the rasterizer and the merger under 2%: only a workload of large or many triangles would show them.

  Two shaders make most of it: the prefilter of environment maps (`specular.frag`) and the trace of the
  probes (`probetrace.comp`). A checked run takes more than twice as long: `checkFlow`,
  `checkInstruction` and `checkExtInst` are 40% of it.
- Next: read four texels of a cube face or of an image in one decode, resolve the texture and the
  sampler of an instruction once for the lanes that share its descriptor, and decode pairs of
  instructions that often follow each other as one, such as `PtrMad` and `LoadB`. Profile a raster workload
  apart.
- Done when: each optimized workload has a repeatable before-and-after measurement and matching
  output.

### std.softgpu.007 — Check multiply-add behavior across configurations

- Tags: #test #validate #conformance #windows
- Evidence: `Core.Math.mulAdd` and compiler floating-point contraction are exercised in different
  configurations, but image and raster results have not been compared across them on Windows.
- Next: run the affected sampler and raster tests in Release and DevMode on Windows and compare
  their recorded outputs.
- Done when: results match or the exact configuration-dependent operation is documented and tested.

### std.softgpu.008 — Document and attribute the public API and test data

- Tags: #doc #api #build
- Evidence: every public declaration of `SoftGpu` has a comment. The block-decoder tables have
  third-party sources and licenses recorded only in fixture documentation.
- Next: regenerate module help, and add missing third-party notices.
- Done when: the public API audit passes and every fixture names its source and license.

### std.softgpu.009 — Make the module error text thread-safe

- Tags: #bug #robustness #concurrency
- Evidence: rejected SPIR-V text is kept in the global `g_rejection` in `src/device/cpu/softgpu/spirv/decoder.swg`.
  Concurrent parse failures can overwrite one another.
- Next: carry the message in the error value or guard it, then test concurrent rejected parses.
- Done when: concurrent failures return their own messages.

### std.softgpu.010 — Preserve screen-linear varyings through homogeneous clipping

- Tags: #bug #conformance #rendering
- Evidence: the clipper interpolates every varying with the
  homogeneous edge fraction. For two vertices with W equal
  to one and two, a clip intersection halfway in homogeneous
  coordinates lies two thirds of the way along the projected
  edge. A `noperspective` varying from zero to one gets 0.5
  there instead of 2/3.
- Next: pass the interpolation qualifiers to clipping and
  compare triangles and lines with unequal W to explicitly
  preclipped controls. Use the projected fraction for
  screen-linear varyings and retain flat provoking values.
- Done when: automatic clipping gives the same screen-linear,
  smooth and flat attributes as the appropriate controls.
- Related: std.softgpu.005

### std.softgpu.011 — Clamp window depth after interpolation

- Tags: #bug #conformance #rendering
- Evidence: depth clamp currently clamps triangle corner
  depths before interpolation and clamps again after bias.
  For depths −1, 0.5 and 0.5 at barycentric weights 0.25,
  0.375 and 0.375, clamping the corners gives 0.375.
  Interpolating first gives 0.125 and wins a depth test
  against a surface at 0.25.
- Next: compare overlapping triangles that straddle the near
  or far plane, including a depth-bias variant. Keep the
  original depths for interpolation and clamp after bias.
- Done when: the mixed-depth cases select the expected
  surface and the fully clamped test cases still match.
- Related: std.softgpu.005

### std.softgpu.016 — Execute 8, 16 and 64-bit types and subgroups

- Tags: #feature #test #validate #windows
- Evidence: integers of 8 and 16 bits, floats of 16 and 64 bits and every subgroup operation of
  Vulkan 1.3 run on Linux, with exact tests whose expected bits come from separate references. The
  same tests have not run on Windows. Still refused on these types: 16-bit inputs and outputs,
  explicit workgroup layouts of 8 and 16 bits, atomics on 8 and 16 bits, and a switch on 64 bits.
- Next: run `/softgpu/spirv.` on Windows. Add 16-bit inputs and outputs if a shader of Prism needs
  them. Leave tessellation and geometry refused until Prism needs them.
- Done when: the exact tests of each width and subgroup operation pass on Windows and Linux.
- Related: std.softgpu.001, std.softgpu.002

### std.softgpu.017 — Compare the interpreter with a second implementation

- Tags: #test #conformance
- Evidence: the bit-exact comparisons of GLSL compilers run both modules on `SoftGpu`, so an
  error of the interpreter itself is the same on both sides and stays unseen. The tests with exact
  answers cover chosen cases only.
- Next: generate small valid shaders (integer and float expressions, control flow, structs,
  arrays, packing, images), run each on `SoftGpu` and through a Vulkan driver, and compare. Require
  equal integers, and floats within the bounds the SPIR-V environment for Vulkan gives. Record the
  opcodes that no test executes.
- Done when: every supported opcode is executed by a test, a long random run has no unexplained
  difference, and each error found has a fixed test.

### std.softgpu.019 — Remove the remaining silent differences of the interpreter

- Tags: #bug #investigate #conformance
- Evidence: found by reading the code, not reproduced. `OpFRem` and `OpFMod` compute
  `x - y * trunc(x / y)` (`floor` for `OpFMod`), which is inexact for large quotients at every width.
  The execution modes that round 32-bit floats toward zero or flush their subnormals are ignored
  without a message. Aliased workgroup blocks (`WorkgroupMemoryExplicitLayout`) are accepted but do
  not share their bytes. The checked mode reports a conversion of a float outside the range of an
  8, 16 or 64-bit integer, but not of a 32-bit one.
- Next: write a module for each, then fix it or refuse it, and report the conversion in the checked
  mode if the shaders of Prism stay without a report.
- Done when: each case has an exact test, or a message that refuses it.
- Related: std.softgpu.002, std.softgpu.017

### std.softgpu.020 — Check the opt-in paths of the CPU device against Vulkan

- Tags: #test #validate #conformance #gpu
- Evidence: `CpuDeviceOptions.meshShaders` and `CpuDeviceOptions.rayQuery` are off by default, because
  the renderer takes other paths when a device reports them. Their pictures match the vertex path
  and the traversal in the shaders, both on the CPU. No Vulkan driver compared them: the front face
  of a ray query comes from the specification alone. Virtual shadow maps through the mesh stages
  have no comparison, `GL_EXT_ray_tracing_position_fetch` is refused, and mesh workgroups and the
  builds of acceleration structures run on one thread.
- Next: compare the traced and meshlet passes with a Vulkan driver, the orientation of faces first.
- Done when: both paths match a driver, or each difference is explained.
- Related: std.softgpu.017
