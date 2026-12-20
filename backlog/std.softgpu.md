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

- Evidence: the parser rejects ray queries, mesh and task stages, subgroup operations, `Float16`,
  `Int16` and `Int8`, `OpSpecConstantOp`, `OpPtrAccessChain`, physical storage buffers,
  `OpImageTexelPointer`, `InterpolateAt*`, the `MinLod` operand, cube arrays, 1D and rectangle
  images, and sparse images.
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

- Evidence: rejected SPIR-V text is kept in the global `g_rejection` in `src/spirv/decoder.swg`.
  Concurrent parse failures can overwrite one another.
- Next: carry the message in the error value or guard it, then test concurrent rejected parses.
- Done when: concurrent failures return their own messages.
