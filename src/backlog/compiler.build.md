# Compiler Build Backlog

This file owns compilation of workspaces: dependency scheduling, incremental reuse, caches,
parallelism, memory budgets, artifact publication, linking orchestration, and the cost of compiling
swc-cpp. Language analysis belongs in [compiler.frontend.md](compiler.frontend.md), generated-code
emission in [compiler.codegen.md](compiler.codegen.md), and transformations of compiled programs in
[compiler.optimization.md](compiler.optimization.md).

Path and workspace dependencies are compiler responsibilities. A package registry would need a
separate product backlog for naming, lockfiles, acquisition and publishing. The native and Micro
backends are the supported architecture. Refresh measurements before using them to make decisions.

### compiler.build.003 — Code-generation invalidation is module-wide

- Evidence: the per-function code cache (`functionCacheFingerprint` in
  `NativeBackendBuilder.cpp`) admits only non-debug functions with at least 64
  micro-instructions and no code relocation. Ordinary functions outside that policy still
  regenerate; this per-function incremental cache has no JIT path. The separate automatic
  `MachineCodeCache` reuses supported non-debug module, runtime and imported-API machine code
  in native and JIT builds, including relocations (compiler.build.030). Lookup still follows
  fresh IR generation.
  `NativeObjFileWriter` already writes one function per archive member, and the integrated
  linker resolves members lazily. Broader coverage therefore extends the fingerprint and
  admission policy, not the storage format.
- Next: extend reuse to debug information, and move lookup ahead of IR generation using the
  compiler.build.120 and compiler.build.119 fingerprints rather than a second dependency graph. Measure an
  adaptive size threshold so that hashing and archiving a small function never costs more
  than its micro passes.
- Done when: a body-only edit regenerates only the changed function and the functions whose
  code depends on it, for native and JIT builds, including debug and unwind metadata. Clean
  and warm builds produce byte-identical cache entries and reject compiler, target,
  configuration, ABI, API and optimization changes. The `bench/edit-build-benchmark`
  workloads show a material win with no measurable clean-build regression.
- Related: compiler.build.120, compiler.build.119, compiler.build.030.

### compiler.build.005 — Set and enforce a compiler memory budget

- Evidence: the compiler still has no enforced workload memory budget. Frozen-source,
  six-worker application observations reach 1,443.543 MiB for the latest DevMode checkpoint;
  the final integrated Release checkpoint reaches 1,221.801 MiB. Different compiler
  checkpoints, host load and publication variation prevent treating these as a controlled
  configuration gap.
  Earlier focused GUI layout tests reached 2,842.3 MiB. On Linux with the Release compiler and
  four workers, rebuilding `core` in the `release` configuration peaks at 595 MiB and hello world
  at about 77 MiB, against targets of 250 MiB (set for `devmode`) and 50 MiB. Refresh the GUI and
  Windows workloads rather than extrapolating these.
- Next: attribute the remaining per-module peak and establish host-normalized limits across the
  affected workloads. Measure compiler memory while an application remains open: native
  `runAfterLink` currently waits for the child while its compiler state remains alive. The build-only
  measurements do not cover that lifetime. Keep compilation and JIT-test execution distinct;
  file filters reduce test execution while retaining whole-module compilation.
- Done when: the campaign publishes host-normalized memory limits, every selected workload stays
  within them, and a regression report names the responsible subsystem.
- Related: compiler.build.007.

### compiler.build.007 — Workspace front ends and code generation run serially

- Evidence: `CompilerInstance::runWorkspace` calls `runWorkspaceModule` synchronously for
  each module in `buildOrder`, and only one `WorkspaceModuleLink` can be in flight, so
  independent ready modules never overlap. `Logger::ScopedStagesDetailed` and
  `Logger::ScopedStageMute` change shared logger state, and command metrics live in the
  process-wide `Stats` singleton. Dispatching the module loop as worker jobs would let its
  blocking `waitAll(clientId)` calls exhaust the pool they need.
- Next: give each in-flight module its own log and metric scope, and drive module stages from
  a coordinator that never blocks a compiler worker on its own pool. Preserve each
  compiler's lifetime through artifact publication and linking, then admit independent ready
  modules within the compiler.build.005 memory budget.
- Done when: independent sibling modules overlap front-end and code-generation work, and
  consumers wait only for the interface or link artifact they need. Compiler and linker
  work share a bounded concurrency policy. Logs, manifests, diagnostics and artifacts stay
  deterministic. Workspace tests cover a diamond graph, concurrent failures, cancellation
  and repeated deterministic builds.
- Related: compiler.build.005.

### compiler.build.016 — Reuse an unchanged standalone script artifact

- Evidence: ordinary `.swgs` runs still prepare and analyze the script and its `#load` closure.
  Imported dependency builds and eligible runtime/API machine code are already reusable. The
  standalone script has no complete artifact hit that bypasses these stages.
- Next: persist the compiled script artifact under a dependency-complete key (loaded
  sources, imported public interfaces, compiler build, target, relevant configuration), and
  make cache population atomic.
- Done when: a second unchanged invocation skips lexing, parsing, semantic analysis and code
  generation. Changes to the script, `#load` inputs, imported public APIs, compiler version,
  target or configuration invalidate the artifact. Cached and fresh paths preserve
  diagnostics, forwarded arguments, environment, output and exit code. Tests cover
  transitive loads, imports, configuration changes, corrupt entries and concurrent
  population.
- Related: compiler.build.120, compiler.build.119, compiler.build.121, platform.portability.080.

### compiler.build.027 — Decide how dynamically loaded modules can adopt the host runtime

- Evidence: `runtime_context_dynamic_consumer` faulted at shutdown when its Core import resolved
  to an archive. Pinning the dependency closure to shared libraries avoids the split. On Linux the
  unpinned consumer links Core in while the loaded library depends on `core.so`, and both copies
  pass the current consumer cases (shared context, cross-boundary failure, hook counts, last-close
  drop, reaper, electric allocator block) under JIT and native execution in `devmode` and
  `release`. Only the TLS slot and process arguments cross `__swc_rt_stage`: each image keeps its
  own `defaultAllocator`, and the loaded Core can leave context fields pointing into its image
  when its last dynamic owner closes it.
- Next: rerun the unpinned consumer on Windows to recover the shutdown fault, then determine
  whether the loaded module can adopt the host's allocator along with the TLS slot and context.
  Validate ownership across both image boundaries.
- Done when: a workspace test with archived dependencies proves that the library shares the host
  allocator and context, or the compiler diagnoses configurations it can prove incompatible and
  the dependency reference states when the shared-library pin is required.

### compiler.build.030 — Skip repeated runtime IR generation

- Evidence: automatic `MachineCodeCache` archives preserve runtime/API machine code,
  unwind data and relocations across executables, with consumer-owned reference fixups.
  Lookup still follows fresh semantic analysis and unoptimized IR generation. Conservative
  global-distance and source-context differences can also produce misses for unchanged sources.
- Next: move eligible lookup ahead of IR generation using stable body and semantic dependency
  identities, preserving configuration, target, ABI, constants, effects and source provenance.
- Done when: warm builds skip the corresponding runtime IR generation, fresh and reused paths
  preserve diagnostics and native/JIT behavior, and complete compilation remains faster after
  fingerprinting and reference fixups.
- Related: compiler.build.003, compiler.build.121.

### compiler.build.061 — Type-info graph publication uses one serialization domain

- Evidence: `ConstantManager::makeTypeInfo` deliberately sends all reflected types to constant
  shard zero, so shared dependencies have one canonical runtime identity. `TypeGen::makeTypeInfo`
  retains exclusive ownership of that segment across `processTypeInfo` and back-reference
  publication. Contention now records the exact storage and owner generation, and every ownership
  release wakes its registered jobs, including semantic pauses. Independent reflection roots still
  cannot generate their metadata concurrently. This is a static concurrency boundary, not an
  attribution of a measured fraction of cold-build time.
- Safety boundary: hashing roots into separate stores would duplicate common dependencies and
  break pointer identity. Publishing an entry before all required payloads and back references
  are ready would expose partial recursive metadata.
- Next: separate canonical graph registration from payload generation, identify independently
  publishable components, and define ownership and completion for recursive components before
  shortening or dividing the exclusive section. Preserve one address per reflected type.
- Done when: independent components can progress on different workers, mutually recursive
  graphs publish no partial data, and identity, interface, and reflection tests pass under
  repeated parallel cold compilation.
- Related: compiler.build.007.

### compiler.build.065 — Remaining barrier rounds still drain the whole module

- Evidence: a publication racing a wait registration still falls back to `Sema::waitDone` and
  drains the client. Compiler-defined names, layouts completed after `setSemaCompleted`,
  new `using` visibility and abandoned lazy-body ownership also depend on a barrier wake.
- Measured: `--dev-sched-stats` now splits barrier wakes and re-parks by wait kind and counts
  rounds by cause. On 4-worker `core` and `gui` rebuilds (`-bc release`), every barrier wake
  comes from the generic `changed` flag (14 of 27 rounds for `core`, 54 of 101 for `gui`, plus one
  compiler-message round); no round is caused by lazy bodies, type-info generation or
  compiler-defined names. Per build there are 47-117 barrier wakes. `Wait type completed`
  (33-48) and `Wait symbol sema completed` (10-28) dominate, and nearly all re-park on the same
  kind. `Wait symbol declared` wakes (1-43) never re-park. Identifier waits take 2-3 barrier
  wakes per build, so a per-name generation alone saves little.
- Next: find out whether a type-completed or sema-completed waiter still needs the `changed`
  wake. Layouts completed after `setSemaCompleted` are the suspect. Publish that completion
  through the symbol flag the waiter rechecks at registration, then let the `changed` round
  skip keyed sleepers whose kind is rechecked.
- Done when: forward identifier and type completion no longer require a barrier round for a
  representative module and the sema, C++ scheduler and std Release checks pass with both compilers.
- Related: compiler.build.069, compiler.build.007

### compiler.build.068 — The job scheduler serializes every transition on one mutex

- Evidence: `JobManager` keeps one `mtx_` for the three ready deques, the client counters, the
  waiter map, and the worker list. Jobs are fine-grained (one per top-level declaration, one per
  function in code generation) and every enqueue, dequeue, park, and wake takes that lock.
  `growWorkersForLoadLocked` still creates threads while holding it. The queue is a global FIFO:
  a resumed job lands on any worker with a cold cache. The default worker count is
  `hardware_concurrency()`, which on a hybrid CPU includes efficiency cores and SMT siblings, so
  critical-path jobs can run on the slowest cores.
- Measured: `--dev-sched-stats` on a 16-worker DevMode `gui` rebuild charges 0.5–0.9% of worker
  time to waiting for this lock (compiler.build.069). It is not the ceiling today; revisit when
  starvation and serial phases shrink.
- Next: prototype per-worker deques with stealing behind the same `JobManager` interface, keeping
  the waiter map and client counters under their own lock, and spawn workers outside it.
- Done when: a std module build at 16 workers spends no measurable time waiting on the
  scheduler lock (VTune or ETW contention view), with the scheduler unit tests and both compiler
  executables green.
- Related: compiler.build.069

### compiler.build.069 — Reprofile remaining module-build worker starvation

- Evidence: the quiet 16-worker standard-library profile attributed 7.4% worker time to semantic
  starvation and 3.2% to deferred-link waits. Other shares have owners below. Recent structural
  changes require a fresh `--dev-sched-stats` baseline.
- Next: identify the longest remaining semantic wait and decide whether deferred-link overlap
  still merits a scaling investigation. Measure stack depth and allocation pressure before
  retrying recursive inline interface buffers; they add 32 bytes per frame.
- Done when: the fresh profile attributes the remaining material waits to owning entries.
- Related: compiler.codegen.002, compiler.build.072, compiler.build.073, compiler.build.065,
  compiler.build.068, compiler.build.007

### compiler.build.072 — Link preparation resolves and places the native image on one thread

- Evidence: `PELinker::prepareImageLinkParallel` loads archives and builds the symbol table as
  jobs, and `buildNativeImage` builds each object description's sections in an indexed
  parallel loop. A module has only six descriptions, so that loop is at most six-way.
  Placement (`placeNativeSection`, the symbol and relocation tables), `resolveSymbols`,
  `appendSymbolTable` and `finishImage` remain serial. In a 16-worker DevMode `gui` rebuild,
  image lowering took about 0.6 s and resolution about 0.2 s of wall time over the five
  native modules.
- Evidence (Linux): `ELFLinker::prepareLink` only builds object bytes; resolution and placement
  run in `buildElfImage` on the background link job. In a 4-worker DevMode `gui` rebuild,
  `link prepare` takes about 1 s over the five shared modules, almost all in the two parallel
  object builds (image and one-function archive members). The archive partition, about
  0.1 s of driver time, now fills its members in an indexed parallel loop, and the report
  shows `link prepare` at 0.0% serial. The exposed remainder is the last module's background
  link, about 0.3 s on one worker for `gui` (image about 0.15 s, archive build and write about
  0.17 s), reported as `workspace link wait`.
- Next: measure `link prepare` in a 16-worker Windows `gui` rebuild with `--dev-sched-stats` and
  decide whether the remaining serial PE placement justifies splitting descriptions further or
  resolving archive members in parallel. On Linux, publish the image and the static archive as
  two link jobs, since they are independent.
- Done when: `link prepare` no longer shows as serial time in the scheduler report, with the
  linker and PDB C++ tests, the native suite, and a linked consumer green under both
  executables.
- Related: compiler.build.069

### compiler.build.073 — Overlap dependent semantic analysis with the producer link

- Evidence: dependent parsing overlaps producer linking. The driver joins before sema because
  compile-time native calls and runtime hooks may load the dependency image, leaving workers idle
  on a nearly linear GUI dependency chain.
- Next: keep sema runnable until a job actually needs the dependency image and resume it after
  publication. Preserve one-worker progress and driver-thread ownership of manifests and retained
  compiler destruction.
- Done when: a GUI rebuild overlaps sema with its producer's link, and compile-time native calls,
  no-op reuse and link failures pass workspace checks with both compiler executables.
- Related: compiler.build.069, compiler.build.007

### compiler.build.083 — Define an embeddable compiler driver boundary

- Evidence: `src/main.cpp` owns process setup and cleanup: allocator configuration, the Windows
  host exception hook, stdio flushing, and the PID-scoped sandbox. CLI parsing and command
  dispatch live in `src/Main/CompilerCli.cpp`. `CompilerInstance` remains the internal compilation
  entry point.
  `Global` still stores process-static services, `CommandLine` is coupled to CLI configuration,
  and `swc.vcxproj` still builds one executable rather than a reusable library target.
- Next: define a host-facing configuration and lifetime contract for diagnostics, cancellation,
  worker shutdown, and repeated compiler instances; build a core library without the CLI and
  process entry; prove a non-CLI consumer can initialize, analyze, and shut down the compiler.
- Done when: the executable entry point and process-only setup are absent from a reusable compiler
  library target, and a host can use that target without parsing command-line arguments or
  exchanging requests over process stdio.

### compiler.build.097 — Reduce the largest retained compiler allocations

- Evidence: the synchronized large-allocation census attributes 157.679 MiB to register
  allocation, 78.343 MiB to other Micro analyses, 94.676 MiB to AST/parser storage and
  149.927 MiB to mixed arenas at one observation. Those requested-byte totals exclude small
  C++ allocations, direct allocator calls and OS mappings. A separate typed-arena census
  partitions 150.688 MiB of arena backing: 45.421 MiB of `AttributeList`, 45.253 MiB of
  `SymbolFunction`, 20.960 MiB of `SymbolVariable`, 15.497 MiB of `SemaInlinePayload`,
  5.913 MiB of `CodeGenLoweringPayload`, 4.663 MiB of finalizers and only 1.295 MiB of unused
  tails. The two diagnostic runs have separate process peaks.
- Next: work down the concrete owners below. Keep useful buffer reuse, stable pointers,
  publication ordering and compilation speed; do not exchange a small memory reduction for
  extra allocations, lookups or repeated analysis without a justified measurement.

| Owner | Remaining investigation |
| --- | --- |
| Attribute lists | Symbols now share interned per-worker snapshots. A Linux DevMode `gui` rebuild of `bin/std` published 272,590 lists (872 bytes each) with only 12,059 distinct; peak RSS fell from 2,295 to 2,225 MiB (6 runs each; 984 to 942 MiB for `core`, 3 runs). Interning costs 113 ms CPU in total and wall time stayed within host noise. Remaining: 98% of lists hold one or two attributes, yet `SmallVector4<AttributeInstance>` reserves 256 inline bytes copied with every `SemaFrame`; measure frame-copy cost before shrinking it. |
| Function symbols | Compile-time JIT caches and body-analysis summary lists now live in side records installed on first use; on Linux `SymbolFunction` fell from 2,120 to 1,352 bytes. Rebuilding Core, 4,501 of 21,926 functions install the summary record and 2,001 the JIT record (the gui workspace: 30,697 and 12,015 of 136,776). Core peak RSS fell about 8 MiB (982 to 974 MiB, means of 13 alternated runs, sd 10) with no measurable time change; a gui difference stayed within noise. Remaining weight: two 160-byte `PointerSet`s (locals, call dependencies), the 160-byte `MachineCode` (8,367 Core functions lowered) and four 56-byte `std::shared_mutex`es. Retake the Windows census before splitting more. |
| Variable symbols and inline payloads | On Linux `SymbolVariable` fell from 136 to 96 bytes: one-bit states share one atomic word, and global-init, thread-local, closure-capture and call-site-alias state moved to a record installed on first use (283 of 178,757 variables rebuilding Core, 3,439 of 1,000,659 for gui). `SemaInlinePayload` fell from 736 to 200 bytes: its write-once binding lists are exact arena spans (gui: 511,226 argument bindings over 224,882 payloads, 721 above the old inline six), a nested payload shares its parent's equal caller binding lists (86k of 129k gui entries), and `#code`/alias/`#uniq` state lives in a 208-byte record only code-parameter and mixin expansions own (581 Core, 2,865 gui). Peak RSS fell from 913 to 898 MiB for Core (10 alternated runs each, sd 12/16) and from 2,210 to 2,124 MiB for gui (9 each, sd 16/15); CPU stayed within host noise (Core 26.6 to 26.4 s, gui 196.6 to 197.1 s, sd 10). Remaining: the 40-byte `localVariables` small vector keeps a finalizer on every payload. |
| Cyclic register liveness | A cyclic function whose dense virtual matrix reaches 1 MiB now solves an exact fixed point over straight-line blocks and publishes each instruction row once into compact storage; with fewer than four instructions per block it keeps the dense instruction worklist. A differential C++ test compares the block solver with the instruction worklist on disconnected components, self-loops, use before definition and random graphs, and a large loop runs under both allocators; single-worker Core and gui artifacts stayed byte-identical. Rebuilding Core and gui reaches the path in only 3 and 10 cyclic compilations (4,439 to 9,868 instructions): the largest fell from 3.079 MiB dense to 0.802 MiB compact, including 16 bytes of row metadata per row, with 0.691 MiB of transient block rows. The Release compiler's peak RSS and CPU stayed within noise (Core 779/779 MiB, 21.7/21.6 s, 6 alternated runs each; gui 1,884/1,866 MiB, sd 16/21, 142.5/142.1 s, 6 each). Remaining: find the workloads behind the 21.978/17.763/12.090 MiB dense examples and check that they take the block path rather than the block-count fallback. |
| Other retained Micro buffers | Workspace builds now end the worker threads at each module boundary (`JobManager::retireWorkers`), which destroys every per-worker `thread_local` pass scratch before the link. On Linux Release, rebuilding the Swag Scope module fell from 3,467 to about 2,690 MiB peak RSS (3 alternated runs each) with no wall-time loss; RSS drops about 500 MiB when code generation ends. Remaining: within one module the scratch still follows each worker's largest function (SSA state, register-allocation liveness, LICM, sink-to-use and peephole queues were about 600 MiB across four workers) when they lower at the same time, which now sets the Core peak. The artifact build also retires the workers once lowering ends. Avoid unconditional shrink/reallocation between functions. |
| Linker, native emission and caches | ELF input names now view the input string tables, merged sections are released as the image is filled, object descriptions are released once the job is prepared, archive members keep a bare file name and exactly sized bytes instead of a full path and a doubled buffer, and the relink cache is built after the image is written. An incremental Swag Scope build still adds about 700 MiB during its 9 s link on top of the retained compiler state: the split per-function and per-allocation objects, their `ELF::File` symbol and relocation vectors, and about 87 MiB of `Target` records. Attribute these with the new code before shortening another lifetime; the compiler state itself (about 1.75 GiB) stays alive during the link. |
| AST and semantic containers | A sampled profile of a Core rebuild attributes 483 MiB of live bytes at the peak: 79 MiB of AST clones, 76 MiB of symbols, 39 MiB of node payloads (symbol references, symbol lists and resolved call arguments), 38 MiB of inline expansions and 23 MiB of parsed nodes, all retained after the function that needs them is lowered. Releasing function-body clones after lowering is the largest remaining step. Also count clone pages, node payloads and nested small vector/map capacities by module and phase; page occupancy was already high, so do not infer a saving from smaller pages alone. |
| Allocator page slack | On Linux the heap no longer asks for transparent huge pages, which charged 2 MiB for each touched slab. An exploratory `MI_ENABLE_LARGE_PAGES=0` run initially looked promising, but its baseline and candidate came from different source revisions. A same-source DevMode comparison found no RSS reduction when generating standard-library documentation or building Hello and only 4.6% when rebuilding Core; the default was restored. An immediate-purge trial reduced RSS but increased CPU time by 12–21%. Re-evaluate page slack against the current source on Windows before proposing another allocator default. |
| Missing ownership coverage | Add small C++ allocations, direct mimalloc allocations and OS/proximity mappings to synchronized accounting, with module/phase/worker identity and shared backing deduplicated. Keep requested bytes, allocator rounding, committed capacity and residency separate. |

- Done when: the dominant retained owners are reduced with preserved behavior and accepted
  compilation speed, and a reproducible census explains the remaining peak without summing
  independent maxima. Low-volume finalizer/header/tail savings must not distract from the
  dominant objects and allocator slack.
- Related: compiler.build.005 (budgets and compiler retention while a child application runs),
  compiler.build.098 (performance acceptance).

### compiler.build.098 — Close compilation-speed acceptance for memory reductions

- Evidence: earlier timing comparisons had materially different host load even after quiet-start
  admission. They have not bounded the effect of memory reductions on compile time.
- Next: compare adjacent checkpoints on frozen sources with isolated caches, verified affinity and
  stable host load in DevMode and Release. Include constant-page packing, compact acyclic liveness
  including wide rows, physical effect masks, fixed virtual operands and mapped cache publication.
  Cover full and warm incremental builds and distinguish residency from private backing.
- Check artifact equivalence for generic instances, string constants and the `Lens.View.create`
  return-borrow mask. Improve specialization identity in Micro listings before accepting reordered
  duplicates as equivalent. Exercise `SWC_DEBUG_MODE` when its inspection path next changes.
- Done when: controlled comparisons bound any slowdown and quantify it against the memory saved.
- Related: compiler.build.005, compiler.build.097.

### compiler.build.106 — Resolve nested functions in runtime startup code

- Evidence: a noncapturing `func loadArguments()->bool` declared and called inside
  `__hostSetupProcessArguments` in `bin/runtime/os.win32.swg` passes semantic checking,
  then native tuning reports `unknown name 'loadArguments'` at its declaration. Prefixing
  the local name with `__` gives the same result. Returning the host setup status directly
  to `__setupRuntime` compiles and passes the native argument-preservation reproducer.
- Linux DevMode reductions: a nested helper in an ordinary function and the same helper in a
  temporary copy of `os.linux.process.swg`'s `__hostSetupProcessArguments` both compile and run.
  Cross-compiling a constant-return helper in `os.win32.swg` completes Micro lowering, then
  stops at the unresolved `TlsAlloc` import.
- Next: run the reduction on a Windows host with the SDK, then inspect runtime cloning,
  symbol publication, and native lowering if the unknown-name diagnostic recurs.
- Done when: a nested runtime helper resolves and executes through native startup, with
  a regression at the owning boundary and no unknown-name diagnosis on its declaration.

### compiler.build.114 — Resolve an intermittent DevMode host exception while compiling Swag Vault

- Evidence: a three-worker Windows golden-test build faulted after rebuilding Pixel. The runtime
  reported a host read-access exception without a resolved compiler stack or source span.
- Next: preserve the matching DevMode compiler and symbols on recurrence, then identify the owner
  of the failing compiler frame and reduce its dependency import path in the workspace suite.
- Done when: a bounded regression exercises the corrected compiler state and Swag Vault compiles
  repeatedly with parallel workers and retained dependencies.

### compiler.build.119 — Front-end invalidation is module-wide

- Evidence: front-end state is not persisted, so editing one private function rebuilds
  every file of its module. The AST is not an immutable parse cache. Semantic
  analysis replaces expressions and appends generated nodes to the per-file AST, and
  `SourceFile::setContent` rejects a change once an AST owns the source view. Invalidation needs
  the dependencies each file observed. Append-only symbol maps also retain declarations. [rustc’s
  incremental query system](https://rustc-dev-guide.rust-lang.org/queries/incremental-compilation-in-detail.html)
  records dependencies and revalidates results whose inputs changed.
- Next: separate an immutable per-file parse result from semantic substitutions. Then persist
  lexical, parsed and semantic state per file, keyed by source content, relevant
  configuration and fingerprints of the imported public symbols the file observed.
- Done when: a private-body edit reanalyzes only the changed file and its semantic
  dependents. A public-signature change invalidates every consumer that observed it.
  Adding, removing or renaming a file, or changing configuration or compiler version,
  invalidates the correct state. Editing one private function is measurably cheaper than a
  clean module rebuild, and equivalent-result tests cover both builds.
- Related: compiler.build.120, compiler.build.003, compiler.build.016.

### compiler.build.120 — Replace generated dependency source with a reusable module interface

- Evidence: `CompilerInstance::appendImportedApiSnapshot` creates an `ImportedApi` source
  file for every published API source. `Command::sema` sends those files through
  `parseSourceFiles`, declaration sema, and full sema in each consumer. Dependency source
  snapshots and native artifact reuse do not preserve the resolved interface for a consumer
  that needs recompilation. `canDelayImportedFunctionBody` already defers eligible free
  function bodies, but excludes methods, interface implementations and other
  context-sensitive cases. Restoring methods' declaration contexts is insufficient by itself:
  delayed `ConcatBuffer.addBytes` and `reserveInPlace` can remain unresolved when native/JIT
  preparation waits on their semantic completion through allocation-failure reporting.
  Repeated closure application remains a local lead: a per-consumer capture set improves
  a 1,000-file shared dependency, but a standard eight-root graph was about 2.7% slower
  overall in Release despite neutral setup timing.
  Parse-image prototypes still required original source loading and a fresh semantic pass;
  their read and reconstruction costs did not establish a whole-command gain.
  `MachineCodeCache` preserves supported compiled bodies, while imported declaration and
  type resolution remain fresh.
  Measured baseline (Release, callgrind, `sema -j 1`): an empty consumer costs 0.65G instructions
  and 57 MB alone, 4.66G and 167 MB with the core and linux APIs (25 files, 1.09 MB, 205k tokens
  for core). Of the 4.01G difference, lexing is 0.07G, parsing about 0.28G and semantic analysis
  3.43G: about 1G completes imported bodies the consumer never calls (methods are not delayed),
  about 0.42G instantiates generics and about 0.5G evaluates constants through the JIT. Warm
  Release builds spend 600-957 ms of 0.65-1.2 s in sema for an empty consumer, the `swag` bench
  and `aoc2024`; every workspace module importing core repeats it.
- Next: prototype a versioned binary interface for resolved non-generic declarations against that
  baseline; retain the source import path for unsupported declarations while expanding
  coverage. Target an empty core consumer at no more than 0.3G instructions and 80 MB. Before widening lazy imported methods, close body materialization across cyclic
  method/free-function calls, then verify both compile-time execution and native presolve.
  Account for whole-command effects before adopting per-capture closure deduplication.
- Interface contract: preserve namespace and overload membership, exported and supporting
  symbols, canonical type identity, layouts, constants and default arguments, attributes
  including safety/borrow contracts, interface implementations, ABI/link identities, and
  source provenance. Index declarations for selective materialization without hiding
  overloads or implementations from lookup. Keep generic templates and required
  inline/macro/mixin bodies in separately indexed sections; instantiate or expand them in
  the consumer context when required. Carry every ordinary exported body by default in an indexed
  section (offset, size, fingerprint, cost and effect summary) using the typed-body representation
  from compiler.optimization.107; load summaries eagerly and bodies only when the optimizer
  selects them (compiler.optimization.106). Private helpers a body references are
  compiler-visible entries, not source-public declarations. Importing metadata must not replay module
  setup or compile-time side effects; requested compile-time calls retain their execution
  behavior. Keep readable `.swg` export for inspection and compatibility.
- Ownership: compiler instances own their identifier, type and constant managers, and symbols
  point into mutable ASTs. Serialize stable interface-local identities and remap them into
  the consumer; do not persist raw pointers or share live semantic state across consumers.
  Reuse immutable interface bytes within a workspace invocation, with consumer-owned
  materialization and generic-instance state.
- Cache/publication: validate format and compiler identity, target/ABI, relevant configuration,
  exported content including required bodies, and transitive interface fingerprints. Publish
  the interface with the matching API/native artifact generation under the existing
  publication protocol. Reject partial, corrupt or incompatible entries; use a complete
  matching source API or rebuild rather than mixing generations.
- Done when: supported workspace imports skip API lexing, parsing and declaration sema;
  complete coverage removes the generated-source import path from ordinary builds. Warm
  imports show lower wall time and peak memory on the measured consumers. Fresh and reused
  paths preserve diagnostics, source locations, overload resolution, generic/inline/macro
  behavior, compile-time execution and native behavior. Workspace regressions cover diamond
  dependencies, configuration and transitive API/body changes, stale/corrupt entries and
  concurrent publication under both compiler executables with real parallelism.
- Related: compiler.build.119, compiler.build.121, compiler.query.001, compiler.build.030,
  compiler.optimization.106, compiler.optimization.107.

### compiler.build.121 — Reuse analyzed prelude state

- Evidence: each fresh compiler process analyzes the unchanged runtime prelude before compiling
  a module or script. Machine-code archives amortize backend emission, but original runtime
  source loading, lexing, parsing and semantic analysis still repeat for each instance.
- Next: serialize the prelude through the ordinary module-interface mechanism and include source, compiler, target, and relevant configuration in its cache key.
- Done when: warm module builds and script launches skip prelude lexing, parsing, and semantic analysis, while fresh and reused paths produce identical diagnostics and artifacts.
- Related: compiler.build.120, compiler.build.016.

### compiler.build.124 — Parallel builds emit different artifacts for the same input

- Evidence: with 4 workers, repeated `gui` workspace rebuilds no longer differ in most symbol
  names, symbol order, `earlyReadParams` or folded functions: a tie key also carries the
  arguments of enclosing generic function instances, and `earlyReadParams` no longer depends
  on how far other bodies had progressed.
  `tools/compiler/parallel-determinism.py` (workspace stage) rebuilds a library and its consumer three
  times and compares every artifact. With the DevMode compiler, three `gui` rebuilds then differ
  only in `pixel`. Release builds still vary in `writesFields` of
  `render_cpu.update_texture` in `pixel.swg` (one field or the whole context) and in the size
  of `read_utf8_chunk` in `core` (2120 or 2136 bytes). Both follow summaries read before they
  are final.
- Evidence: a checked division in each function of the workspace determinism case embeds
  runtime safety locations; twelve DevMode builds with six workers emitted identical artifacts.
  The manifest's read times differ by design.
- Evidence: parallel `pixel` rebuilds can keep the same function order and still emit different
  `.text` bytes in `RenderCpu.tryDrawStrokeIntervalBand`, `RenderCpu.drawScanFillBand`,
  `RenderCpu.rasterScanFill`, the EXR scanline worker closure, and `Exr.decodePizHuffman`.
- Evidence: a variant of the workspace case with an explicit inline between `specialized` and
  `adjust` varies across repeated builds with four workers.
- Evidence: some functions sharing a location still have equal tie keys in `core`, so discovery
  order names them. `round` and `finalRound`, local to the generic `xorFourHardware` in `aes.swg`,
  have no enclosing function in `nativeLexicalParent`; instances of `Crypto.secureClear` differ only
  by anonymous records of equal text. A parallel `truetype` rebuild swaps the ordinals of such a pair.
- Progress: indexed native link partitions derive from the function count, so worker count
  no longer changes function placement. The workspace case compares parallel and serial builds.
- Progress: debug records omit synthetic inline results and loop storage. Those slots
  carried scheduler-dependent names into the DWARF variable records.
- Next: trace the first differing pass in the Pixel functions and identify which consumers observe
  incomplete write summaries.
- Done when: repeated parallel `gui` rebuilds produce byte-identical artifacts under both
  compiler executables.
- Related: compiler.build.003, compiler.build.030.

### compiler.build.126 — A second `sema` of an unchanged executable module fails

- Evidence: `swc-cpp sema -w bin/apps -m swagscope -bc release` succeeds once, then answers
  `cmd_err_native_artifact_missing` in under a second on every later run, until a source changes or
  `--rebuild-module` is given. Swag Vault and Swag Capture do not fail.
- Lead: the module is judged up to date from the manifest the first `sema` wrote, and
  `NativeBackendBuilder::publishExistingArtifact` then requires the executable, which `sema` never
  builds. Only a module that publishes its dependencies takes that path.
- Impact: a type check repeated without a change reports an error that has nothing to do with the
  source.
- Next: skip the publication for commands that produce no artifact.
- Done when: two `sema` runs in a row succeed on an executable that publishes its dependencies, with
  a workspace test.

### compiler.build.127 — Report two modules that import each other

- Evidence: `swc-cpp sema -w` on a workspace where the setup files of `alpha` and `beta` import each other
  ends with a segmentation fault (exit code 139) and no message, on every run.
- Next: detect the cycle when the dependencies are ordered, before any setup code runs.
- Done when: the command names the modules of the cycle and the location of each import, and a test
  covers cycles of one, two and three modules.

### compiler.build.128 — An incremental Release build can mix two versions of the diagnostic table

- Evidence: a warm Release object tree linked `SemaClone.obj` older than `Errors.Sema.inc`.
  Inserting an ID shifted nearby printed diagnostics, and recompiling that translation unit
  restored them. `DiagnosticTypes.h` includes the ID catalogs, while `.msg` files supply text.
- Next: reproduce a catalog edit over a warm Release object tree and inspect the MSBuild tracked
  reads for `DiagnosticTypes.h`, its `.inc` catalogs, and the affected translation units. Distinguish
  an identifier insertion in `.inc` from a message-only edit in `.msg`, then fix the dependency
  that fails to invalidate.
- Done when: an incremental Release build after ids are added to an `.inc` catalog either
  recompiles what depends on them, or cannot produce a binary whose reported id and printed text
  disagree.

### compiler.build.129 — Measure Release LTO build cost and compiler throughput

- Evidence: Release currently disables whole-program optimization and link-time code
  generation (`src/swc.vcxproj`, also documented in `tools/README.md`). Earlier LTCG links took
  several minutes, including after a change to one semantic-analysis source; those observations
  are not a current comparison of compiler throughput, memory and incremental build cost.
- Next: measure compiler throughput, binary size, peak memory and incremental link time with
  and without LTO under comparable load; consider a separate fast-iteration build if the costs
  outweigh the measured compiler throughput benefit.
- Done when: comparable measurements support the Release policy and any fast-iteration option
  has an explicit place in the build workflow.
