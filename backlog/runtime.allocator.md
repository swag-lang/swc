# Runtime Allocator Backlog

This backlog tracks the performance, memory, and safety contracts still required for the Swag
runtime allocator to demonstrate behavior comparable to the vendored
[mimalloc](../src/Support/Memory/mimalloc/readme.md). The C++ compiler already uses mimalloc
through `src/Support/Memory/Allocator.cpp`. [README.md](README.md) defines the backlog format;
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
- Related: runtime.allocator.001, compiler.optimization.113, compiler.optimization.114

### runtime.allocator.005 — Scale the large-block cache with threads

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

### runtime.allocator.020 — Explain the cost of fresh 128 KiB blocks in JIT programs

- Evidence: a JIT-run script (`swc run` on a `.swgs`) allocates through the compiler's
  `runtimeAllocatorAlloc`, which is plain `mi_malloc`; the Swag runtime allocator never runs.
  On the Linux release compiler, 8000 fresh 128 KiB `Memory.alloc` calls took 0.9 to 1.3 s
  there, every sampled stack in `mi_page_free_list_extend` under `_mi_page_fresh`, while the
  same loop built natively took 57 to 82 ms. Reused blocks are fast in both. A scaling
  reproducer for the runtime allocator must therefore be built natively.
- Next: reproduce with a C++ loop over `mi_malloc(128 * 1024)` in the compiler's mimalloc
  configuration, and compare its page kind, free-list extension and options with upstream
  defaults before changing either allocator.
- Done when: fresh 128 KiB allocations in JIT programs cost no more than a page fault per
  touched page, or the cost is explained by a documented mimalloc setting the compiler keeps.
- Related: runtime.allocator.001.

### runtime.allocator.021 — Return what idle pool threads keep after a large piece of work

- Evidence: a pool worker that built a large structure keeps its pages once it is freed. When another
  thread frees the blocks, only the owner can collect them, and it sleeps on the scheduler until
  the next work item. Opening a 1.2-million-word ODT in Swag Scope leaves about 295 MB live and
  650 to 950 MB resident, minutes later as well. `trim()` returns only the pages of its caller and
  the abandoned ones: called from the interface thread or from the worker that disposes, it gives
  back a small and variable part.
- Next: measure with the breakdown of runtime.allocator.019, then let a worker that found no work
  for the purge delay give its heap up as an exiting thread does, so that the abandoned pages are
  collected by any later purge. Keep the short sleeps of parallel loops free of that cost.
- Done when: a process idle after such a work item is resident within a stated share of its live
  bytes, with the scheduler and allocator benchmarks unchanged.
- Related: runtime.allocator.001, runtime.allocator.019.
