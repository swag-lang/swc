# Optimization Backlog

This file owns transformations of Swag programs: local and intermodule analysis, specialization,
inlining, loop optimization, profile feedback, and final program layout. It does not track the
speed or memory use of compiling swc; that belongs in [compiler.build.md](compiler.build.md).
Lowering, ABI, register allocation, and instruction selection belong in
[compiler.codegen.md](compiler.codegen.md).

The intermodule program below applies to **every Swag module whose matching implementation is
available locally**: application modules, sibling workspaces, vendored dependencies, package
caches, third-party checkouts, and the standard library. Availability and semantic proof decide
eligibility; origin, license, module name, and installation path do not. An open-source dependency
benefits because its implementation can be analyzed. A proprietary dependency supplied with source
gets the same benefit. No transformation in this program may require a `std` whitelist or a
library-specific name match.

Source availability and a closed set of callers are separate facts. A body can be available for
optimizing a known direct call while exports, plugins, callbacks, or a replaceable shared library
still prevent whole-program assumptions. Preserve a canonical externally callable version wherever
the boundary requires it. A local file with the same module name is not proof that it implements
the binary selected by the build. Other-language sources require a supported frontend or compatible
optimization representation; merely finding their text does not make them Swag bodies.

The intended optimization pipeline is resolved typed bodies and summaries, global symbol/call resolution,
then bounded interprocedural transformations. ABI lowering, the Micro pipeline, and instruction emission
belong to [compiler.codegen.md](compiler.codegen.md). Reuse semantic analysis and local passes. Keep compile-time execution as
a separate consumer of the resolved program; importing a body must not re-execute module setup
or compile-time side effects.

The table shows implementation dependencies. Each entry owns an independently finishable
outcome with a measurable acceptance condition.

| Wave | Deliverable | Entry identifiers |
| --- | --- | --- |
| Foundation | Local implementation discovery, typed bodies, global index, incremental reuse | compiler.optimization.106, compiler.optimization.107, compiler.optimization.108, compiler.optimization.109 |
| First useful release | Effect summaries and automatic intermodule inlining | compiler.optimization.110, compiler.optimization.111 |
| Contextual optimization | Specialization, devirtualization, aggregate transport, allocation elimination, loop proofs, partial inlining | compiler.optimization.112, compiler.optimization.113, compiler.optimization.114, compiler.optimization.115, compiler.optimization.116, compiler.optimization.117 |
| Late code and data | Callee register contracts and whole-image liveness | compiler.optimization.118, compiler.optimization.119 |
| Measured deployment | Profile feedback and final code/data placement | compiler.optimization.120, compiler.optimization.121 |
| Advanced experiments | Partial evaluation, CPU variants, private data representations | compiler.optimization.122, compiler.optimization.123, compiler.optimization.124 |

For each implementation, select validation using
[validate-swag-changes](../.agents/skills/validate-swag-changes/SKILL.md). Import, publication,
identity, and cache cases belong in `bin/unittests/workspace`; runtime code shapes in `native`;
compile-time behavior in `jit`; guarded paths in `safety` or `sanity`; graph, cache, IR, ABI,
linker, and profile helpers in the corresponding C++ tests. Dedicated debug-information fixtures
opt into `--debug`. Scheduling/publication changes also exercise both compiler executables and
real parallelism.

Before the first transformation, establish baselines for small and large module graphs, deep wrapper
chains, diamond dependencies, recursion, generics, callbacks, aggregate returns, and mixed source,
binary, and shared dependencies. Include a standalone third-party workspace outside `bin/std`.
Compile equivalent eligible modules under different names and roots, including a read-only package
root, and require equivalent decisions after path normalization. Synthetic cases prove decisions;
representative applications measure value.

Record runtime distributions, text/data size, startup and allocation counts where affected, cold
and warm build wall/CPU time, peak committed memory, imported-body counts, and incremental
invalidation fan-out. Compare enabled/disabled transformations with identical inputs/compiler
builds, unchanged-binary controls, and alternating runs on a quiet machine. Set explicit code-growth,
compile-time, and memory budgets from those baselines before default rollout; instruction-count
reductions alone do not establish a performance win. Measure a private helper edit, public signature
edit, unrelated edit, and profile change separately.

Record deterministic profitability and legality decisions with `--optimizer-remarks`.
Preserve source and inline provenance, stack walking, diagnostics, cleanup, error propagation,
evaluation order, and effective safety, sanity and floating-point contracts. Optimization level must
not change which source programs are well-typed. Cheap proven transformations should become normal
for eligible modules; costly experiments stay selectable until measured. Keep existing `Never`,
`Inline`, and `NoInline` contracts explicit. This plan invents no command-line spellings or
new language syntax.

SIMD work is owned by the compiler, platform, or consuming module according to the change. Consumer kernels keep a scalar fallback, prove boundary and tail parity, and compare Release performance.


### compiler.optimization.005 — Investigate the remaining Levenshtein outer-loop allocation costs

- Evidence: the exact indexed load/store copy loop now has a four-way scalar unroll with the
  original loop retained as its tail. Odin can vectorize the equivalent row-copy loop.
  Swag's SLP pass needs a proof of the loop's memory dependencies. A runtime overlap guard
  made large copies legal after allocation, but could erase the savings from wider accesses.
  Account for the guard, store forwarding and critical-path costs. Amortize the check outside
  the repeated region.
- Evidence: a reconstructed Linux Release workload (checksum 67441) executes 237.4M
  instructions with scalar row copies and 228.6M with the four-way scalar form. With 16- and
  four-lane vector copies, an overlap guard that subtracted the two full row addresses
  brought the count back to 230.2M. Folding the shared address base removes five guard
  instructions per row (1,159,636 rows), for 224.4M instructions. The scalar tail and the
  18-instruction inner cell are unchanged. Timings on this host did not resolve a difference.
- Evidence. In a matched Release ELF control at fixed instruction addresses, the
  dictionary offset stayed in the same integer register through the row latch. Removing
  its spill pair and retaining the query base in an unused SIMD register together remove
  2.39M data references at checksum 67441. D1 misses are flat and native CPU falls
  within the identical-repeat variation. The register fact is specific to this emitted allocation.
- Next: trace why the query and dictionary bases still reload at the outer row boundary.
  The query base is stored once per pair and reloaded on 994,213 nonfirst row entries.
  Prove the relevant frame identities and lifetimes before forwarding those loads. Hoisting
  the dictionary byte base manually removes 2.23M data references and 16 bytes of frame,
  but loop-entry padding raises instruction count by 0.42M. Check layout on the paired
  function before widening the nested-loop profitability rule.
- Done when: outer-region accesses are eliminated or attributed to unavoidable carry
  initialization/lifetime costs while preserving any confirmed inner-loop gain.

### compiler.optimization.020 — Share the remaining frame alias proofs across memory passes

- Current boundary: LICM and SLP consume MicroPassHelpers::analyzeFramePrivacy.
  SLP additionally checks escape reachability so an escape after a loop does not
  invalidate its earlier private-frame proof. MemToReg now reconciles direct SP
  accesses with the captured frame using shared CFG displacement facts when SP moves.
  PostRALoopHoist still owns a separate frame-object reachability model.
- Evidence: LoopLoadForward can now prove disjoint ranges derived from one entry capture of
  a moving stack pointer. In the reconstructed Linux Release Levenshtein workload it
  forwards the previous row's overlapping read across the disjoint current-row store.
  This reduces the inner cell from 18 to 15 instructions and two row reads to one. The
  complete workload falls from 224.4M to 201.2M executed instructions and from 50.8M to
  44.7M data references, with checksum 67441. Carrying the word adds 16 bytes of frame
  and introduces a reload of the dictionary offset at subsequent row entries. A separate
  exact before/after Linux Release build of all 4,125 video functions emitted the same
  `video.so`, including the four H.264 functions below.
- Next: reconcile the post-allocation object model with the shared proof without
  losing byte-range precision, including stable frame-derived pointer offsets
  and moving-SP paths, then use disjoint spaces in forwarding and value
  numbering. Inspect the four H.264 allocation changes caused by the necessary SP
  alias repair: applyMotion, deriveDirectTemporal, deriveDirectSpatial, parseSubMvs
  together add four instructions and five memory operands; preserve the repair.
- Done when: shared facts cover those consumers, forwarding crosses a proven
  disjoint store in a real codec loop, and remaining local allocation costs are resolved.
- Related: compiler.codegen.006.

### compiler.optimization.022 — Extend copy elision for inlined aggregate arguments beyond pure leaves

- Evidence: read-only indexed and foreach access can still force a local snapshot outside the
  pure-leaf variable/constant boundary in `classifyInlineBinding`. The transpose test incurred
  40 instructions and a 0x1C8 frame with a value, compared with 28 and 0x80 through a pointer.
- Evidence: a cross-file inlined lookup returning a numeric array element can share caller
  storage when every scanned callee has a declared imported write-free effect. The measured
  function uses seven instructions and no snapshot stores on Linux and Windows. Alias writes
  and later argument mutation still require the snapshot. Aggregate returns remain open.
- Evidence. The actual VP9 lossless residual caller also works with a value-returning
  transpose imported from a separate static module. Both forms emit 16 interleaves
  and eight stack references. The value form uses 1,066 bytes versus 1,072 in place.
  All bytes agree across 193 blocks, including the DC-only branch, and the 4-million-call
  checksums agree. Paired native CPU differs by about 1%.
- Next: prove caller storage stays stable for larger bodies, callees with calls and more argument
  expressions, accounting for writes, addresses, captures, evaluation order and copy/drop.
  Revisit `Core.Math.Simd.transpose4x4` using its actual caller.
- Done when: the value-returning transform is as cheap as the in-place form on the video corpus,
  including bodies beyond the current pure-leaf rule.

### compiler.optimization.029 — Reduce SSA rebuilding after definition-changing and redirected-use rewrites

- Evidence: CFG identity and unchanged definitions now allow operand refresh and several analyses to
  reuse current SSA values, phi inputs, reaching definitions, and rename trees. Definition-changing
  rewrites still rebuild SSA; copy elimination is one remaining caller.
- Rejected: merging redirected reads into value-use lists in a function without phis
  avoids 5,271 renames in a fresh Core build (92,959 to 87,688) and emits the same `.text`.
  CPU time across three pinned, interleaved Release-program rebuild pairs rose from
  31.52 to 32.60 s at the median. Find a cheaper refresh contract before retrying.
- Evidence. A seedless constant-folder control avoids 5,018 SSA requests in a fresh Core
  build, with identical `.text`. The profiled CPU runs varied by too much to attribute a
  timing gain. Measure the seed scan with interleaved unprofiled builds before adoption.
- Next: identify remaining rebuild callers at a measurement milestone. Any reuse contract must
  preserve reaching values, phi edges, duplicate uses, and visit order, with a safe fallback when a
  later instruction invalidates its assumptions.
- Done when: remaining rebuilds are reduced without changing generated code and a repeatable
  compiler-time gain is distinguishable from the measurement floor.
- Related: compiler.build.030, compiler.optimization.005.

### compiler.optimization.032 — Control register pressure in wider partial unrolling

- Evidence: the two-round SHA-256 form has no frame accesses inside the compression loop but
  adds six outside it. A four-round trial had three transient XMM registers for four write-only
  homes and needed a back-edge copy and four frame stores per group.
- Evidence: in the reconstructed SHA-256 compression function, keeping a loop-invariant
  32-bit mask in a register blocked the two-round grouping. Lowering its forwarded unsigned
  multiply and mask to a 32-bit multiply restores a 68-instruction pair with no hot-loop
  stack accesses, compared with 87 instructions and seven stack references for one round
  in the masked baseline. The Linux and Windows fixtures agree on checksum 2503168387.
- Evidence: a carried integer can share its register with the sole latch exit value
  once interference has been checked across the complete function. On the measured
  SHA-256 compression path on Linux and Windows, this takes a default pair from 68 to 66
  instructions and a forced four-round group from 132 to 119, with three fewer stack
  accesses in the latter loop. Both forms agree on checksum 2503168387. The forced
  four-round form grows the function, and paired timings did not establish a win over
  the pair, so the default grouping remains at two.
- Evidence. The `h0` frame slot preserves the incoming chaining word while the round
  register evolves. Both the pre-loop load and the post-loop feed-forward need that word.
  A fixed-address SIMD carry removes about 393,000 data references at the same checksum,
  adds the same number of padding instructions, and has a paired CPU ratio of 0.999.
- Next. Recheck four-round grouping at fixed code placement with a second compression
  loop. Account separately for the outer chaining homes and the inner register pressure.
- Done when: wider grouping saves per-round work while keeping the hot loop spill-free, and the
  retained two-round form no longer incurs the extra outer frame accesses.
- Related: compiler.optimization.005, compiler.codegen.006, compiler.codegen.009.

### compiler.optimization.036 — Finish shared address folding and isolate its remaining allocation cost

- Evidence: late pre-allocation scheduling folds a single-use constant-offset address into
  indexed and ordinary memory operands. Cross-block candidates need an SSA proof that the
  base is unchanged.
  It costs `Slice.parsePartitions` three instructions and two memory operations. Shared
  addresses stay outside the single-use rule, including the context-array base at
  Slice + 0x98 that feeds four copies in `residualCabac`.
- Evidence: rebuilding the late CABAC context address directly from Slice and its dynamic
  index removes the common-base store/reload in all six Linux `residualCabac` variants.
  Aggregate explicit stack operands fall from 119 to 110. Nonpadding code grows by 46
  bytes and padding shrinks by 45, for one extra byte overall. All 37 native H.264 tests
  agree with the baseline. An added pointer-value use gives each shared base a fifth use
  that cannot be folded as an address.
- Evidence. A guarded scratch rewrite removes all 81,464 shared-base stores and
  55,260 restores in the same 37-test native H.264 workload. Net stack references fall by
  134,024, while CABAC executes 54,363 more instructions and the six code extents gain
  30 nonpadding bytes. Chroma DC 4:2:2 adds 3,392 stack references by spilling a different
  context value. A fifth consumer rejects all six rewrites. `parsePartitions` and
  `parsePartitionsB` retain their instruction and data counts.
- Next: attribute `parsePartitions`' new spill choice, and consider shared-base substitution
  only when every use preserves the base and removing the address does not extend pressure.
  Keep the late stage so array promotion/vectorization retain their input shape.
- Done when: the local allocation cost is resolved or explained and profitable shared
  address cases have a bounded all-use proof.

### compiler.optimization.106 — Publish analyzed bodies at module boundaries by default

- Model: a module boundary bounds build and native-code reuse, not visibility. Every exported
  function keeps its canonical symbol in the artifact; its analyzed body is also published in the
  module interface by default. A consumer materializes a body only when the optimizer selects it for
  inlining, constant cloning, or propagation; otherwise the call stays an ordinary call. A published
  body never changes source validity, overload resolution, or diagnostics; absent or invalid
  material falls back to the call.
- Evidence: [ModuleApiExport.Generate.cpp](../src/Compiler/ModuleApi/ModuleApiExport.Generate.cpp)
  (`exportsForeignDeclaration`) publishes 1,779 of core's 2,443 public non-generic functions as
  bodyless `Foreign` declarations; 664 carry a hand-written `Inline` to cross the boundary.
  `canInlineCall` rejects `Foreign` callees, and `shouldAutoInline` in
  [SemaInline.cpp](../src/Compiler/Sema/Helpers/SemaInline.cpp) also rejects another module
  namespace. Each consumer still re-lexes, re-parses and re-analyzes the textual API: importing
  core and linux into an empty consumer costs 4.01G of its 4.66G instructions under callgrind
  (+110 MB RSS), 85% of it semantic analysis (compiler.build.120).
- Evidence: under the unchanged public policy (leaf, at most 128 tokens, scalar signature) 207 core
  functions would be eligible, 4,187 tokens or 2% of the API. Measured consumers (bench `swag`,
  `aoc2024`, std `truetype`) reach them at 10-15 static sites each; their frequent core calls are
  excluded by policy, not by the boundary: the parser leaves `String.opEquals` unmeasured (37-48
  sites), `Guid128.opEquals` takes an aggregate (21), `StrConv.toS32` is fallible. At run time
  `aoc2024` spends 1.4% of its instructions in `core.a` against 16.9% in std generics already
  compiled locally; forcing `Inline` on its hottest `String` callees saved 0.0008%. Among the 19
  bench kernels only `murmur` makes a hot cross-module call (compiler.optimization.112).
- Identity: std qualifies through its provider, not its name. `prepareDependencyPlan` builds the
  std artifact and its interface in-process before the consumer, and a compiler change already
  rebuilds std, so recording that build generation in the interface and checking it at link is the
  whole proof. A workspace module records its published artifact generation and revalidates it at
  link consumption; a reread path, module name, size or timestamp is never proof. An external or
  replaceable shared dependency uses declarations only unless it is linked statically. Without proof
  the call stays a call; never optimize one implementation while linking another.
- Invalidation: fingerprint declarations and each body separately. A consumer module records the
  imported bodies it materialized with their fingerprints, so a private body edit rebuilds only the
  consumers that used it and relinks the rest. Per-function records follow compiler.optimization.109
  and compiler.build.119. `MachineCodeCache` already keys native code by input Micro, which contains
  inlined code.
- Opt-out: a function attribute (working name `Swag.Opaque`) keeps a body unpublished while still
  inlinable inside its module, for hot-patch points, behavior that must follow a loaded shared
  library, or constant-time code; a module `BuildCfg` field does the same for ABI-stable plugin
  libraries. Explicit `Inline` keeps its forced-expansion meaning.
- Debug and JIT: inlined foreign code keeps the producer's source provenance and safety mask; with
  the binary interface, lines point to the shipped std source instead of the copied API file
  (`.output/...` or `/tmp/swag-0/dep/...` today). Optional imported bodies never emit diagnostics.
  The JIT keeps calling canonical symbols, and importing a body never replays module setup or
  compile-time side effects.
- Evidence: scratch ELF and COFF links can consume pinned archive bytes in their original
  search order. Generated producer and consumer objects resolve the selected symbol and
  its read-only data after the mirror moves. The COFF control rejects both mixed API/archive
  generations with preserved sizes and timestamps. Publication and warm caller invalidation
  still need a production boundary.
- Next: record a joint publication identity for the API body and its static artifact. The
  current API capture and native mirror have independent freshness stamps. Confirm that the
  linker consumes the artifact whose identity authorized the body, even if a rebuild replaces
  a path without changing its size or timestamp. Publish eligible leaf bodies with symbols the
  consumer can resolve, then let the std provider select them for inlining. Small imported leaf
  methods already support on-demand analysis in the callee's declaration context. Prove the
  full path with a workspace consumer that inlines `ByteStream.position` without an annotation.
- Then: widen the cross-module policy (compiler.optimization.111) and retire hand-written std
  `Inline` marks one by one where the heuristic matches them, since forced expansion costs about
  1.5G instructions of cloning at each import. Extend publication to workspace modules with the
  regression matrix below. Constant cloning across the boundary is compiler.optimization.112; the
  binary interface that carries bodies without re-analysis is compiler.build.120.
- Regression matrix: source, API and artifact edits with preserved sizes and timestamps;
  interrupted and concurrent publication; original versus mirrored dependency paths; relocated
  read-only packages; the same module name at different versions; shared and static alternatives
  of one dependency; transitive imports and overrides.
- Done when: unannotated eligible std and workspace bodies inline or clone across modules with a
  recorded identity, external shared and opted-out bodies stay calls, a private body edit
  reanalyzes only the consumers that used it, decision records name the exact eligibility reason,
  and the std step keeps core API growth within 3% and empty-consumer sema within 1%.
- Related: compiler.optimization.107, compiler.optimization.109, compiler.optimization.111,
  compiler.optimization.112, compiler.build.119, compiler.build.120.

### compiler.optimization.107 — Preserve resolved bodies before ABI lowering

- Evidence: ordinary inlining clones and re-analyzes syntax. Wider aggregates and non-leaf or
  nontrivial lifecycle cases retain their ordinary call. Micro receives concrete ABI slots
  from `ABICall::prepareArgs`.
- Evidence. A private resolved-body replay uses the shared ABI and native lowering
  helpers. It preserves delayed global loads across a sibling call and binds same-name
  overloads by their resolved signatures. Four native and JIT modes pass the guarded
  fallbacks. Across 14 unmodified Core functions, the complete packet uses 1,946 bytes
  versus 4,120 for the frozen projection records. Both modes produce the same 5,911,606-byte
  Core archive, and independently linked consumers pass all 12 public reference tests.
  Final import identity and debugger stepping still need production coverage.
- Next: prototype immutable typed bodies above the ABI with calls, parameters, returns, memory
  objects and symbolic globals. Compare frozen resolved bodies with a compact IR on size and
  lowering cost.
- Scope: preserve symbol and type identity, control flow, configuration, source locations and
  ownership, cleanup and failure edges. Keep private helpers compiler-visible, and refer to
  the original global and TLS storage in clones.
- Expansion: preserve generic identity, moves/copies/drops, `defer`, fallibility, nullable facts,
  receivers, closures and variadics before accepting each shape. Optimize resolved runtime
  results without replaying macro, mixin or compile-time expansion.
- Done when: round trips and cross-module cloning preserve behavior and locations, global and
  TLS have one identity, unsupported shapes fall back, and Micro needs no second semantic pass.
- Related: compiler.optimization.106, compiler.optimization.108.

### compiler.optimization.108 — Build a bounded global call index and optimization driver

- Evidence: [MicroPassManager.cpp](../src/Backend/Micro/MicroPassManager.cpp) operates on individual
  functions; semantic automatic inlining has a limited call graph; the linker resolves emitted
  symbols. These are not a general selective importer and interprocedural transformation driver.
- Evidence. A private capture reads resolved direct relocations while the existing
  code-generation job owns Micro. In a Core consumer it records 469 nodes and 860 direct
  edges. The readiness graph has 1,216 edges and differs in both directions. A separate
  282-body fixture produces the same index with one and four workers. Three paired Core
  builds produce identical code and pass all 12 tests. An edited diamond selects the
  exact incoming callers.
- Next: summarize identities, cost, direct edges, possible indirect targets, address uses, visibility,
  and referenced data. Resolve a combined index for the actual link closure and import only selected
  bodies. Analyze recursive strongly connected components with conservative fixed points.
- Algorithm: publish completed immutable facts, use change-driven worklists and explicit widening/
  budgets, and reschedule only affected functions. Revisit reachability after graph changes.
  Alternate specialization, devirtualization, inlining, and local simplification in bounded rounds,
  then lower ABI and run Micro. Separate proof facts from profitability estimates.
- Scheduling: parallel independent partitions under a memory budget, evict unused imports, and use
  stable work ordering and deterministic budget allocation. Avoid semantic wait cycles and
  publication barriers that require every dependency to finish native linking first.
- Elsewhere: [ThinLTO](https://clang.llvm.org/docs/ThinLTO.html) combines compact summaries, selective
  function importing, parallel backends, and incremental reuse.
- Done when: recursive, diamond, and large sparse graphs converge deterministically with bounded
  imported memory; newly direct/dead edges trigger targeted reanalysis; unrelated partitions stay
  reusable; instrumentation accounts for time and memory by phase.
- Related: compiler.optimization.107, compiler.optimization.109, compiler.build.073.

### compiler.optimization.109 — Cache bodies and the assumptions used by callers

- Evidence: the incremental ELF object cache in [NativeBackendBuilder.cpp](../src/Backend/Native/NativeBackendBuilder.cpp)
  keys Micro without relocations. The shared `MachineCodeCache` also fingerprints relocations.
  Workspace import mirrors now repair a cached API copy that differs from captured bytes
  even with the original size and timestamp. Importing implementations still creates
  dependencies that public API fingerprints alone cannot describe.
- Evidence. In a three-module workspace, a private implementation edit relinks both
  ordinary callers and a public signature edit recompiles both, even with unchanged
  archive bytes. Replacing an archive at the same size and modification time can reuse
  the old output. Private generation preflight detects the byte change and rebuilds
  only the caller that consumed the recorded fact. An absent record clears that fact
  while leaving the ordinary peer warm. Final artifact ownership still needs integration.
- Next: define separate immutable caches for typed bodies/summaries and native variants. Key variants
  by body, referenced types/constants, compiler/IR schema, target/CPU, semantic configuration,
  optimization policy, and relevant profile identity.
- Dependencies: track imported private bodies, propagated effects/value facts, specialized arguments,
  binding resolution, and devirtualization assumptions. Include negative/global facts: adding a
  target or caller may invalidate uniqueness or all-callers proofs without changing an old body.
- Publication: content-addressed records, atomic completion, schema rejection, concurrent readers,
  cancellation-safe writes, and consumer-owned writable caches for read-only packages. Logical
  identity should allow harmless path relocation without confusing distinct builds. Track generated
  and compile-time inputs through the build model; untracked environmental dependencies prevent reuse.
- Done when: private edits invalidate affected callers/variants, unrelated edits retain hits,
  target/configuration/summary/profile changes cannot reuse stale code, and interrupted concurrent
  builds cannot publish partial artifacts. Measure cold, warm, and edit/rebuild costs separately.
- Related: compiler.optimization.106, compiler.optimization.108, compiler.build.030.

### compiler.optimization.110 — Infer interprocedural memory and value summaries

- Evidence: `SymbolFunction` already carries borrow/escape/release summaries; API publication exports
  `BorrowSummary` and `ReadOnly`; LICM and selected post-allocation passes consume direct readonly
  calls. Extend this foundation instead of introducing a separate incompatible effect system.
  Missing noncapture costs a reload per inner iteration in `Array` loops: after `resize`
  receives the array's address, a byte sieve and a Life step reload `Array.buffer` from the
  frame on every iteration, since any pointer store may hit the escaped slot. The existing
  stores summary covers only global destinations and cannot prove noncapture.
  Hoisting `next.buffer` by hand out of the Life step measured no gain (87.4 vs 87.7 ms, and
  79.2-84.2 vs 80.3-81.7 ms over six builds shifting the step by 64-byte multiples): the
  reload hits L1 beside a store, so the case for noncapture rests on what it unlocks (LICM of
  loads that feed addresses, vectorization), not on the reload itself. The byte sieve of the
  `swag` bench agrees: hoisting `flags.buffer` by hand cuts its executed instructions by 18%
  (1.479G to 1.220G under cachegrind) and its time not at all, since the strided stores miss
  D1 as often as gcc's and clang's do (55.8M write misses each); the sieve runs at gcc's speed.
  A 256x256 `f64` matrix product over three `Array` locals shows what it unlocks: its `j` loop
  reloads `b.buffer` and `c.buffer` for each element and stays scalar, 0.48 s for 40 products
  against 0.32 s for g++ -O2. The same loop over slices taken before it vectorizes: 0.095 s.
  A sound fact needs bottom-up callee summaries: `resize` reaches `grow`, `reserve`, `realloc`
  and an allocator interface call, while callers only wait for leaf callees before lowering,
  and the sema borrow masks are lifetime facts, not capture proofs.
  Noncapture would also end a relocated local's lifetime at its relocation: `insertionSort`
  resets and drops the string it holds aside after each insertion, because passing it to
  `compare` or to a user `<=>` counts as an escape. Ignoring the operator escape measured within
  noise on a 200k-string sort, so this alone does not justify the work.
- Evidence. In a matched Release static-library import, an ordinary pointer load and
  `Swag.atomicLoad` both export `BorrowSummary` with `writesNothing: true` and
  `observesExternal: false`. Each caller still reloads a private global inside its loop after the
  out-of-line call. An otherwise identical ordinary load with explicit `ReadOnly` lets LICM
  hoist that load into the preheader. All three callers return 2,688. The imported borrow
  summary needs a separate ordering fact before it can authorize the same motion.
- Next: summarize reads/writes by parameter-derived/global region, capture, allocation/release,
  ambient-state access, callback effects, and return ranges/nullability/alignment/argument relations.
  Compute transitive facts over recursive components and serialize them with their body/configuration.
- Consumers: preserve facts through calls in value numbering, load/store elimination, LICM, and
  range propagation. Unknown external/indirect behavior remains unknown. Keep noncapture, readonly,
  purity, no-alias, termination, and failure distinct; model atomics, volatile accesses, TLS/context
  mutation, aliasing, and reentrant callbacks.
- Proof: deleting an unused call also needs termination/error and other observable effects to permit
  removal; readonly alone is insufficient. Reuse existing borrow proofs where their meaning matches,
  without treating a lifetime guarantee as a stronger alias guarantee.
- Done when: a third-party readonly helper preserves an unrelated load without being inlined;
  transitive writers/callbacks invalidate it; recursion converges; summary-only imports help callers
  even when their bodies are not imported.
- Related: compiler.optimization.108, compiler.optimization.109, compiler.optimization.020.

### compiler.optimization.111 — Inline ordinary functions across module boundaries

- Evidence: the namespace guard in `shouldAutoInline` in `SemaInline.cpp` prevents automatic
  intermodule inlining. Its signature/body exclusions are correctness boundaries; deleting the guard
  or marking every export `Inline` does not implement general importing.
- Evidence. On one Core archive, explicitly published equality bodies reduce paired
  CPU to 0.48x for a `Guid128` lookup and 0.69x for a String comparison, with equal
  checksums. The GUID caller already passed its receiver by address. Import removes
  the call and boolean materialization. Explicit publication changes the API bytes
  and points the inline debug rows at generated source.
- Next: once std publishes leaf bodies under the unchanged public policy
  (compiler.optimization.106), widen the cross-module policy on measured cases: implicit-member
  methods the parser leaves unmeasured (`String.opEquals`, 37-48 sites a consumer), receivers
  passed by address (`Guid128.opEquals`, 21), and the in-loop wrapper bonus. Then inline resolved
  unannotated callees from any eligible module through typed bodies, folding caller constants
  immediately, and expand supported shapes with focused regression coverage.
- Cost model: estimate residual work after substitution, loop depth/frequency, duplicated code,
  register pressure, frame growth, and downstream vectorization. Bound total caller growth,
  recursion, imported bytes, and compilation work. A single-caller bonus requires proof that the
  final call/body can disappear; share growth budgets with unrolling.
- Semantics: retain effective callee contracts, evaluation order, cleanup, and unique storage.
  Preserve canonical bodies for remaining calls/observed addresses. Honor `Never` and `NoInline`;
  define interaction with explicit `Inline` without incidentally changing its semantics.
- Done when: profitable unannotated helpers and private helper chains in unrelated packages
  inline automatically, forbidden/oversized cases remain calls, and runtime, size, compile-time,
  and memory results justify the default policy. Import visibility never changes source validity.
- Related: compiler.optimization.107, compiler.optimization.108, compiler.optimization.110,
  compiler.codegen.002, compiler.optimization.022.

### compiler.optimization.112 — Specialize ordinary calls on constants and known callbacks

- Evidence: a call whose arguments are all constant already folds through
  `SemaJIT::tryRunConstCall`, and value generics clone per constant (`GenericInstanceKey`); a
  partially constant call to an ordinary function runs the general body. Inlining is the only path
  that delivers a call-site constant to a callee, its selection (`Parser::finalizeAutoInlineCandidates`,
  `shouldAutoInline` in [SemaInline.cpp](../src/Compiler/Sema/Helpers/SemaInline.cpp)) never reads
  the arguments, and there is no Micro-level inliner.
- Evidence: the `swag` bench `murmur` calls core `Hash.murmur3` with `13 + (off & 31)`. The
  caller's Micro passes already prove 13: the call site is `mov $0xd, %edx`. A `NoInline` local copy
  with `len = 13` set on entry runs 34 instructions a hash against 50 for the general body
  (cachegrind; Micro 76 to 34), 76-93% of what inlining saves. Marking core `murmur3` `Inline`
  saves 18.0 instructions a hash over the whole program (386.9M to 368.0M, 4.9%); gcc -O2 runs 36
  an iteration against Swag's 65. `murmur3` is a 284-token body with a call, so it exceeds the
  automatic inline size even once bodies are visible (compiler.optimization.106).
- Evidence: one `swag` build (core, runtime, bench; throwaway sema instrumentation) has 16,393
  residual direct calls (not inlined, not intrinsic). 2,602 (15.9%) pass a sema constant, 108 of
  them across modules. Most constants are data (allocation alignment, messages, syscall numbers,
  serialization ids) and gain nothing; the control uses are mode flags on cold paths
  (`addBytes(contiguous)`, `compress(last)`, `seek(origin)`, `typeCmp(flags)`). Of the 19 bench
  kernels, only `murmur` has a hot call with a constant argument.
- Evidence: a sema clone is the wrong level. Sema never sees murmur's constant, and binding `len`
  to 13 makes `13 * m` raise a compile-time `integer overflow` that the general body never reports.
- Evidence. A private compiler clone binds the constant to the incoming virtual value
  before optimizing. Its body matches the 204-byte handwritten clone. The two proven
  length-13 calls use it while the neighboring length-19 call keeps the canonical target.
  An extra clobber rejects redirection. Capturing facts only on machine-cache misses
  loses both specializations after a reconstruction with cache hits.
- Next: specialize after the caller's Micro passes, within one module. Trigger on a direct call
  that passes an immediate or a function address in an argument register, when the callee's Micro
  feeds that parameter into a compare, branch, loop bound, shift count or switch index. Regenerate
  the callee's Micro, load the value on entry, and optimize it. Keep the variant
  `(callee, position, value)` only when it saves at least 15% and 8 instructions, and redirect the
  call to it. Prove it on a local copy of `murmur3` (76 to at most 36 Micro instructions), with no
  variant kept for `realloc(alignment)`.
- Then: clone across modules from the bodies compiler.optimization.106 publishes by default, with
  no opt-in export attribute. The producer marks a leaf body of up to about 512 tokens as clonable
  when a parameter reaches a control use and publishes it beside the auto-inline bodies, std first.
  The consumer clones a private variant; the canonical symbol stays called when no variant wins.
  Target bench `murmur` at no more than 50 instructions an iteration with the clone and 47 inlined.
  Fold the proven one-trip block loop and the immediate-by-immediate `imul` that the variant keeps.
- Deferred: constant propagation without cloning waits for compiler.optimization.108 and for a
  decision on whether `NoInline` also forbids it (bench kernels receive their sizes from `main`).
  A parameter-level "constant if known" attribute waits for a case that needs a compile-time
  algorithm choice, such as formatting with a constant format. `Macro` with `#isconstexpr` covers
  this today: `#isconstexpr` of a parameter is true in a macro and false in an `Inline` body.
- Evidence. The real MurmurHash64A loop already sees length 13 in pre-allocation Micro.
  Retargeting only its direct call to an ABI-equivalent clone reduces 70.1 to 53.1
  instructions per hash. Two paired CPU series improve by about 14% and 22%. Retaining
  the canonical address-taken body and the clone grows `.text` by 256 bytes (0.58%).
  Dynamic and indirect lengths match the reference. A constant seed retains the same
  instruction count and callee size.
- Policy: at most 4 variants a callee and 3% more code a module, charged to the budgets shared
  with inlining and unrolling. Never for the JIT, below `-O2`, or for bodies with `global` or `tls`.
  `MachineCodeCache` keys each variant by its input IR; panic-only paths do not count as gain.
  Cross-module variants require the identity proof of compiler.optimization.106.
- Done when: the Micro cloner keeps only variants that measure faster, with code growth within 1%
  and compile time within 2% on core and the benches; bench `murmur` comes within 15% of gcc
  through a published std body with no annotation; data and cold constants produce no variant;
  and general callers stay correct.
- Related: compiler.optimization.106, compiler.optimization.107, compiler.optimization.108,
  compiler.optimization.109, compiler.optimization.111, compiler.optimization.113,
  compiler.optimization.120.

### compiler.optimization.113 — Devirtualize interfaces, callbacks, and stable context regions

- Evidence: `SemaInline::tryInlineCall` leaves dynamic interface dispatch intact. Global value flow
  can establish targets more precisely than an interface type; local source availability alone does
  not prove a closed implementation set.
- Next: track function/interface targets through construction, assignment, parameters, returns, and
  closures, then replace proven singleton targets with direct calls across modules. Preserve receiver
  adjustment, capture layout, lifetime, and canonical function identity.
- Expansion: identify regions with a stable allocator, writer, comparator, or other interface value,
  using context read/write summaries. Specialize their call chains for that proven context; stop at
  mutation, unknown callbacks/reentrancy, or external escape.
- Boundaries: exported interfaces, plugins, shared libraries, and unknown FFI callbacks retain
  open-world behavior. Profile-dominant targets may get guarded fast paths with complete fallbacks;
  frequency never proves that other targets are impossible.
- Elsewhere: [LLVM WholeProgramDevirt](https://llvm.org/docs/doxygen/WholeProgramDevirt_8cpp_source.html)
  demonstrates whole-program virtual-call reasoning.
- Done when: a third-party interface pipeline becomes direct where proven, dynamic implementations
  still work, new reachable targets invalidate cached proofs, and context mutation/reentrancy defeats
  invalid region specialization.
- Related: compiler.optimization.108, compiler.optimization.110, compiler.optimization.112.

### compiler.optimization.114 — Specialize aggregate transport and internal signatures

- Evidence: compiler.optimization.022 owns a local aggregate-copy gap. Cross-module body/use
  information additionally permits changing internal calls instead of transporting the entire
  public ABI representation.
- Evidence. A bounded System V indexed aggregate return control removes eight
  instructions and eight explicit memory operations per particles loop iteration.
  The 6,000 result lanes agree bit for bit. The Win64 control requires its indirect
  return buffer for alias and failure semantics and retains byte-identical code.
- Next: create an internal worker taking only needed scalar fields and returning consumed values;
  keep a canonical ABI entry for external/indirect/unrewritten calls. Apply argument promotion,
  unused-argument elimination, return decomposition, and caller return-storage reuse.
- Proof: preserve by-value snapshots under alias writes, argument effects, copy/drop hooks, moves,
  failures, and address identity. Unused result fields do not authorize removing observable work.
  Materialize objects whose address, layout, or whole-object operations remain observable.
- Expansion: scalarize short-lived aggregates through module boundaries and feed existing
  memory-to-register/vectorization passes. Keep the existing local copy-materialization entry as
  the owner of that defect rather than duplicating its work here.
- Done when: eligible third-party aggregate round trips lose redundant copies/hidden return
  storage, external wrappers retain their ABI, and alias/lifecycle regressions prove value semantics.
  Report throughput, frame size, and code size.
- Related: compiler.optimization.107, compiler.optimization.110, compiler.optimization.022.

### compiler.optimization.115 — Eliminate proven temporary allocations across calls

- Evidence: borrowing, escape, release, and ownership analysis already exists; imported bodies can
  expose producer/consumer lifetimes hidden by module calls. Nonescape alone does not permit
  suppressing allocations with observable behavior.
- Evidence. A borrowed 1 KiB buffer removes a temporary allocation from a Pixel KTX2
  level and reduces CPU by 4.6% to 6.0% on the raw-level controls. A compressed check
  has no repeatable gain. The local-stack control reserves 1,304 additional bytes.
  An allocator refusing the original request observes a panic that borrowed storage
  avoids, even though successful decoded pixels agree.
- Next. Evaluate explicit caller-supplied scratch for repeated levels. Preserve the
  default allocator contract and match cleanup and decoding diagnostics.
- Proof: preserve allocator hooks, allocation failure behavior, finalization, address comparisons,
  alignment, provenance, and diagnostics required by the configuration. Custom allocators may
  observe every operation. If current semantics lack the necessary freedom, first decide a narrowly
  scoped explicit contract rather than silently changing those semantics.
- Expansion: eliminate redundant ownership transfers/copies along the same lifetime and fuse
  construction/consumption where effects allow it. Bound stack growth; reject unbounded promotion.
- Done when: an ordinary dependency pipeline loses a measured temporary allocation while escapes,
  observable allocators, failures, and cleanup ordering retain their behavior. Report allocation count,
  stack footprint, compilation cost, and runtime.
- Related: compiler.optimization.110, compiler.optimization.113, compiler.optimization.114.

### compiler.optimization.116 — Carry intermodule proofs into loop and vector optimization

- Evidence: Micro already has LICM, induction analysis, unrolling, and SLP. Existing leads identify
  lost alias/range facts; imported bodies can expose simpler loops and stronger facts to these passes.
- Evidence. A 40-product Release matrix over imported Core arrays reloads two descriptors
  inside the inner loop. Imported `toSlice` retains the descriptor loads. Snapshotting both
  row buffers before the loop emits AVX2 and reduces paired CPU time to 0.138x with equal
  result bits. In a formed-row control the two descriptor-overlap checks are independent
  of declared `ReadOnly`; projecting the buffers removes both and preserves the real
  data-overlap check. A separate 64-bit row-plus-index form can block vectorization.
- Evidence. A full-width affine index control preserves the descriptor and data
  overlap checks and lowers the unchanged Core Array matrix to 0.157x paired CPU.
  An inherited narrow-index case shows that a store can initialize a pointer before
  a later read follows it. A vector path must respect that dependency when hoisting
  descriptor loads to its preheader.
- Next: propagate proven lengths, strides, alignment, disjoint regions, and return ranges through
  calls. Remove repeated enabled guards, hoist stable memory, simplify induction, and expose
  vectorizable work after specialization/inlining.
- Expansion: investigate bounded loop unswitching, runtime alias/alignment versioning, loop
  vectorization, and producer/consumer loop fusion where dependence/effect proofs permit. Keep the
  general path when a runtime precondition fails; coordinate growth with inlining and unrolling.
- Semantics: respect signed arithmetic/overflow, configured FP behavior, traps/error order, zero-trip
  loops, atomics, and observable memory. This work does not change safety-guard defaults.
- Done when: loops crossing third-party helper boundaries retain facts and gain demonstrated
  optimization; overlap, changing lengths, overflow, and guarded fallback cases remain correct.
  Existing local gaps remain with their existing entries.
- Related: compiler.optimization.110, compiler.optimization.111, compiler.optimization.112,
  compiler.optimization.020, compiler.safety.008.

### compiler.optimization.117 — Inline fast paths while sharing cold continuations

- Evidence: `MicroColdBlockLayoutPass` moves selected cold blocks within a function, but whole-body
  inlining can still duplicate refill, allocation, and error paths. Current allocator comparisons
  are not attributable: Java drops tree references after checking them, while Swag visits and frees
  each node inside the timed region.
- Evidence. A matched tree workload frees every node in both runs. A shared cold
  continuation in a rebuilt Core reduces `.text` by 7,680 bytes and its imported
  tree executable by 832 bytes, with identical hot allocation counts. At 674,478
  nodes, the 53 cold calls add 795 instructions. Linux verifies custom dispatch,
  failure locations, cleanup, and unwind through the helper.
- Next. Validate the same narrow Core source change with a Windows producer and
  imported consumer, including failure locations and stack walking.
- Contracts: preserve live-in/live-out values, stack and borrow lifetimes, cleanup ownership, error
  edges, and source locations. Share continuations only when state, effects, and identity permit.
- Done when: a package-local refill or checked-operation pattern gains an inlined fast path and one
  correct shared slow path, growth is bounded, and failure/cleanup/stack-walking coverage passes.
- Related: compiler.optimization.111, compiler.optimization.114, compiler.optimization.120.

### compiler.optimization.118 — Extend precise callee register contracts beyond leaves

- Evidence. Tracking proven same-file expansion removes 48 bytes from `String.append`
  and about 24M instructions across four million copies. Five pinned cold Core
  pairs measure 1.009x CPU and 1.005x RSS. Opaque wrappers and move controls retain
  their code, and 43 selected Core cases pass with the original and trial compilers.
- Evidence: lowered callees containing a call still publish the full ABI clobber mask. A wider
  leaf rule reduced memory traffic but slowed a map probe through different register assignment.
  Joining all direct callees after lowering raised fresh Core peak RSS by 21.5%.
- Evidence: the private `memcmpDifferenceIndex` now expands as a macro, so its five calls
  leave no dependency that hides `memcmp`'s leaf clobbers. The emitted `memcmp` is byte-identical.
  The Wordfreq benchmark phase uses 5.6% less median CPU with all 5,000 results identical.
- Next: explain the earlier map probe regression before widening leaf eligibility. Extend published
  masks to transitive callees with selective acyclic ordering and conservative recursion,
  preserving caller values only in proven registers.
- Expansion: measure cluster-specific internal conventions and extend Linux sibling calls to
  wrappers with frames, stack arguments and other ABIs where unwind and stack contracts hold.
  Keep canonical ABI entries for external, indirect and address-taken uses.
- Constraints: invalidate callers when a callee contract changes, bound build serialization,
  and keep unknown calls, instrumentation and patchable targets conservative.
- Done when: noninlined helpers permit fewer caller spills, recursive and opaque calls stay
  correct, and runtime savings justify image size and build costs.
- Related: compiler.optimization.108, compiler.optimization.109, compiler.optimization.114.

### compiler.optimization.119 — Recompute whole-image liveness after specialization

- Evidence: `partitionArchiveObjects` already emits one function/read-only allocation per archive
  member; `PELinker::resolveSymbols` extracts demanded members and folds some identical functions/
  data. Transformations can create new dead code/data and reveal equivalence before machine emission.
- Evidence: the COFF per-function cache now verifies that every relocation target belongs to
  its saved member. A warm Windows rebuild had reused offsets into discarded read-only data
  and returned `inf` for a finite sum. Old self-contained cache entries remain eligible.
- Evidence. The ELF cache now follows self-contained member relocations and preserves
  only the final native roots of a warm executable. The regression fixture keeps 182
  functions on both builds and reuses the unaffected caller immediately, with identical
  output. The old warm build emitted an additional function that the caller had inlined.
- Next: extend precise emitted-reference reachability to remaining library and data roots.
  Global initialization scans root every recorded constant/function target even when its
  allocation is not emitted. Recover precise roots without dropping initializer
  effects, exports, address uses, callback registrations, interface tables, runtime type
  information, TLS, or explicitly retained symbols.
- Foreign archives: Scope uses only the GLSL frontend of Shaderc, but the bundled Windows
  archive also carries the HLSL one. Measure a GLSL-only MSVC archive.
- Linux Shaderc prelink probe. GCC 14 full LTO across the pinned dependencies
  reports conflicting SPIR-V enum definitions between glslang and SPIRV-Headers
  and fails in LTO partitioning. Optimizing SPIRV-Tools alone before passing a
  native relocatable object to the existing archive recipe avoids that dependency
  boundary. A native shared-library probe linked with the system C++ runtime
  shrinks by 432,480 bytes. Its 41 successful shader inputs yield identical
  SPIR-V, and seven alternating compile batches have a median paired change of
  -0.57%. Measure the complete Scope executable and hardware-backed model
  workloads before adopting a separate SPIRV-Tools prelink in packaging.
- Expansion: omit unreachable bodies, data, and metadata edges; remove initialization only when
  its effects permit; recover granularity where unrelated writable globals share an object.
  Evaluate semantic merging of specialized/generic bodies beyond byte equality while preserving
  observable function/data addresses and mutable-storage identity.
- Boundaries: reflection and dynamic lookup contribute roots under their actual contracts.
  Unknown external behavior stays conservative. Debug provenance must not unnecessarily retain
  executable code, and unused globals do not imply effect-free initializers.
- Done when: specialized third-party features lose their unused implementation/data closure,
  registered callbacks and reflection survive, initialization order/effects remain correct, and
  text/data/startup gains are measured against the existing linker.
- Related: compiler.optimization.108, compiler.optimization.112, compiler.optimization.113.

### compiler.optimization.120 — Collect and consume stable application profiles

- Evidence: no general profile-feedback pipeline was found in the inspected optimization/linking
  paths. Call frequency, branch bias, and target/value distributions can distinguish profitable
  specialization from harmful code growth.
- Evidence: two particle inputs with identical per-PC five-outcome frequencies took 28.0 and
  112.4 ms with the same branch code. The selection code took 43.1 and 43.4 ms. Cachegrind
  reports 5.5M extra misses for the faster branch input. Keep unrolled PCs distinct and qualify
  prediction models against native measurements.
- Evidence. A private native collector preserves two logical clone identities across a
  512-byte relocation and matches independently reconstructed histories on all six particle
  inputs. Its versioned sidecar rejects mismatched compiler, body, configuration, and schema.
  Merged counters saturate on overflow. Across 13 pinned pairs, full collection costs 53.3% on
  Periodic2 and 24.8% on Euler2. Sampling one in 16 whole calls with the ordinary branch PCs
  held fixed costs 19.6% on Periodic2. The Euler2 difference falls within repeat variation.
  The ordinary warm executable retains its bytes, modification time, and result.
- Next: start with opt-in function/call/branch instrumentation in selected functions. Measure
  the cost of collecting bounded contiguous outcome windows before collecting full histories.
  A five-outcome histogram requires 256 bytes per site per thread with 32-bit counters.
  Retain stable logical identities,
  including imported/inlined origins. Define versioning, merging, saturation, workload weighting,
  and matching to compiler/configuration/body identity.
- Expansion: bounded indirect-target and useful value histograms, followed by a separate assessment
  of sampling import on supported platforms. Attribute counts through cloning/inlining/outlining
  without double counting or applying old binary addresses to a new layout.
- Consumption: feed inlining, specialization, devirtualization, loop decisions, and cold paths.
  Missing/partial/stale profiles fall back predictably with decision records. Profiles guide
  profitability; they never prove an unobserved branch/target impossible.
- Done when: training and held-out workloads show repeatable benefit, collection overhead and
  storage are measured, profile changes correctly affect variants/caches, and unprofiled or changed
  dependencies compile correctly.
- Related: compiler.optimization.109, compiler.optimization.112, compiler.optimization.113,
  compiler.optimization.117.

### compiler.optimization.121 — Optimize final code and data layout with retained structure

- Evidence: final layout still needs metadata across object and cache boundaries. On Granite
  Rapids, `bench3 atoi` varied from 115 to 163 ms across 64-byte shifts because of exact
  taken-branch address combinations. Static address-bit rules did not generalize. In
  `bench3 indirect`, splits between the call's return address and back edge increase latency;
  moving just the small target functions does not. Keep counting the caller's full loop.
- Evidence: a line-fitted function and its loop start on 64-byte boundaries in linked Linux
  executables on both a cold build and an unchanged-function cache hit, even when the addresses
  move between links. Grouping and hot/cold layout still need their own metadata.
- Evidence. ELF function definitions and aliases now retain their exact code lengths
  across objects and relinks. The 804-byte leaf and 24-byte caller keep the same final
  bytes and unwind ranges on cold, warm, and provider-relinked builds. In a fixed-size
  Atod layout control across four instruction-address phases, adding 64 KiB to the direct
  call displacement leaves both simulated instruction-cache miss counts equal in every
  near/far pair. Native CPU timings do not establish an ordering benefit.
- Next: retain the metadata needed to order functions by measured call locality, with a
  deterministic fallback. Compare shifted builds on both sides to account for address-sensitive
  variance.
- Expansion: measure instruction-cache behavior and size before hot/cold splitting, nearby
  constants, profile-aware alignment or final-distance branch relaxation. Respect displacement
  and identity constraints. Keep relocations, unwind records, debug ranges, symbols and cached
  offsets consistent as final sizes change.
- Done when: large modular consumers show reproducible locality gains in valid images,
  stack-walking/debug fixtures pass, and size, startup, runtime and build costs are measured.
- Related: compiler.optimization.118, compiler.optimization.119, compiler.optimization.120.

### compiler.optimization.122 — Partially evaluate dependency code and freeze eligible data

- Evidence: Swag already has compile-time execution and purity analysis. Imported resolved bodies
  could extend constant reasoning to ordinary functions with partly static inputs without explicit
  compile-time annotations at every call.
- Evidence. A scratch build precomputes six real Nikon RAW Huffman tables and keeps
  codebook choice, predictors, input bytes, and errors at runtime. An independent table
  generator matches all 24,576 entries and both variants pass the six native checks.
  This saves 896 bytes of text and adds 98,160 bytes of read-only data. Repeated tiny
  strips are faster. The 2,048 by 128 strip and 4,096 by 3,072 full-image timings fall
  within repeat variation.
- Next: reuse typed-body evaluation for bounded pure computations with known inputs, or residualize
  partly known computations into smaller runtime bodies. Do not replay module setup or execute
  arbitrary effectful dependency code while trying an optimization.
- Expansion: precompute deterministic dispatch/parsing tables, immutable initialization, and
  schema/format-dependent work when inputs and target behavior are known. Keep data relocatable
  and shareable; host-process pointers are not target-program addresses.
- Proof: preserve observable I/O/state, nondeterminism, allocation effects, and failure timing.
  Respect target integer/FP semantics and configuration. Bound steps, recursion, memory, and output
  size; exhaustion retains the runtime computation.
- Done when: ordinary third-party computations lose proven static work, partial inputs yield
  bounded reusable residual bodies, host/target differences are respected, and unsupported/effectful/
  expensive computations reliably remain at runtime.
- Related: compiler.optimization.107, compiler.optimization.110, compiler.optimization.112,
  compiler.optimization.119.

### compiler.optimization.123 — Generate profitable CPU variants across source modules

- Evidence: a final application may target a known CPU or a baseline with optional extensions.
  Source-visible dependency kernels can follow the same target policy as their callers instead of
  being limited to a separately built library's instruction selection.
- Evidence. The current `--cpu` string reaches both a static provider and its consumer.
  Switching between two handwritten fixed variants and runtime dispatch rebuilds both modules
  even though their API bytes match. Warm builds retain their bytes and modification times.
  The same dispatched executable selects its AVX2 path on emulated Haswell and packed
  rotates on the native host with equal results. In real Core ChaCha20, masking the existing
  packed-rotate query takes 1.36x the median CPU across 22 pairs at identical code addresses.
  The baseline and optional paths both match OpenSSL across all 16,421 output bytes.
- Next: prove consistent fixed-target propagation through imports/caches/specialized callees,
  then prototype two measured kernel variants behind one baseline-safe dispatcher. Select kernels
  by cost/profile evidence instead of cloning whole dependencies.
- Boundary: reuse the optional-feature query and dispatch contract owned by platform.portability.103; this
  entry owns variant generation and reuse across source-module boundaries.
- Scope: account for OS-enabled vector state as well as CPU features; isolate unsupported
  instructions behind the guard; hoist dispatch outside hot loops when stable. Preserve canonical
  exported/address-taken identity, unwind, and debug behavior.
- Policy: bound variant count and code growth, key profiles/caches by feature sets, and omit dispatch
  for fixed-target builds. This is ahead-of-time multiversioning; deploying the compiler's JIT
  inside applications would require a separate runtime/deployment decision.
- Done when: a third-party kernel has a measured faster variant on supporting hardware, the
  baseline runs on the declared minimum target, dispatch is correctly gated/amortized, and build
  cost plus artifact growth justify the chosen variants.
- Related: compiler.optimization.109, compiler.optimization.112, compiler.optimization.120,
  platform.portability.103.

### compiler.optimization.124 — Evaluate private data representation specialization

- Evidence: global use/escape facts can expose internal data, but source availability alone does
  not allow changing Swag layout, reflection, addresses, or serialized representations. This is
  an exploratory outcome after the shared proof infrastructure.
- Evidence. Pixel SVG contour nodes can shrink from 40 to 24 bytes while preserving
  candidate order and original contour pointers. This saves 256 KiB at 65,536
  contours, with no repeatable grouping CPU gain. A supplied allocator observes
  the smaller allocation requests even though the node layout is private.
- Next. Limit further automatic layout trials to regions whose representation and
  allocation callbacks are both proven unobservable under the active contract.
- Proof: account for offsets, size/alignment queries, pointer arithmetic/casts, whole-object copies/
  comparisons, reflection, serialization, FFI, debug inspection, concurrency, and identity. Preserve
  observed representation or establish a correct boundary conversion. Do not silently redefine
  ordinary public/source-observable types.
- Decision: determine whether current semantics admit useful cases or a narrowly scoped explicit
  representation-freedom contract is needed. Any language/API change follows its own syntax,
  documentation, and compatibility workflow; this plan does not preselect one.
- Done when: the investigation delivers a legal measured prototype and bounded implementation
  decision, or establishes why the benefit does not justify the required semantic freedom.
  Speculative transformations must not become default behavior without that evidence.
- Related: compiler.optimization.110, compiler.optimization.114, compiler.optimization.115,
  compiler.optimization.119.

### compiler.optimization.133 — Calibrate optional optimizer work independently of convergence guards

- Evidence: two earlier probes reached no pre-RA/post-RA stops and often changed code in the
  final pre-prologue sweeps. Reducing SLP depth from 512 to 32 doubles a supported deep chain's Micro
  instructions. Timing controls remain too noisy to select a replacement default or O3 multiplier.
- Evidence. Every appended SLP plan instruction now counts against the cap, including
  recursive unwind and stores. An exhausted seed releases its pending work. A 192-deep
  fixture needs 194 instructions, stops at 193, and matches the default artifact at 194.
  With the default cap, the four deep cases and 32 representative cases retain their
  original code. The representative fixture reaches 52 instructions. Paired compile
  timings did not establish a better default.
- Next: use `--optimizer-remarks` to identify SLP rejection reasons and record sweep details
  to measure late useful rewrites. Count retained instructions and failed
  exploration separately. Measure selected policies on a quiet machine, keeping convergence
  guards, optional work, output growth and pressure independent.
- Done when: representative paired campaigns identify repeatable Pareto improvements, the chosen
  defaults preserve the relevant code/semantic boundaries, and any O3 policy increases useful work
  without changing arithmetic, FP or allocation-feasibility contracts.
- Related: compiler.optimization.029, compiler.optimization.032, compiler.codegen.007.

### compiler.optimization.134 — Share the cleanup of a function's failure exits

- Evidence: each `try` that can leave a function emits the deferred drops of the live locals
  at its own exit. The TLS fast test and `__hasErr` fallback converge at that exit on both native
  targets. Releasing the local built in the return slot on failure took
  `TrueType.parseCffFont` from 120 to 588 inlined drop calls and 1 033 to 2 180 final instructions
  in release; 104 other fallible constructors grew the same way (+3 266 instructions in all).
- Evidence: a machine-level cross-jump before emission (identical runs ending in a jump to the
  same label, relocations compared by target) is no substitute. On compression-benchmark it
  saved 912 bytes of 500 726 but executed 4% more instructions (82.5M to 85.8M in zlib decode):
  without profile data it also merged hot paths. Restricted to runs that call out, it matched
  nothing, because each failure branch calls its drops at its own source location, which a
  shared copy must keep for traces. The sharing has to be decided where the scope is lowered.
- Evidence. A private two-owner Windows proof emits two independently unwindable helpers
  for four sites. Code without a PDB shrinks from 2,286 to 2,184 bytes and `.pdata` grows by
  24 bytes. All nine failure and four success paths preserve the error and drop order.
  The PDB resolves four distinct caller PCs. An offline `.swagdbg` split at the return PCs
  resolves the same lines without a PDB. The real `TrueType.parseCffFont` stays at 4,919 bytes
  across 47 passing native tests. Its 16 failure arms depend on indirect return storage and
  already-resolved recursive drops, which the proof excludes.
- Scope size evidence. In the 45,889,280-byte Linux Release image built with the packed
  Shaderc archive, `Document.loadProjection` occupies 1,122,207 code bytes. It has 53,096
  direct calls to `String.opDrop`, accounting for 690,248 bytes with their adjacent stack
  adjustments, before argument setup. `Reader` stores eight `TablePaintState` values, each
  with three arrays of 63 `TableEdgeCarry` values. Constant-count lifecycle lowering
  unrolls each array recursively, and the same drop sequences appear on multiple exits.
  The full image has 84,319 direct `String.opDrop` calls in 38 functions that each contain
  at least 128 such calls, accounting for 862,180 bytes with adjacent stack adjustments.
  Measure bounded lifecycle loops and shared cleanup separately. Use valid DOCX files and
  early and late failure paths to check load time, drop order, and stack use.
- The Scope reader now scans the first section into a `PageLayout` and lends its one `Reader`
  to the fallible body projection. A same-compiler Linux Release build of Scope drops from
  51,654,312 to 50,650,936 bytes. `Document.loadProjection` goes from 1,122,207 to 106,320
  code bytes and its `String.opDrop` call sites from 53,096 to 7,250. The projection helper
  adds 6,559 bytes. Eight alternating pairs per document in a CPU-pinned process produce
  identical HTML and tracked-change output. Median paired load times improve by 6--25% on
  three fixtures, vary by +0.15% on the large Internet Governance report, and vary by +2.00%
  on Christmas Carol, with its individual pairs ranging from -2.83% to +5.98%. The fixed-array
  expansion still applies in other callers.
- Lifecycle loop proof. A native Linux Release fixture with a 63-element drop verifies
  the call count, aggregate values, and element order. The unrolled array drop emits
  761 code bytes, the counted loop 55 bytes, and groups of seven with a dynamic tail
  251 bytes. Ten runs of each variant pinned to one CPU, with variant order reversed
  halfway through each run, have median times of 560.42, 566.71, and 588.97 ms for
  four million drops of the whole array. These measurements exercise a small synthetic
  hook. They establish the size trade-off and do not establish parity for the DOCX viewer.
- Tail-merge evidence. A pass over the final operations merged the identical runs in front of a
  common label, return or trap, limited to runs that call out. It removed 290,928 bytes from
  Linux Release Swag Capture and 208,984 from Swag Vault without executing more instructions
  in the video, PDF and compression workloads. Merged calls then reported the source line of the
  retained copy. Requiring one source location for each merged call left 53,376 and 49,248 bytes,
  so the pass was dropped.
- Shared lifecycle calls. A struct whose lifecycle makes at least three calls now runs through its
  generated wrapper, and constant arrays of more than four elements run in a counted loop. With
  the earlier stack-frame change, the same sources give Linux Release images of 15,398,424 bytes
  for Swag Vault (from 15,854,144), 23,624,064 for Swag Capture (from 24,508,312) and 49,372,816
  for Swag Scope (from 51,932,288). Each call keeps its source line. What remains is one call per
  live local at each exit, and the error-frame calls around it.
- Next: share cleanup between sites only when the live actions match and every triggering source
  location remains visible in runtime stack traces. Check the cleanup and source-location records
  together. The runtime can report source locations even when full debug information is disabled.
- Done when: a fallible constructor with several `try` calls emits its live-local drops once per
  scope rather than once per failure branch, with failure-path drop counts unchanged in the
  `native` lifecycle tests.
- Related: compiler.optimization.117.

### compiler.optimization.138 — Extend loop reductions and finish vector memory profitability

- Evidence: the existing vectorizer retains scalar tails and proves disjointness or checks
  a runtime address window for accesses involving a store. It handles dynamic-bound byte sums,
  wrapping integer sums and bitwise reductions, 32-bit signed/unsigned min and max,
  and narrow 8/16-bit elementwise arithmetic. Signed 64-bit reductions use AVX2 compare
  and blend for sufficiently long loops. In matched Release loops over 16,387 elements,
  the minimum alone gains 3.35x and the min/max pair gains 2.46x. The 31-element scalar
  control is flat. The paired function grows from 50 to 549 bytes.
  The Linux `bytes` kernel executes 99.1M instructions against 144.4M for GCC and
  98.3M for Clang on the same input. All three execute about 61.7M data references.
  Aligning Clang's arrays to 64 bytes makes the timing gap indeterminate. Bypassing
  Swag's runtime alias window leaves paired CPU flat.
- Evidence. AVX2 unsigned 64-bit min and max use sign-bit-biased comparisons, with the
  original bits available to other reductions. At 16,387 elements the Linux min/max pair
  is 2.89x faster and the single maximum 4.18x faster. The 31-element scalar timing is
  flat. Under Wine the min/max pair is 1.47x faster and the one-element minimum rises
  from 3.13 to 3.44 ns in the matched dynamic-call control.
- Evidence. Floating-point reductions can use packed lanes when the module explicitly
  enables `backend.math.unsafe`. Release leaves it disabled. The opted-in 1,048,579-element
  f32 dot product gains 2.28x paired median speedup across 21 Release trials. A cancellation
  fixture observes 1 in strict order and 64 with the opt-in on both Linux and Wine.
- Evidence. AVX2 sign-extends 32-bit loads directly into the 64-bit wrapping sum lanes.
  At 16,387 elements the loop gains 2.85x on Linux and 3.08x under Wine. Dispatch stays
  scalar below 24 elements. At one and three elements the Linux dispatch adds about 0.6 ns.
- Next. Measure the length and relative alignment threshold for a short scalar
  prefix on dynamic rows. A 16 KiB control with all three bases at offset +1 reaches
  0.703x paired CPU when the prefix aligns all three. Aligning only the destination
  leaves the time flat. Preserve the runtime alias checks and compare scalar, aligned,
  and mixed-phase inputs before enabling the prefix.
- Next. Add remainders by a constant into a wider sum on lanes: `sum += value % 1000` with a
  `u64` sum computes the remainder in 64 bits and stays scalar. The sums of squared differences,
  of `u32` into `u64` and of `u16` products into `u64` in `native/optimizer/widened_sums.swg`
  still run scalar.
- Done when: the byte kernel's remaining gap is measured or removed, and supported additional
  reduction widths and conversions vectorize with proven memory behavior and scalar-equivalent
  results across short lengths, tails, and overlap.
- Related: std.core.043, std.core.048.

### compiler.optimization.142 — Weigh float store selects by how often their branch mispredicts

- Evidence: `BranchSimplify` can convert a data-dependent float store triangle once its memory
  proof holds. A measured random-phase particles loop improved from 57.2 to 46.5 ms, while its
  never-taken branch control regressed from 39.0 to 46.4 ms with the same code shape. The pass
  already keeps the branch for a provably loop-invariant condition. Whole-struct selects would
  add writes on paths where an original field was only read.
  A matched Release ELF control replaced the selects with conditional arithmetic in the same
  two-way unrolled loop. Clustered and shuffled inputs had the same values and a 50% taken
  fraction at each branch site. Across 11 interleaved pairs on one Xeon Platinum 8573C core,
  median CPU times for select and branch were 46.8 and 123.1 ms on shuffled input, and 47.0
  and 30.9 ms on clustered input. Cachegrind modeled 8.44M branch mispredictions on shuffled
  input and 4.99K on clustered input. The identical-code invariant control took 31.7 ms in
  both artifacts. The runtime order changes predictability at a fixed taken fraction.
- Next: use branch predictability from compiler.optimization.120 when available. Evaluate
  an unprofiled rule where analysis can prove predictability. Preserve the memory proof
  and compare shuffled and clustered input, a predictable clamp, and an invariant condition.
- Done when: profitable measured paths use the select, predictable controls keep the branch, and
  no transformation changes which fields are stored.
- Related: compiler.optimization.120, compiler.optimization.138.

### compiler.optimization.144 — Schedule the n-body divider chains ahead of their consumers

- Evidence: the bound is the divider on the step's recurrence. `nbody` runs at about 162 ms,
  124 cycles per step on the Granite Rapids host (3.85 GHz), against gcc -O2 221 ms and
  clang -O2 248 ms. The shipped `benchNBody`, disassembled and reassembled into a C harness,
  gives the same checksum and time, and edits to that copy (min of 7, interleaved, `chrt -f 50`)
  show which work counts. Replacing the 5 `vsqrtpd` and 5 `vdivpd` by one-cycle operations
  gives 130 ms. Storing the new positions away from the arrays, which breaks the step-to-step
  recurrence, gives 148 ms. Both give 113 ms, about 87 cycles: the port 0, 1 and 5 bound that
  llvm-mca `-mcpu=graniterapids` reports (79 to 87 cycles for 389 instructions). On this host
  `vsqrtpd xmm` issues every 6.2 cycles, `vdivpd xmm` every 4.5, with 13.5 cycles of latency.
  The `ymm` forms (13.4 and 8 cycles) gain nothing per lane. So each step keeps the divider busy
  for about 53 cycles. Each pair interacts with every body, so the first square root of a
  step needs the last division of the step before. That is the serial chain: about 35 cycles
  of positions, differences and `d2` before the divider, then the velocity and position FMAs
  after it.
- Evidence: none of the following moved the time beyond noise. Dropping the 19 spill stores of
  copied positions and masses. Keeping the spilled velocities in `xmm16`-`xmm31`. Loading the
  masses instead of `vmovq` from integer registers. Contracting the two products left as
  `vmulsd` then `vsubsd`/`vaddsd`. Stack store-and-reload round trips cost nothing measurable
  on this host. Contracting those two products changes the checksum (335843609 to 4909947384):
  whether a product contracts here depends on register assignment.
- Evidence: hand scheduling the head of each packed pair (loads, differences, `d2`, square root,
  division) ahead of the previous pair's velocity updates, with registers renamed, gives
  157 ms against 162 ms, about 3% (six interleaved rounds). The same code renamed but not
  reordered runs at 162. Looking further ahead does not fit in 32 registers. Reloading the
  positions to relieve pressure costs 30%, because they reload slots the previous step has
  just stored.
- Evidence: the codegen-benchmark `nbody` kernel on the Linux host measured 532 ms against gcc -O2 513 ms
  after the group-flattening work, so no further gap shows there beyond the hand-measured 3%.
  No general scheduling rule was found while looking at it: the gain needs the next pair's head
  hoisted across the previous pair's FMAs within the register budget, which the existing
  list scheduling does not model. The entry stays open on the Next below.
- Evidence: current Linux Release `nbody` has one scalar square-root/divide chain per
  inner-loop block. A matched two-way unroll with head scheduling takes 5.1% less CPU
  than that loop, with identical energy and all 280 state bytes. Scheduling accounts
  for 1.7% against the same unroll. The fully expanded control gains 5.3% over the
  control with only register renaming, but grows the 267-byte loop to 2,505 bytes. The matched
  two-way `spectral` control is within timing noise. An overlapping memory range prevents
  the move in the dependence control.
- Evidence. On the shipped rolled loop, moving a velocity load and independent
  multiply into the divide preparation window measures 0.994x baseline CPU across three
  matched placements. Two-way exposure and exposure with complete-head motion measure
  0.973x and 0.974x, within the matched repeat intervals. The controls preserve every
  output byte and the energy. The earlier whole-head move still gains about 3% when
  both divider chains are already exposed.
- Next: find an independently profitable way to expose two divider chains in one block,
  then start the next chain as its inputs allow within the register budget. Measure
  scheduling against the same unroll and preserve the original rounding. If no bounded
  combination pays, close the investigation at the measured divider bound.
- Done when: `nbody` gains the measured 3% with bench, bench2 and bench3 controls flat, or the
  entry is deleted as above.

### compiler.optimization.147 — Keep loop alignment padding off the fall-through path

- Evidence: header padding sits behind the last return, jump or trap before a loop when one
  exists, so the first chunk loop and the exponent loop of `Atod.shortNumber` no longer run it.
  Its integer digit loop and both fraction loops have no such barrier after the loop before them
  and still run 9 `nop`s per exponent-form token (15 before). Jumping over that padding measured
  slower (bench `hash` 274 to 292 ms, 1M-token `Atod.parse` 302 to 315 ms), and leaving those
  loops unaligned slower still (bench3 `strcmp` 92 to 108 ms, `utf8` 494 to 534 ms).
- Evidence: padding can also run on every iteration. In the aoc2019 day 10A scan (`for` over
  the asteroids calling `Math.Geometry.distanceFromPointToSegment`, release-debug, cachegrind),
  the body's last block falls into the header of the enclosing loop: `cs nopw; nop` execute 11.6M
  times there, two of the loop's 28 instructions per iteration.
- Evidence: on current Linux Release, `Atod.shortNumber` puts all five padding regions after a
  return or jump. Eight million mixed exponent-form parses still produce the same checksum with
  those bytes replaced by traps. Regions with no preceding barrier can still execute padding.
- Evidence: a Levenshtein pair-preheader control has three executed padding instructions
  per row. Replacing them by a jump to the same loop address removes 2.32M instructions
  and keeps checksum 67441. In 90 interleaved pinned pairs the CPU medians were 19.20 and
  19.14 ms, with 41 wins for the jump. This did not establish a timing gain.
- Evidence. The historical AoC back-edge padding is absent in the current Release
  scan. On an ELF shared library and a PE build, two `Atod.shortNumber` remainder
  paths still execute preheader padding. A same-address bypass removes 1.125M Linux
  instructions per 200,000 mixed tokens and slows the mixed workload by 2.52% on
  Linux and 3.23% under Wine. WordFreq's matched preheader bypass is flat across
  131 CPU pairs.
- Next. Keep current placement on those paths. Reopen block movement for a live
  back-edge case with the same-address CPU controls.
- Done when: the affected hot paths skip padding or measurements show that the remaining padding
  costs no time, while preserving the gains of loops that benefit from alignment.

### compiler.optimization.149 — Keep the vec3 accumulator out of integer registers without losing time

- Evidence: the bench3 `vec3` loop (`benchVec3`) sent the `z` lane of `c`, of
  `scale(c, 0.001)` and of `acc` through `vmovq %xmm, %rsi; vmovq %rsi, %xmm` round trips.
  `emitMemCopyChunk` in [CodeGenMemoryHelpers.cpp](../src/Compiler/CodeGen/Core/CodeGenMemoryHelpers.cpp)
  copies a 24-byte `Vec3` as a 16-byte XMM chunk plus an 8-byte chunk through an integer
  temporary, and mem-to-reg promotes each slot with one cross-class move
  (`%274 = %f139; %f366 = %274`), which copy elimination does not forward
  (`isForwardableVirtualCopy` in [Pass.CopyElimination.cpp](../src/Backend/Micro/Passes/Pass.CopyElimination.cpp)).
- Evidence: InstructionCombine now stores a lane from the vector register it was moved from
  (`tryStoreLaneFromVectorRegister`) and moves it back between vector registers behind a clear
  (`tryReturnLaneWithoutGeneralRegister`), whenever the vector register still holds the value.
  Codegen-benchmark `particles` goes from 52 to 35 ms (min of 15, interleaved, one pinned core, a
  shared 4-vCPU host; gcc -O2 12 to 16, clang 25 to 27) and an f64 `Vec3` accumulate-and-dot loop
  of the `benchVec3` shape (`pts[i] + pts[i + 1]`, `acc += scale(c, 0.001)`, `d += dot(acc, c)`)
  from 45 to 29 ms (gcc 27, clang 24). The earlier attempt in copy elimination, which rewrote
  `%g = %i` into `%g = %f` for the same moves, ran `benchVec3` at 90-92 ms against 84-86 and
  replacing only the `acc.z` round trip by NOPs cost the same 5%, while two dependent
  `vorpd xmm2, xmm2, xmm2` recovered most of it, so that loop is sensitive to something other than
  latency. The harnesses bench, bench2 and bench3 are not in this checkout: `benchVec3` itself is
  not re-measured with the new rules.
- Evidence: a synthetic f64 loop at the vector register-pressure limit kept y and z carries
  while refusing x. Scheduling the dot product before assigning the accumulator removed two
  register copies per trip and preserved all five output bit patterns with and without FMA.
  Pinned timings overlapped. An exact native register exchange removed the last copy without
  changing the arithmetic order or function footprint.
- Evidence. In the tracked `particles` benchmark under Linux and Windows Release,
  the packed and scalar loops keep the accumulation in SIMD registers. The reconstructed
  f64 loop also retains its accumulator with and without FMA. Its remaining float-to-integer
  extraction implements the final bitwise checksum. Explicit out-of-line calls can still
  materialize aggregate returns, which is covered in compiler.optimization.114.
- Next: run bench3 `vec3` on the current compiler. If it still loses to the earlier compiler,
  find what makes the early `acc.z` value slow on this host (port binding of the `dot` FMAs, or a
  bypass delay between the fast adder and the FMA units) with a standalone assembly loop; if it
  does not, delete this entry.
- Done when: `--print-micro benchVec3` shows no integer register holding a `Vec3` lane and
  bench3 `vec3` runs no slower than gcc -O2, with nbody, bench2 and the other bench3 cases flat.
- Related: compiler.optimization.107, compiler.optimization.144, compiler.optimization.150.

### compiler.optimization.150 — Carry the last `Vec3` lane in `benchVec3` without copies

- Evidence: `LoopLoadForward` carries `pts[i + 1].y` and `.z` of bench3 `benchVec3` into
  the next trip as `pts[i].y` and `.z`, but its register guard rejects `.x`: the body already
  holds 15 float registers and a value whose consumer reads it before the producer's load costs
  two. The carried values also replace memory operands that the post-RA peephole had folded
  into multiplies, so the loop gains five `movaps` copies (`xmm9 = xmm7`, ...). The element
  pointer is now carried (late `iv-reduce`, one `lea r10, [r10 + 0x18]` per trip, no index
  scaling), which takes integer registers only: it leaves the float pressure as it was.
- Evidence (failed attempt): lifting the guard for `.x` carries it but spills one float register
  per trip, and the post-RA contraction then fuses all three `dot` products on the `acc.x`
  recurrence: `vec3` runs 105 ms against 76 (min of 11, interleaved, `chrt -f 50`).
- Evidence: a scalar add directly following its next-lane load can consume that loaded lane
  and the old carry, then update the carry. A reconstructed Vec3 loop loses three vector
  copies per iteration with identical bits under both FMA policies. The remaining copies
  and the higher-pressure `.x` case still need a separate control.
- Next: let the carried register stand in a memory operand's place only where the reader can
  take a register operand without a copy, which frees float registers; then retry the `.x` lane
  with the pressure this leaves, keeping the `dot` contraction off the `acc.x` chain.
- Done when: `benchVec3` loads each lane of `pts[i + 1]` once per trip and nothing of `pts[i]`,
  with no added copy, and bench, bench2 and the other bench3 cases are flat.
- Related: compiler.optimization.149.

### compiler.optimization.164 — Let the interval walk allocate dense switch loops without losing to the local scan

- Evidence: a function whose switch jump table needs edge moves at the computed jump falls back
  to the local allocator, since one spot before the jump cannot hold per-edge moves. Nothing in
  `std` (core with its tests, linux, audio, net, ogl, truetype), bench, bench2, bench3 or the
  native unit tests reaches that fallback except `jump_table_edge_moves.swg`; core's only jump
  table (`Keyboard.keyToVirtualKey`) needs no edge move, and bench2 `interp` has too few cases
  for a table. On generated 46-case register-machine loops with 10 to 12 live `u64` values, the
  walk with correct edge moves (at the head of a case label the jump alone reaches, else in a
  block behind the table that the table and the jump are retargeted to) ran 5% to 45% slower
  than the fallback (predictable opcodes, ms: 340/433/520 against 325/331/355): it splits
  around the dispatch and reloads a spilled value at the end of every case.
- Evidence: in the current Linux reproducer, only the 46-case loops with 11 and 12 live
  values fall back. The first rejected computed-jump edge reloads a spill home into `rcx`
  in each. For the otherwise identical 10-value loop, forcing local allocation raises
  executed instructions from 85,725 to 110,498 and explicit stack operands from 2 to
  27,082 per 4,096 iterations. On a 31-case branch tree with 11 live values, local allocation
  lowers instruction count but increases stack traffic. All allocator pairs agree on their
  checksum. The computed-jump limit and spill placement need separate controls.
- Evidence. A bounded retry agrees on a spill home between accesses for sparse conflicts
  in dense computed jumps on the measured Linux register bank. At 46 cases and 12 live
  values it reduces executed instructions by 23% and stack references by 65%. Held-out
  mixed schedules improve in 236 of 240 System V pairs and 120 of 120 Linux Swag pairs.
  The 11-value and Windows x64 controls retain their original code.
- Next. Measure the Windows x64 register bank and denser conflict sets at fixed entry
  addresses before widening the retry. Existing wider attempts were placement-sensitive.
- Done when. A broader case can pass the same correctness, code-size and CPU controls,
  or measurements identify where the local fallback should remain the default.

### compiler.optimization.166 — Let a module control Release floating-point contraction and NaN assumptions

- Evidence: the Release preset fuses `a * b + c` and `c - a * b` into a fused multiply-add,
  including the two-statement form, and assumes no NaN and no infinity, so `x != x` can fold away.
  Setting `cfg.backend.math.*` in `module.swg` is overridden by `-bc release`. `Prism.SoftGpu`
  keeps determinism only through `Swag.mulAdd`, bit-level NaN tests and a guard test
  (`det.compiler.swg`); one missed product-plus-sum changes a rendered pixel.
- State: `#global #[Swag.StrictFloat]` withdraws every permission for the functions of one file, and
  `Swag.fusedMulAdd` fuses where the source says so. A module still has no single switch.
- Next: decide whether a module may pin the floating-point policy it needs, move `Prism.SoftGpu` to
  `Swag.StrictFloat`, and document the Release defaults in the language reference.
- Done when: a module can build with unfused arithmetic or the reference states exactly what
  Release does.
- Related: std.softgpu.007

### compiler.optimization.179 — Fold a chain of bounds-checked tests in fewer sweeps

- Evidence: in `devmode`, the pre-RA loop folds about one link of `line[at] == 'a' or line[at] == 'b' ...`
  every two sweeps. `severityAt` in Swag Scope shrinks from 1688 to 438 instructions over 24 sweeps and
  was still shrinking when it met the former fixed limit. `branch-simplify` removes the most each time,
  after `copy-elim` and `instcombine` have exposed one more block.
- Impact: every sweep reruns the whole pass list, so parsers and scanners pay a compile time that
  grows with the length of the chain.
- Next: find why `branch-simplify` stops after one merged block, and let it, or value numbering, carry
  the known element and bound through the remaining links in the same sweep.
- Done when: `bin/unittests/native/optimizer/long_test_chain.swg` settles in fewer than ten sweeps in
  `devmode` with the same final instruction count.

### compiler.optimization.180 — Write a small float record without a narrow round trip through the stack

- Evidence: a `Vector2` or `Vector3` built from scalars, as in `deref out = {a[i], a[i + 1], a[i + 2]}`
  or `deref offset = corners[index] - origin`, stores its fields on the stack as 4 bytes each and
  copies them back as 8 bytes. The wide load waits for the narrow stores. This was the main cost of
  the FBX vertex weld, of `PolygonCutter` and of the normals: writing the fields one by one in the
  source, with a faster cutter, took 15 to 25% off large FBX meshes.
- Next: when a record built from scalars is only copied to its destination, store each scalar there
  and drop the temporary. Then remove the field-by-field writes in `import/fbx/geometry.swg` and
  `import/polygon.swg`, which exist for this reason only.
- Done when: both forms above compile to direct stores and the importers keep their speed without
  the field-by-field writes.

### compiler.optimization.181 — Keep the frame in registers when a conditional chooses between two structs

- Evidence: `up ? Pair{x, 1} : Pair{-x, 2}`, inlined in a caller, joins the two temporaries by address:
  each branch leaves a frame pointer in `rax` and the block after reads through it. Every later local
  of the function then stays on the stack, dead stores included: `ternary` in the example keeps 0x60 bytes of
  frame, and choosing each field in its own conditional leaves none. `sinLarge32` in
  `bin/runtime/math.single.swg` went from 47 to 20 cycles when its conditional was rewritten that way.

  ```swag
  struct Pair { a, b: f64 }
  #[Swag.Inline]
  func pick(x: f64, up: bool)->Pair => up ? Pair{x, 1} : Pair{-x, 2}
  #[Swag.NoInline]
  func ternary(x: f64, up: bool)->f64
  {
      let p = pick(x, up)
      let y = p.a * p.a + p.b
      return y * p.a + y
  }
  ```
- Next: build both branches in one shared temporary, or let the frame promotion follow a pointer joined
  from known frame addresses.
- Done when: the example compiles without a stack frame.
