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
- Policy: no cheap deterministic layout rule avoids the class; without the undocumented history
  hash it cannot be predicted statically, and any fixed placement only trades one collision for
  another. Treat it as measurement noise: compare benchmarks over several shifted builds per
  side, and leave layout changes to profile-guided placement that measures candidate offsets.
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
- Related: compiler.optimization.118, compiler.optimization.119, compiler.optimization.120,
  compiler.codegen.003.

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

### compiler.optimization.106 — Resolve local implementations and optimization boundaries

- Evidence: `shouldAutoInline` in
  [SemaInline.cpp](../src/Compiler/Sema/Helpers/SemaInline.cpp) rejects another module namespace.
  [ModuleApiExport.Generate.cpp](../src/Compiler/ModuleApi/ModuleApiExport.Generate.cpp) normally
  publishes ordinary functions as `Foreign` declarations and preserves explicit inline bodies.
  A source installation alone therefore does not supply an optimization body.
- Resolution seam: `DependencyPlanBuilder::resolveNode` in
  [CompilerInstance.Module.cpp](../src/Main/CompilerInstance.Module.cpp) already captures API bytes
  under `ModuleApi::DirectoryAccess`, retains original artifact paths in `sourcePaths`, and records
  consumer mirror paths separately. `ModuleSetupInputApplier` selects static/shared linkage for
  the actual closure. Extend that resolved graph rather than adding a second module search.
- Next: prototype a provider mapping the selected module/function identity to its exact immutable
  implementation and build contract. Compare in-process handoff for sibling modules with a
  published descriptor/body store for independently built packages. Prove both through two local
  workspaces and an unannotated scalar helper before expanding the supported body shapes.
- Publication: `exportModuleApi` publishes before native generation; deferred linking can overlap
  compilation of the next module. Freeze the API/body generation together, then certify its match
  to the selected artifact at native publication/link consumption. A later reread of a source path,
  a matching module name, or unchanged size/timestamps is insufficient. Do not introduce a mandatory
  native-link barrier before consumers can analyze bodies; final binding must validate assumptions
  or discard/recompile affected variants before emitting the image.
- Scope: track source/IR availability, implementation identity, binding stability, external visibility,
  address escape, and whether all callers are known as separate facts. Distinguish a Swag import
  lowered through `Foreign` from an opaque external implementation without changing its ABI.
  Cover transitive imports, overrides, multiple versions, generated sources, and read-only packages.
  Resolve the dependency selected by the build; do not scan unrelated files or fetch missing source.
- Fallback: absent/incompatible optional optimization material keeps the ordinary verified artifact
  path. A source/binary mismatch must never optimize one implementation while linking another;
  use normal rebuild policy or decline the optimization.
- Regression matrix: source/API/artifact edits with preserved sizes and timestamps; interrupted and
  concurrent publication; original versus mirrored dependency paths; relocated read-only packages;
  the same module name at different versions; and shared/static alternatives of one dependency.
  Capture generated and compile-time-dependent implementation context through the build model;
  source-file hashes alone cannot reconstruct a resolved body or authorize its reuse.
- Done when: equivalent local, vendored, and third-party implementations expose equivalent
  eligible bodies; mismatched and opaque imports stay correct; shared exports retain their required
  binding; decision records identify the exact eligibility reason.
- Related: compiler.optimization.107, compiler.optimization.109.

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
  Hoisting `next.buffer` by hand out of the Life step measured no gain (87.4 vs 87.7 ms): the
  reload hits L1 beside a store, so the case for noncapture rests on what it unlocks (LICM of
  loads that feed addresses, vectorization), not on the reload itself. The byte sieve of the
  `swag` bench agrees: hoisting `flags.buffer` by hand cuts its executed instructions by 18%
  (1.479G to 1.220G under cachegrind) and its time not at all, since the strided stores miss
  D1 as often as gcc's and clang's do (55.8M write misses each); the sieve runs at gcc's speed.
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
- Next: inline resolved unannotated scalar/pointer direct callees from any eligible module using
  typed bodies. Fold caller constants and simplify immediately, then expand supported shapes with
  focused regression coverage.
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

- Evidence: separately compiled functions lose call-site constants and callback identities. Existing
  generics and constant folding do not constitute a general intermodule residual-function pipeline.
- Next: clone an ordinary function for a proven constant scalar/enum/mode argument, simplify it,
  and redirect eligible calls without requiring generics in source. Extend to lengths, alignment,
  known callback targets, and profitable type/context facts.
- Sharing: intern semantic specialization keys so callers reuse variants. Propagate through wrappers
  and recursive components with bounded variant counts; preserve a general version where needed.
  Never duplicate a static/TLS object along with a cloned body.
- Policy: charge growth/work to the shared driver budgets. Profile-frequent values require a guard
  and general fallback; proven constants do not. Avoid cloning for large or rare constant domains.
- Elsewhere: [GCC interprocedural options](https://gcc.gnu.org/onlinedocs/gcc/Optimize-Options.html)
  describe constant propagation and cloning.
- Done when: consumers share useful mode-specific variants with dead branches removed, known
  comparators become direct calls, general callers remain correct, and bounded clone families show
  measured value beyond merely removing call instructions.
- Related: compiler.optimization.109, compiler.optimization.110, compiler.optimization.111,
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

- Evidence: `Swag.memcmp`'s fallback compares 8/4/2/1-byte chunks. An inlined short-key
  map probe still calls `Swag.memcmp` after checking equal lengths, while Go can inline
  its byte comparison into an equivalent probe. A new `<8`-byte entry guard grew
  `Swag.memcmp` across callers.
- Next: find a representative existing consumer with short keys and inspect whether an
  inlining rule can use established length facts to remove caller and callee work.
  Include equal keys, unequal keys and long comparisons in the control inputs.
- Done when: emitted code and repeated comparisons establish competitive cost on short
  keys, or expose a reproducible remaining gap with a concrete implementation path.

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
- Related: compiler.codegen.003, compiler.optimization.111.

### compiler.optimization.140 — Keep wide integer constants in a register across loops

- Evidence: `imul reg, imm64` keeps its 64-bit immediate inline until legalization, which runs
  after LICM and value numbering, so each reader gets its own ten-byte `movabs` inside the
  loop. Core `Hash.murmur3` (MurmurHash64A) reloads `0xC6A4A7935BD1E995` three times per
  eight-byte block with free registers; gcc and clang keep it in one register. Admitting
  wide `LoadRegImm` values in LICM does nothing, because the loads do not exist yet there.
- Measured: keeping a wide multiplier as a register load (no fold into `imul`, no copy or
  constant forwarding back to an immediate, value numbering sharing the load) took murmur from
  10.7 to 10.5 ms best of 15 and left the bulk hash case flat, inside noise. It needs the guard
  in constant folding too, or that pass and value numbering re-enter the same state on core
  `Crc64` (`--validate-micro` names the pair). The gap to gcc was elsewhere: gcc's interprocedural
  constant propagation clones the hash for the bench's constant length 13 even when it is
  `noinline`, so its tail is straight-line code with one `xor` into the hash; a `noipa` build
  of the generic function runs as slowly as ours did. The bench's length is constant only
  through `off & 31`, whose fold compiler.optimization.155 tracks.
- Next: materialize a wide immediate operand into a virtual register before LICM, where a
  loop reads it, and keep constant folding from re-inlining it; then let value numbering share
  one register per value, with a cap on distinct values held across a loop.
- Done when: the murmur3 block loop loads its multiplier once outside the loop, without extra
  spills in SHA-512 or other loops with many constants.
- Related: compiler.codegen.007.

### compiler.optimization.141 — Retarget the register a branch-joined byte flag is built in

- Evidence: after the post-RA width rewrite, Life's cell update is `cmp $3,%bl; mov $1,%r13d;
  je` then `cmp $2,%bl; mov $0,%ebx; jne`, a guarded `setne %bl`, and a `movzbl %bl,%r13d` join.
  gcc builds the result in one register (`mov $1,%r13d; cmp $3,%bl; je; xor %r13d,%r13d; cmp
  $2,%bl; jne; ... setne %r13b`). Moving the second constant above its compare is refused
  because the compare reads `rbx`, and the join copy stays because the allocator gave the two
  arms different registers. A hand-written loop of the gcc shape runs 77.7 ms against 83.5 ms
  for the current shape; Life itself measures 76.5 to 79.5 ms against gcc 77 and clang 80.
- Next: let the width rewrite (or a join-coalescing step) rename the guarded arm's byte
  result to the join destination when that register is free on the arm, so the constant moves
  above the compare and the `movzx` join disappears.
- Done when: Life's inner loop has no join copy and no constant between a compare and its
  jump, with the C++ edge tests extended to the renamed form.
- Related: compiler.optimization.121.

### compiler.optimization.142 — Weigh float store selects and trim the loop around them

- Evidence: BranchSimplify turns a float triangle that rewrites the block's own stores into
  selects, and constant folding moves a negation into a known factor under `noNaN`. With both,
  bench2 `particles` runs at 46.6 ms (clang -O2 49.9, gcc -O2 66.7). The conversion has no
  branch-weight input: it always fires once the memory proof holds, which costs about four uops
  per iteration on a branch that predicts well. The loop still recomputes the 16-byte element
  index (`lea r11, [r9 + r9]` feeding `[r10 + r11 * 8]`) where clang advances a pointer. It also
  copies the mask before `andps [rip]`, because FloatThreeOperand refuses the memory form of
  scalar bitwise operations, which read a whole vector.
- Measured: a whole-struct vector select (all four fields in one register) ran at 43.6 ms in a
  C model. It stores `vx` on a path that did not store it, so it is not a legal rewrite. Do not
  extend the conversion to arms whose locations the block only read.
- Measured (cachegrind branch simulation, bench2 `particles`): the `p.y < 0` branch is taken
  on 3.2 % of the 50 M element updates, and the gcc -O2 binary mispredicts 1.68 M conditional
  branches against 1.58 M takes: almost every take is a miss, because each particle bounces
  at its own phase. The Swag select build mispredicts 14 K. A weight that only says "rarely
  taken" would keep this branch and pay the misses gcc pays, so a taken-rate bias alone is
  the wrong input for this conversion.
- Measured (hand-written loops in one C harness, min of 33 interleaved runs on a loaded
  4-core Xeon at 2.3 GHz): the current Swag loop 47.0 ms, gcc's branched loop 50.5 ms; the
  same loop with a pointer induction variable, `vmovss` instead of `vmovd`, `vblendvps` and
  the mask fed to `vandps` directly 46.0 ms; pointer induction alone 47.3 ms; `x` and `y`
  joined into one 8-byte store 50.0 ms. The three trims together are worth about 2 %, inside
  the noise of this host: the loop is bound by its three stores and its FMA chains, not by
  the index `lea` or the mask copy. Particles no longer shows a gap against gcc -O2 or
  clang -O2.
- Next: when the conversion gets a weight input, make it a misprediction estimate (taken
  rate combined with how regular the outcome is), not a taken-rate bias, and keep the select
  for a rarely taken branch whose takes do not repeat with a short period, as here. Treat the
  pointer induction and the `copy + and/xor [rip]` fold as cleanups to land with another
  loop that measures them, not as particles work.
- Done when: a predictable-branch control loop keeps its branch while particles keeps its
  select, with bench, bench2 and bench3 controls flat.
- Related: compiler.optimization.138.

### compiler.optimization.143 — Optimize the rest of a function that dispatches through a table

- Evidence: a switch of 32 or more dense cases lowers to `jump_reg` and a jump table. The
  control-flow graph, loop load forwarding, loop unrolling, if-conversion (`prepareDiamondScan`)
  and the short-circuit result coalescing already treat the table as data behind its jump: they
  count every label the table names, and the table's own label, as a reference. The other
  rewrites built on `ensureBranchScan` (absolute range tests, equality chains to bit tests,
  `or` chains to branchless code, three-way sign diamonds, switches to packed tables, float
  selects to min/max, cheap else-arm speculation) still get no scan once the function holds a
  `jump_reg` or a label address, so those shapes stay branched in a lexer or a decoder.
- Next: count the table's labels in `ensureBranchScan` and `buildProgramLayout` instead of
  setting `indirectJump`, then audit each of those rewrites for a region that could take in
  the dispatch or its table; give each a C++ test with a table that names a label inside its
  shape (kept) and one that does not (rewritten).
- Smaller tables do not pay yet: lowering the table threshold to five cases turned bench2
  `interp` (random opcodes 0 to 8) from 2.51 into 2.80 s, as slow as gcc's and clang's tables,
  and left murmur flat (7.4 to 7.6 ms either way), so the compare chain stays below 32 cases.
- Done when: every `BranchSimplify` rewrite applies to the other branches of a function with
  a table dispatch as it would without the table, with C++ tests on such a function.
- Related: compiler.optimization.140.

### compiler.optimization.144 — Find what bounds the fully unrolled n-body step

- Evidence: bench `nbody` runs at about 169 ms against gcc -O2 -mfma 193 ms, gcc -O2 224 ms,
  gcc -O3 254 ms and clang -O2 254 ms (min of 40 interleaved runs on a loaded host whose
  cores run near 3.8 GHz). Its step is ten pairs fully unrolled; each pair of square roots
  and divisions, and the paired distances, run packed. The step takes about 125 cycles for
  about 350 instructions. That is above both the loop-carried latency, about 80 cycles
  (position load, subtract, distance, packed square root, multiply, packed divide, velocity
  FMA, store and reload, position FMA, store and reload), and the llvm-mca throughput bound
  of about 76 cycles, which is set by the scalar multiplies on ports 0 and 1. Removing about
  30 instructions per step moved the time by less than 2 %, and separating the packed
  multiplies from their additions did not change it either.
- Evidence: removing the dead inner loop that split the step (the `j = N` residue of the last
  copy of the flattened nest) and contracting the position updates that then appeared took
  `nbody` to 162 ms against 173 ms for 2ee2dc8532, although cachegrind counts more
  instructions (2.28 G against 2.10 G): the whole step is one block, so the velocities stay
  in registers, but every back edge now rotates about twenty loop-carried values through
  register moves, stores seven of them, and reloads the positions from other spill slots
  than the ones the step stored them to. Store-and-reload round trips were a real bound.
- Next: measure the step with hardware counters on an idle host (uops per port, divider
  occupancy, store-forwarding stalls) before choosing a transform. If ports 0 and 1 bound it,
  pack the pair consumers (`v[j] += d * m[i] * mag` is independent and adjacent across a root
  pair). If store forwarding bounds it, keep the step's positions and velocities in registers
  where pressure allows, which removes two store-and-reload trips per step. First, let the
  allocator give each loop-carried value the same register or slot on both sides of the back
  edge, which removes the rotation of moves, stores and slot changes the single-block step
  now pays on each iteration.
- Done when: `nbody` improves measurably with bench, bench2 and bench3 controls flat, or the
  counters show the step at a bound no rewrite under the release math flags can lower.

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

### compiler.optimization.146 — Test a forwarded error inline instead of through the context getter

- Evidence: a fallible wrapper such as `func parse(s) fail => try .parse(s, format)` tests the
  error after the call through an out-of-line runtime function. It reads the context key, then
  calls a getter that spills `xmm6` to `xmm15` around `pthread_getspecific`: 64 instructions per
  call on Linux, almost a tenth of the `Atod.parse` benchmark before std.core.058 moved the
  short reader ahead of its `try`.
- Next: keep the context pointer or the error flag where a `try` can test it with one load, or
  call the getter through the System V convention so that it saves no vector registers.
- Done when: a `try` that forwards a successful call executes no call in its error test.
- Related: compiler.optimization.134.

### compiler.optimization.147 — Keep loop alignment padding off the fall-through path

- Evidence: the loops of `Atod.shortNumber` are aligned with two or three multi-byte `nop`s
  placed where the code before the loop falls into it, so each entry executes them: 11 of the
  277 instructions per token on exponent-form tokens.
- Next: when the block before an aligned loop header falls through, either skip the alignment
  for a loop that runs few iterations or jump over the padding.
- Done when: no executed `nop` remains on the entry path of the `Atod.shortNumber` loops,
  without a slowdown on the bench loops that alignment helps.
- Related: compiler.optimization.140.

### compiler.optimization.148 — Copy a short runtime-sized block without a byte loop

- Evidence: `Swag.memcpy` with a runtime size (`Memory.copy`) lowers to a call to a helper that
  walks 64-, 16- and 8-byte loops and then copies the remainder one byte per iteration. An
  18-byte copy costs about 55 instructions, 30 of them in the byte loop. Formatting 1M doubles
  with `Dtoa.appendInvariant(..., 'g', -1)`, the one `ConcatBuffer.addBytes` copy per value
  still costs 60 M instructions out of 950 M; glibc copies 16 to 32 bytes with two overlapping
  16-byte moves and 8 to 16 with two overlapping 8-byte moves.
- Next: finish the tail with overlapping moves from the end (a last 8-, 4-, 2-byte move ending at
  `size`) instead of the byte loop, and dispatch sizes below 32 straight to two overlapping moves.
- Done when: an 18-byte `Memory.copy` executes under 15 instructions, with the copy tests
  unchanged and bench, bench2 and bench3 flat.

### compiler.optimization.149 — Keep float values out of integer registers in the vec3 loop

- Evidence: the bench3 `vec3` inner loop (`benchVec3`, 3 cross products, scale, add and dot on
  `Vec3 {x, y, z: f64}`) runs 12 `vmovq` between general and vector registers per iteration in
  about 50 instructions; gcc -O2 and clang -O2 run none (gcc keeps every value in XMM and copies
  with `movapd`). Min of 7 runs: Swag 92 ms, gcc 86.7, clang 86.5. `--print-micro
  "benchVec3:post-<pass>"` shows two independent sources, 6 moves each.
- Evidence (A, web-rename): `preserveRepeatedLoads` in
  [Pass.WebRename.cpp](../src/Backend/Micro/Passes/Pass.WebRename.cpp) renames a repeated
  scalar double load whose floating destination is destructive (`%f70 = [%62]; %f70 *= ...`)
  into an integer load plus a copy (`%269 = [%62]; %f70 = %269`), so value numbering shares it.
  `pts[i].z` and `pts[i].x` are each read three times by `cross` and `dot`, so each becomes one
  GPR load and three `vmovq gpr, xmm` (`pts[i].x` also pays `vmovsd (%r11), %xmm11;
  vmovq %xmm11, %r11`, because one use folded the load back into XMM). The destructive form
  it guards against disappears anyway: instcombine turns `%f = %g; %f *= %h` into the
  three-operand `%f = %g * %h` when `%g` is a float register, as it does for the scale factor.
  The rename was added for nbody memory-operand counts (e1f9148fe4).
- Evidence (B, typeless struct copy then mem-to-reg): `emitMemCopyChunk` in
  [CodeGenMemoryHelpers.cpp](../src/Compiler/CodeGen/Core/CodeGenMemoryHelpers.cpp) copies a
  24-byte `Vec3` as one 16-byte XMM chunk and one 8-byte chunk through an integer temporary.
  The `z` lane of `c`, of `scale(c, 0.001)` and of the `acc = add(...)` result each crosses
  such a copy: source slot written from `%f139`, read as `%151 = [slot]`, stored to the
  destination slot, read back as float. Mem-to-reg (the class-disagreement rule near "Determine
  the slot's register class" in [Pass.MemToReg.cpp](../src/Backend/Micro/Passes/Pass.MemToReg.cpp))
  promotes each slot with one cross-class move, which leaves `%274 = %f139; %f366 = %274`.
  Copy elimination forwards only same-class copies (`isForwardableVirtualCopy` in
  [Pass.CopyElimination.cpp](../src/Backend/Micro/Passes/Pass.CopyElimination.cpp)), so three
  `vmovq %xmm, %rsi; vmovq %rsi, %xmm` round trips reach the binary. The `acc.z` one sits on
  that accumulator's loop-carried chain.
- Next: (B) in copy elimination, rewrite a 64-bit copy `%g = %i` of an integer register that is
  itself a 64-bit copy `%i = %f` of a float register into `%g = %f`, when every reader of `%g`
  is a scalar 64-bit float use; drop `%i` when it has no other reader. Unit-test the pair in
  `src/Unittest/Micro`, with a negative case for a 32-bit link and for an integer reader of `%i`.
  (A) Then have `preserveRepeatedLoads` name the shared load with a float register when the
  function's float pressure allows it, or skip it when every destructive reader can take the
  three-operand form, and check nbody (compiler.optimization.144) does not regress.
- Done when: `--print-micro benchVec3` shows no integer register holding a `Vec3` lane, the
  loop has no `vmovq` in `objdump -d`, and bench3 `vec3` with nbody, bench2 and the other
  bench3 cases flat or better.
- Related: compiler.optimization.107, compiler.optimization.144.

### compiler.optimization.150 — Carry struct lanes of the next element in `LoopLoadForward`

- Evidence: bench3 `benchVec3` reads `pts[i]` and `pts[i + 1]` (24-byte `Vec3` of `f64`) in a
  store-free single-block loop. gcc carries the three lanes of `pts[i + 1]` into the next trip;
  Swag loads 8 values per trip (3 of `pts[i + 1]`, 2 of `pts[i]`, and `pts[i].y` three
  times) where 3 suffice. Before `loop-load-forward` the lanes are
  `%a = &[%24 + %20 * 0x18 + d]` then `load_reg_mem [%a]`; `pts[i].x` and `pts[i].z` are loaded
  into integer registers and copied to float ones, while `pts[i + 1]` lanes load straight into
  float registers. Reproducers over `for i in p.count - 1 { s += p[i].x * p[i + 1].x }`:
  an 8-byte element forwards; a 24-byte one does not (scale `0x18`); a 16-byte one does not
  (its index becomes `&[%13 + %13 + 0x2]` with scale 8); `p[i + 1].x * p[i].x` on an 8-byte
  element does not (load order); in `p[i].x * p[i + 1].x + p[i].x` the second `p[i].x` load is
  neither forwarded nor shared with the first.
- Failing preconditions, in `src/Backend/Micro/Passes/Pass.LoopLoadForward.cpp`:
  `describeAccess` accepts only scales 1, 2, 4 and 8 (line 187), so every `Vec3` lane is
  rejected first. Behind it, `findForwards` needs the producer later in the body than the
  consumer (line 296), which `pts[i].x` and `pts[i].z` fail because `cross` reads
  `pts[i + 1].x` and `.z` first; needs both values in one register class (line 299), which
  the integer loads of `pts[i].x` and `.z` fail; and needs the index defined by an immediate
  step (lines 270-278), which the doubled index of a 16-byte element fails. Only `pts[i].y`
  would forward once the scale is accepted.
- Next: accept any constant scale for the `LoadAddrAmcRegMem` plus `LoadRegMem` form, with
  `stride = step * scale`, and emit the preheader load as an address and a plain load when the
  scale is not encodable, since legalize only splits the scale of an address instruction.
  Accept a producer before the consumer by placing the consumer's copy from the carried
  register before the producer's copy, when the consumer's destination has one definition and
  no use in the body before the load. Bridge integer and float values of one width with a
  cross-class copy. Then find why value numbering leaves the repeated `pts[i].y` loads of a
  store-free body unshared.
- Done when: `benchVec3` loads each lane of `pts[i + 1]` once per trip and nothing of
  `pts[i]`, with C++ tests for a 24-byte stride, a producer before its consumer, and a
  cross-class pair, and bench, bench2 and bench3 flat elsewhere.

### compiler.optimization.151 — Share a repeated load whose first register a two-address compute overwrote

- Evidence: `bench3` `benchVec3` (converged pre-RA IR, `post-value-numbering`) reads `pts[i].y`
  three times per iteration in one straight line with no store between:
  `%f55 = [%47]; %f55 *= %f56`, later `%f136 = [%47]; %f136 *= %f89`, later
  `%f318 = [%47]; %f317 *= %f318`; the final code still has three `[rdi]` reads. The keys match
  (same address value, same epoch), but each earlier destination is overwritten in place by the
  two-address `fmul`, so value numbering only records an alias. The minimal case
  `s += p[i].x * p[i + 1].x + p[i].x` (8-byte element) shows the same shape before
  `loop-load-forward`: `%f32 = [%17 + %13 * 0x8]; ...; %f32 *= %f33; ...;
  %f42 = [%17 + %13 * 0x8]`. `.x` and `.z` of `benchVec3` are shared only because
  `web-rename`'s `preserveRepeatedLoads` turned them into integer loads plus cross-class copies.
- Cause: `Pass.ValueNumbering.cpp:1037` gives up on a matching candidate whose register no
  longer holds the value unless the compute is a high multiply into an integer register
  (`isPreservableCompute`); loads are never preserved. `preserveRepeatedLoads`
  (`Pass.WebRename.cpp:77`) is the only other route and misses both cases: it accepts only
  `LoadRegMem` (not the `LoadAmcRegMem` of `p[i].x`), and it closes its window at any integer
  definition (`Pass.WebRename.cpp:143`), so the `lea` of `.z` and its own integer loads between
  the `.y` reads end the window.
- Next: in value numbering, also preserve a same-result load whose earlier register was
  overwritten: insert `kept = earlier` after the first load (the existing `preservations` path),
  in an integer register for a scalar float load as entry 149 settles, then retire
  `preserveRepeatedLoads` if nothing else depends on it.
- Done when: `benchVec3` reads `pts[i].y` once per iteration and the `s += p[i].x * p[i + 1].x +
  p[i].x` loop reads `p[i].x` once, with bench, bench2 and bench3 not slower.
- Related: compiler.optimization.149.

### compiler.optimization.152 — Drop the dead local area under merged vector-register saves

- Evidence: bench3 `benchVec3` (Linux, `-bc release`) keeps `sub rsp, 0x2D8`: `0x270` bytes of
  locals that mem-to-reg emptied (no `rsp` access is left in the body before `prolog-epilog`) plus
  the saves of `xmm6` to `xmm11`, which the body really uses for floats, stored at
  `[rsp + 0x270]` and up. A leaf with no vector saves loses the same kind of dead frame
  (`sub rsp, 0x20` disappears), and a leaf summing eight floats keeps `0x50` dead bytes under its
  `xmm6`-`xmm15` saves. Each such frame wastes stack and cache lines, and on Windows a dead area
  above 4 KiB also pays the guard-page probes. Which vector registers get saved at all is
  compiler.codegen.026.
- Root cause: `frame-compact` gives up when no frame-base definition survives
  (`Pass.FrameCompact.cpp:110`), which is exactly the case where every slot was promoted.
  `PrologEpilogSanitize::trimUnusedStackFrame` (`Pass.PrologEpilogSanitize.cpp:574`) would drop
  the area, but it runs after `prolog-epilog`, which has already folded the save slots above the
  body allocation (`Pass.PrologEpilog.cpp:779` and `:823`); the saves then address `rsp` and the
  trim rejects the frame (`Pass.PrologEpilogSanitize.cpp:648`).
- Next: in `prolog-epilog`, before merging the saves, shrink an entry allocation that no body
  instruction addresses to what `trimUnusedStackFrame` would keep (the callees' shadow space and
  alignment, or nothing for a leaf), sharing that helper; or let `frame-compact` treat a function
  without a frame-base definition and without any `rsp` use as an empty local region.
- Done when: `--print-micro "benchVec3"` shows an allocation sized only by the vector saves and
  the alignment (about `0x68`), with the C++ micro tests and the campaign unchanged.
- Related: compiler.codegen.026.

### compiler.optimization.153 — Prefer `add [mem], 1` to `inc [mem]` in the bench2 histogram loop

- Evidence: the bench2 `histo` gap (64.2 ms against 62.2 for gcc -O2 and 64.8 for clang -O2) is
  noise. Under `chrt -f 50`, interleaved min-of-25 and min-of-60 runs give Swag 61.5, 61.7 and
  61.1 ms against gcc 61.6, 61.3 and 62.0 ms (medians swing between 66 and 84 ms on the shared
  4-core machine). The hot loop of `benchHisto` (Linux, `-bc release`) is gcc's loop
  instruction for instruction, same 32-byte alignment, except one opcode:
  `movzx r11d, byte [r10 + r9]; inc qword [rsp + r11 * 8]; add r9, 1; cmp r9, r8; jb` where gcc
  emits `add qword [rsp + rcx * 8], 1`. On Intel cores before Ice Lake, `inc m64` costs one more
  fused-domain uop than `add m64, imm8` (3 against 2). An asm harness with the two loops on the
  same data measured `inc` 60.7, 63.1, 60.3 ms against `add` 59.8, 62.2, 58.8 ms (min-of-25,
  25, 60): a steady 1 to 1.5 ms (about 2 %) in the same direction, below the run-to-run noise
  of the benchmark itself. The loop is otherwise bound by the counter read-modify-write chain.
- Evidence (source): the `inc` is formed in `instcombine`, not by an encoder opcode choice.
  `--print-micro "benchHisto:pre-instcombine"` shows the triple
  `load_amc_reg_mem %29, [%1 + %24 * 8]; op_binary_reg_imm add, %29, 1; load_amc_mem_reg
  [%1 + %24 * 8], %29`; `post-instcombine` shows `op_unary_amc_mem inc, [%1 + %24 * 8]`. The
  rewrite is `tryMemoryFoldAmcTriple` in
  `src/Backend/Micro/Passes/Pass.InstructionCombine.MemoryFold.cpp`: line 501 sets `unaryUpdate`
  when the immediate is 1, the operation is `Add` or `Subtract` and the flags are dead after it,
  and line 507 then rewrites to `OpUnaryAmcMem` instead of taking the `immediateUpdate` branch
  (which emits the `add [amc], imm` form). In `OpUnaryAmcMem` and `OpUnaryMem`, `Add` and
  `Subtract` mean INC and DEC: `X64Encoder::encodeOpUnaryAmcMem`
  (`src/Backend/Encoder/Encoder.X64.cpp:3604-3608`) and `encodeOpUnaryMem` (lines 3546-3551)
  encode them as `FF /0` and `FF /1` (`FE` for bytes). The base plus offset fold
  (`tryMemoryFoldTriple`, same file) has no such special case, which is why each image carries
  about 120 `add $0x1, mem` forms. `reuseIndexedResultFlags`
  (`src/Backend/Micro/Passes/Pass.PostRAPeephole.cpp:142`) matches `OpUnaryAmcMem` followed by
  `CmpAmcImm` and `JumpCond`, so it relies on the `inc` form.
- Evidence (images, `-bc release`, Linux, `objdump`): the real memory `inc` and `dec` forms are
  1 in bench, 2 in bench2 and 1 in bench3 (the other hits are data disassembled as code). bench2
  has `inc qword [rsp + r11 * 8]` in `benchHisto`; all three images share one
  `inc byte [rcx + rax]` from common std or runtime code (next to an `add qword [rdi + 0x18], 1`).
  No other benchmark loop uses a memory `inc`.
- Next: drop the `unaryUpdate` special case at `Pass.InstructionCombine.MemoryFold.cpp:501`, so
  `+= 1` and `-= 1` on an indexed memory destination take the `immediateUpdate` branch and emit
  `add [amc], 1` (keep `directUnaryUpdate`, and keep `inc` on registers, where it is not slower),
  and extend `reuseIndexedResultFlags` to that binary immediate form, which sets SF and ZF the
  same way. An encoder-only alternative (encode `Add` and `Subtract` in `encodeOpUnaryAmcMem` and
  `encodeOpUnaryMem` as `83 /0 ib 1`, or `80 /0 ib 1` for bytes) is one byte longer per site and
  also safe because the fold proves the flags dead. Expected effect: bench2 `histo` and the shared
  byte increment only. Confirm with the C++ micro tests and an interleaved min-of-N A/B of bench2
  `histo` against gcc. No hardware counters (`perf`) are available on the Linux machine, so a
  cycle-level check needs another host.
- Done when: `--print-micro "benchHisto"` shows `add [rsp + r11 * 8], 1` in the inner loop and
  the min-of-N `histo` time is not above gcc's, with bench, bench2 and bench3 flat.

### compiler.optimization.154 — Drop the bound test and the index copy from the sort's insertion loop

- Evidence: the `swag` bench `sort` (`Array.sort` of 1M `u64`, 3 reps) runs at gcc's speed within
  the host noise: min of 15 under `chrt -f 50`, interleaved, Swag 183.1 and 184.6 ms, gcc -O2
  178.5 and 184.5, clang -O2 182.7 and 185.7 (min of 7: Swag 184.7 to 190.6, gcc 178.7 to
  181.7). The gap to gcc is 0 to 3%, under the 10% the shared host varies by. The partition
  scans of `Slice.quickSort` already match `std::__introsort_loop`: one load, one compare and
  one branch per step, the pivot in a register. The difference is the leaves. Swag ends each
  range of 11 or fewer values with a call to `insertionSort`, whose shift loop is 8
  instructions: `r10 = &[r9 - 1]`, the load, compare and branch, the store, `r9 = r10`, and
  `cmp r10, 0; ja` for the `j > 0` bound. gcc leaves ranges of 16 unsorted, then makes one
  `__final_insertion_sort` pass whose `__unguarded_linear_insert` shifts in 6 (store, copy,
  load, pointer step, compare, branch) with no bound test, since a smaller value always lies
  to the left once the first 16 are sorted.
- Evidence (unguarded leaves, measured, not landed): `insertionSort` took a `Bounded: bool`
  generic; without it the slice starts one value early, on the sentinel just before the range,
  and the shift loop is `while precedes(value, buffer[j - 1])`. `quickSort` took a `leftmost`
  argument, cleared once a range lies right of a pivot, and only the leftmost leaf keeps the
  bound. The shift loop of an inner leaf drops to 6 instructions (store, `r9 = r10`, decrement,
  load, compare, branch), gcc's count; the copy joining `j - 1` and `j` remains. Same checksum;
  `slice/sort.swg` passes in release and devmode. Min of 15 under `chrt -f 50`, interleaved, 4
  rounds: unguarded 182.3, 185.2, 182.2, 184.4 ms; current 188.6, 186.0, 186.3, 185.6; gcc -O2
  182.5, 179.6, 179.7, 180.2. The unguarded leaves win every round by 1 to 6 ms (about 1.5%),
  inside the host noise, and leave Swag 0 to 3% behind gcc as before.
- Next: the unguarded leaves pay too little to justify a second generic argument and a
  `leftmost` flag in `Slice.quickSort`; land them only together with a larger leaf change, such
  as gcc's single final insertion pass over ranges left unsorted, which removes the per-leaf
  call as well. The remaining lead is in the Micro backend: find why the `j - 1` address and
  `j -= 1` stay two registers joined by a copy in the shift loop instead of one decrement
  (`--print-micro "insertionSort"`).
- Done when: the shift loop of an inner leaf has no bound test, `slice/sort.swg` passes in
  release and devmode, and `sort` is no slower than gcc -O2 in an interleaved min of 15.

### compiler.optimization.155 — Prove the low bits of a stride-aligned induction variable zero

- Evidence: the `swag` bench `murmur` is within the shared host's noise of gcc -O2. Min of 25
  to 40 under `chrt -f 50`, interleaved, on a host at load 5 to 8: Swag 6.9, 7.2, 7.3, 7.9 and
  7.9 ms, gcc 7.0, 8.4, 6.5, 6.9 and 8.6, clang 7.7, 7.8, 6.3, 8.7 and 8.0. Cachegrind shows the
  code difference: 63 instructions a hash for Swag (66.1 M for the 1 M hashes, net of a run
  that hashes nothing), 36 for gcc and 27 for clang. The time stays close because each hash
  seeds the next, so the chain of four dependent `imul`s bounds the loop. gcc inlines
  `murmur64a`, knows `off` starts at 0 and steps by 64, so `13 + (off & 31)` is 13; it folds
  `len * m` into one constant, the block loop into one block, and the `len & 7` switch into
  the five-byte tail. Swag keeps `and rax, 0x1F; lea rdx, [rax + 0xD]`, calls the core
  `Hash.murmur3`, and runs the generic block loop and a seven-compare switch chain.
- Evidence: a scratch copy of the hash marked `#[Swag.Inline]` in the bench gives the same
  checksum and 61 instructions a hash, so inlining alone pays nothing while the length stays
  unknown. The same copy with a literal length of 13 drops to 42 instructions a hash and ran
  6.2 ms in the round where Swag ran 6.9 and gcc 7.0. The six left above gcc are the multiplier
  reloaded by `movabs` at each use (compiler.optimization.140).
- Next: in the Micro value analysis, carry the known trailing zero bits of a loop-carried
  register from its initial value and constant step (0 and 64 here), and fold `and reg, mask`
  to zero when the mask lies inside them. Then check with `--print-micro "benchMurmur"` that
  the bench, with `Hash.murmur3` inlined, folds its length to 13.
- Done when: `off & 31` folds to zero in the murmur bench loop, with a C++ test on an
  induction variable of constant stride, and `murmur` shows fewer than 45 instructions a hash
  under cachegrind.
- Related: compiler.optimization.140.

### compiler.optimization.156 — Place the Life step's inner loop on the lines `Pass.Emit` planned

- Evidence: with the join-register fix (0f02f7a329), bench3 `life` runs 79.1-79.8 ms against
  gcc -O2 75.9-76.8 and clang 79.5-79.8 (min of 15, interleaved, `chrt -f 50`, four rounds on a
  host at load 9-11). Cachegrind, net of a run that selects no case: Swag 697.9 M instructions
  (937.1 M - 239.2 M), gcc 686.3 M (847.0 M - 160.7 M), a 1.7% gap for a 3-4.5% time gap over
  32.3 M cell updates. The inner loops differ by two instructions: Swag reloads `next.buffer`
  from the frame and adds `p` to it each cell (`mov rax, [rsp + 0x18]; add rax, r15`) where gcc
  steps a store pointer, and Swag indexes all eight neighbour loads off one counter, as clang
  does, where gcc uses three pointers. The reload is compiler.optimization.110.
- Evidence: neither difference is the gap. The bench's C++ recompiled locally with gcc 13.3 -O2
  emits the same inner loop with its head at 8 mod 64, and runs 78.2-81.2 ms, with Swag. The
  same assembly with one extra frame load per cell (`cmp qword ptr [rsp], 0`) ran 76.7-76.9 ms
  against 78.2-78.6, and with only the head moved to 0 mod 64 (`.p2align 6`) 76.5-79.0, with
  the shipped gcc binary (its head at 0 mod 64, 70 bytes in two lines). The time follows the
  loop's line placement, not its instructions.
- Evidence: Swag's loop is 94 bytes, at offset 0xc0 in benchLife, so `fitInnerLoopsInFetchLines`
  sees two lines and pins nothing beyond its 64-byte function alignment. In the linked bench3
  the function starts at 0x41d3b0, 0x30 mod 64 (`.text` at 0x419340 with alignment 32), and the
  loop spans 0x41d470-0x41d4ce: three lines. The line rule assumes a 64-byte start that the
  final ELF image does not give this function.
- Evidence: the alignment is not lost on the Linux path. `Pass.Emit.cpp:1202` raises
  `context.codeAlignment` to the pinned 64; `MachineCode.cpp:164` copies it; the machine-code
  cache stores and restores it (`MachineCodeCache.cpp:813`, `:658`, capped at 4096);
  `NativeImageBuilder.cpp:89-90` raises the `.text` requirement and places each function at an
  aligned offset; `SectionProperties.COFF.h:13-14` carries it to `LinkSection::align`;
  `ObjectWriter.ELF.cpp:103` writes it as `sh_addralign`; `ImageWriter.ELF.cpp:606-619` aligns
  the contribution and keeps the largest section alignment, and `:1469`/`:1490` align the
  section address. The PE path shares the builder and `NativeObjFileWriter.COFF.cpp:170-171`.
  bench3 rebuilt at 16:42 UTC with the campaign binary (6c9121024b and later) links `.text`
  with alignment 64 at 0x419340, and benchLife (found by its first 24 bytes, one match) starts
  at 0x419e40, 0 mod 64, so its loop at +0xc0 sits on two lines. The 0x41d3b0 / alignment-32
  image was produced by a compiler that requested no 64-byte function: no fix is needed in the
  image writers. Not checked: per-function counts for bench and bench2 (the image has no
  symbol table to map functions to requests).
- Evidence: the 0 mod 64 placement does not close the gap. bench3 built at 16:45 UTC with the
  campaign release binary, and the 16:43 image with benchLife at 0 mod 64, run `life` in
  80.2-81.7 ms against gcc -O2 76.4-76.9 and clang 79.5-80.6 (min of 15, interleaved,
  `chrt -f 50`, seven rounds, host load 7-8): 5-6% behind gcc and 1-2% behind clang, the
  same gap as the 0x30 mod 64 image. No shifted builds were measured.
- Next: measure `life` over several shifted builds per side as compiler.optimization.121
  requires, to tell line phase from code; if a phase-neutral gap remains, compare the inner
  loops again (the `next.buffer` reload is compiler.optimization.110). Add a test that a
  line-fitted function lands at 0 mod 64 in a linked Linux image.
- Done when: functions whose inner loop was line-fitted start on a 64-byte boundary in the
  linked Linux image, with a test on the text offset, and `life` is within noise of gcc -O2.
- Related: compiler.optimization.110, compiler.optimization.121, compiler.optimization.141.

### compiler.optimization.157 — Trim the call loop and exit path of bench3 `strcmp`

- Evidence: bench3 `strcmp` (50 000 words of 24 bytes, 200 passes, about 10 M calls of a
  `#[Swag.NoInline]` byte compare) runs 104.8-105.0 ms with Swag against gcc -O2 98.1-98.5 and
  clang -O2 96.0-96.4 (min of 15 and of 21, interleaved, `chrt -f 50`, two rounds on the shared
  4-core host). Clang's lead over Swag (about 9%) and over gcc (about 2.5%) held in both rounds.
- Evidence: the compare loop is not the difference. Swag's `compareBytes` inner loop is gcc's
  instruction for instruction (`movzx r9d, [rdx + rax]; cmp [rcx + rax], r9b; jne; add rax, 1;
  cmp rax, r8; jb`), and the function starts at 0 mod 64 with the loop head at 7 mod 64 in one
  line. Clang loads both bytes and compares registers (`movzx; movzx; cmp cl, r8b; jne; inc; cmp;
  jne`, head at 0 mod 16): an unlaminated indexed `cmp mem, reg` is avoided, and that form is
  the plausible source of clang's 2.5 ms lead over gcc.
- Evidence: the remaining 6.5 ms between Swag and gcc sit around the call. Swag's caller loop
  is 11 instructions per call against gcc 10 and clang 9: it steps two pointers (`add r15, rsi;
  add r14, rsi`) and a counter, copies the counter through `r11` (`lea r11, [rax + 1]` ...
  `mov rax, r11`), and sign-extends the result (`inc eax; movsxd rax, eax`) where clang proves
  `r + 1` non-negative and adds it directly, and gcc steps one pointer
  (`mov rdi, rsi; add rsi, rdx`). Swag's mismatch exit is three dependent instructions
  (`setae al; movzx eax, al; lea eax, [rax + rax - 1]`) where gcc and clang use two
  (`sbb eax, eax; or eax, 1`). With one mispredicted exit per call (the mismatch position is
  random), the work right after the call and the return is on the refill path of every call.
- Evidence: neither the exit nor the caller pays. Patches of the gcc -O2 assembly of the C
  reference and of the linked Swag bench3 (same lengths, nops), min of 15 interleaved under
  `chrt -f 50`, identical checksums: gcc 93.3 ms; gcc with Swag's `setae; movzx; lea` exit 93.3;
  gcc with two extra caller instructions (counter copied through a register, one more argument
  move) 93.9; both 94.1; Swag 107.9; Swag with gcc's `sbb; or` exit 108.1. The difference is the
  alignment of the compare loop's back-edge target: gcc's `.p2align 4` puts it at 0 mod 16
  (`add rax, 1` at 0x24f0); removing only that padding (target at 0xd mod 16, the whole function
  still in one 64-byte line) gives 101.0 ms against 93.1 and Swag 103.7 in the same run. Swag's
  back-edge target (`movzx` at 7 mod 64) is not aligned either.
- Next: align the target of a hot loop's back edge to 16 in the x64 emitter (gcc's
  `.p2align 4,,10`: pad only when 10 bytes or fewer are needed), or rotate the loop so the
  aligned head is the target, and measure `strcmp` against gcc over several shifted builds per
  side (compiler.optimization.121). Keep the `sbb/or` exit and the caller shape out of scope: they
  measured within noise. Separately, try clang's two-load compare form for byte compares in loops
  against gcc's.
- Done when: `strcmp` is within noise of gcc -O2 over several shifted builds per side (layout
  effects per compiler.optimization.121), with the chosen lowering covered by a focused test.
- Related: compiler.optimization.121, compiler.optimization.156.
