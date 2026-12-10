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

### compiler.codegen.005 — Measure remaining SIMD spills in hot video loops

- Evidence: previous frame-traffic measurements in `Video.H264.mcChroma`,
  `Hevc.Decoder.filterLumaEdge`, and `Hevc.Decoder.interpolateLuma` predate the split allocator
  or the straight-line promotion and cannot establish current spills.
- Next: dump current Release functions and measure time by segment. Attribute each remaining
  frame reference to register pressure or a missed allocation or hoist opportunity.
- Done when: evidence supports a profitable change with byte-exact decoder output or explains
  why the remaining frame traffic is necessary.

### compiler.codegen.006 — Extend carried-slot promotion beyond private 64-bit spills

- Current boundary: post-allocation promotion caches private 64-bit spills across eligible loops,
  including call and shared-exit cases when entry seeding, clobber handling, and write-back are
  proven. Mixed-width and source-object slots remain outside the rule.
- Evidence: retained codec rewrites show fewer hot-loop frame operations without extra pushes;
  detailed per-function diffs and correctness results are in the linked generated-code reports in
  Git history. No runtime speedup has been established.
- Evidence: `MemToReg` refuses every slot whose value is live across a loop back edge, so a
  struct local updated by a loop stays in the frame. The main loop of `Zstd.SequenceDecoder.decode`
  keeps the four fields of its `ReverseBits` local there: each `readGroup` loads `remaining`,
  `start`, `source` and `word` and stores `remaining` (22 references to those slots, about 9 of
  its ~118 instructions per sequence). The loop is also under heavy register pressure (about 200
  stack references in the function, most of them spills), so promoting those fields may only move
  the traffic. Making `ReverseBits.init` inline does not change this (-1.3% instructions): the
  frame address stops escaping, the fields stay in memory because they are loop-carried.
  `VecLoopPromote` already does this for 128-bit chunks, but needs a call-free body and one
  fall-through exit; the decoder loop has call-bearing failure exits.
- Evidence: the ideal scalar promotion was emulated in source (the four reader fields copied into
  locals before the loop, `remaining` carried in a local updated through an inline function). It
  gains 2.2% of the decoder's instructions (507.5M against 518.8M per decode of the 24 MB corpus),
  so a compiler pass for it is not worth its soundness cost: the frame address escapes to
  `ReverseBits.init` and to the `__setErrRaw` failure structs, so function-wide frame privacy
  fails and a sound pass would need per-object escape extents the Micro IR does not carry.
  Do not build a scalar `VecLoopPromote` for this loop.
- Next: inspect hot source-object slots and mixed-width spills elsewhere than the zstd sequence
  loop. Any extension must prove reuse on each call-delimited path and account for aliases, exits,
  and write-back.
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

### compiler.codegen.017 — Measure Windows descriptor unification and resolve metadata precedence

- Evidence: the linkers group descriptors by the type key and prefer the declaring or richer copy.
  An importer can implement an interface unseen by the declarer, so picking one copy can omit
  metadata. Windows incremental relinks may reuse an unsplit executable object. Linux Release
  Capture measured a 5.0% image reduction from the grouping; equivalent PE costs remain unmeasured.
- Next: compare clean and incremental Release Capture links on Windows against the previous
  grouping, measuring image size, relocation count, time, and memory. Compare the 64-bit key with
  byte-based grouping and add an importer-only implementation fixture to decide whether metadata
  requires merging. A mixed function/type cyclic fold saved nothing after unification in the ELF trial.
- Done when: PE and ELF unification have measured costs and preserve type identity, reflection,
  serialization, dispatch, lifecycle callbacks, rebased loading, and native/JIT behavior.
- Related: compiler.build.120, compiler.codegen.030, compiler.optimization.119.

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

### compiler.codegen.019 — Verify the 256-bit SIMD module ABI and alignment

- Evidence: `TypeInfoSimd` is emitted, and boxed 16- and 32-byte values report their expected
  descriptor and size in a focused native and JIT check. `simd_boundary.swg` exercises only
  16-byte values. A 32-byte shape currently has 16-byte alignment and uses unaligned moves.
- Next: extend the workspace fixture with a non-inline exported function taking and returning a
  32-byte vector. Measure whether 32-byte alignment pays for its padding.
- Done when: the wide module-boundary case passes in native and JIT builds and an alignment
  decision is documented.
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

### compiler.codegen.026 — Call C functions from Swag code on Linux without saving xmm registers

- Evidence: the Swag convention keeps xmm6 to xmm15, rsi and rdi nonvolatile on every target
  (`setupX64RegisterFile` in `CallConv.cpp`, for Windows unwinding), while System V clobbers
  them. A Swag-convention function on Linux that calls a C function therefore saves and restores
  ten xmm registers and pushes rsi and rdi, whether it uses them or not: `__tlsGetPtr` does so
  around `pthread_getspecific` (20 xmm moves, 3 pushes and 3 pops around an 18-instruction libc
  call), and so does every runtime or std wrapper around a libc call.
- Evidence: `try`, `catch` and `Swag.getContext()` no longer reach that path once a module has
  looked up its context: native Linux code reads the glibc slot through `fs` at the distance
  `__hostTlsThreadOffset` learns (`canReadContextThreadSlot`), and calls the runtime only on a
  thread without a context or under a C library laid out otherwise.
- Refused: a per-module "an error was ever raised" flag, because each module has its own data
  segment while the context is shared, so a test in one module would miss a failure raised in
  another.
- Next: decide whether the Linux Swag convention treats xmm6 to xmm15 as volatile, then measure
  the new spills across calls in float code (bench `nbody`, bench2 `particles`) against the saves
  it removes from Swag wrappers around C calls.
- Done when: a Swag function on Linux that calls a C function saves no register it does not use
  itself, with bench, bench2 and bench3 flat.
- Related: platform.portability.095.

### compiler.codegen.028 — Preserve dynamic fields when forwarding fresh aggregates

- Evidence: forwarding `SqueezePlane{width, height}` directly to `Array.add` left its `samples`
  array in an invalid state while decoding `libjxl-squeeze-rgb23.jxl`. `SqueezePlane` owns a
  dynamic `Array!{s32}` field. Naming the value before `Array.add` selects the copy path and
  restores the decoder test. Existing `fwd_temporary_move.swg` covers nested lifecycle methods and
  fixed arrays, but no aggregate with dynamic storage. Both the temporary-to-call handoff and the
  reserved/growing `Array.add` slot paths remain possible fault sites.
- Next: add native regressions that first observe a fresh aggregate with dynamic fields through a
  `#fwd` parameter, then insert the same aggregate into a reserved and a growing `Array`; inspect
  ownership transfer and dynamic identity at each boundary.
- Done when: fresh literals and by-value call results preserve scalar fields and nested dynamic
  storage through `#fwd` and `Array.add`, while named copy and explicit move controls retain their
  documented behavior.

### compiler.codegen.030 — Evaluate compact enum and function reflection rows

- Evidence: the selected 32-byte struct field rows and sealed dynamic identity are in place.
  The experimental 24-byte form reduced image size further but slowed attribute and 256-field
  lookups. Relative references need stable rows and a wide fallback when they cannot reach.
- Next: evaluate typed enum and function rows, keeping the attribute and name scan benchmarks.
  Include folded constant indexes and constexpr receivers borrowed by the JIT.
- Done when: the chosen rows are implemented across compiler, runtime and consumers and their
  image size, relocation count, serialization, and property-grid costs are measured.
- Related: compiler.codegen.017.

### compiler.codegen.031 — Evaluate an SSE4.2 CRC32C instruction path

- Evidence: `Hash.crc32c` uses the CLMUL folding paths and has no access to the scalar SSE4.2
  `CRC32` instruction. On the campaign host, Core reaches 0.659× the throughput of a single-chain
  SSE4.2 reference across 65–256-byte inputs (0.486–0.494× at 65–113 bytes), reaches parity at
  191–256 bytes, and is 1.891× faster at 1 KiB. A scratch compiler prototype added CPUID gating,
  an x64 encoder, and the instruction; it passed 1,929 compiler unit tests, the focused CRC32C
  JIT/native tests, and an oracle sweep for lengths 0–256 at offsets 0/1. Yet its median throughput
  was only 0.965× current Swag at 65–256 bytes (95% interval 0.959–0.973), including 0.887× at
  127–160 bytes, so it was rejected as a regression. The comparison reference is scalar and does
  not establish parity with multi-lane libraries such as ISA-L. Compiler/runtime feature support
  is therefore not currently justified by the single-chain path.
- Next: only resume this lead with a concrete multi-accumulator design that can beat ISA-L on short
  buffers or the existing CLMUL path on a defined profile. The prototype patch and detailed results
  are in `/tmp/swc-crc-intrinsic-result-20261206/` and
  `/tmp/swc-crc-intrinsic-proto-20261206/`; do not integrate the single-chain variant.
- Done when: a supported-host path and its fallback both pass compiler encoding and CPU-feature
  tests plus the CRC32C oracle, and paired Release measurements show a stable end-to-end win over
  both current Core and the relevant production library without regressing IEEE CRC32. Otherwise,
  close the lead with the measured rejection.

### compiler.codegen.033 — Close the HEVC and H.264 decode-rate gap with FFmpeg

- Evidence: `tools/video-benchmark` decodes generated 1080p streams with one runtime worker.
  Swag takes about 1.4 times FFmpeg's single-thread time on H.264 and 1.7 on HEVC. On the HEVC
  stream Swag runs 9.4 billion instructions against FFmpeg's 7.1 under callgrind (1.3 times), so
  roughly half of the time gap is lower throughput per instruction. Release builds carry no safety
  checks. Weighted by executed instructions, 7.6% of the HEVC decode touches the stack frame
  (4.4% loads, 3.2% stores), so frame traffic alone does not explain the gap; it is highest in
  `filterFlaggedEdge` (18%), `filterLumaEdge` (17%), `residualCoding` and `applySaoBlock` (11%).
  `residualCoding` is 17% of the instructions and calls 19 functions.
- Evidence: callgrind's cache and branch simulation on the same HEVC stream gives similar branch
  mispredictions (40.0 million against 36.4) and fewer data references than FFmpeg (2.41 billion
  against 2.60), but twice the first-level write misses (46.6 million against 21.5) and 1.6 times
  the total misses. The write misses sit in `combinePrediction` (6.8 million), `applySaoBlock`
  (6.4), `memcpy` (4.5), `Frame.reducePlane` (4.4, plus 8.7 read misses), `fillBlocks`,
  `storeMotion`, `startPicture` and `memset`: sixteen-bit working planes, their conversion to the
  output planes, and whole-plane copies and clears. `inverseTransform` and `combinePrediction`
  hold the most mispredictions (1.9 and 1.6 million).
- Next: measure with hardware counters on a machine that has them (cycles, store-forwarding
  blocks, fetch stalls) to size each cause. Then cut data movement first: write the output planes
  directly for 8-bit streams, drop the plane-wide copies and clears per picture, and fuse
  `combinePrediction` with the SAO pass where the blocks are still in cache. After that take the
  instruction-count gap function by function (`residualCoding` first). Measure instructions and
  time with alternating passes after each change.
- Done when: the Swag/FFmpeg single-thread ratio is repeatably below 1.2 on both streams with
  decoded planes unchanged, or the remaining gap is attributed to named causes with evidence.

### compiler.codegen.034 — Keep the DFA scan's invariants out of its hot back edge

- Evidence: in `Parser.RegExp` the DFA forward scan (`dfa.swg`, the `while pos < limit` loop of
  the forward search) has calls only on its cold arms (`computeTransition`, `resync`). The hot
  path reads a byte, a class and a transition, yet each iteration also stores `pos` and the slot
  to the frame and, on the back edge, reloads six loop invariants (`limit`, `data`, `classes`
  and three others) from their spill slots, `r14` and `r15` included. The values sit in
  registers the body reuses for temporaries, so the merge after the cold arms restores them. A
  scan of `[a-z]+[0-9]+[a-z_0-9]*` over 470 KB runs about 20 instructions per byte, 8 of them
  frame traffic.
- Next: dump the allocation of that loop with `--print-micro` and find why the invariants are not
  given registers the hot path leaves alone, with the cold calls saving them instead. Prefer a
  general split around cold call arms over a change to the DFA source.
- Done when: the hot back edge of the DFA scan has no frame loads, and the regexp kernel's time
  drops without regressing the codec consumers of compiler.codegen.007.
- Related: compiler.codegen.007.
