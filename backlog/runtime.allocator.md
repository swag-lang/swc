# Runtime Allocator Backlog

This backlog tracks the performance, memory, and safety contracts still required for the Swag
runtime allocator to demonstrate behavior comparable to
[mimalloc](https://github.com/microsoft/mimalloc). [README.md](README.md) defines the backlog format;
completed implementation history lives in Git.

The page path serves requests up to 64 KiB with alignment at most 64 bytes. Blocks carry no
header and recover their page from their address. Larger or over-aligned requests and diagnostic
modes use the header path. There are 45 size classes from 8 bytes through 64 KiB, using 64 KiB
or 512 KiB pages inside 4 MiB segments. Each thread heap has a current page per class, and local
allocation/free lists avoid locks and atomics.

Preserve allocation, failure, ownership, and diagnostic behavior while tuning. Measurements must
touch payloads and distinguish working set, committed bytes, and reserved address space. Use
runtime.allocator.001's comparable workloads and parity gate before deciding whether to retain or
replace the allocator; a similar architecture alone does not establish comparable behavior.

### runtime.allocator.001 — Complete comparable allocator workload and retention measurements

- Tags: #optim #test #memory
- Evidence: allocation microbenchmarks already have a harness; application allocation and
  retention still lack a comparable quiet-host measurement.
- Next: capture representative application allocations. Replay their sizes, lifetimes and
  thread handoffs with both allocators in fresh, pinned processes. Measure gated throughput,
  latency, system calls and idle retention using the per-source breakdown in runtime.allocator.019.
- Parity gate: geometric-mean throughput within 10% of mimalloc, no representative workload
  more than 25% slower, and no unbounded retained-memory case.
- Done when: repeated comparable results cover the listed workloads and parity gate, with
  application time, latency tails, retention, build settings, and measurement limits recorded.

### runtime.allocator.002 — Close the remaining distance on the allocation hot path

- Tags: #optim #memory #concurrency
- Evidence: release `pair`, `trees`, mixed small allocations and concurrent large blocks
  trail mimalloc. In `spreadrep:8`, acquisitions beyond a class's retained spare contend on
  the segment mutex. Windows Release `Memory.free` still reserves a 112-byte request frame,
  stores its location, hint, address and size, and also dispatches through the interface.
- Next: attribute request construction, dispatch and code/data placement. Try a scalar
  `IAllocator` free with a compatibility adapter for custom allocators. Preserve `SanityRelease`
  on the freed address and the diagnostic's caller location through direct and interface calls.
- Retry constraints: a concrete-overload type test grew Micro from 98 to 158 instructions.
  Retrying a failed page claim under an exclusive lock broke the one-shot OS failure fallback.
  Retest either only with a cheaper dispatch or a protocol separating failure from concurrent
  changes. An owner token must live in the page and avoid touching a retired owner's heap.
- Validation: cover aliases, parameters, fields, nulls, double frees, custom allocators and
  diagnostic modes, including `inline_allocator_free.swg`, `use_after_free_parameter_location.swg`,
  `lifecycle_summary.swg` and `allocator_os_failures.swg`. Use rotating samples and identical
  binary controls to separate concurrent noise and layout effects from generated work.
- Done when: throughput and retention meet runtime.allocator.001's gates with ownership and
  allocator fallback behavior intact.
- Related: runtime.allocator.001, std.compiler.075, std.compiler.079

### runtime.allocator.005 — Scale the large-block cache with threads

- Tags: #optim #memory #concurrency
- Evidence: header-path blocks are freed into a best-fit cache (up to twice the request, 256
  entries inside the byte budget), behind a lock-free per-thread front of the last sixteen
  blocks under 2 MiB, with live headers sharded eight ways. On a front miss, each operation
  still pays the live-byte atomic, the shard lock, the clock read on free, the global cache
  lock with its linear best-fit scan, and page faults on blocks fresh from the system.
  A four-worker large-block trial reached the throughput gate on a shared host.
  Mixed-workload retention after `trim()` remains above mimalloc.
- Next: use the per-source counters in runtime.allocator.019 to repeat the four-worker case and
  representative application traces on a quiet machine before changing the front policy.
- Done when: four threads cycling large buffers are within the parity gate of
  runtime.allocator.001 without more retained memory than mimalloc.
- Related: runtime.allocator.001, runtime.allocator.019.

### runtime.allocator.007 — Tune size classes from traces rather than from the table

- Tags: #optim #investigate #memory
- Classes split each power of two into four above 128 bytes, which bounds the step at a fifth of
  the class it lands in. Eight-way splitting would halve that at the cost of doubling the class
  count and the per-heap page queues.
- Decide it from measured fragmentation on real traces, and consider cache-line placement and false
  sharing in the page table as part of the same measurement.
- The approximately 20% bound is unused bytes divided by obtained block size, not by requested
  bytes, and excludes the smallest classes and unused capacity in partially occupied pages.
  The four-per-doubling structure resembles jemalloc's documented classes; this alone says
  nothing about real application fragmentation.
- Next: record requested bytes, class-rounded bytes and resident/committed page occupancy on
  identical traces before changing the class table.
- Done when: a trace-backed decision covers both internal fragmentation and per-thread
  page retention, including very small and aligned allocations.
- Related: runtime.allocator.001, runtime.allocator.005.

### runtime.allocator.019 — Attribute retained bytes to pages and header caches

- Tags: #feature #memory
- Evidence: `Swag.Allocator.stats()` aggregates page slack and quarantine bytes. It reports
  process-wide commits under each allocator but leaves the global header cache and per-thread
  fronts out of the byte breakdown. A working-set trace therefore cannot tell which allocator
  structure retained a freed buffer. [jemalloc exposes active, dirty and retained
  arena statistics](https://jemalloc.net/jemalloc.3.html#stats.arenas.i.pactive).
- Next: expose a diagnostic snapshot of retained current pages, idle pages, global header cache,
  thread fronts and quarantine. Define attribution for shared reservations, and state what a
  concurrent snapshot can guarantee without adding counters to the allocation fast path.
- Done when: measurements with blocked worker threads and after their retirement separately
  show the retained sources, account for commits exactly on a quiescent allocator, and explain
  how much `trim()` can reclaim from each source.
- Related: runtime.allocator.001, runtime.allocator.005, runtime.allocator.007.

### runtime.allocator.021 — Use every name that the sources of the runtime declare

- Tags: #refactor
- Evidence: the Linux `allocatorHostPageRelease` reads `committedSize` only when the `ValueBorrow` check is on,
  and one loop of `core.swg` (`for x in g.count`) never reads `x`. A compiler that reports unused names has
  to make an exception for the runtime, as `swc` does now.
- Next: discard the parameter where the check is off, and write the loop without a name.
- Done when: `swc sema -d runtime` reports nothing with the exception removed.
- Related: std.compiler.009

### runtime.allocator.022 — Leave the diagnostic lock before a panic

- Tags: #bug
- Evidence: in the diagnostic modes, an operation of `Swag.Allocator` holds `mutex` while it checks the block, and a check that fails calls
  `Swag.panic` there: a corrupted block, a write after or past it, a second `free`, an address that is not allocated. The hook of the
  program runs with the lock held, so a hook that allocates from this allocator should wait forever (read in the source, not run).
  When `Swag.catchPanic` catches the panic, the lock stays held: `recoverLock` of `allocator_stale_access.swg` releases it by hand.
- Next: have the checks return what is wrong, release the lock, and then panic with the same message and the same location.
- Done when: `recoverLock` is gone from the tests, which allocate again after each caught panic, and a hook that allocates from the
  allocator returns.
- Related: design.safety.005.
