# `Prism.SoftGpu`

`SoftGpu` lives in `std/prism`, under `src/device/cpu/softgpu/` (it began as the `std/softgpu`
module and was merged into Prism, whose software device is its only client). It is a CPU SPIR-V interpreter, image sampler, rasterizer and output merger. Its
math operations use `Core.Math`. The module design lives in
[docs/design/softgpu/README.md](../docs/design/softgpu/README.md).

### std.softgpu.001 — Run the module tests on Windows

- Evidence: texture, raster and SPIR-V outputs have only been validated on Linux.
- Next: run the SoftGpu tests of Prism (`tests/cases/functional/softgpu/`) in Release on Windows and compare its recorded outputs.
- Done when: every result matches or a configuration-specific difference is explained and fixed.
- Related: compiler.optimization.166

### std.softgpu.002 — Support the remaining SPIR-V features

- Evidence: the parser rejects `OpSpecConstantOp`, `OpPtrAccessChain`, physical storage buffers,
  `OpImageTexelPointer`, `InterpolateAt*`, helper invocation queries, the `MinLod` operand, cube
  arrays, 1D and rectangle images, and sparse images. The larger features have their own entries:
  std.softgpu.013 to std.softgpu.017.
- Next: choose the smallest feature with a concrete test shader and implement its SPIR-V contract.
- Done when: supported SPIR-V constructs have exact-answer tests and unsupported ones are reported
  clearly.

### std.softgpu.004 — Close the texture format and sampling gaps

- Evidence: ASTC covers 4x4 LDR only, invalid blocks and non-LDR void extents return magenta,
  signed BC6H differs from one decoder on a small number of texels, and Dref gather has one fixture.
- Next: add other ASTC block sizes and HDR, compare signed BC6H with a second decoder, and test
  Dref gather directly.
- Done when: every advertised format and sampling mode has a reference test.

### std.softgpu.005 — Complete the raster state

- Evidence: Raster has no dual-source blending, logic operations, `gl_PointCoord`, polygon modes
  other than fill, or line stippling and smoothing; depth bias assumes a 32-bit float attachment,
  and two- and eight-sample configurations have only a coverage-mask test.
- Next: add each missing state with a focused result test.
- Done when: supported raster state has exact-answer coverage and unsupported state is explicit.

### std.softgpu.006 — Make the interpreter and raster faster

- Evidence: the interpreter benchmark measures instruction throughput, while image operations
  resolve texture and sampler bindings for each instruction. Larger raster workloads have not been
  profiled independently.
- Next: profile representative image, interpreter and raster workloads; optimize a measured hot path
  without changing its test results.
- Done when: each optimized workload has a repeatable before-and-after measurement and matching
  output.

### std.softgpu.007 — Check multiply-add behavior across configurations

- Evidence: `Core.Math.mulAdd` and compiler floating-point contraction are exercised in different
  configurations, but image and raster results have not been compared across them on Windows.
- Next: run the affected sampler and raster tests in Release and DevMode on Windows and compare
  their recorded outputs.
- Done when: results match or the exact configuration-dependent operation is documented and tested.

### std.softgpu.008 — Document and attribute the public API and test data

- Evidence: the public API audit is incomplete, some declarations have only brief comments, and the
  block-decoder tables have third-party sources and licenses recorded only in fixture documentation.
- Next: complete API comments, regenerate module help, and add missing third-party notices.
- Done when: the public API audit passes and every fixture names its source and license.

### std.softgpu.009 — Make the module error text thread-safe

- Evidence: rejected SPIR-V text is kept in the global `g_rejection` in `src/device/cpu/softgpu/spirv/decoder.swg`.
  Concurrent parse failures can overwrite one another.
- Next: carry the message in the error value or guard it, then test concurrent rejected parses.
- Done when: concurrent failures return their own messages.

### std.softgpu.010 — Preserve screen-linear varyings through homogeneous clipping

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

### std.softgpu.012 — Report undefined behavior in shaders

- Evidence: the interpreter gives every undefined operation a quiet, repeatable result: a
  division by zero gives 0 and unset variables start at zero. Such a shader passes here and can
  misbehave on a GPU. Comparing the GLSL compiler with its reference met several: indices
  outside constant arrays, unset variables, and divisions moved above the test guarding them.
- Next: add a checked mode that reports the operation, the shader line when `OpLine` gives it,
  and the invocation: dynamic indices out of bounds, integer division by zero, shifts by the
  width or more, math functions outside their domain, implicit derivatives a quad does not
  fully reach, and results that change with the contents of unset variables. Turn it on in
  Prism's tests, where a report fails the test, and keep the unchecked path at its speed.
- Done when: each kind has a test that is reported and a guarded one that is not, the renderer's
  own shaders run without a report, and the unchecked benchmark is unchanged.
- Related: std.softgpu.002, std.softgpu.006

### std.softgpu.013 — Execute fragment shaders that read `gl_PrimitiveID`

- Evidence: of 740 shaders that Prism's tests compile, 65 are refused. 19 of them are the
  fragment shaders of the visibility buffer, refused only because `gl_PrimitiveID` declares the
  `Geometry` capability, which the parser rejects whole.
- Next: accept the capability on a fragment stage, give `PrimitiveId` from the rasterizer, and
  keep refusing the geometry stage itself with a clear message. Do the same for `Layer` and
  `ViewportIndex`.
- Done when: the visibility shaders run on the software device, and tests check the identifier
  for lists, strips, instances and clipped triangles.
- Related: std.softgpu.002

### std.softgpu.014 — Execute mesh and task shaders

- Evidence: 14 mesh and 15 task shaders of the same 740 are refused, so no CPU test checks what
  they emit. Only `spirv-val` and the Vulkan tests cover them.
- Next: run a task workgroup with its payload and `OpEmitMeshTasksEXT`, then a mesh workgroup
  with its output arrays and `OpSetMeshOutputsEXT`, and hand the result to the rasterizer.
- Done when: the meshlet shaders of the renderer run, and their picture is the one of the vertex
  path for the same geometry.
- Related: std.softgpu.013

### std.softgpu.015 — Execute ray queries

- Evidence: 17 shaders of the same 740 use `GL_EXT_ray_query` (15 compute, 1 vertex and 1
  fragment). The CPU device reports `rayQuery=false`, so the traced shadows, occlusion and
  reflections have no deterministic reference.
- Next: bind acceleration structures to a CPU one, and implement initialize, proceed, confirm,
  terminate and the intersection getters. Look first at the ray code Prism already has on the
  CPU.
- Done when: hits, misses, any-hit candidates, masks, culling flags and instance transforms have
  exact tests, and the traced passes have CPU goldens.
- Related: std.softgpu.002

### std.softgpu.016 — Execute 8, 16 and 64-bit types and subgroups

- Evidence: a language suite of 234 valid shaders has 78 that are refused. 21 of them need
  `Float64`, about 17 need 8 or 16-bit types, and most of the `Float64` ones are subgroup tests
  that use every type at once. 14 more need the tessellation or geometry stages.
- Next: add the integer widths, then `Float16` with one defined rounding, then `Float64`.
  Define a fixed subgroup size and implement the vote, ballot, arithmetic, shuffle and quad
  operations on it. Leave tessellation and geometry refused until Prism needs them.
- Done when: each width and subgroup operation has exact tests with the same bits on Windows and
  Linux.
- Related: std.softgpu.001, std.softgpu.002

### std.softgpu.017 — Compare the interpreter with a second implementation

- Evidence: the bit-exact comparisons of GLSL compilers run both modules on `SoftGpu`, so an
  error of the interpreter itself is the same on both sides and stays unseen. The tests with exact
  answers cover chosen cases only.
- Next: generate small valid shaders (integer and float expressions, control flow, structs,
  arrays, packing, images), run each on `SoftGpu` and through a Vulkan driver, and compare. Require
  equal integers, and floats within the bounds the SPIR-V environment for Vulkan gives. Record the
  opcodes that no test executes.
- Done when: every supported opcode is executed by a test, a long random run has no unexplained
  difference, and each error found has a fixed test.
- Related: std.softgpu.012

### std.softgpu.018 — Stop copying the whole invocation memory for every pixel

- Evidence: `Machine.start` (`softgpu/spirv/machine.swg`) copies all of `Module.template` into each lane. The
  template holds the constants and the initial values, but also every slot the decoder reserved for a result.
  Most copies seen while rendering `tests/cases/integration/cpuexplore.swg` in Prism were of 91,080 bytes, and
  `Machine.start` took 6 to 7% of the processor time in program counter samples (Linux, Release). The
  copy also pushes other data out of the first-level cache, a cost these samples do not show.
- Rest of the same profile, as shares of the processor time: `Machine.exec` itself 31 to 35%, all of
  `Memory.copy` 9 to 17% with the template copy included, `execExtInst` itself 6 to 11%, the conversion of
  half floats 1 to 4%, the math functions 1 to 3.5%.
- Method: sample the program counters of the unmodified test executable from outside. Shared atomic counters
  added to the interpreter slowed the frame and overstated the extended instructions.
- Next: let the decoder record the ranges a run must find reset, which are the initialized variables and the
  variables read before they are written. Copy the full template only when the lane last ran another module,
  and those ranges otherwise. Check that nothing writes to a constant slot, then compare the frame times.
- Done when: a pixel start costs in proportion to its variables, the goldens keep their bits, and the gain
  is measured.
- Related: std.softgpu.017
