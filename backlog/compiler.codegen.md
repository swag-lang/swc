# Compiler Code Generation Backlog

This file owns lowering, ABI handling, the Micro backend, register allocation, instruction selection, and emitted-code shape. Program transformations belong in [compiler.optimization.md](compiler.optimization.md); compilation speed and workspace orchestration belong in [compiler.build.md](compiler.build.md).

### compiler.codegen.001 — Reduce the PDF spill-slot regression to a standalone language test

- Evidence: `sinkFrameStoreIntoBranchTarget` once compared raw stack displacements across
  outgoing-call stack adjustments and erased a live spill store in `Pdf.parseContent`.
  Comparing entry-relative addresses fixed it, and the C++ Micro test
  `PostRAPeephole_SpillStoreSinkingTracksStackDepth` fails without that fix. No source under
  `bin/unittests` does: Core-only and two-loop reductions change register allocation and no
  longer place the two loops' spills at the conflicting adjusted displacements.
- Next: reduce the interacting loops and their register pressure while checking the pre-fix
  post-allocation instruction stream, then keep a native suite case that fails without the
  fix.
- Done when: `bin/unittests/native` reproduces this stack-depth aliasing independently of
  GUI, alongside the existing C++ regression and PDF consumer tests.

### compiler.codegen.002 — WebP's macroblock reconstruction takes seconds to generate and holds back `pixel`

- Evidence: in 16-worker DevMode `gui` rebuilds, the longest code-generation job is one WebP
  function, `Pixel.Webp.decodeLossy` or `Pixel.Webp.vp8Reconstruct` depending on the run, 3–8 s in
  one slice. The `pixel` module's first code-generation round lasts exactly that long: the round is
  bounded by one job, not by when it starts. Per-pass timing on `decodeLossy` (DevMode, six
  workers) spreads about 4 s over the whole pipeline — register allocation 0.8–0.9 s in one run,
  branch-simplify 0.7 s, instcombine 0.5 s, const-fold 0.5 s, copy-elim 0.4 s, most pre-RA passes
  running eight or nine times — so no single pass misbehaves; the function is simply enormous.
  `vp8ReconstructMacroblock` runs two 4×4 loops that call `vp8Predict4` and `vp8InverseDct4`;
  single-call auto-inlining (`K_AUTO_INLINE_LAST_CALL_COST`, 4 096 tokens per callee, no cap on
  the caller's growth) folds the whole chain into its caller, and unrolling then repeats it sixteen
  times. Code generation now enqueues functions largest first, estimated from their own size plus
  what semantic analysis inlined into them, which removes late starts but not this length.
- Next: bound the growth a caller may receive from last-call auto-inlining and from unrolling
  loops whose bodies contain inlined calls, then compare WebP decoding speed and `pixel` build time
  before and after with the same existing WebP test images and isolated caches.
- Done when: no single function's code generation in `bin/std` takes more than a tenth of its
  module's wall time at 16 workers, without a measurable loss in WebP decoding speed.
- Related: compiler.build.069

### compiler.codegen.005 — Keep hot SIMD values out of the frame

- Evidence: `Video.H264.mcChroma`, `Hevc.Decoder.filterLumaEdge`, and `Hevc.Decoder.interpolateLuma` have had frame traffic in their hot loops. Previous measurements predate the split allocator and are no longer a current baseline.
- Landed: an aligned pair of 128-bit reads can consume a private 256-bit value
  from registers after a single store. The rewrite checks straight-line order,
  overlapping accesses and address escape. In the experimental AVX2 JPEG reducer,
  three MCU functions lose 24 vector stack references. On the same reducer,
  13 paired runs on the d0e931be35 compiler base reduce 4K CPU time by 3.2% for
  4:2:0 and 8.8% for 4:2:2 at Q80. The 960 controlled packets are byte-identical.
- Next: dump the current Release functions and measure per-segment time. Attribute each remaining spill to register pressure or a missed allocation/hoist opportunity before changing the backend.
- Done when: current evidence identifies a profitable change with byte-exact decoder output, or shows the remaining frame traffic is necessary and the entry is removed.

### compiler.codegen.006 — Extend carried-slot promotion beyond private 64-bit spills

- Current boundary: post-allocation promotion caches private 64-bit spills across eligible loops,
  including call and shared-exit cases when entry seeding, clobber handling, and write-back are
  proven. Mixed-width and source-object slots remain outside the rule.
- Evidence: retained codec rewrites show fewer hot-loop frame operations without extra pushes;
  detailed per-function diffs and correctness results are in the linked generated-code reports in
  Git history. No runtime speedup has been established.
- Next: inspect hot source-object slots and mixed-width spills. Any extension must prove reuse on
  each call-delimited path and account for aliases, exits, and write-back.
- Done when: current codec dumps identify and resolve the remaining promotion boundary with
  aliasing, exit-path, and reference-frame coverage; do not repeat the completed private 64-bit
  multi-access rewrite.
- Related: std.video.005, compiler.codegen.005, compiler.optimization.020.

### compiler.codegen.007 — Improve spill choices after register and memory promotion

- Evidence: after removing the permanent integer legalization reserve,
  `Slice.parsePlaneResidualCabac` gained one memory operation and
  `Slice.parsePlaneResidualCavlc` gained six plus thirteen instructions.
  The full register pool remains available.
- Additional case: promoting whole-copied locals with scalar lane reads removes
  frame traffic in ChaCha and H.264. A promoted string's pointer and length can live
  across several integer multiplications and earn spills that its old aggregate copy avoided.
- Next: inspect splitting and rematerialization around implicit multiply claims in an existing
  consumer. Compare the two H.264 functions' interval choices.
  Preserve the extra register and legal packed promotion while correcting these
  local allocation costs. No elapsed-time regression is inferred.
- Done when: these local increases are removed or explained by a necessary tradeoff.

### compiler.codegen.008 — Defer callee-saved XMM traffic past an early exit

- Evidence: MSVC can delay callee-saved XMM spills until a function passes its early guard.
  Swag's native and JIT unwind interfaces currently publish
  one range per function/allocation, so delayed saves cannot yet describe every path correctly.
  The save slots must remain in the entry frame and each return path needs the matching unwind state.
- Next: represent chained unwind ranges in `MachineCode`, emit them from the final instruction
  stream, and publish all ranges in native `.pdata` and the JIT function table. Then delay only saves
  for registers first defined below the guard. Cover both arms, nested calls, and exceptional unwind
  in native and JIT output. Compare the early and late paths with MSVC.
- Done when: the short path skips unused saves and restores without adding spill traffic to the hit
  path, and unwind and ABI checks pass; otherwise keep the current eager save plan.

### compiler.codegen.009 — General value-web normalization still extends live ranges too far

- Intent: give independent def-use webs separate virtual registers so LICM, value numbering
  and memory forwarding can distinguish computations that lowering gave the same name.
  Live phi joins and destructive updates must retain a common name. Dead phi cycles must not
  glue otherwise independent values together.
- Existing boundary: the unroller already renames independent temporaries in straight-line
  copies, but leaves carried values and bodies with internal labels unchanged. A flattened
  nested loop can therefore still contain independent values sharing a register.
- Evidence: reconstructing value groups from SSA phi nodes and read-modify-write operations
  lengthened live ranges and increased frame traffic in floating-point code. Splitting a reused
  register at a specific store-to-load use enabled forwarding with a smaller change to liveness.
- Next: attribute the extra floating interference and improve residency before expanding
  eligibility beyond a concrete store-to-load forwarding opportunity. Recheck deblocking
  and another floating-point consumer under any broader rule, including instruction counts
  and frame traffic.
- Done when: independent webs expose the intended hoisting and forwarding without
  worsening the affected hot paths through additional transfers or spill traffic.
- Related: compiler.codegen.006.

### compiler.codegen.010 — Retain one floating zero across unrolled arms

- Evidence: a zero can serve several consecutive floating-point comparisons, as in MSVC
  output. Swag can clear the same register again in each unrolled arm. The unroller renames
  private temporaries in straight-line bodies. When internal labels keep the same virtual
  register in several arms, the value may be overwritten before its next comparison.
  Straight-line value numbering and simple per-arm renaming left those clears in place.
- Next: inspect a control-flow-aware way to split a private zero definition across cloned
  arms. A candidate should retain a single zero only where that saves executed clears
  without adding copies, spills, or saved registers. Compare an unrelated unrolled floating
  loop and a case with intervening calls before changing general value numbering or
  allocation.
- Done when: repeated clears disappear in unrolled floating-point arms without spills,
  an unrelated case improves under the same rule, and native/JIT behavior remains correct.

### compiler.codegen.011 — Retain the probe mask without increasing spills

- Evidence: a post-allocation rule (`PostRALoopHoist`) moves a folded bitwise memory operand
  into an idle, already saved register when the base is stable, the loop has no memory
  writes and only `ReadOnly` direct calls. A collision step can keep its mask across
  `memcmp` when the entry and repeated reads have a common base. Establishing the base
  equivalence across different address expressions remains open. On collision-free input,
  keeping the mask in a register can add entry work with zero repeated reads saved.
- Rejected: indiscriminately hoisting invariant fields across read-only calls and inlining
  map initialization only to expose the mask constant. Both approaches added spills,
  frame reloads or jumps.
- Next: find a real map lookup where retaining the mask across a read-only comparison can
  remove a repeated load. Inspect dependencies, register and frame traffic, and emitted
  layout against a preserved compiler. Include collision-free queries as a control.
- Done when: a general rule improves executed probe work in a representative map lookup
  without increasing spill traffic, or evidence rules out the remaining opportunity.

### compiler.codegen.012 — Reuse one relocation base for indexed constant arrays

- Evidence: MSVC can materialize `__ImageBase` once and read several immutable arrays
  through indexed operands. Swag's `LoadRegPtrReloc` materializes a separate pointer for
  each allocation. Sharing a base would remove repeated address work where the target's
  relocation model can describe the indexed displacement.
- A post-allocation rewrite that keeps the first array pointer and adds source-address differences to later loads is invalid for native artifacts: `NativeRDataCollector` emits only reachable allocations and may compact the gaps between them. JIT constants are resolved from shard and offset at patch time. Each indexed consumer therefore needs a relocation relative to a reusable segment or image base, or an equivalent layout contract that survives both backends. The existing emitter binds only RIP-relative scalar accesses, not indexed displacements.
- The native linker already understands `IMAGE_REL_AMD64_ADDR32NB` as an image-relative `Rva32` relocation, but code emission has no base-relative indexed relocation form, and the internal linker does not expose `__ImageBase` as a code symbol. The JIT's 2 GiB proximity arena can host code and constant shards together; its exhaustion fallback needs an explicit range or copy strategy for any base-relative displacement. An intervening call can clobber a transient base register. Keeping the base across the call requires an allocation and callee-save decision.
- Folding a scalar indexed load into each floating operation is not an independent instruction saving here. A load and three-register AVX operation take two instructions, as do a copy and a destructive memory-form SSE operation. The existing post-RA fold requires the destination to hold the left operand because the memory-form SSE instruction overwrites it. Adding a copy to force that fold would leave the instruction count unchanged and add a copy dependency.
- Next: design and validate a relocation-aware indexed displacement against one reusable base in JIT and native output. Compare a current indexed-table consumer with MSVC. Include arrays in different allocations and shards, a library artifact, and an address that cannot share the base. Account for register lifetime across the intervening call and JIT arena exhaustion before selecting the base.
- Done when: indexed reads of separate immutable arrays reuse one base without relying on source allocation spacing, pass JIT/native relocation checks, and eliminate repeated base materialization without extra spills.

### compiler.codegen.015 — Finish the AVX boundary cost and caller-state audit

- Evidence: native, JIT, foreign-return and callback dirty-AVX-state probes match
  clean-state results and performance after the boundary fix. The compiler cost of the
  boundary handling remains unmeasured. Only the fused zero-store and carry-less helpers
  end with `vzeroupper`; typed 256-bit values and the vectorized float row update
  (compiler.optimization.138) return to their callers with dirty upper halves.
- Swag code itself pays nothing for a dirty upper state: the x64 encoder emits every scalar
  and packed float operation in VEX form (two-operand Micro operations included, by design).
  The Release `bench` image contains no legacy-SSE float instruction (0 `addsd`/`movaps`/
  `pxor`-class forms against about 7,000 VEX ones). Its 46 `vzeroupper` all follow wide
  zero stores. A linear scan finds three functions that reach `ret` after a YMM write with no
  `vzeroupper`, and foreign calls such as the `powf` import are not preceded by one.
- Measured cost on this machine (Granite Rapids, family 6 model 173, glibc 2.39, `chrt -f 50`,
  min of 5 runs, three rounds; model in C with inline assembly): a function that writes a
  YMM register and returns without `vzeroupper`, then one non-VEX SSE instruction, costs
  108 to 135 ns per occurrence (about 300 to 400 cycles), against 0.8 to 1.6 ns with
  `vzeroupper` before the return. 64 legacy instructions cost the same as one, and a 2M
  iteration legacy-SSE loop entered once in the dirty state runs at clean speed (ratio 1.00
  over the `movaps`+`mulps` and `addsd`-chain kernels). This core therefore behaves like the
  pre-Skylake state-transition model with a very large transition, not like the Skylake/Ice
  Lake per-instruction blend and false dependency. The `vzeroupper` itself is within noise
  (under 0.5 ns). A dirty return followed by glibc `sin`, `log` or `fmod` costs +120 to
  +150 ns per call (about 15 to 30 times the 4 to 9 ns clean call), `exp` and `powf`
  +220 to +283 ns. glibc `memcpy` and `strlen` show no penalty: their selected AVX2/EVEX
  variants are VEX-only and end with `vzeroupper`, which also cleans the state for later code.
  Exposed paths are foreign imports compiled for baseline x86-64 (libm, most C libraries),
  host or C code calling a Swag callback that returned dirty, and gcc-compiled code inlining
  SSE copies. Skylake-client to Ice Lake cores instead pay a blend uop and a false dependency
  on every legacy-SSE write while dirty; Haswell/Broadwell pay about 70 cycles per transition;
  AMD Zen does not penalize mixing. The penalty does not apply to Swag-to-Swag calls.
- Recommendation: do as gcc and clang do. Emit `vzeroupper` before `ret` and before every call
  whose callee is not known to be VEX-only Swag code (foreign imports, function pointers,
  lambdas or interfaces that may reach C), on any path where a 256-bit or 512-bit register
  write may still be live in the upper state. A per-function flag set when lowering any B256
  or B512 vector operation is enough for a first version: insert it in the epilogue and in
  foreign-call lowering of those functions only, so 128-bit-only code is unchanged. A forward
  "upper may be dirty" dataflow over the Micro CFG can later drop it where a previous
  `vzeroupper` already cleaned the path. Exported functions and callbacks must always clean
  before returning, since their callers are compiled by other toolchains.
- Next: implement the function-level epilogue and foreign-call `vzeroupper` for functions using
  256-bit or 512-bit operations. Verify the three dirty-return functions in `bench` and the
  matmul row update, and time a loop that alternates a 256-bit Swag function and a libm call.
  Check compile time and memory for the boundary analysis on an existing consumer
  with foreign calls.
- Done when: no Swag function reaches `ret` or a non-Swag call with a dirty upper state, the
  alternating loop matches the clean-state time, and compiler cost is assessed.
- Related: compiler.optimization.121, platform.portability.103.

### compiler.codegen.016 — Drop overwritten defaults in returned locals

- Evidence: a defaulted local built in the caller's return storage can clear every byte before
  the succeeding field assignments fill it. Frame dead-store elimination does not prove that
  the same hidden return pointer stays unread. Fully specified scalar literals already skip
  their pure zero fill when disjoint field stores cover the return slot.
- Next: prove which ranges are overwritten before any load, call, or escape of the return
  pointer. Preserve bytes for incomplete writes, padding, overlapped fields, and dynamic or
  lifecycle initialization. Include the existing native Scope video test after rebuilding its
  dependencies.
- Done when: a local of the return type filled field by field writes each byte of its return
  slot once, and partial and observable initialization cases preserve their behavior.

### compiler.codegen.017 — Reduce reflection metadata and absolute-pointer relocations in native images

- Evidence: a Release Swag Capture image contains 132,370 distinct base-relocation sites;
  110,541 are attributed to runtime reflection metadata. Live type descriptors retain their
  complete reflection closure even where runtime code only needs identity or dispatch.
- Next: trace reflection demand from retained code through constants and imported functions.
  Discard undemanded metadata edges before extracting their allocation and callback closures,
  then attribute the remaining roots before considering graph interning or a runtime ABI change.
- Done when: only demanded reflection metadata survives across module and executable boundaries,
  substantially reducing metadata and relocation size while preserving type identity, reflection,
  serialization, dynamic dispatch, lifecycle callbacks, rebased loading, and native/JIT behavior.
  Measure compiler CPU time and memory as well as image size.

### compiler.codegen.018 — Measure the runtime-symbol opt-out on Windows executables

- Evidence: `--no-runtime-symbols` omits the `.swagdbg` runtime stack table independently of native
  debugger information. ELF executable checks cover clean and incremental switches, file sizes
  and panic output. A Release PE size comparison remains unmeasured; a Linux cross-target attempt
  stopped at unresolved `TlsSetValue` without Windows API link inputs.
- Next: build the same Release executable with and without the flag on a Windows link host, compare
  file and `.swagdbg` sizes, then check default stack frames after incremental switches in both
  directions.
- Done when: the opt-out is measured on a Release PE as well as ELF, while the default retains runtime
  frames.

### compiler.codegen.019 — 256-bit vectors are not expressible

- Next: extend the type constructor to 32-byte geometry (`#simd [32] u8`, `#simd [8] f32`) gated
  on AVX2, with YMM registers, 32-byte spills/constants/alignment, operators, intrinsics, arguments,
  returns, type information, cross-module exports, and matching `Math.Simd` aliases.
- Done when: every supported 32-byte shape compiles and runs, crosses a module boundary, and
  128-bit code generation remains byte-identical when the wider path is not selected.
- Related: platform.portability.103, compiler.codegen.023.

### compiler.codegen.020 — 512-bit vectors and AVX-512 masks have no representation

- Next: add 64-byte `#simd` shapes, ZMM register allocation, and explicit predicate-mask values
  for AVX-512 targets without making AVX-512 a baseline requirement.
- Done when: arithmetic, comparison, masked load/store, calls, spills, constants, reflection,
  and cross-module use work behind feature gating, with the x86-64-v3 baseline selected on
  supported machines that lack the optional feature.
- Related: platform.portability.103, compiler.codegen.019, std.core.043, std.core.044.

### compiler.codegen.021 — Packed integer division and modulo have no portable lowering

- Next: define integer lane division/remainder semantics and implement constant-divisor strength
  reduction plus a profitable target-independent sequence or explicit fallback, instead of treating
  the absence of one machine instruction as a permanent operator restriction.
- Done when: signed/unsigned lanes, zero divisors, `Min / -1`, constant and variable divisors,
  constant folding, and runtime execution have one documented contract and the cost model declines
  transformations that would lose to scalar code.
- Related: std.core.050, std.pixel.040, std.pixel.042.

### compiler.codegen.022 — Dot products have no VNNI form

- Next: select the VNNI dot-product instructions where the host has them. Unsigned and signed
  byte SAD (`psadbw`), the 16-bit pairwise product (`pmaddwd`) and the unsigned/signed byte
  product (`pmaddubsw`) are the baseline forms and are already selected.
- Done when: a VNNI accumulation is chosen on a host that reports the feature, the baseline
  sequence still runs everywhere else, and both answer the same on the differential tests.
- Related: platform.portability.103, compiler.codegen.023, std.pixel.041, std.pixel.image.054, std.pixel.image.055.

### compiler.codegen.023 — Packed code generation misses idiomatic hardware forms

- Intent: complete dynamic lane insertion and extraction and prove the remaining 64-bit lane constructions.
  Immediate lane shuffles, horizontal reductions and SAD already lower through dedicated
  operations. Under `backend.math.fma` (on in `release`), a post-RA peephole contracts eligible
  scalar and packed product accumulations when the product is otherwise dead in every lane;
  packed contraction also requires `backend.math.noNaN`. Explicit scalar and vector `Swag.mulAdd`
  preserve separate multiply and add rounding, including when contraction is enabled.
- Evidence: a constant lane read of a register-resident vector never touches the frame. A 32- or
  64-bit lane is a `movd`/`movq`, through one `pshufd` past lane zero; an 8- or 16-bit lane slides
  down by bytes (`psrldq`) and leaves through the same move, extended from its own width. A
  constant lane written into a vector local is one `vpinsrb`/`vpinsrw`/`vpinsrd` where it was a
  sixteen-byte spill, a narrow store and a wide reload stalled behind it.
  `bin/unittests/native/simd/lanes.swg` covers signed and unsigned narrow reads and all four
  insertion widths, including `vpinsrq` when a whole stored vector is updated. A trial that also
  built vectors from two qword stores changed H.264 output; those stores can form slices and other
  scalar aggregates, so that broader rewrite is not retained without a stronger proof. Every
  dynamic index still goes through the frame: `v[i]` spills the vector and reads `[rsp + i * 4]`,
  `v[i] = x` spills, stores the lane and reloads sixteen bytes.
- Next: isolate the two-qword aggregate failure and prove its alias and lifetime conditions;
  lower a dynamic lane read through a byte shuffle with a computed control where that beats the
  spill, preserving the explicit `mulAdd` rounding contract.
- Done when: encoder tests and `PrintMicro` show each idiom on a representative standard-module
  kernel and end-to-end benchmarks show no regression on the fallback target.
- Related: compiler.codegen.022.

### compiler.codegen.024 — Branching calls repeat stack adjustments in the loop

- Evidence: 22 pinned Release round-robin runs on an AMD EPYC 9V74, with matching checksums,
  using the compiler built from `cb20064d3351d04241b39485f92f3bccd8c3764f`, put the six-u64
  Swag call loop at 17.94 ms versus GCC 14.2 at 14.89 ms, Rust 1.100.1 at 15.09 ms, and Go
  1.27.4 at 15.94 ms. A second branch-heavy shape is 23.46 ms in Swag, 16.58 ms in GCC,
  17.34 ms in Rust, and 23.65 ms in Go. GCC uses `-O3 -march=native`, Rust
  `-C opt-level=3 -C target-cpu=native`, Go's default optimized build, and Swag Release O2 for
  x86-64. The final Micro output hoists the simple call's stack allocation out of its loop, but
  keeps one `sub/add rsp, 8` pair at each of the branch shape's two call sites. GCC's final
  caller has no stack adjustment around either call. A direct argument-register ABI change
  crashed during compilation and was reverted; preserve the current ABI while investigating.
- Next: find a production caller with a branch-selected call and measure how its outgoing stack
  area is built. Prototype hoisting only proven call-alignment adjustments while preserving
  outgoing stack argument slots; cover calls that do pass stack arguments as the counterexample.
- Done when: the call gap closes on independent source shapes without regressing the simple call,
  stack-passed arguments or ABI tests.

### compiler.codegen.025 — Isolate DNG forward-matrix corruption under caller pressure

- Evidence: `pixel`'s `image.raw.dng.linear.swg` Release test fails in the forward-matrix
  scaling path when nested dynamic indices update `Matrix3x3` fields; one or more coefficients
  can differ from their input by exactly 1.0, with the affected cells varying between runs.
  Logging around the loop makes the result stable, and explicit coefficient construction passes
  the focused and full `pixel` functional tests. The same loop in a standalone helper test passes,
  so a compiler defect is not yet confirmed; caller state or source-level lifetime may be involved.
- Next: reduce the DNG call context to a native compiler regression test, inspect its Micro and
  emitted code, and distinguish a backend miscompile from caller-state or lifetime corruption.
- Done when: a minimal compiler test reproduces and a backend fix passes, or a source-level cause
  disproves the compiler bug and this entry is removed.

### compiler.codegen.026 — Read the error flag on Linux without saving xmm registers

- Evidence: the Swag convention keeps xmm6 to xmm15, rsi and rdi nonvolatile on every target
  (`setupX64RegisterFile` in `CallConv.cpp`, for Windows unwinding), while System V clobbers
  them. A Swag-convention function on Linux that calls a C function therefore saves and restores
  ten xmm registers and pushes rsi and rdi, whether it uses them or not. `__tlsGetPtr` does so
  around `pthread_getspecific` (`--print-micro __tlsGetPtr`: 20 xmm moves, 3 pushes and 3 pops
  around an 18-instruction libc call), and it runs for every `Swag.getContext()` and every
  `try` or `catch` test (`__hasErr`) on Linux. Windows reads the context from its TEB slot inline
  (`canReadErrorFlagInline`) and never calls. A loop of `catch fwd(i) orelse v`, where `fwd` is
  `func fwd(x)->Parsed fail => try inner(x)`, runs 647 instructions per iteration under callgrind,
  with 4 context lookups through `pthread_getspecific`.
- Refused: a per-module "an error was ever raised" flag would skip the call, but each module has
  its own data segment while the context is shared, so a test in one module would miss a failure
  raised in another. Skipping the test after a `try` whose call is the returned value
  (`return try g()`, both edges are the same return) is sound for lifecycle-free results with no
  cleanup, but it does not reach `Atod.parse`: its two anonymous result structs are distinct
  types and are copied field by field. A Release wrapper with no `defer` and no drop also has
  `hasDeferredStatements` set, so its failure edge emits an empty `__pushErr`/`__popErr` pair
  and a gate on that flag refuses it.
- Next: give Linux an inline context read with no C call, an initial-exec ELF TLS slot holding
  the context pointer (needs PT_TLS and TPOFF relocations, see platform.portability.095), or make
  the Linux Swag convention treat xmm6 to xmm15 as volatile and measure the new spills across
  calls in float code (bench `nbody`, bench2 `particles`) against the saves it removes.
- Done when: a `try` test and `Swag.getContext()` on Linux save no register around a C call,
  with bench, bench2 and bench3 flat.
- Related: platform.portability.095.

### compiler.codegen.027 — Forwarding `try` parks an error around no cleanup

- Evidence: in Release, `func fwdParse(x: u64)->Parsed fail => try innerParse(x)` (a micro
  benchmark with a plain-data `Parsed` result; std `Atod.parse(s, numberFormat)` ends the same way) has no `defer`, no
  droppable local and no handler, yet `--print-micro "fwdParse"` shows the failure edge of its
  `try` as `call __pushErr; call __popErr; jump` with nothing between the two calls. The pair
  costs two runtime calls on every failure, and because the failure edge no longer matches the
  success return it also stops the forwarded error test from being dropped.
- Cause: `CodeGen::exec` (`src/Compiler/CodeGen/Core/CodeGen.cpp:639`) sets
  `hasDeferredStatements_` through `containsDeferredActions`, which returns true for every
  `ErrorManagementExpr` and `ErrorManagementStmt` (`CodeGen.cpp:2170`), whatever its keyword.
  Only `catch`, `expect` and `assume` (`fallibleHandlerKind`,
  `src/Compiler/CodeGen/Ast/CodeGen.Function.Post.cpp:207`) push a defer scope and register a
  `PopErrorScope` action (`emitFallibleWrapperPreNode`, `CodeGen.Function.Post.cpp:1499` and
  `:1512`); a propagating `try` registers nothing. `emitFallibleJump`
  (`CodeGen.Function.Post.cpp:1318`) then keys the `__pushErr`/`__popErr` pair on the flag alone,
  not on whether any cleanup is emitted between them. Neither the result type nor a return
  temporary is involved: the parameter and local scans in `functionHasImplicitDrops` stay false, and
  Release disables the value-borrow guard that also sets the flag.
- Next: in `containsDeferredActions`, count an error-management node only when its lowering
  payload's `fallibleWrapperTokenId` is a handled kind (`catch`, `expect`, `assume`), so a bare
  `try` no longer sets the flag. Independently, in `emitFallibleJump`, skip the pair when
  `emitFallibleDeferredActions` would emit nothing: no temporary drop for the target and no
  action that emits code between the innermost scope and the target (a function with an
  unrelated `catch` elsewhere keeps the flag). Both are sound because the pair only parks the
  error while cleanup runs, and with no cleanup nothing can clear the flag between them. Then
  revisit dropping the error test of a `try` call that is the returned value, which needs both
  edges to be the same plain return.
- Done when: `--print-micro "fwdParse"` and `Atod.parse` show no `__pushErr`/`__popErr` on the
  `try` failure edge, while `defer`, `catch`, `expect`, droppable-local and value-borrow failure
  tests in the compiler and `std` suites still pass on Linux and Windows.
- Related: compiler.codegen.026.
