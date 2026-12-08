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

These waves express dependencies, not promises of measured speedups. Each entry owns an
independently finishable outcome and stays here while its next outcome remains open.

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

Expose deterministic decision records: unavailable/incompatible body, open binding, unsupported
semantics, insufficient benefit, exhausted budget, imported body, selected clone, and invalidating
dependencies. Preserve source/inline provenance, stack walking, diagnostics, cleanup, error
propagation, evaluation order, and effective safety/sanity/FP contracts. Optimization level must
not change which source programs are well-typed. Cheap proven transformations should become normal
for eligible modules; costly experiments stay selectable until measured. Keep existing `Never`,
`Inline`, and `NoInline` contracts explicit. This plan invents no command-line spellings or
new language syntax.

SIMD work is owned by the compiler, platform, or consuming module according to the change. Consumer kernels keep a scalar fallback, prove boundary and tail parity, and compare Release performance.


### compiler.optimization.126 — Preserve nullable value-pointer types in automatic inline bindings

- Evidence: nullable inline bindings retain their declared parameter contract, including widened
  non-null arguments and constants (`nullable_parameter_widening.swg`). Automatic eligibility
  still excludes nullable value-pointer wrappers with calls or postfix assertions; repeated
  single-site wrappers with nullable block pointers qualify. The inline frame also bounds flow
  facts so a callee assertion cannot change the caller's subsequent `unwrap value`
  (`inline_nullable_assert.swg`).
- Next: evaluate automatic nullable value-pointer eligibility without adding unnecessary homes
  or volunteering one-time setup. Broad nullable eligibility previously added frame
  loads and stores to an inlined scan. Inspect actual call-site conversions and use a nullable
  scan as a control.
- Done when: repeated wrappers with nullable value-pointer parameters auto-inline with their
  flow contract intact and the emitted hot paths of representative callers gain no
  per-iteration work.
- Related: compiler.codegen.008, compiler.optimization.117.

### compiler.optimization.020 — Share the remaining frame alias proofs across memory passes

- Current boundary: LICM and SLP consume MicroPassHelpers::analyzeFramePrivacy.
  SLP additionally checks escape reachability so an escape after a loop does not
  invalidate its earlier private-frame proof. MemToReg now reconciles direct SP
  accesses with the captured frame using shared CFG displacement facts when SP moves.
  PostRALoopHoist still owns a separate frame-object reachability model.
- Next: reconcile the post-allocation object model with the shared proof without
  losing byte-range precision, including stable frame-derived pointer offsets
  and moving-SP paths, then use disjoint spaces in forwarding and value
  numbering. Inspect the four H.264 allocation changes caused by the necessary SP
  alias repair: applyMotion, deriveDirectTemporal, deriveDirectSpatial, parseSubMvs
  together add four instructions and five memory operands; preserve the repair.
- Done when: shared facts cover those consumers, forwarding crosses a proven
  disjoint store in a real codec loop, and remaining local allocation costs are resolved.
- Related: compiler.codegen.006.

### compiler.optimization.032 — Control register pressure in wider partial unrolling

- Current boundary: exact even loops too large to fully unroll can group two straight-line
  bodies, reusing the full unroller's temporary renaming and retaining counter updates and
  relocations. Calls, internal control flow and CPU-flag consumers remain outside the rule.
  Write-only private spill homes can use the existing free-XMM loop cache.
- Evidence: two SHA-256 rounds execute 95 instructions / four memory reads / zero frame
  accesses, against 100 / four / zero before, but whole `main` gains 42 instructions and
  six explicit RSP accesses outside that compression loop.
  A four-round prototype executed 180 instructions with a back-edge register copy and four
  frame stores per group: its three transient XMM registers for integer values left too
  few for all four write-only homes.
- Next: trace the remaining register-copy and store placement across four-round groups,
  and the six additional outer-loop frame accesses in the retained two-round form. Extend
  only with a joint allocation plan that preserves the now spill-free compression loop.
- Done when: wider grouping reduces per-round work without reintroducing hot frame
  traffic, and the retained two-round form's outer spill cost is resolved.
- Related: compiler.optimization.005, compiler.codegen.006, compiler.codegen.009.

### compiler.optimization.022 — An inlined by-value aggregate argument is copied even when the body only reads it

- Evidence: `materializeInlineBindings` binds a by-value aggregate argument to a concrete
  local. `classifyInlineBinding` can keep a direct binding, but an indexed or foreach
  by-value aggregate still requires a home through `use.indexOrFor`, even if those uses only
  read. Pure leaf inlines already borrow a plain array from a stable caller variable when
  every argument is a same-type bare variable or constant; parameter writes,
  addresses/buffers, captures, calls, generated source and nontrivial copy/drop types keep
  snapshots.
  A by-value `[4] U32x4` transpose inlined into a caller cost 40 instructions and a 0x1C8
  frame against 28 and 0x80 for the pointer form, which `Core.Math.Simd.transpose4x4` now
  takes. Read-only syntax alone does not prove the caller's storage stays unchanged while
  the inlined body runs.
- Next: extend the stability proof to larger/non-leaf bodies and argument evaluations that
  currently fail the conservative leaf/constant-or-variable boundary. Revisit the SIMD
  transpose with evidence from its actual caller, preserving copy/drop and alias semantics.
- Done when: the value-returning block transform is as cheap as its in-place shape on
  the video corpus, including bodies outside the retained pure-leaf boundary.

### compiler.optimization.005 — Investigate the remaining Levenshtein outer-loop allocation costs

- Evidence: the exact indexed load/store copy loop now has a four-way scalar unroll with the
  original loop retained as its tail. Odin can vectorize the equivalent row-copy loop.
  Swag's SLP pass needs a proof of the loop's memory dependencies. A runtime overlap guard
  made large copies legal after allocation, but could erase the savings from wider accesses.
  Account for the guard, store forwarding and critical-path costs. Amortize the check outside
  the repeated region.
- Next: reproduce the row-copy shape with current sources and inspect native code in a paired
  comparison. Keep the unroll only if measurements confirm the hot-path estimate without a loss; investigate SIMD
  separately with an alias/disjointness proof and cost model.
- Done when: outer-region accesses are eliminated or attributed to unavoidable carry
  initialization/lifetime costs while preserving any confirmed inner-loop gain.

### compiler.optimization.029 — Reduce SSA rebuilding after definition-changing and redirected-use rewrites

- Evidence: CFG identity and unchanged definitions now allow operand refresh and several analyses to
  reuse current SSA values, phi inputs, reaching definitions, and rename trees. Definition-changing
  rewrites still rebuild SSA; copy elimination is one remaining caller.
- Next: identify remaining rebuild callers at a measurement milestone. Any reuse contract must
  preserve reaching values, phi edges, duplicate uses, and visit order, with a safe fallback when a
  later instruction invalidates its assumptions.
- Done when: remaining rebuilds are reduced without changing generated code and a repeatable
  compiler-time gain is distinguishable from the measurement floor.
- Related: compiler.build.004, compiler.build.030, compiler.optimization.005.

### compiler.optimization.036 — Finish shared address folding and isolate its remaining allocation cost

- Evidence: late pre-allocation scheduling folds a single-use constant-offset address into
  indexed and ordinary memory operands. Cross-block candidates need an SSA proof that the
  base is unchanged.
  It costs `Slice.parsePartitions` three instructions and two memory operations. Shared
  addresses stay outside the single-use rule, including the context-array base at
  Slice + 0x98 that feeds four copies in `residualCabac`.
- Next: attribute `parsePartitions`' new spill choice, and consider shared-base substitution
  only when every use preserves the base and removing the address does not extend pressure.
  Keep the late stage so array promotion/vectorization retain their input shape.
- Done when: the local allocation cost is resolved or explained and profitable shared
  address cases have a bounded all-use proof.

### compiler.optimization.121 — Optimize final code and data layout with retained structure

- Evidence: local cold-block placement and loop alignment exist; the integrated linker owns
  final symbols/relocations and can retain function/block boundaries and profile edges
  instead of reconstructing them from an executable. Blanket modulo-32 alignment enlarged text
  and gave mixed execution results. Innermost loops of at most two 64-byte lines now touch
  the fewest lines their size allows, in functions starting on a 64-byte line (`Pass.Emit`
  `fitInnerLoopsInFetchLines`), which removed the line-crossing class of swings (particles,
  a 105-byte loop: 46.6 ms in two lines, 50.8 ms in three) for about 2% more text.
- Evidence (Granite Rapids host): moving every function by multiples of 64 bytes still moved
  bench3 atoi between 115 and 163 ms. With all functions at one offset modulo 1024 the time has
  period 256: a start at 0 modulo 256 is slow, 64/128/192 fast, so bits 6-7 of the branch
  addresses decide, as with branch-predictor path-history hashing; gcc's atoi stays flat under
  the same shifts. A 173-byte loop (utf8) lost 3.5% at line phase 0 against 16 or 48 with the
  same line count, so the line rule stops at two lines. Memory-bound cases (hash, sieve,
  bsearch) vary 15-60% between runs on a loaded host, independently of layout.
- Evidence (bench3 indirect, same host): the 15% loss seen when every function started at 0 mod
  64 is not the step functions' alignment. In the release binary, repointing the call table to
  copies of the four step functions at 0 mod 64, 0 mod 256, 0 mod 1024, 16 or 32 mod 64, or
  packed in one line (gcc's layout) left the time within run noise (1331-1415 ms, min of 6-11
  interleaved runs); an assembly model of the loop gave the same with every target sharing
  address bits 0-9. Each call mispredicts on random selectors, so target alignment classes and
  BTB aliasing do not show. Moving benchIndirect instead reproduced the loss: with the 28-byte
  loop (call, then add/cmp/jb after the return address) in one line, or split so the return
  address starts the second line, 1318-1410 ms; with the call straddling the line boundary or
  the return address and back edge in different lines, 1450-1560 ms. A loop containing a call
  is the same line-touch class `fitInnerLoopsInFetchLines` removes; the current layout keeps it
  in one line (loop at 0x424b40, 1318-1375 ms).
- Policy: keep small leaf and indirect-call targets at default alignment; aligning them buys
  nothing here and costs text. Fitting must keep counting loops that contain calls, including
  the call instruction and the path from its return address to the back edge, as one loop body.
- Evidence (bench3 atoi, same host): the slow class is one exact address combination, not an
  address-bit rule. benchAtoi was reassembled with nop padding at chosen points and placed in
  the text tail (min of 6-7 interleaved runs under `chrt -f 50`). With the release layout at 0
  mod 256 (digit loop `ja` exit at +0x5d, `jb` back edge at +0x71, outer `jb` at +0x89) it runs
  160-166 ms at 0x200, 0x600 and 0xa00 mod 0x1000; at +0x40 117 ms. Moving only the outer back
  edge by 1, 2, 4, 8, 16, 32, 64 or 128 bytes gives 114-119 ms, although its line, its bits
  6-7 and the digit loop's line are unchanged for the small moves. Moving the digit loop by 8,
  16 or 32 bytes gives 129-137 ms, by 64 113 ms. From fast starts (+0x40, +0x80, +0xc0), 11 outer-edge
  moves of 4 to 128 bytes stayed at 114-123 ms. The time therefore depends on the exact addresses of the
  loop's taken branches together, as a global-history footprint collision would; the 1-in-4
  share seen when whole functions move by 64 bytes is the four values of bits 6-7 with the
  internal layout fixed. Ruled out as rules: keeping the loop's conditional branches in one
  64-byte line (slow and fast placements have identical line structure), any bit-6/7 relation
  between the branches (a 1-byte move fixes it), and higher address bits (period 256 holds).
- Evidence (bench3 atoi, assembly model, same host): with the 35-byte digit loop at 16 modulo 64
  (the earlier fitted layout) the number loop ran 113-117 ms at 6 of 8 positions 64 bytes apart
  and 158-160 ms at 2; with the digit loop at the line start it ran 111.8-112.6 ms at all 8.
  `startLineWithLoop` now places innermost loops of 33 to 64 bytes without calls there.
- Policy: no general deterministic layout rule avoids the class; without the undocumented history
  hash it cannot be predicted statically, and any fixed placement only trades one collision for
  another. Treat it as measurement noise: compare benchmarks over several shifted builds per
  side, and leave layout changes to profile-guided placement that measures candidate offsets.
- Next: add a test that a line-fitted function lands at 0 mod 64 in a linked Linux image.
- Next: retain layout metadata through object/cache boundaries and reorder
  functions by weighted call locality with deterministic static fallback. Measure
  instruction-cache behavior and binary size before expanding to block splitting or data placement.
- Expansion: global hot/cold separation, constants near consumers, final-size/profile-aware
  alignment, and eligible branch relaxation/re-encoding once distances are known. Respect
  displacement limits and identity constraints; allow bounded feedback when final sizes change
  earlier profitability estimates.
- Output: update relocations, debug ranges/inline provenance, unwind/exception records, runtime
  symbol tables, and cached offsets together. Keep target-specific restrictions behind backend
  interfaces; deterministic placement needs stable global-data identities too.
- Elsewhere: [BOLT](https://github.com/llvm/llvm-project/blob/main/bolt/README.md) demonstrates
  profile-guided post-link layout. Its ELF implementation is a design reference, not a drop-in
  replacement for Swag's PE backend.
- Done when: large modular consumers have reproducible valid images and measured locality gains,
  stack-walking/debug fixtures pass, unprofiled builds retain useful placement, and runtime, size,
  startup, and build costs are evaluated separately.
- Related: compiler.optimization.118, compiler.optimization.119, compiler.optimization.120.

### compiler.optimization.107 — Preserve resolved bodies before ABI lowering

- Evidence: ordinary inlining clones and re-analyzes syntax in `SemaInline.cpp`. Automatic selection
  excludes generic and fallible functions and most aggregate signatures; all ordinary inline modes
  reject bodies declaring static storage.
  Leaf bodies now also take and return named structs of scalar fields once the struct is
  complete (bench3 vec3 356 to 151 ms, gcc -O2 130); wider aggregates, bodies with calls and
  structs with lifecycle operators keep the call boundary.
  [CodeGenCallHelpers.Call.cpp](../src/Compiler/CodeGen/Core/CodeGenCallHelpers.Call.cpp) assigns
  concrete argument registers/stack slots through `ABICall::prepareArgs` before Micro passes.
- Next: prototype an immutable, typed, serializable scalar body with calls, parameters, returns,
  memory objects, and symbolic globals above the ABI. Compare a frozen resolved-body representation
  with a compact new IR on size and lowering cost; select the smallest correct design.
- Scope: stable symbol/type identities, control flow, explicit effects, source provenance,
  configuration, and ownership/cleanup/error edges. Private helpers remain compiler-visible without
  becoming source-public. Cloned function-local globals/TLS still refer to their original storage.
- Expansion: preserve generic-instance identity, moves/copies/drops, `defer`, fallible returns,
  nullable facts, receivers, closures, and variadics before admitting each shape. Macros/mixins and
  compile-time constructs retain their semantic expansion rules; optimize their resolved runtime
  result without replaying expansion in the consumer.
- Done when: body round trips and cross-module cloning preserve behavior and locations, static
  storage has one identity, unsupported shapes fall back cleanly, and existing Micro lowering
  consumes bodies without a second semantic analysis of ordinary function syntax.
- Related: compiler.optimization.106, compiler.optimization.108.

### compiler.optimization.123 — Generate profitable CPU variants across source modules

- Evidence: a final application may target a known CPU or a baseline with optional extensions.
  Source-visible dependency kernels can follow the same target policy as their callers instead of
  being limited to a separately built library's instruction selection.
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
- Next: when std exports a module, publish the body of every `Foreign` function that passes the
  public `shouldAutoInline` policy, marked "body available" rather than `Inline`, and skip without
  error a body that references a symbol the API does not expose. Delay its semantic analysis in the
  consumer (`canDelayImportedOrRuntimeFunctionBody`, extended to methods as compiler.build.120
  requires), lift the namespace guard only for such bodies bound through the std provider, and call
  the canonical symbol otherwise. Prove it with a workspace test where a consumer inlines
  `ByteStream.position` unannotated.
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

### compiler.optimization.108 — Build a bounded global call index and optimization driver

- Evidence: [MicroPassManager.cpp](../src/Backend/Micro/MicroPassManager.cpp) operates on individual
  functions; semantic automatic inlining has a limited call graph; the linker resolves emitted
  symbols. These are not a general selective importer and interprocedural transformation driver.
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

- Evidence: [NativeBackendBuilder.cpp](../src/Backend/Native/NativeBackendBuilder.cpp) fingerprints
  Micro for its native function cache and currently excludes bodies with relocations. Importing
  implementations creates dependencies that public API fingerprints alone cannot describe.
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
- Next: choose one temporary with bounded size/lifetime and matched cleanup; prove scalar replacement,
  stack placement, or construction directly into consumer storage. Start with existing contracts.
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
- Next: match the timed work and object lifetimes first. Then compare caller-plus-callee Micro work
  for the direct default `Allocator.alloc` fast path against the indirect interface call, preserving
  custom allocator dispatch.
- Contracts: preserve live-in/live-out values, stack and borrow lifetimes, cleanup ownership, error
  edges, and source locations. Share continuations only when state, effects, and identity permit.
- Done when: a package-local refill or checked-operation pattern gains an inlined fast path and one
  correct shared slow path, growth is bounded, and failure/cleanup/stack-walking coverage passes.
- Related: compiler.optimization.111, compiler.optimization.114, compiler.optimization.120.

### compiler.optimization.118 — Extend precise callee register contracts beyond leaves

- Evidence: optimized direct calls already consume clobber masks from proven semantically
  leaf callees whose lowered code contains no call. `MachineCode::leafCallClobbers` reads
  final physical writes, and `SymbolFunction::narrowCallClobbers` lets callers retain values
  in preserved transient registers. Machine-code and incremental-function caches retain
  those masks. A body containing a call still publishes the full conservative mask, so
  transitive non-leaf contracts remain unavailable.
  Accepting callees whose nested calls disappear through inlining can change the caller's
  register assignment and critical path. A trial reduced memory traffic in a map probe and
  increased execution time. Explain that tradeoff in a current consumer before widening
  eligibility.
- Next: extend the existing masks to transitive callees and retain caller values in proven
  preserved registers. Lower acyclic callees first; use conservative fixed points or the
  ordinary ABI inside recursive components, preserving the existing leaf path.
- Expansion: measure internal worker conventions with argument/result placement chosen for a call
  cluster and remove redundant saves. Extend the simple register-only Linux sibling calls to
  wrappers with frames, stack arguments or other target ABIs when their unwind and stack contracts
  can be proved. Keep canonical ABI entries for external, indirect and address-taken uses.
- Stability: invalidate callers when contracts change, avoid allocation oscillation, and do not
  infer preservation through unknown calls, instrumentation, or patchable targets. Bound the
  compilation serialization introduced by bottom-up lowering.
  Joining every direct callee after lowering retained caller bodies and raised fresh core
  build peak RSS by 21.5%; selective published-candidate joins avoided that memory increase.
- Elsewhere: [GCC interprocedural register allocation](https://gcc.gnu.org/onlinedocs/gcc/Optimize-Options.html#index-fipa-ra)
  exploits registers known not to be clobbered by callees.
- Done when: noninlined third-party helpers permit fewer caller spills under verified contracts,
  recursive/opaque cases remain sound, and runtime savings justify code-size and scheduling costs.
- Related: compiler.optimization.108, compiler.optimization.109, compiler.optimization.114.

### compiler.optimization.119 — Recompute whole-image liveness after specialization

- Evidence: `partitionArchiveObjects` already emits one function/read-only allocation per archive
  member; `PELinker::resolveSymbols` extracts demanded members and folds some identical functions/
  data. Transformations can create new dead code/data and reveal equivalence before machine emission.
- Next: extend the emitted-reference reachability boundary to incremental objects and library
  binding. Cached functions without an in-memory relocation stream still retain their semantic
  dependency sets. Global initialization scans also root every recorded constant/function target,
  even when its allocation is not emitted. Recover precise roots without dropping initializer
  effects, exports, address uses, callback registrations, interface tables, runtime type
  information, TLS, or explicitly retained symbols.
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
- Next: implement end-to-end function/call/branch instrumentation with stable logical identities,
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

### compiler.optimization.122 — Partially evaluate dependency code and freeze eligible data

- Evidence: Swag already has compile-time execution and purity analysis. Imported resolved bodies
  could extend constant reasoning to ordinary functions with partly static inputs without explicit
  compile-time annotations at every call.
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

### compiler.optimization.124 — Evaluate private data representation specialization

- Evidence: global use/escape facts can expose internal data, but source availability alone does
  not allow changing Swag layout, reflection, addresses, or serialized representations. This is
  an exploratory outcome after the shared proof infrastructure.
- Next: inventory representation-observing operations and select one workload with known producers/
  consumers. Compare field elimination, hot/cold splitting, compact tags, or array-of-structures
  to structure-of-arrays conversion; prototype one only after establishing legality and expected value.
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

### compiler.optimization.085 — Reduce call overhead in short-key comparisons

- Evidence: a `HashTable!{string, u32}` probe of 4 to 20 byte keys in separate buffers runs about
  133 instructions per hit (callgrind, 1024 keys, the probe loop included), against about 90 for an
  equivalent C probe (gcc and clang -O2, same hash and layout). Reading the slots before the hash
  call, hashing a string without its null fallback and leaving `Swag.stringCmp` frameless (its
  long path now ends in a tail call) took it from 150. Three calls remain on the hit path:
  `tryFind` (37 instructions), `hashBytes32` (40) and `Swag.stringCmp`, whose size-class compare
  of 1 to 32 bytes is about 29.
  A hash hit compares equal lengths almost always, so lowering string `==` with the length and
  pointer-identity tests inline at the compare site only moved that work out of the callee and
  raised the hit path by 8 to 11 instructions; that lowering helps unequal lengths and shared
  buffers only, and is not worth its call-site code on the table path.
- Next: attack the cost of the remaining string-compare call on a hit: the result
  materialization (`setne` then a second test) after the call, and the spills `tryFind` keeps
  around it; or compare a short equal-length pair at the site for a bounded size class.
  Keep equal, unequal and long (over 32 byte) inputs among the controls.
- Done when: a short-key probe is within about 1.5 times a C equivalent, or the remaining gap is
  attributed to a named mechanism.

### compiler.optimization.133 — Calibrate optional optimizer work independently of convergence guards

- Evidence: two earlier probes reached no pre-RA/post-RA stops and often changed code in the
  final pre-prologue sweeps. Reducing SLP depth from 512 to 32 doubles a supported deep chain's Micro
  instructions. Timing controls remain too noisy to select a replacement default or O3 multiplier.
- Workspace `build --optimizer-stats` reports zero pipelines even when module compilers ran
  the optimizer: each `CompilerInstance` owns its totals, and the driver report does not include
  the module instances that performed the work.
- Next: aggregate module profiles into the workspace report, then correlate `--optimizer-stats`
  with function listings and add function/sweep attribution for late useful rewrites and SLP
  rejection reasons. Cover remaining analysis budgets where
  observed work warrants it; distinguish retained plan size from failed exploration. Evaluate
  cached tuple reuse before depth rejection and measure selected policies on a quiet machine,
  keeping convergence guards, optional work, output growth and pressure independent.
- Done when: representative paired campaigns identify repeatable Pareto improvements, the chosen
  defaults preserve the relevant code/semantic boundaries, and any O3 policy increases useful work
  without changing arithmetic, FP or allocation-feasibility contracts.
- Related: compiler.optimization.029, compiler.optimization.032, compiler.codegen.007.

### compiler.optimization.134 — Share the cleanup of a function's failure exits

- Evidence: every `try` that can leave a function emits the deferred drops of the live locals on
  each failure branch, and the error check has two branches (the TLS fast test and `__hasErr`).
  Releasing the local built in the return slot on failure, which the former `retval` leaked, took
  `TrueType.parseCffFont` from 120 to 588 inlined drop calls and 1 033 to 2 180 final instructions
  in release; 104 other fallible constructors grew the same way (+3 266 instructions in all).
- Next: give the failure exits of one scope a shared landing block that runs the drops once and
  jumps to the function's failure return, keeping the fast success path unchanged.
- Done when: a fallible constructor with several `try` calls emits its live-local drops once per
  scope rather than once per failure branch, with failure-path drop counts unchanged in the
  `native` lifecycle tests.
- Related: compiler.optimization.117.

### compiler.optimization.138 — Generalize loop reductions and prove vector memory access

- Evidence: `Pass.SlpVectorize` works within a basic block. `Pass.LoopUnroll` handles
  fixed-bound 32-bit XOR, unsigned-byte sums, and conditional or unconditional unsigned
  32-bit sums into a 64-bit accumulator. The sums accept dynamic bounds and retain scalar
  tails. Byte sums can rebase a signed index after a wrap check and hoist pure invariant
  address calculations, as in WebP row prediction. More reduction forms need a general
  analysis. Loops that write memory also need alias proofs or runtime checks.
  Any unit-stride elementwise loop (global or pointer bases, several inputs and stores, invariant
  scalars, invariant loads guarded by a runtime range check) over f32/f64 or 32/64-bit integer
  lanes vectorizes the same way: float add, subtract, multiply and divide; integer add, subtract,
  and/or/xor, 32-bit multiply and constant shifts. Every pair of accesses involving a store is
  proved apart statically or guarded by a runtime window check. Narrow (8 and 16-bit) lanes,
  conversions and compare-select bodies stay scalar.
  Integer accumulators that take `acc op= element` (add, and, or, xor over 32 or 64-bit lanes,
  directly or through a copy-in/writeback temporary) keep one vector accumulator per register
  of the group, folded into the register before the scalar remainder. A running value that is
  stored or read inside the loop stays scalar. Min/max reductions (setcc plus conditional
  moves) and float sums (which would reorder rounding) are still open.
  The unit-stride float row update `c[j] = c[j] op (s op b[j])` (f32/f64; add, subtract,
  multiply) vectorizes in groups of four 256-bit registers, then single registers
  (contracted to FMA), behind a runtime overlap check, keeping the original loop for rows
  shorter than one register, close overlaps and remainders: the 256x256 matmul runs at
  7.0 ms against 11.4 ms with groups of two 128-bit registers (clang -O2 with AVX2 and FMA
  9.5, gcc -O3 for the host CPU 11.1, clang -O2 13.2). Other shapes that write memory
  still need the general alias proofs or checks.
- Next: add loop vectorization that recognizes associative reductions, versions
  alias/alignment checks, and generates masked or peeled tails using the explicit SIMD
  operation set.
- Done when: sum/min/max/bitwise reductions and an unknown-length byte loop vectorize under
  the supported target policy with scalar-equivalent results and profitable cost decisions.
- Related: std.core.043, std.core.048.

### compiler.optimization.139 — Reproduce the devmode failure in an inlined local function

- Evidence: a runtime local first reached through an inline body was cached at an address created
  in one branch, then reused in its sibling. `local_inline_branch_repro.swg` covers both branches;
  its JIT and native runs pass with address caching disabled for inline bodies. The full campaigns
  currently stop at a separate auto-inline semantic collision in Pixel's BC7 decoder (`colors` is
  declared twice while `decodeBc7Block` is inlined).
- Next: resolve the BC7 auto-inline symbol collision, then run `painter.scanfill` and the full
  functional and unittest campaigns with the runtime-storage fix.
- Done when: the minimal regression and `painter.scanfill` pass, followed by green full functional
  and unittest campaigns.
- Related: compiler.optimization.111.

### compiler.optimization.142 — Weigh float store selects by how often their branch mispredicts

- Evidence: BranchSimplify turns a float triangle that rewrites the block's own stores into
  selects whenever the memory proof holds; nothing weighs the select against the branch. A
  select costs about one cycle per iteration in these loops (llvm-mca, Skylake-AVX512: 3.2
  against 2.5 cycles for a clamp body; cmpps and two two-uop blends against comiss and jcc),
  a miss about 17, so it pays only above a misprediction rate of about 5 %.
- Measured (one Swag harness, the conversion on and off, min of 15 interleaved runs under
  `chrt -f 50`, checksums identical): bench2 `particles` with random phases runs at 46.5 ms
  with selects against 57.2 ms branched (cachegrind: 13.8 K against 1.64 M mispredicts). The
  same function on data whose branch never takes: 46.4 against 39.0 ms; on particles that all
  bounce in phase: 46.6 against 41.8 ms. A clamp `if p.y > 1000 { p.y = 1000; p.x *= 0.5 }`
  that never takes: 47.1 against 32.8 ms. A loop-invariant condition
  `if k < 0 { p.y = -p.y; p.x = -p.x }`: 42.7 against 33.2 ms when false, 42.5 against
  56.8 ms when true, because the branched arm reloads and stores again what the block stored.
- Measured: no static shape separates `particles` from its predictable controls, which are
  the same function on other data, so a code-shape weight cannot satisfy both. `vblendvps`
  instead of `vpblendvb` moved the controls by under 1.5 % (min of 25 runs); pointer induction
  and the `copy + and [rip]` fold were worth about 2 %. The trims do not change the trade.
- Measured: a whole-struct vector select ran faster in a C model but stores a field on a path
  that did not store it. Do not extend the conversion to arms whose locations the block only
  read.
- Measured: a loop-invariant condition no longer forms a select. When neither compare
  operand changes in the innermost loop, `sinkStoresIntoPaths` keeps the branch, the arm
  reads the stored registers and stores once, and the block's store moves to a path that
  skips the arm. `k < 0` runs at 31.3 to 32.9 ms (select 39.5 to 42.7) when false and 38.1 to
  40.1 ms (select 40.3 to 42.7) when true. The true path still issues six loads per
  iteration, two of them the sign-flip constants folded into its `xor`s, as the select does.
- Next: choose the default for data-dependent conditions with a misprediction input. Without
  profile data, either keep the branch, as GCC and LLVM do, and lose `particles` by about
  20 %, or keep the select and lose 16 to 45 % on guards and clamps that predict.
- Done when: a predictable-branch control loop keeps its branch while particles keeps its
  select, with bench, bench2 and bench3 controls flat.
- Related: compiler.optimization.138.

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
- Next: give Micro a block scheduling step that starts each divider chain as soon as its inputs
  allow, within the block's register budget. Check it on bench, bench2 and bench3 before
  extending it. If it does not pay, delete this entry: the step is then at its divider bound
  under exact rounding.
- Done when: `nbody` gains the measured 3% with bench, bench2 and bench3 controls flat, or the
  entry is deleted as above.

### compiler.optimization.145 — Decide whether a math flag may reassociate float reductions

- Evidence: bench2 `dot` (`sum += a[i] * b[i]` in f32 over 1M elements, 200 passes) runs at
  the latency of its single `addss` chain in every compiler: one dependent `addss` costs
  0.54 ns on the campaign machine, 200M of them 108 ms. Swag emits gcc's loop (6 instructions
  per element, 1.2G instructions under cachegrind; clang unrolls by four with folded loads,
  0.75G), and interleaved runs give swag 114.0, clang 111.8, gcc 108.6 ms: instruction count
  does not matter, and no contraction to FMA happens, which would lengthen the chain to 4
  cycles. Only independent accumulators or vector lanes would beat the floor, and they change
  rounding. Release sets `fma`, `noNaN`, `noInf` and `noSignedZero`; none permits
  reassociation, and `math.unsafe` is reserved and read by no pass.
- Next: decide whether `math.unsafe` (or a new `reassociate` flag) grants reassociation, and
  stays off in release by default. With it, compiler.optimization.138's reduction
  vectorization can split a float sum across lanes and accumulators.
- Done when: the decision is recorded in the build configuration documentation, and, if
  granted, an opted-in `dot` vectorizes its reduction with C++ tests on the split and the
  epilogue.
- Related: compiler.optimization.138.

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
- Next: count the front-end slots the remaining padding takes on the `Atod.parse` benchmark with
  hardware counters, and delete this entry if they cost no measurable time.
- Done when: no executed `nop` remains on the entry path of the `Atod.shortNumber` loops, or the
  remaining ones are shown to cost no time, without a slowdown on the bench loops that alignment
  helps.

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
- Next: reduce one such loop (`switch code[pc]` in a `while`, 46 cases mixing add, xor, shift
  and memory operations over N variables) and compare the walk's split placement with the local
  scan's loop residency, before the walk is given computed jumps again.
- Done when: the interval walk allocates a function whose computed jump needs edge moves, and
  is no slower than the local allocator on such a loop.

### compiler.optimization.165 — Bring `Md5.transform` to gcc's time

- Evidence: `Md5.transform` (core `crypto/md5.swg`) still executes 5.5% more instructions than
  gcc -O2's `md5_block` (bench `md5`, cachegrind: 656M against 622M). The cited round-3 shape
  (`mov r10, r15; xor r10, rdx; mov r14, rcx; xor r14, r10`) no longer appears in the release
  final code: a step is `mov r10, r15; xor r10, rdx; xor r10, rcx; add rdi, r10`, one copy
  whose source stays live. A post-RA rule for `mov d, a; d op= b; reader(d)` with `b` and `d`
  dying matched nothing in `transform` and was dropped. What remains is the `b + rol(...)`
  step, `mov r10, r15; add r10, rdi` with the rotated value dying, whose result stays live for
  later steps (a live range rename, which belongs to the allocator), and the message words,
  loaded once and spilled to the frame or to xmm registers, where gcc reloads them from its own
  stack copy.
  Recount on ff8703e5 with the same 64 steps in C (10M one-block digests of 12-byte inputs,
  checksum 2111412847 for all; gcc 13.3 and clang 18.1.3 at -O2): `transform` executes 597
  instructions per block against gcc's 577, and the whole run takes 990 ms against 888 ms for
  gcc and 1031 ms for clang (best of 5, taskset cpu 2). In the final code 41 `vmovq` move message
  words to and from xmm registers and 14 more instructions touch the frame; before allocation each
  word is one load whose value stays live across the four rounds. The same hot path is 55% of
  `bin/examples` aoc2015 (day 4 mines MD5 digests).
  Re-reading each word as the memory operand of its distant adds (an instcombine rule, not
  kept) removed every `vmovq` and left the time within noise: best of 7, 956 ms against 942 ms,
  gcc 876 ms, the same instruction count. The spills are not the cause.
- Next: compare the dependency chain of one step with gcc's (`lea` of `a + x + K` ahead of the
  boolean function, the order of the final `add b`) using the per-step latency, and look at the
  copies the two-address forms leave on that chain.
- Done when: `Md5.transform` runs within 3% of gcc -O2 on this harness.

### compiler.optimization.169 — Bring the accumulated recursion of `fib` to clang's time

- Evidence: the accumulate-recursion pass turns the last self-call of `x op self(...)` into a
  loop, which takes `fib(42)` called at run time from 1060 ms to 738 ms; clang -O2 takes
  650-660 ms and gcc -O2 470 ms on the same 4-vCPU Xeon @ 2.30 GHz (gcc 13.3, clang 18.1.3;
  `fib` with `n` read from a mutable global, since sema can fold `fib(42)`, compiler.frontend.014).
  The post-RA rotation then repeats the `n < 2` test on the back edge, which takes it to
  630 ms against clang's 603 ms and gcc's 361 ms (best of 5, `taskset -c 2`): the loop now has
  clang's seven instructions and one taken branch per level.
  The `n < 2` return now sits behind the rotated back edge, with no added jump on leaving:
  `fib(38)` with `n` read at run time executes 1.314G -> 1.280G instructions, wall time
  unchanged (98 ms, best of 9).
- Next: gcc inlines one level of the recursion into the loop (two calls per level, half the
  frames); try the same partial unrolling on the accumulated loop.
- Done when: `fib` is within clang's time with the call made at run time.

### compiler.optimization.172 — Trim the scalar floating-point loop of `nbody`

- Evidence: `nbody` takes 408-451 ms against 352-369 ms for rustc and 392-403 ms for gcc -O2
  (4-vCPU Xeon @ 2.30 GHz, gcc 13.3, clang 18.1.3, rustc; harness `tools/codegen-benchmark`,
  `--kernels nbody`, best of 5, checksums compared). `matmulT`, the other kernel of this entry,
  now runs its inner loop as load, fmul from memory, fadd, increment, and executes 28% fewer
  instructions than before (cachegrind).
  Swag executes fewer instructions than gcc -O2 (5.41G against 6.00G, cachegrind). The
  loop-carried store and reload of `g_Bodies[i].vx/vy/vz` is not the limit: keeping them in
  locals across the `j` loop by hand leaves the time unchanged (best of 5: 413 ms against 400 ms,
  same output). gcc pairs `x, y` and `vx, vy` in SLP vectors; the inner loop here also
  recomputes `g_Bodies` (a relocated address LICM keeps in place by design) and `i * 56 + base`
  on every `j`.
- Next: count cycles per pair with `perf stat` where available, or compare the sqrt/div
  dependency chain and port pressure with gcc's loop, before choosing a transformation.
- Done when: `nbody` is within 5% of gcc -O2.
- Related: compiler.optimization.165.

### compiler.optimization.173 — Count a guarded `or` in branch form as the value form does

- Evidence: `acc += (c == '\n' or (c == '\r' and text[i] == '\n')) ? 1 : 0` over 1 MB of random
  `\n`, `\r` and letters (x100) runs 229 ms since the `or` keeps one branch
  (`mergeExclusiveShortCircuitExits`), 417 ms before; the same test written
  `if ... { acc += 1 }` still runs 416 ms with both branches, because the branch form lowers to
  jumps that never materialize the boolean the accumulate fold
  (`Pass.InstructionCombine.BooleanAccumulate`) and the exit merge need.
- Next: lower an `if` whose body only adds a constant to a register, under a short-circuit
  condition with a guarded right side, as the value form: materialize the condition byte, let the
  exit merge take the left test, and add the byte.
- Done when: both forms of the line-end count compile to the same loop and run within noise.

### compiler.optimization.174 — Save registers only on the paths that need them on Windows

- Evidence: on Linux the prologue now moves below an entry test whose early return needs neither
  the saved registers nor the frame (`sinkPrologueBelowEarlyExit`). A saved register the test
  writes is set again after the pushes, from a scratch register the function never names, or by
  moving the copy itself. The null fast paths of `Core.Memory.free` and `HashTable.tryFind` run
  without stack traffic. Probing sixteen tables of which fifteen are empty costs 1.390G
  instructions instead of 1.800G, and the median time falls from 188 ms to 151 ms. The
  always-present `hprobe` table pays one register copy per lookup: 2.674G instead of 2.654G
  instructions, at the same speed. Windows x64 keeps the whole prologue at the entry, because its
  unwind rules describe the saves there.
- Next: give Windows x64 the same entry, with chained unwind information or a split entry whose
  first part saves nothing.
- Done when: the null fast paths of `Memory.free` and `tryFind` run without stack traffic on
  Windows, and the native unwind and stack-trace tests pass there.
- Related: compiler.optimization.085.

### compiler.optimization.177 — Count a compare with a carry instead of a conditional move

- Evidence: the inner loop of aoc2023 `6B.swg` (`if travelDistance > recordDistance { winningCount
  += 1 }` over unsigned values) compiles in Release to `cmp %r10,%r14; lea 0x1(%r9),%r14d; cmova
  %r14d,%r9d`, 9 instructions per iteration. Cachegrind counts 47.7M iterations, 429M of the
  program's 626M instructions. With the operands swapped, `cmp %r14,%r10; adc $0x0,%r9d` counts the
  same in 8, as gcc emits it. `Pass.PostRAPeephole.Flags.cpp` already turns a `setcc` added to a
  register into `adc` or `sbb`, but not a select of the register plus one.
- Next: recognise an unsigned-condition select between `x` and `x + 1` (or `x - 1`) whose flags
  come from a compare with a swappable operand order, and rewrite it as `adc` or `sbb` with a
  zero immediate when the flags are dead afterwards.
- Done when: that loop issues no `cmov` or `lea` for the count in Release, and the native
  optimizer tests cover the above, below, and inverted forms.
