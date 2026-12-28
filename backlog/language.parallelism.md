# Native Parallelism and Concurrency

This domain owns the native concurrency model: structured tasks, checked memory access, parallel
computation, suspension, cancellation, and the runtime contract that connects them. It covers
both simultaneous CPU execution and concurrent operations that mostly wait.

All new Swag types of this concurrency system belong to `runtime`. Library algorithms and
consumer migration stay in [std.core.md](std.core.md), general memory-safety prerequisites in
[std.compiler.md](std.compiler.md), and operating-system adapters in
[platform.portability.md](platform.portability.md).

## Vocabulary

| Term | Meaning in this domain |
| --- | --- |
| Task | A logical computation owned by a group or supervisor, with one eventual terminal outcome. |
| Group | An owner that limits child lifetime, propagates policy, and joins accepted work before releasing its resources. |
| Operation | An awaitable action, such as a receive or I/O request; it need not allocate another task. |
| Executor | The authority that schedules accepted continuations under a placement and affinity contract. |
| Region | Storage and aliases connected by ownership/access relationships that the compiler must track. |
| Isolation domain | An authority that controls access to mutable state; it is not necessarily a dedicated physical thread. |
| Cancellation | A request to stop, whose acknowledgement and cleanup occur before actual completion. |
| Data race | Conflicting unsynchronized accesses to the same memory, with at least one write. |
| Logical race | An incorrect result caused by operation ordering, even when all memory accesses are synchronized. |

## Entries

### language.parallelism.001 — Define an enforceable contract for native concurrency

- Tags: #design #safety #concurrency #language
- Evidence: waiting still occupies its worker, late submissions during teardown lack an
  admission protocol, and concurrent captures can race without a diagnostic.
- Next: settle suspension and results (language.parallelism.002), executors and affinity
  (language.parallelism.003), disjoint partitions (language.parallelism.014), then checked captures
  (language.parallelism.015). Define late submission behavior as part of executor
  shutdown and state the enforced guarantees in the language and runtime references.
- Done when: those four entries close under a single contract for ownership, suspension,
  cancellation, failure and memory access.
- Related: std.core.025, language.parallelism.011, std.core.028, std.compiler.046,
  std.compiler.044, std.compiler.047, platform.portability.035.

#### Progress constraints

| Construction | Progress boundary |
| --- | --- |
| Finite independent kernels and descendant-only fork/join | Preserve single-worker completion when sequential work terminates and the executor services ready work. |
| Ranked locks | Prevent acquisition cycles only when all acquisitions follow the declared order. |
| Explicit task graph | Reject cycles in graph edges. Define separate contracts for waits inside node bodies. |
| General channels, promises, actors and leases | State protocol progress independently of memory safety. |
| Foreign waits and external systems | Define backend-specific progress without a universal deadline. |

Keep targeted child helping compatible with a guard held across a join. An explicit
`Swag.drainWork` can dispatch unrelated accepted work and requires reentrancy. A child waiting
for a lock held by its joining parent still needs a dependency or lock-order contract.

#### Workloads still to be answered

These remaining workloads are acceptance cases for the entries in this domain.

| Workload | Desired expression | Adversarial case to settle | Evidence required |
| --- | --- | --- | --- |
| Bounded streaming pipeline | Transferred buffers and finite-capacity channels. | Consumer stops while producer is blocked; one stage fails after a partial transfer. | Every buffer and rejected message has an owner; failure closes and drains the pipeline under its stated policy. |
| Recursive CPU work | Nested structured tasks or parallel partitions. | One worker and an exhausted task-lifetime quota. | No hidden quota wait cycle, bounded bookkeeping, and equivalent completed results. |
| Dependency graph | Typed nodes with explicit result edges. | A dynamic edge introduces a cycle, or one node awaits an unrelated external event. | Cycle rejection for graph edges; no false claim that arbitrary node bodies are deadlock-free. |
| Foreign blocking operation | A task scheduled on the blocking or dedicated executor. | The operation ignores cancellation or synchronously calls back into the host. | Borrowed resources survive; callback and runtime attachment stay valid; no unsupported timeout bound is promised. |
| Lock-free shared structure | Typed atomics with a reclamation domain. | ABA, a stalled reader, and reclamation during shutdown. | Storage lifetime is justified separately from atomic ordering; the unchecked implementation boundary is explicit. |
| Latency-sensitive audio | Dedicated execution, preallocated memory, no-allocation and no-wait contracts. | A device callback that must never allocate or block. | The contract is checked rather than documented; no hard real-time guarantee is claimed on a general-purpose operating system. |

For each case, record the source size, annotations, explicit clones, unchecked escapes,
allocations, and runtime costs the preferred path needs. A short keyword example is not evidence
of simplicity when every useful helper needs an unchecked contract.

#### Validation that every entry here inherits

- Semantic tests accept safe transfers and partitions and reject hidden aliases, cross-module
  global writes, escaped borrows, incompatible callable effects, and wrong-executor destruction.
  A guarantee that only a warning or a devmode guard enforces is not the guarantee.
- A runtime-only consumer declares and uses the concurrency types without importing Core, and a
  sequential program starts no execution resource it never asked for.
- Native and JIT lifecycle tests cover every exit after capture, including failed admission before
  capture, a failing later capture after an earlier move, and serial fallback after partial
  dispatch.
- A controlled scheduler and a fake backend enumerate cancellation before publication, during
  registration, at commit, after completion, and during cleanup, together with simultaneous
  completions, withdrawn channel operations, producer abandonment, and late native callbacks.
- Runtime tests distinguish one worker from several, nested fork/join, quota exhaustion, pool
  shutdown, and a stalled foreign call. Soundness is not inferred from stress testing.
- Consumer evidence comes from a real pixel operation, a real GUI background lifecycle, and a real
  native-affinity operation. Measure creation and join cost, memory per live task, queue
  contention, cancellation latency under stated cooperation assumptions, serial thresholds, and
  throughput against what the code did before.
- Every implemented syntax change updates the language reference, the editor grammar, the
  formatter and the relevant diagnostics together. Serialized effect summaries
  and runtime ABI changes must invalidate incompatible kept code of the scripts.

### language.parallelism.002 — Nothing suspends

- Tags: #feature #design #concurrency #language
- Evidence: waiting on a task, lock or foreign call continues to occupy the worker.
- Next: settle the `async`/`await` grammar and callable effect, stackless frame ownership and
  addresses, and native/JIT entry boundaries. Define what `try`, catch-all, `defer #fail` and
  `defer #nofail` observe across suspension.
- Done when: an awaiting task releases its worker and native and JIT cases cover immediate
  completion, suspension, cancelled waiters with outstanding loans and exactly-once destruction.
- Related: std.core.025, std.core.028, language.parallelism.001.

### language.parallelism.003 — A dedicated executor, but no UI or blocking executor

- Tags: #bug #crash #feature #concurrency #ui #language
- Evidence: a `Swag.Barrier` with four participants, entered by four `Swag.TaskGroup` children,
  hangs. The pool decides how many children run at once; a participant then waits for one the
  pool has not started, and the waiting participants occupy the workers that would start it.
  Under compile-time execution, where the count is zero, the first child blocks the only thread.
  The same reasoning applies to `Swag.Semaphore.acquire` and `Swag.Condition.wait`: a waiting
  thread runs no ready work, so what it waits for must already be running. This is the
  evidence that the pool is the wrong owner for anything that waits for another task.
- Evidence: besides the pool, `Swag.Executor` gives work one thread of its own, and a task's
  notification can post a `Gui.TaskEvent` to a window. There is still no main/UI executor and no
  blocking executor, and nothing requires that a value is created, used and destroyed on one
  executor: the H.264 and H.265 lane decoders stay on their thread only because the stream submits
  their work there. The audio device and the GUI event loop still own a private thread; each runs
  one loop rather than a sequence of tasks.
- Next: a UI executor that the GUI event loop services, so a task can finish on the window thread
  instead of posting an event to it. Then the affinity restriction that makes a native handle's use
  and destruction stay on its executor, including during cancellation and shutdown, and a bounded
  blocking executor whose limit for mutually dependent foreign calls is documented and tested.
- Done when: a thread-affine resource is created, used and destroyed on its required executor
  under a shutdown that races its last callback, and the UI executor keeps servicing completion
  and destruction while it drains.
- Related: platform.portability.035.

### language.parallelism.006 — Ready lists are sharded per worker; spinning and core classes remain open

- Tags: #optim #concurrency
- Evidence: `runtime/scheduler.swg` keeps one ready list and lock per worker, plus one shared
  list for other threads. A worker pushes and pops the newest node of its own list and steals the
  oldest node of another worker's list; every thread takes the newest node of the shared list, so
  a submitter that joins its children oldest first meets the workers only at the end. A node
  records its list, so a targeted claim is still constant time. Background work keeps its FIFO,
  admission budget and normal-work streak under the scheduler mutex. Atomic `queued` and
  `sleeping` counts replace the shared head: a submission wakes a worker only when one is
  parked, and takes and releases the mutex before the wake so the woken worker does not block on
  it. An idle worker reads `queued` 4 096 times before it parks.
- Measured: on a 4-core Linux sandbox whose host was noisy (best and median of four alternating
  runs, release, trivial bodies, microseconds, before the change first): fork/join over 65 536
  values with 64-element leaves takes 524/561 and 441/461 on one worker, 972/1 075 and 391/460 on
  two, 1 202/1 512 and 412/497 on three; spawning 4 000 tasks in a `TaskGroup` takes 24 507/26 270
  and 20 027/21 480 on three workers. A 4 000-job `TaskGraph` chain and a wide graph stay level or
  improve on three workers, and differ within the host's noise on one and two. Both versions
  spend about three quarters of their CPU time in the kernel parking and waking threads, so the
  remaining cost of fine-grained work is the park and wake, not the lists.
- Constraints: the worker cap stays at 64, because a parallel range reserves one runner per
  worker in its dispatch frame. Nesting stays unrestricted, because one process has one
  pool.
- Next: measure the spin length and an exponential backoff on a quiet machine, and let a waiting
  thread park on its node only after the same spin. Decide whether the pool should know the core
  class of hybrid processors.
- Done when: fork/join over 64-element leaves stops getting slower as workers are added (met on
  four cores), spawn throughput stops falling between one worker and every worker, and the
  result is confirmed on a machine with more cores.
- Elsewhere: [Rayon's registry](https://github.com/rayon-rs/rayon/blob/main/rayon-core/src/registry.rs)
  maintains per-worker deques with stealing and a shared queue for injected work.
- Related: language.parallelism.001, language.parallelism.003, language.parallelism.015,
  language.parallelism.017

### language.parallelism.009 — Add cancellation deadlines and cancellation-aware blocking waits

- Tags: #feature #robustness #concurrency #api
- Evidence: the request is ambient: `Swag.isCancelled` answers for the running task, task-group
  child or `parallel for` partition, and a group or loop started inside cancelled work inherits
  the request. A `Swag.Task` deliberately does not inherit it, because it can outlive the work that
  submitted it; dropping it cancels it instead. A request wakes a task parked in
  `Task.waitUnlessCancelled`. Swag Vault's progress still keeps a cancellation flag of its own. No
  task, group or loop carries a deadline: a program that wants to stop after a duration polls a
  clock it wrote itself. The request is also invisible to the waiting primitives:
  `Swag.Condition.waitFor` expires on its own timeout without consulting it, and
  `Swag.Semaphore.acquire` and `Swag.Barrier.arrive` cannot be woken by it.
- Next: make a deadline one more source of the same request rather than a second mechanism, then
  migrate Swag Vault's flag to `Swag.isCancelled`. State the boundary at the waiting
  primitives instead of implying it: today `acquire` has no cancellation input or wake path.
  A cancellation-aware blocking wait can return early without async suspension; define its
  wake registration, permit-consumption race, and cleanup independently of language.parallelism.002.
- Done when: a deadline produces the same observable request, a cancelled wait returns early, and
  no consumer keeps a cancellation flag of its own.
- Elsewhere: Swift propagates cancellation to every child task and exposes it as task-local
  state; Kotlin cancels a `Job` together with its children; Java's `StructuredTaskScope` and
  .NET's linked `CancellationTokenSource` both build the tree explicitly. All four are
  cooperative, and none of them stops at one level.
- Related: language.parallelism.001, language.parallelism.002, language.parallelism.003

### language.parallelism.010 — Nothing detects a data race while the program runs

- Tags: #feature #design #safety #concurrency
- Evidence: language.parallelism.015 tracks two accepted program shapes: two partitions writing the same element, and a captured pointer whose
  pointee is mutated elsewhere. Neither is caught at run time either. The `devmode` configuration
  checks allocation lifetime and bounds, and the sanity pass reasons inside one function's flow,
  but no configuration records happens-before edges between threads. A race in a partitioned loop
  therefore surfaces as an occasional wrong pixel or an intermittent crash somewhere unrelated,
  which is the shape of several intermittent defects already recorded in this repository.
- Next: choose the instrument before writing it. Only a checker that knows the runtime's own
  synchronization points -- lock, unlock, atomic operation, submission, completion, join, and
  partition boundary -- can see the edges this runtime creates, so the shadow state belongs
  beside the scheduler rather than in a foreign tool. The edges to record are the ones the
  memory model of the language reference lists. Scope it to one build configuration with a
  stated slowdown budget, start from the accesses the compiler already instruments for bounds and
  lifetime, and decide what it does with a foreign call, which is opaque to it for the same reason
  it is opaque to std.compiler.044.
- Done when: a test writing one element from two partitions fails deterministically in that
  configuration, naming both accesses and the edge that is missing between them, and a correct
  partitioned loop reports nothing.
- Elsewhere: [Go’s race detector](https://go.dev/doc/articles/race_detector) reports both
  conflicting accesses and where the involved goroutines started.
- Related: language.parallelism.015, std.compiler.044, std.compiler.047

### language.parallelism.011 — Extend the channel of the runtime

- Tags: #feature #design #concurrency #api
- Evidence: `Swag.channel!{T}(places)` has one end that sends and one that receives, which move. It is
  bounded, drains after a close, and its waits occupy their threads. `send` on a closed channel
  releases the value. In strict sources `Swag.Level` on what holds an end orders the channels.
- Evidence: nothing defines cancellation, a limit of time and selection. Swag Scope’s video queue coordinates producer and consumer with `Swag.Mutex` and
  `Swag.Condition`. [Tokio’s bounded channel](https://docs.rs/tokio/latest/tokio/sync/mpsc/index.html)
  documents backpressure, endpoint ownership and draining after closure.
- Next: define the rendezvous form, selection and a limit of time. Settle whether an end can be
  cloned, who gets back a moved message that is rejected, and the single commit point of a selection
  before adding any Core convenience function.
- Done when: focused channel and selection tests cover backpressure, closure, cancellation,
  simultaneous readiness, and withdrawal without a lost message or a duplicate consumption.
- Related: language.parallelism.002, std.core.025

### language.parallelism.012 — Extend pressure admission to nested work and dedicated decoders

- Tags: #feature #optim #memory #concurrency #video
- Evidence: pool admission counts `Background` task bodies, but a body can submit normal children
  or enter `parallel for`, and dedicated executors sit outside that admission. Video's AVC/HEVC
  streams still size fixed arrays for sixteen/eight frame lanes with separate 640 MiB budgets;
  both deblock passes cap their lanes at eight. These are implementation budgets, not format limits.
- Evidence: the Windows CPU sampler declines `GetSystemTimes` above 64 processors because its
  group-local totals cannot be subtracted from process-wide CPU time. Admission then retains a
  conservative budget and still responds to memory pressure.
- Next: carry resource accounting through nested work without blocking dependency joins, expose
  decoder working-set estimates to shared admission while preserving executor affinity, and use
  processor-group-aware CPU counters. Keep reference-picture and reorder bounds separate.
- Done when: nested workloads and simultaneous streams share a measured CPU/memory budget without
  local concurrency ceilings or dependency starvation, including hosts with several processor groups.
- Related: language.parallelism.001, language.parallelism.003, language.parallelism.006, std.video.013

### language.parallelism.013 — A parallel loop cannot combine per-partition results

- Tags: #feature #optim #concurrency #language
- Evidence: every partition of a `parallel for` receives the same captures. A loop that computes
  one value -- a sum, a maximum, a count, a first match, an accumulated bounding box -- cannot
  say that each partition needs its own accumulator and that the accumulators combine at the
  join. Consumers write one of two workarounds: an atomic on the shared destination, which
  serializes the loop's hot line and, with `AtomicValue.store` lowered to a locked exchange,
  pays a full barrier per iteration; or an array indexed by a partition number the language does
  not expose, which forces the body to know the partitioning it is explicitly told not to depend
  on.
- Evidence: the general escape, one accumulator per thread, is also expensive. Every access to a
  `tls` global calls the runtime's `__tlsVarPtr`
  (`CodeGenMemoryHelpers::emitGlobalVariableAddress`), which reads the global's slot identifier
  with an atomic compare-exchange before the host thread-storage lookup; the direct slot load of
  `2f353d606` serves only the runtime context. The per-thread block is released at thread exit
  without running `opDrop`, so it can only hold a plain value.
- Evidence: `parallel for |reduce sum with +|` gives each partition its own part of an integer, joined
  once with an atomic at its end, with `+`, `&`, `|` or `^`. The result is the same in any order.
- Evidence: of the 181 parallel loops of `std` and `apps`, 2 would reduce a minimum or a maximum: the
  worst distance of `triangledistance.swg` and the changed range of `drawtable.swg`, both in Prism.
  Each one keeps a result for each index and joins them after the loop.
- Next: add a maximum, a minimum and operations of the program to this form when a loop needs them, stating
  the identity and the combining operation together. Settle whether the operation must be associative and commutative or only
  associative -- floating-point addition is not associative -- and say what result the program is entitled
  to when it is not. Decide whether the form is a clause of `parallel for` or a value the
  statement produces.
- Done when: a parallel sum, a parallel maximum and a parallel bounding box are written
  without an atomic on the hot line and without indexing a partition, and a single-worker run of
  the same source produces the same value the loop promises.
- Elsewhere: OpenMP has `reduction(+:x)` and user-declared reducers; Rayon, .NET PLINQ and Java
  streams reduce through the iterator; Chapel writes `+ reduce`. All of them treat reduction as
  the second data-parallel primitive after the map, not as a library afterthought.
- Related: language.parallelism.001, language.parallelism.014, std.core.025

### language.parallelism.014 — Partitions cannot prove disjointness

- Tags: #feature #design #safety #concurrency #language
- Evidence: `try/catch/expect parallel for` now carries failures across the join, but there is
  still no way to express an exclusive view of part of a container. Consumers index captured
  buffers, including H.264 reconstruction, and the compiler proves nothing about those indices.
- Next: add exclusive row, tile, chunk, stride, split and zip views with bounds and overlap
  contracts, and a checked partition constructor for the cases static proof cannot reach. That
  validation is semantic input checking, not a release-disabled guard. Read-only source halos
  beside disjoint destination tiles must be expressible, because stencils and image transforms
  need them. Preserve the fallible loop's join and partial-effect contract while adding views.
- Done when: a partitioned image operation needs no manual indexing into a captured buffer,
  overlapping mutable views are rejected, and success still means every index ran exactly once.
- Related: language.parallelism.001, language.parallelism.013, language.parallelism.015.

### language.parallelism.015 — Captures do not prove task lifetime or race freedom

- Tags: #bug #design #safety #concurrency #language
- Evidence: borrow analysis follows named and initialized captures, including addresses, field
  references, slices, aggregates and deferred call-result summaries. It rejects the tested local
  borrows returned in a closure or stored in a task from an outer lexical scope. Local destructor
  ordering also matters: a task declared before its captured source joins after that source is
  destroyed. Borrow merges retain the shortest local lifetime across captures, fields and flow
  alternatives. `tests/sanity/borrow_escape_drop_order.swg` exercises these cases. Two
  partitions writing the same element and a captured pointer whose pointee is mutated elsewhere
  are still accepted.
- Linked-storage gap: the group no longer demonstrates it. `Swag.TaskGroup` holds its first
  children itself, so `reserveChild` can return a pointer into the group, `spawn` feeds a
  stores-into-group summary, and `groupBeforeCapture` in
  `tests/sanity/borrow_escape_drop_order.swg` is rejected with its expected diagnostic.
  The rule itself did not change: only block pointers carry owned payload, because treating every
  `*T` as owned would confuse parent and callback back-references with ownership, so a child
  reached solely through `blocks: *GroupBlock?` is still invisible to the ownership analysis.
  Find or build another case before extending the rule to linked storage.
- Both `Swag.Task.opDrop` and `Swag.TaskGroup.opDrop` join their work, including on early return
  and failure. An owner can still release a borrowed field in its own destructor before the
  implicit destruction of its task field; it must join before releasing that storage.
- Next: follow owned linked storage through accessors, with both an owned child and a non-owned
  parent pointer as regression cases. Then infer transferable (`Send`) and shared-readable
  (`Sync`) properties from fields, allocation, copy, move and destruction effects, and require
  them at captures. `NoCopy` does not imply `Send`, `const` does not imply deep immutability, and
  an atomic reference count does not synchronize its pointee. Raw pointers, opaque owners, native
  handles and foreign calls need a stated contract rather than automatic acceptance.
- Done when: a rejected capture names the concrete alias, allocator, destructor or executor
  constraint and points at a valid partition or ownership alternative; semantic tests reject
  hidden aliases, escaped borrows and cross-module global writes without optional analysis.
  Until then the capture list states intent rather than proving race freedom.
- Related: std.compiler.046, std.compiler.044, std.compiler.047,
  language.parallelism.001, language.design.070, language.design.071.

### language.parallelism.016 — Lock order is a convention the compiler does not check

- Tags: #feature #design #safety #concurrency #language
- Evidence: the progress table in language.parallelism.001 lists ranked locks as preventing
  acquisition cycles "only while all acquisitions obey the declared order", and notes that
  nothing declares one yet.
- Proposed contract: a lock declares a rank as part of its type or declaration. A function's
  inferred effects (language.design.071) include the highest rank it may hold and the ranks it
  may acquire; acquiring a rank not above the ones held is a compile error. Locks without a
  rank keep today's behaviour.
- Next: assign ranks by hand to the runtime's own locks and the `std/core` ones, and check on
  paper whether any existing acquisition path violates them. Then prototype the check for
  direct calls only.
- Done when: an out-of-order acquisition between two ranked locks is rejected at compile time
  with both acquisition sites, across direct calls.
- Related: language.parallelism.001, language.design.071.

### language.parallelism.017 — A frame of fine-grained jobs stops scaling past one worker

- Tags: #optim #concurrency
- Evidence: `Core.Threading.TaskGraph` (`std/modules/core/src/thread/taskgraph.swg`) now runs
  each job as a `Swag.Work`, the light unit of `runtime/work.swg` (a closure and a priority,
  no outcome, notification, cancellation scope or error owner), and waits with
  `Swag.helpUntil`, which runs ready pool work instead of sleeping. On a 4-core Linux sandbox
  (release, trivial bodies, best of ten; before the change in parentheses, when jobs were
  `Swag.Task` and the waiter slept) 1 000 independent jobs take 0.75 ms on one worker (1.4),
  0.68 ms on two (0.6) and 1.06 ms on three (2.0); 4 000 take 3.7 (5.1), 4.4 (2.9) and 4.8 ms
  (8.2); a chain of 4 000 takes 2.9 (2.6), 6.9 (3.4) and 7.7 ms (4.1). The light unit pays off
  where one thread dominates, but every submission and claim still takes the one scheduler mutex
  of language.parallelism.006, and while a helper is parked every completion broadcasts under that
  mutex, which is why chains get slower with more workers.
- Constraint: the graph stays in `std/core` above the runtime; `std/prism` and later engine
  modules build on it, and none keeps a scheduler of its own. The runtime gains only primitives.
- Next: language.parallelism.006 sharded the ready lists. Chains and wide graphs no longer get
  slower on three workers, but the park and wake of each job still dominates; continue there
  with the spin before parking, and wake a parked helper by submission rather than by every
  completion. Measure again with the same benchmark (kept outside the repository).
- Done when: 4 000 trivial jobs run in less than 1 ms on four workers, wide graphs and chains get
  faster or stay level as workers are added, and a thread waiting for a graph helps run it.
- Related: language.parallelism.001, language.parallelism.003, language.parallelism.006,
  std.core.064

### language.parallelism.018 — Admit background work by the memory Windows can still commit

- Tags: #optim #memory #concurrency #windows
- Evidence: `BackgroundBudget` (`runtime/workpressure.swg`) admits one background body when the
  available commit falls below an eighth of the commit limit. Under a Windows-managed page file that
  limit grows on demand. A 32 GB machine opening the Bistro exterior had 10 GB of physical memory
  free and 0.6 to 1.4 GB of commit left, below the reserve of about 4.7 GB, so the pool ran
  its background work one body at a time. Prism now compiles pipelines on its own threads, but
  every other background job is still held back.
- Next: tell a page file of fixed size from one the system grows, and count the room left for
  growth on its volume. Keep the reserve on physical memory.
- Done when: the same load keeps several background bodies with free physical memory, and a fixed
  page file near its limit still brings the budget down to one.
- Related: language.parallelism.006

### language.parallelism.019 — Specify portable placement and recovery for parallel for

- Tags: #feature #design #robustness #memory #concurrency #gpu #language
- Evidence: the optional provider handles 1D mutable destinations, disjoint read-only inputs and
  scalar captures, rectangular outputs, and one checked unsigned reduction. These paths preserve
  host writes until completion. Native and forced GPU meanings are documented in the reference.
- Next: extend the typed capture ABI and test allocation, device loss and nested scheduling across
  both implementations. Couple the generated loop to the opt-in cost policy only after parity tests.
- Cpu runs natively and never initializes Vulkan. Gpu requires a compatible hardware adapter, gives a
  compile diagnostic for an illegal body and a typed runtime failure for unavailable hardware, capability
  or submission. Preserve a distinct explicit SoftGpu validation path. Auto chooses only legal variants.
  Keep unmodified loops on CPU until language.parallelism.020 proves compatibility. A program must link
  and run without Gpu, a loader, window or driver. Install a lazy optional provider without a
  runtime-to-std dependency cycle.
- Preserve join, error ordering, allocator and lifetime guarantees. Allow CPU fallback before submission.
  After submission require a valid unchanged snapshot and private output before replay. Otherwise surface
  failure through a fallible call or keep the operation on CPU from the start. Never apply partial writes
  twice. Hold captures and resources until completion even on cancellation.
- Done when: tests cover absent provider, missing loader, no adapters, software-only driver, unsupported
  operation, OOM, lost device before and after submission, nested loops and abandoned calls. Cpu performs
  no probe, Auto produces valid CPU results without hardware, and Gpu never silently substitutes CPU.
- Related: language.parallelism.014, language.parallelism.015, std.compiler.133

### language.parallelism.020 — Select execution by cost and residency without probing user work twice

- Tags: #optim #validate #robustness #concurrency #gpu
- Evidence: `Swag.chooseCompute` accepts measured rates and explicit transfer and residency costs.
  Pixel ImageBatch exposes it through an opt-in profile and trace. A separate opt-in profile enables
  unqualified proven affine fills. `Swag.setParallelComputeProfile` also covers exact pointwise
  unsigned maps that copy or combine one disjoint input and an optional scalar with bitwise operations.
  Rectangular maps accept same-index or immediate clamp, wrap or mirror reads with those operations.
  Proven binary rectangular maps also opt in. Their estimate counts both input uploads and the
  output readback. Single- and two-input scalar f32 range maps also opt in when the compiler
  proves same-index reads and strict rounding for addition, subtraction or multiplication.
  A one- or two-input f32 grid can also use immediate clamp, wrap and mirror reads under the
  same arithmetic rules. A literal `sampleOr` border is also eligible under strict FP32
  with immediate offsets. Proven pointwise `Grid3` maps also opt in with one or two immutable
  `f32` arrays. The two-input estimate counts both uploads. A separate Linux process
  checks that tiny work leaves Vulkan unmapped and
  that a failed selection with no ICD restarts on CPU from the original captures.
  `#cpu` bypasses selection. A bounded scope reuses the device and exact cached pipelines and remembers
  deterministic startup failures. A placement trace reports the reason, an attempted provider and any
  fallback error. The loop default without a profile remains CPU.
- Next: combine measured chain and affine workloads with runtime CPU profiling. Learn rates from
  completed work and extend the no-probe and fallback checks to other provable kernel shapes.
- Estimate setup, pipeline misses, transfer bytes and bandwidth, submission, work and final wait. Account
  for current data location, future consumers, memory budget and device capabilities. Avoid opening a
  device for tiny host inputs. Cache unavailable environments with explicit invalidation on device
  change. Learn timings from useful executions with hysteresis. Never replay a CPU sample iteration on
  the GPU.
- Enable ordinary parallel for placement only when numeric, error, capture and visibility guarantees
  hold. Keep uncertain cases on CPU. Provide an explanation with the first decisive cost or legality
  constraint. Allow Pixel Auto to use the same policy with a CPU-only provider.
- Done when: no-driver builds and existing CPU tests still pass. The 13-element host case does not open
  Vulkan. Synthetic profiles switch a large resident chain to hardware and avoid repeated transfers.
  Publish cold and warm physical measurements before changing defaults.
- Related: language.parallelism.019, design.gpu.016, std.pixel.064

### language.parallelism.021 — Extend parallel reductions and collective algorithms to both targets

- Tags: #feature #test #concurrency #gpu #simd #api
- Evidence: one checked `u32` sum over a read-only array emits exact two-word GPU workgroup partials
  and merges them on the host. Tests cover carry, partial groups, overflow, aliased destinations and
  no-provider behavior. Empty ranges keep the initial total and do not open a device.
- Evidence: unsigned `min` and `max` use atomic partition merges on CPU and GPU workgroup partials.
  The initial value participates once. An empty domain leaves it in place.
- Evidence: `Core.Slice.minMax` returns both signed `s32` extrema from one native or device pass.
  The checked seeded overload includes its initial bounds once, including for empty input. The GPU
  path reads eight bytes per workgroup after one copy and wait. Tests distinguish the unseeded empty error from the seeded no-device case.
- Evidence: `Core.Slice.gather` and `scatter` for `u32` snapshot overlapping
  read views, reject invalid indices before duplicate scatter destinations, and preserve the
  output on failure. Successful scatter preserves unselected cells. CPU and Auto run without a
  driver. The Vulkan provider validates indices and claims destinations in one compute pass, with
  one submission and one wait. The native, SoftGpu and Vulkan validation fixtures cover overlap,
  malformed indices, duplicate targets across workgroups, and transactional publication.
- Evidence: `Core.Slice.stableSortByKey` sorts equal-length disjoint `u32` key and value slices
  in ascending unsigned order and preserves value order on ties. CPU and Auto run without a driver.
  The Vulkan provider keeps 32 stable radix partitions resident and publishes both slices after
  one submission, one wait, and a single readback of the pairs. Fixtures compare ties, unsigned boundaries,
  partial workgroups and failure cleanup. Use the `sort` mode of the collective benchmark.
- Evidence: `Core.Slice.histogram` replaces `u32` bin counts with checked exact-index counts.
  The source length bounds each bin count. Overlap reads the original source. Invalid indices
  and device failures preserve the bins. Empty input clears them without opening a device.
  One Vulkan pass increments the private bins atomically and reads the counts and status together
  after one submission and one wait. Use the histogram mode of the collective benchmark.
- Next: generalize integer reductions, measure the new collectives physically, and compare
  group-local accumulation with the current exact-index histogram on skewed data.
- Specify identity, initial value, empty input, overflow, tie order, permitted floating point variation
  and collision handling per operation. Require explicit atomics or a defined merge for concurrent
  destinations. Support subgroup vote, shuffle and reduction by capability with portable alternatives.
  Compare local aggregation with the three atomics per star in shine. Share primitives with Pixel
  histograms and convolution.
- Done when: CPU and GPU fixtures cover empty and uneven partitions, dense collisions, skew, ties and
  differing subgroup widths. Strict reductions reproduce the documented order or decline GPU placement.
  Each algorithm has a no-device implementation and end-to-end measurement.
- Related: language.parallelism.013, std.compiler.134, std.pixel.062
