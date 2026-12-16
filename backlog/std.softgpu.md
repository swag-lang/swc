# `std/softgpu`

The `softgpu` module is a deterministic software GPU: a SPIR-V interpreter, a sampler, a
rasterizer and an output merger that give the same bits on every host. `Prism.CpuDevice` runs on
it so Prism can have image goldens. The design contract lives in
[docs/design/softgpu/README.md](../docs/design/softgpu/README.md).

### std.softgpu.001 — Run the `softgpu` tests on Windows

- Evidence: the recorded hashes in `det.hash`, `image.determinism` and the Raster CRC pin come
  from Linux. Whether Windows Release fuses multiply-add in the same places, folds the same
  decimal literals and gives the same `Swag.floor` and `Swag.sqrt` is not measured.
- Next: run the `softgpu` suite and `det.compiler` in Release on Windows and compare every
  recorded constant.
- Done when: every constant matches, or each difference is explained and removed.
- Related: std.prism.008, compiler.optimization.166

### std.softgpu.002 — Support the SPIR-V features Prism does not use on the CPU yet

- Evidence: the parser rejects ray queries (three Prism compute shaders), mesh and task stages,
  subgroup operations, `Float16`, `Int16` and `Int8`, `OpSpecConstantOp`, `OpPtrAccessChain`,
  physical storage buffers, `OpImageTexelPointer`, `InterpolateAt*`, the `MinLod` operand, cube
  arrays, 1D and rectangle images and sparse images. The CPU device reports `rayQuery` and
  `meshShaders` as false.
- Next: start with the ray-query shaders, which need a deterministic acceleration structure, and
  keep every other opcode behind a Prism shader that uses it.
- Done when: the CPU device reports the same features as the Vulkan device, or each gap is
  documented as a deliberate limit.
- Related: std.prism.087

### std.softgpu.003 — Exercise the 64-bit alpha and visibility shaders from Prism sources

- Evidence: the 64-bit paths of the alpha-capture, alpha-resolve and visibility-raster shaders sit
  behind `PASS_ALPHA_CAPTURE` and other macros that no dumped permutation defined, so only
  synthetic `int64` fixtures cover them.
- Next: dump those permutations with the 64-bit device features set, parse and run them, and compare
  with numpy references.
- Done when: transparency modes that use them render on the CPU device with a golden.
- Related: std.prism.087

### std.softgpu.004 — Close the texture format and sampling gaps

- Evidence: ASTC covers 4x4 LDR only, with invalid blocks and non-LDR void extents returning
  magenta where astcenc returns NaN. Anisotropic filtering is a fixed algorithm written for this
  module, not a GPU's. Signed BC6H disagrees with Pillow on under 0.5% of texels, believed to be a
  Pillow defect. Dref gather is covered by one fixture.
- Next: add the other ASTC block sizes and HDR, check signed BC6H against a second decoder, and
  test Dref gather directly.
- Done when: every format Prism can load decodes with a reference from a second implementation.

### std.softgpu.005 — Complete the raster state

- Evidence: Raster has no dual-source blending, logic operations, `gl_PointCoord`, polygon modes
  other than fill, or line stippling and smoothing, its depth bias assumes a 32-bit float
  attachment, and two and eight samples only have a coverage-mask test.
- Next: add each feature the first Prism pipeline that needs it, with an exact-answer test.
- Done when: the Raster state covers `Prism.PipelineDesc` and the debug draw modes.

### std.softgpu.006 — Make the interpreter and raster faster without changing a bit

- Evidence: the interpreter runs about 155 million instructions per second in Release, and image
  operations look up the texture and sampler through `IBindings` on every instruction. A frame with
  global illumination takes one to two seconds at 96 by 96, the first frame of a renderer takes 8 to
  14 seconds, and the complete Prism golden pass takes tens of minutes.
- Next: profile the hot opcodes, cache resolved resources per invocation, and split tiles and
  workgroups across threads with a sequential merge whose result equals the sequential one.
- Done when: the Prism golden pass takes half the time and every golden is unchanged.
- Related: std.prism.091

### std.softgpu.007 — Find the multiply-add the Release fusion still reaches

- Evidence: a Release and a DevMode build differ by one level on one pixel of the 4x MSAA golden
  and by 84 edge pixels of the debug text golden, while one-sample renders and the CPU-side text
  records match. Some expression outside `Swag.mulAdd` depends on fusion. Goldens are
  Release-only, so this does not fail a test, but it names a place where the result depends on the
  compiler.
- Next: bisect the MSAA resolve path (`sceneresolve.frag`, `Raster.resolveColor`, the texel
  encoders) and the glyph-atlas path by comparing intermediate textures between the two builds.
- Done when: both configurations give identical bytes, or the expression and its reason are
  recorded in the source.
- Related: compiler.optimization.166, std.prism.090

### std.softgpu.008 — Document and attribute the public API and its test data

- Evidence: `swc doc` and the public-API audit were not run on the module, several public
  declarations have summary comments only, and the design contract still lives under `docs/design`.
  The block-decoder tables were produced with Pillow, texture2ddecoder and astc-encoder-py, and
  `tests/fixtures/image/README.md` is the only record of their sources and licenses.
- Next: complete the doc comments, generate `bin/help` through `python tools/tool.py docs`, add the
  third-party notices to `bin/THIRDPARTY.md`, and move the contract into the module help.
- Done when: the audit passes and every fixture names its source and license.

### std.softgpu.009 — Make the module error text thread-safe

- Evidence: the decoder keeps the text of a rejected module in the global `g_rejection` in
  `src/spirv/decoder.swg`, because the runtime does not copy dynamic error messages safely. It is
  not thread-local, so two parse failures at once can race.
- Next: carry the message in the error value or guard it, and add a test that parses rejected
  modules from several threads.
- Done when: concurrent rejected parses return their own messages.

### std.softgpu.010 — Stop `halfToFloat` from overflowing under the DevMode safety checks

- Evidence: `python tools/tool.py std test softgpu -bc devmode` fails `image.compressed.astc.swg:6083`
  with a runtime panic "integer overflow" at `src/image/packing.swg:21`, where `halfToFloat`
  computes `magnitudeBits - 0x400 < 0x7800` and relies on the unsigned subtraction wrapping. The
  Release program configuration has the check off and passes.
- Next: write the range test as a wrapping subtraction, or as two comparisons.
- Done when: the whole module passes with `-bc devmode`.
