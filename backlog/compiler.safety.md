# Safety Backlog

What the language guarantees about memory, and where it stops guaranteeing.

Four layers carry that today, and they are not interchangeable:

| Layer | Spelling | On in `release` | Cost |
| --- | --- | --- | --- |
| Borrow rules | none — part of the language | yes | none |
| Static sanity proofs | `#[Swag.Sanity]`, `buildCfg.sanityGuards` | yes | none |
| Runtime guards | `#[Swag.Safety]`, `buildCfg.safetyGuards` | no | measured per guard |
| Runtime poison | `.Lifecycle` half of `#[Swag.Safety]` | no | stores on abandoned storage |

The reference states the line between them
([013_000](../bin/reference/modules/language/src/013_000_error_management_and_safety.swg),
[013_004_borrowing.swg](../bin/reference/modules/language/src/013_004_borrowing.swg)): the borrow
rules are the language and no attribute turns them off; everything else is tooling a caller can
switch off, and a guarantee a caller can switch off is not a guarantee.

The runtime guards are deliberately absent from `release`, and no entry here proposes putting one
back by default. `release` is the configuration that costs nothing, a build that wants the guards
turns them on — `buildCfg.safetyGuards`, or a target of its own — and a fix that adds an
instruction to a guard-free build is not a fix. What the entries below ask for instead is more
proof at compile time, where the cost is the compiler's rather than the program's.

The direction is safety by design before safety by guard: a rule the language enforces on every
build outranks a proof the tooling may find, which outranks a guard a configuration may carry.
compiler.safety.036 states the contract the other entries serve — every dangerous operation is
proven, checked by code the caller wrote, or visibly assumed — and the language-side changes that
make more of the program provable are in [language.design.md](language.design.md)
(language.design.067 through language.design.074).

Measured against that line, the frame is in good shape and the heap is catching up. Escapes, view
invalidation, iterator invalidation, definite initialization, non-null types and mandatory error
handling are all enforced without a single annotation, and a value that owns a release now states
no copy without being annotated either. The use-after-free proof reaches the storage a program
actually keeps a pointer in — a parameter, an element of a local table, a field, a copy into
another local — and survives an ordinary call: what a function never hands an address to, no callee
can reassign. What is left on the heap side is the shape nothing marks as an owner at all, a
release proven on only one path, storage whose address the function does hand over, and the
operations that forge a pointer out of nothing being spelled like ordinary code. Field release
summaries now invalidate copied pointer fields when a callee frees and clears only its receiver.

The fault-class entries use [bin/unittests/safety/corpus](../bin/unittests/safety/corpus):
one file per CWE, a fault half that names the diagnostic it expects and a sound half that must
stay silent. Unsafe gap examples are commented out and tagged with their owning entry; safe
wrong-value probes may remain executable. Analysis, API, performance, and documentation entries
also name their own evidence below; they do not all have a CWE reproducer. `rg "GAP " bin/unittests/safety/corpus`
is the current scorecard.

[README.md](README.md) defines the shared backlog conventions.

### compiler.safety.032 — Confirm native terminal-expect reporting on Windows

- Evidence: commit `017485df` changed the fixtures to match the safe contract: a terminal panic
  cleans up captured errors and records one failed test, then stops the native process instead of
  running another test after its frame was abandoned. The current tests are
  `Compiler_NativePanicReleasesCapturedErrorsBeforeStop` and
  `Compiler_ExplicitExpectStopsThroughInlineExpansion`; both pass in the Linux DevMode C++
  filesystem suite. Windows has not been rechecked against these updated expectations.
- Next: run `swc.dm unittest --dev-full` on Windows and verify both fixtures report
  the failed tally before the native process stops.
- Done when: both fixtures pass with the terminal panic contract on Windows.

### compiler.safety.031 — Preserve inline-string views across interface calls

- Evidence: `Core.Log.print` produced fourteen zero bytes when it passed a local `String`'s
  `toString()` view through a local `string` variable to `ILogWriter.print`. The local owner remained
  in scope, and calling `w.print(rendered.toString())` directly fixed the log test. Longer,
  heap-backed messages did not reproduce the failure. Linux native DevMode and Release tests now
  pass for both a short inline `String` view passed through a local interface callback and
  `Core.Log.print` with a short formatted result. A direct/interface comparison also found that
  escape analysis diagnosed a concrete retaining call but missed the same call through an interface.
  Concrete implementation summaries now cover statically known local and imported interface targets;
  focused sanity and workspace consumer tests keep non-retaining calls silent and reject retained
  local views. Mutable frame-local interface bindings also use the concrete summary while their
  storage remains unaddressed; assignments, address-taking and by-reference captures invalidate
  that proof.
- Next: reproduce the original fourteen-byte failure on Windows with a regression that preserves
  the exact `StringBuilder` and writer call path. Then trace borrow/liveness analysis and generated
  code, and ensure an actual escaping view still receives its existing diagnostic.
- Done when: the compiler either keeps the inline string valid through the callback or rejects the
  invalid lifetime before code generation, with positive and negative regressions covering both
  cases.

### compiler.safety.030 — Measure the runtime cost of value-borrow guards

- Evidence: `bin/unittests/native/functions/value_borrow_cost.swg` compares identical
  native small-argument and block-sum calls with only `.ValueBorrow` toggled. Shared-machine
  drift prevents a tight timing bound.
  Frame-write proofs and an inline address-extent test avoid unnecessary runtime checks.
  `Pass.ValueBorrowFastPath` also hoists the extent load before eligible loops, or to function
  entry when the function calls only write checks and fault reports; a call-free function
  with no remaining write check registers no borrow.
  On the full `aoc2024` console workload with always-active result checks,
  `release-safe` took 2585 ms median versus 545 ms with only `.ValueBorrow`
  disabled (twelve alternating samples each). Disabling `.BoundCheck` or `.Overflow`
  individually yielded a smaller reduction.
  CPU backdrop convolution also exposes process-wide registration-lock contention: a native
  DevMode Gaussian pass exceeded 300 seconds with the default worker pool, while a single
  worker completed the scene. Small `Vector4` arithmetic repeatedly enters and leaves the
  same registry. Packed SIMD channel arithmetic removes that pressure from this renderer,
  and address-based registry shards reduce contention for ordinary parallel value calls.
  On the Vault form-fit case with the original presentation path, the sharded registry
  reduced the DevMode case from 90.2 s to 4.1 s with the host worker budget. The one-worker
  sample moved from 3.0 s to 8.0 s. The conservative extent stays widened after the last
  borrow closes, so the generated guards may call the runtime even while the registry is empty.
- Next: repeat the paired fixture on a quiet machine with an unchanged A/A control.
  Attribute the application's loop checks, argument copies,
  cold failure-call layout and per-value-parameter borrow registration before choosing another
  change. Isolate the one-worker cost of retaining the conservative extent, compare it with
  shard bookkeeping, and measure writes after the last borrow closes. Include parallel
  small-value arithmetic and shard collisions. Retain cross-thread conflicts and panic
  checkpoints. Checking a writing
  function's own ranges inline still needs a runtime entry that
  reports a conflict. Tiny-call ratios must not stand in for application overhead.
- Done when: reproducible measurements state the workload, compiler and program configurations,
  guard settings and variability, and give a bounded assessment of the runtime overhead.
- Related: compiler.safety.033, compiler.safety.037,
  language.parallelism.015.

### compiler.safety.041 — A caught value-borrow report loses its middle without the guard fast path

- Evidence: `Pass.ValueBorrowFastPath` is an optimization, yet a compiler that skips it (or
  that folds a guard's constant size straight into its argument register, which stops the
  pass from matching the call) fails `bin/unittests/native/functions/value_borrow_edges.swg:26`
  under the JIT: `catchPanic` reports a 256-byte message whose bytes 16 to 239 are zero.
  `valueBorrowPanic` builds the full report; the damage happens inside the `Swag.memcpy` that
  `catchPanicHook` uses to copy it, while that copy's own write guards call
  `__valueBorrowWrite` during the panic. The same 256-byte `Swag.memcpy` in an ordinary
  `.ValueBorrow` test copies correctly with and without the pass.
- Next: reproduce with an environment switch that returns early from
  `MicroValueBorrowFastPathPass::run`, then watch the destination of the hook's copy to find
  which guard-path write clears it: the registry walk, its thread-local setup, or reentrant
  use of state the interrupted `__valueBorrowWrite` still holds.
- Done when: the fast path and the always-call path give the same result on
  `value_borrow_edges.swg`, and a test runs that file's cases with the pass disabled.
- Related: compiler.safety.030.

### compiler.safety.019 — Bound current sanity cost and attribute retained-state storage

- Evidence: a prior profile puts sanity at 5.5% of compiler CPU cycles on core devmode
  and 2.8% on full-std
  release, with no iteration-cap hits. Propagation and checking perform most transfer
  work. Logical retained register/stack payload peaks at 1.26/1.86 MiB per invocation;
  spare capacity, hash storage, transient copies and allocator overhead remain unattributed.
  Unchanged timing controls varied by over 10x, preventing a tight wall/CPU-time bound.
- Next: measure actual retained capacity and heap overhead, then repeat quiet A/A controls
  before accepting an elapsed-time bound. Use the phase and visit counts to isolate
  transfer/state work without weakening proofs or changing analysis limits.
- Done when: current CPU and state-heap costs are attributed and accepted or reduced with
  a repeatable comparison and the safety/sanity behavior preserved.
- Related: compiler.build.005.

### compiler.safety.008 — Runtime bound guards still impose measurable hot-loop cost

- Evidence: `release` builds without runtime guards; `devmode`, and any build enabling
  `.BoundCheck`, pays them. Range and repeated-guard proofs plus cold-block layout already
  remove settled checks and move failure paths off the common path. Remaining costs include
  loop-bounded indices, repeatedly loaded counts and loop-invariant `late` checks.
- A full `aoc2024` comparison found that removing `.BoundCheck` alone did not
  reduce the measured wall time. Its large whole-preset gap is mainly
  `.ValueBorrow` (compiler.safety.030).
- `SemaInitFlow::walkLoopBody` analyzes a body once and cannot carry a guarded read across a
  loop that may execute zero times. A first version now hoists the check for one narrow shape: an
  unfiltered `for` whose first statement copies a late global into a local, either through a
  declaration or a simple local assignment. The source may be the global itself or a direct
  member access rooted in it. Codegen places the check after the empty-loop branch and before the
  loop label; the back-edge skips it. Filters, conditional first reads, other loop forms and
  late-field reads retain their existing checks.
- `bin/unittests/safety/late_global.swg` covers unset global and direct-member reads, local
  declaration and assignment forms, dynamic zero and positive counts, an initialized loop, and
  filtered/conditional counterexamples. The focused DevMode `safety` suite passes, including JIT
  execution of the zero-trip and panic paths.
- `--print-micro lateSafetyReadUnsetLoop:pre-emit` shows the count-zero branch before the null
  comparison, and the back-edge targets the body after the one-time comparison. The previous
  compiler places the comparison in the body and sends the back-edge through it again.
- Fixed-array index proofs also accept a dynamic unsigned lower bound with a constant in-range
  upper bound, and dynamic unsigned upper bounds when their type maximum fits the range form:
  exclusive maximum at most the array extent, inclusive maximum below it. `PrintMicro` covers
  `u8` over `[255]` through exclusive upper 255 and over `[256]` with an inclusive upper; checks
  remain for `[254]` and for inclusive `u8` over `[255]`.
- A noinline loop workload runs 10 calls of 4 million iterations in DevMode. Twelve interleaved
  process samples measured median 16.3 ms with the hoisted check and 23.3 ms before it; this
  focused workload shows a 30% reduction in total runtime.
- Next: extend the late-read proof to additional unconditional first-read shapes and filtered
  loops that can identify their first accepted iteration, then investigate remaining loop-bounded
  indices and measure guard costs.
- Done when: loop-bounded indices and invariant `late` values need no repeated guard, and
  the residual cost of runtime guards is measured on the affected loops with behavior
  preserved.


### compiler.safety.010 — An integer becomes an enum value that no member names

- Rule: casts to ordinary enums require a compile-time value matching a declared member. Runtime
  values cannot be converted, even with `try cast`; use `#[Swag.EnumFlags]` for bit sets.
  `#[Swag.Incomplete]` enums intentionally accept values outside their declared members. This
  avoids invalid values for closed enums regardless of runtime safety settings while a checked
  conversion API is unspecified.
- Evidence: semantic checks reject runtime ordinary-enum casts and preserve flags-enum casts.
- Binary and TagBin deserialization now reject undeclared members of closed enums; numeric flags
  and `#[Swag.Incomplete]` enum payloads retain their declared semantics. TagBin validates enums in
  raw arrays, including enums nested in raw structs and fixed arrays. JSON string-backed enums map
  only to declared constants so decoded values do not borrow a temporary parser buffer. Custom
  `ISerialize.read` and `readElement` hooks are checked recursively after they fill a value.
- Audit: generic `cast` calls use the same specialized sema rules; reflection assignment copies
  values of one runtime type; text parsing accepts declared enum names; command-line parsing uses
  that parser. `assume cast` remains the explicit unchecked escape hatch.
- Next: run the application tests in a GUI-capable environment, including the migrated Swag Capture
  enum storage and user-data paths.
- Done when: JIT/native and semantic suites pass, including constant member values, rejected runtime
  values, a runtime flags combination, an open enum, and the migrated shipped call sites; the cast
  reference documents the rule.

### compiler.safety.007 — A foreign function is opaque to every safety analysis

- Evidence: `#[Swag.BorrowSummary]` can be written by hand on a `#[Foreign]` declaration, and the
  reference says so — but nothing requires it, nothing checks it against the callee, and a foreign
  function with no summary is treated as borrowing, storing and freeing nothing. A C function that
  keeps the pointer it was handed is indistinguishable from one that does not.
- Consequence: every `win32` and system binding is a hole in the borrow rules that no diagnostic
  marks. This is inherent — the compiler cannot see the callee — which is exactly why it belongs on
  the unsafe surface rather than inside the analysis.
- Next: decide the default. Either a foreign call is one of the operations that requires the marker
  from compiler.safety.033, or a foreign declaration without a written summary is assumed to store
  everything it receives and the bindings are annotated. Measure the second option against
  `bin/std/modules/win32` before choosing.
- Done when: the foreign boundary has one documented default, and the reference says what
  crossing it suspends.
- Related: compiler.safety.033.

### compiler.safety.033 — Raw memory operations have no common unsafe opt-in

- Evidence: Swag has no common opt-in or compiler mode for operations that can violate memory
  safety: integer-to-pointer casts, unchecked raw-memory construction and access, pointer
  arithmetic, union reinterpretation, byte-copy intrinsics, lifecycle bypasses, and foreign calls.
  Pointer casts between unrelated structs are already rejected. Checked dynamic casts have explicit
  `try`, `expect`, and `assume` forms and must be distinguished from unchecked assumptions. The
  first shipped-source inventory found 1,788 `assume cast` occurrences (1,029 outside tests),
  1,051 `Swag.makeSlice` calls, 968 byte-copy calls, 183 `#nodrop` or `#relocate` uses, 71 union
  declarations (6 outside tests), and 27 unqualified `#[Foreign]` attribute sites outside tests.
  A current source scan finds 82 foreign attribute sites across 63 shipped `.swg` files outside
  tests, help, and the reference: 27 unqualified `#[Foreign]` and 55 qualified
  `#[Swag.Foreign]`. A site can annotate a foreign block with multiple functions; these are
  candidate site counts, not unsafe-site counts. The sites cover 1,161 directly attributed
  `func`/`mtd` signatures, which also is not a call-site or unsafe-operation count. Most casts
  and slices are bounded or checked by their caller, while the same raw intrinsic is used by both
  safe wrappers and unchecked adapters. A trust-boundary example is Swag Vault's WinFsp adapter:
  `stringFromWide` and `cString` scan native zero-terminated pointers before constructing views,
  while `copySecurity` writes through a native output pointer after checking caller-provided
  capacity.
- `Swag.makeSlice` and `Swag.makeString` check a direct fixed-array source at runtime, including
  dynamic and signed indices. A view cannot start at or beyond the array's end, even when its
  length is zero. `Swag.memcpy`, `Swag.memmove` and `Swag.memset` check byte counts when their
  direct fixed-array operands use constant or dynamic element indices, including signed negative
  indices. Raw-pointer operations and pointer-derived offsets still have no compiler-visible
  extent. `makeSlice`, `makeString`, memory-copy and set checks also recover the extent through a
  frame-local immutable `let` alias chain of up to eight bindings ending at `&array[index]`. A
  dynamic index is reusable only when it names another frame-local immutable `let`; mutable
  pointer/index aliases, complex dynamic index expressions and longer chains remain outside that
  proof.
- Next: classify production call sites for `makeSlice`, byte-copy intrinsics, pointer casts and
  lifecycle bypasses as checked wrappers or trust-boundary operations. Include the 82 current
  foreign attribute sites, their 1,161 attributed signatures, and tagged native integrations,
  then choose which boundary can cover the remaining sites without marking checked operations
  unsafe. Prefer one named class per kind of operation (raw memory, integer-to-pointer,
  reinterpretation, lifecycle bypass, foreign) over a single undifferentiated marker, so that
  compiler.safety.039 can grant them per module, and decide whether a trusted block must state
  the invariant it restores on exit (language.design.067).
- Done when: the unsafe operation list is fixed and documented, safe code cannot reach any of
  them without a visible marker, `bin/` compiles with the boundary enforced, and the reference
  states which faults the safe subset excludes.
- Related: language.design.055, compiler.safety.007, compiler.safety.034, compiler.safety.039.

### compiler.safety.034 — Nothing states what the safe subset guarantees

- Evidence: [013_002_safety.swg](../bin/reference/modules/language/src/013_002_safety.swg),
  [013_003_sanity.swg](../bin/reference/modules/language/src/013_003_sanity.swg) and
  [013_004_borrowing.swg](../bin/reference/modules/language/src/013_004_borrowing.swg) each describe
  a mechanism accurately, and no page says what a program written without the unsafe operations
  cannot do. A reader can learn that indexes are checked in `devmode` and that views cannot outlive
  their storage; they cannot learn whether a use-after-free is possible.
- Consequence: the language's actual position is stronger than its documentation implies in some
  places — definite initialization is total and there is no `undefined` escape hatch, non-null is the
  default with use-site proofs, errors must be handled, `const` cannot be cast away — and weaker in
  others. Neither is legible, so the language gets judged on its mechanisms rather than on its
  guarantee.
- Next: inventory each fault class, what excludes it today and in which configuration.
  Publish the resulting guarantee once compiler.safety.033 settles the unchecked boundary.
- Done when: the reference carries one page stating, per fault class, whether the safe subset
  excludes it, in which build configurations, and by which mechanism — and every claim on it is
  backed by a test in `bin/unittests`.
- Related: compiler.safety.033, compiler.safety.008.

### compiler.safety.036 — An unproven guard is checked in `devmode` and silent in `release`

- Evidence: every `SafetyWhat` guard the compiler cannot prove away is emitted when
  `buildCfg.safetyGuards` is on and dropped otherwise, so a `release` build cannot tell a proven
  operation from an unchecked one. `--guard-report` now totals, by class, the guards still in
  generated code after the passes, and `--guard-sites` lists each one as
  `<path>:<line>:<column>-<end>: guard[<class>]: function '<name>'`; a source check lowered
  several times is one site. On `std/core` built `release-safe` the report gives 16,052 sites:
  9,998 `value-borrow`, 4,108 `overflow`, 1,386 `bound-check`, 341 `expect`, 112 `dyn-cast`,
  56 `math`, 34 `switch`, 16 `null`, 1 `unreachable`.
- Proposed contract: a guarded operation is in exactly one of three states. Proven: no code, the
  normal case. Checked: the test is written by the caller (`try`, `if`, `orelse`) and is part of
  the program in every configuration. Assumed: an explicit `assume` with its `SafetyWhat` class,
  counted. A runtime guard stays what it is today, a diagnostic aid for the assumed and
  not-yet-classified sites; it stops being the thing that makes the code correct.
- Owner decision: `Swag.Proven` is removed, with its std headers, tests and diagnostics. A verdict read off the optimized code of one target is a
  property of the generated code, not of the program, and the language needs a guarantee that
  is. The study of where the verdict diverged: on Windows the `std/core` headers that failed were in
  `*.win32.swg` files (keyboard and console tables, remote path and mount checks, sandbox
  argument parsing, the watcher), which a Linux host never compiles, so they were unverifiable
  there rather than ABI-sensitive; the watcher also inherits an allocator bound check through
  inlining in `devmode`, so a verdict follows inlining decisions too. The pre-RA micro IR is
  made of virtual registers before legalization and allocation, but code generation builds it
  per target (calling convention, by-value aggregates, return registers), so a proof that
  crosses a call or a parameter can still differ by ABI. Neither a target-neutral IR nor a
  second lowering exists. Direction: decide the guard where the typed program is still
  neutral. Sema already hands code generation a per-node runtime safety mask
  (`CodeGenLoweringPayload::hasRuntimeSafety`); a proof made on the typed function (ranges from
  types and constants, dominating tests, loop bounds, compiler.safety.038's index-to-extent
  fact) clears the bit, so the guard is never emitted, in every configuration, at every
  optimization level, with no second compile. The optimizer keeps removing what it can prove
  and never decides acceptance. A rejection, where one is wanted, comes from the typed analysis
  with the missing fact named, and its rules are stated in the reference
  (compiler.safety.034). A per-module budget of residual sites from `--guard-report` can
  replace the per-file headers as a regression signal.
- Count proofs: a count the program tested now decides the indexes below it. Two things hid
  that test. A chain `a and b and c` gave each link its own exit, so a false first link
  reached the test of the third through a join and the tested count was lost; every link of
  a chain of one operator now leaves through one exit. And the combiner folds the load of a
  count into the compare that tests it (`cmp [s + 8], 4`), where the later load of the same
  cell was not recognized; the implied-branch proof now climbs above that load and follows
  the cell, against a constant or against a register, up to the first store or call; a
  frame slot is one cell however its address was taken. This
  closes the `if values.count <= index` case the contract used to miss. Shapes covered by
  [proven.swg](../bin/unittests/sanity/proven.swg): an early return on a short count, a count
  opening a chain of `and`, a count as the first link of a chain of `or`.
- Value proofs: facts are matched by value, through the copies that carry it, so a test and
  the operation it guards may read two copies. A subtraction is read as the compare whose
  flags it sets, so the overflow guard of `a - b` is decided by an earlier `a < b`, including
  the second link of `x > m or y > m - x`. Facts on one value from several links are
  intersected (`v >= 0x80 and v <= 0x9F`), and a value tested against a constant is also
  read through a constant offset and through a widening, so `table[v - 0x80]` is in range.
  A slice to the end no longer checks the count against itself.
- Definition bounds: a value is also bounded by what defines it, with no test at all: a
  constant, a mask, a logical right shift, a zero extension or a condition flag, so
  `Hex[byte >> 4]` needs no check. A dword value read as a qword has a zero upper half, so a
  dword test decides a qword check: `cast(u8, v)` after `v <= 0x7F`. A constant compared
  with a bounded value is ordered the same way, so `U64.Max - v` never borrows.
- Loop counters: a counter is the phi of its loop header, and it is bounded on every turn
  when the header has one way in from above and one back edge, the back edge goes on only
  while `next < limit`, and the limit is defined above the loop. The limit keeps the bound the
  tests before the loop gave it, so `if count > 64 return` before `for i in count` proves
  `values[i]` on a `[64]` table. A path into the loop around its header defeats the proof.
  Library loops rarely test their count first: `rsa.swg` indexes `[64]` limb tables by
  counters bounded by `limbCount`, which no function tests, so its 113 bound checks stay
  until the module states or tests that invariant.
  `for i in count { dst[i] ^= src[i] }` after `if dst.count < count or src.count < count`
  stays checked: each turn reads `dst.count` again from the slice argument while the loop
  writes through `dst`, so the proof needs the argument storage to be stable, which is
  compiler.safety.037.
- Joins and shifts: a join of edges from above is bounded by the largest bound an edge brings,
  so `cast(u32, Swag.min(size, 4096))` and a clamp need no check; a constant shifted by a
  masked amount is bounded by the constant shifted by the mask, so
  `cast(u8, 1 << (index % 8))` needs none either. A constant whose lowest set bit stays inside
  the register once shifted by the largest count is never zero, so the mask `(1 << width) - 1`
  does not borrow after the shift count guard; deflate and zstd build such masks in their
  decode loops. An entry read from a constant table is at most the largest entry its bounded
  index reaches, so `codeLengthSizes[LengthDezigzag[i]]` needs no check.
- Dword results: a value a dword operation defined (a subtraction, an `and`, a `lea`) has a zero
  upper half, so its qword read is the dword value: `let value = raw - 257` then
  `if value >= 29 { return }` proves `table[value]`, which the proof lost wherever the index was
  widened from such a result and not from a load. A `lea` is read as the sum it computes.
  `std/core` built `release-safe`: `bound-check` 1,163 to 1,157, `overflow` 3,886 to 3,870.
- Minimums: a conditional move that picks a constant once a value is above it yields at most that
  value, so `size - Swag.min(size, 16)` and the `remaining -= amount` of a chunked loop do not
  borrow. A maximum, or the minimum of another value, proves nothing. `std/core` built
  `release-safe`: `overflow` 3,870 to 3,866.
- Frame cells read twice: a slice a call returns into the frame is read back for its test
  and again for each access. A compare of a register read from a cell now speaks of the cell
  when nothing between the read and the jump writes memory, calls or joins another path, so
  `bytes.count >= 3 and bytes[2] == 0xBF` after `let bytes = stream.remainingBytes()` needs no
  check. A string the function returns lives behind the result pointer, spilled to a frame
  slot: two reads of that untouched slot give one pointer, so the cell behind it keeps its
  tested count and `if not one.count or one[0] != '{'` in `parseValue` needs no check.
  An element tested in place, `cmp [base + index * k + d], imm`, speaks of the same
  address read again with the same base and index values and nothing written between, so
  `seen[slot] - 1` inside `while seen[slot]` does not borrow.
- Measured on `std/core` built `release-safe`: `bound-check` 1,305 to 1,150 and `overflow`
  4,109 to 3,822 across the count, value, definition, join, shift, table and frame-cell proofs
  (the end figure includes the master of 2026-12-08). Of the overflow guards that remain, about 45
  instructions test a subtraction from memory, `Swag.U64.Max - .seek`, which the proof does
  not read: six sites, not worth a matcher yet. Shift counts read from constant tables,
  `1_u32 << LiteralExtra[code]`, are not yet given the table bound. A failed
  `Swag.assert` is not known to stop the program, so `Swag.assert(dest.count >= 4)` proves
  nothing of `dest[0]`; that is a language decision. Letting cell facts cross the calls to
  the value-borrow runtime was measured and frees only 7 overflow guards, so those calls are
  not the obstacle. Most of what remains needs facts the function cannot see: a loop counter
  bounded by another variable's trip count (`width += 1` while `current >>= 7`), an index
  that a caller keeps below a capacity, or a pointer a callee returns into a buffer
  (`cast(u64, next - bytes.buffer)`).
- Missing facts, from the residual sites of `std/core` built `release-safe` (3,635 distinct
  `overflow` and 1,118 distinct `bound-check` sources): about 300 `overflow` sites are
  accumulations (`pos += n`, `.length += n`) whose operands nothing bounds, which only a wider
  type, a stated limit or an explicit `wrapping` operation makes provable; about 110 are
  `count - offset` in a loop (`while count - offset >= Step`, then `offset += Step`), which needs
  the loop invariant `offset <= count`, a relation between two values that the value-keyed facts
  cannot state. Of the `bound-check` sites, `crypto/rsa.swg` alone holds 112 behind
  `context.limbCount`, a struct field that nothing bounds by type; a field that a constructor
  checks once is the same fact language.design.067 asks the language to carry. Asserts are no help:
  `Swag.assert(width <= 32)` is gone from `release` and so decides no later shift.
- Limits of the report: it sees only the guards a configuration emits, so `release` reports the
  explicitly enabled ones alone; it does not say which fact the proof lacked; `assume` and
  `Swag.assert` sites, lifecycle poison stores and the `.Bool` and `.Memory` classes are not
  counted; a guard without a source location is skipped.
- Next: decide the guard on the typed function, as the owner decision above describes, and
  name the missing fact for the two largest classes. In the `crc32` sliced loop the facts exist
  but the locals live in frame slots the value-borrow write checks call around
  (compiler.safety.037).
- Done when: a guard the typed analysis proves is never emitted, in every configuration and at
  every optimization level, the report covers every class, and the reference states the three
  states. No instruction is added to a guard-free build.
- Related: compiler.safety.008, compiler.safety.030, compiler.safety.034.

### compiler.safety.037 — Value-argument stability is guarded at run time instead of proven at the call

- Evidence: a by-value struct parameter borrows a const address, and `.ValueBorrow` registers the
  borrow at run time to catch a write to that storage during the call. It is the most expensive
  guard measured (compiler.safety.030), the most frequent one left after the passes — 9,998 of
  the 16,052 residual sites of `std/core` (compiler.safety.036) — and it is absent from
  `release`, where the same write goes unseen. Function summaries already record what a callee
  stores, frees and invalidates.
- Proposed contract: exclusivity is decided at the call site. Intersect the storage the callee and
  what it calls may write with the storage each value argument borrows. Disjoint: pass the
  address, no guard. Not provably disjoint: the argument is copied into a call-site temporary,
  and the copy is reported as a residual obligation (compiler.safety.036). Prove or copy, never
  guard.
- Decisions: whether an unproven site copies silently, copies with a diagnostic, or is rejected
  until the caller writes `#copy`. A copy is an instruction in a guard-free build, which the
  header rules out for fixes; here it replaces an unsound read, so decide it explicitly rather
  than by default. Indirect calls, interfaces and foreign callees need a summary or take the
  unproven path.
- Measured: instruction combining already drops the registration a callee emits at entry
  when the function calls nothing but the registration and the panic reports and keeps no
  write check. Extending that rule to calls of pure functions (assign own locals only, call pure
  functions only) removes 11 of the 9,997 sites of `std/core`: pure functions are small and
  already inlined. A callee-side fact about what the function calls does not reach the bulk; the
  remainder needs the fact the caller holds, which storage it passed.
  A borrow is registered twice, by the caller at each indirect value argument and by the
  callee at entry, so that either side built without the guard is still covered. Before any
  proof at the call, the 9,986 `value-borrow` sites of `std/core` built `release-safe` split
  into about 5,700 write checks, 3,200 registrations at a call and 1,250 at a callee's entry.
- Proven at the call, registering nothing there: an argument built blind, that is a
  compile-time constant of the parameter's own type, and a local or by-value parameter (or a
  field path through struct values) that the function exposes to nothing. A local qualifies
  only when its type has no lifecycle hook and its initializer is blind too (none, a constant
  of its type, a plain copy): a hook, an implicit `opSet` and a callee writing its return
  storage all receive the address and can publish it, which
  `bin/unittests/native/functions/value_borrow_edges.swg` requires to stay detected. The
  exposure scan accounts for a name passed by value, a scalar field read or written, a whole
  copy, and the count and element reads of a slice or string; every other use exposes the
  variable, as do closures, inline expansions and returned locals. `std/core` is at 8,889
  `value-borrow` sites.
- Return storage: body sema records on a function that it builds its result blind (every
  `return` hands back a constant, a copy, or a local only ever returned or touched through
  scalar fields), and the result of such a call is then storage only the caller names.
  `std/core` is at 8,832 `value-borrow` sites: about 5,700 write checks, 1,250 registrations
  at a callee's entry and 1,900 at a call. The proofs reach their limit here: core declares
  about 1,100 locals of a borrowable type whose initializer is not blind (310 inline results,
  330 direct calls, 210 `try` calls, 60 casts), far fewer than the write checks left.
- Write checks (`--guard-report` splits them by kind): on `std/core` built `release-safe`, 6,200
  of the value-borrow sites involve a write check, 2,110 through a parameter pointer or slice,
  1,041 of the hidden return slot, 857 through a local pointer, 750 to a frame variable, 652 in
  lifecycle hooks, 438 in intrinsics. About 600 of the frame ones were `result`, a local that move
  elision builds in the caller's return slot. The prologue already checks that whole slot against
  every open borrow, so a write inside it needs no check of its own unless this function opens a
  borrow over the slot; `isCheckedReturnStorageWrite` states that, through struct fields and
  bound-checked array elements, never a pointer. Frame sites 750 to 223, `value-borrow` 9,053 to
  8,542.
- Return slot: the caller owns the check of the slot it hands to a native Swag callee, and the
  prologue of a Swag-convention function no longer repeats it (a function reachable from foreign
  code keeps it). At a call with an indirect result the caller checks the slot only when an open
  local borrow may cover the variable the result is built in; a fresh temporary or a variable
  just declared needs none, and the slot the function was itself handed was checked against every
  borrow open then, the call's own argument borrows included. `write-return-storage` 1,041 to
  474, `value-borrow` 8,542 to 8,270. Mixed builds lose the second line of defence: a caller built
  without `.ValueBorrow` no longer has the callee cover it. Windows and `--release` are not yet run.
  The next blocks are writes through `me` and pointer parameters (2,110), which need the caller to
  prove disjointness, and the 474 slot checks that remain at calls.
- Write-free callees: sema infers per function that it writes no memory a caller can see
  (`SymbolFunction::writesNothingVisible`, kept apart from `Swag.ReadOnly`, which LICM and read
  motion consume). A whitelist scan of the body accepts only reads, writes to the function's own
  locals and its return slot, and calls to functions that qualify too, plus the lifecycle hooks of
  its own locals; pointer, slice and global writes, `#move` and `#relocate`, intrinsics that
  write (init, drop, memcpy, atomics), interface and closure calls, `try`/`catch`/`throw` and any
  node the scan does not know reject the function. Candidates are demoted to a fixpoint once the
  module is done (`finalizeWriteSummaries`), and the fact is exported as `writesNothing: true` in
  `Swag.BorrowSummary`, so it crosses modules; a fact not yet final reads as false. A function that
  qualifies registers no borrow at entry, and a call to it registers none for its by-value
  arguments, but only when no other argument expression of that call holds a call or another effect:
  a borrow also covers the evaluation of the later arguments, which
  `value_borrow_dynamic.swg` requires to stay detected (`inlineReadBeside` and `readBeside`).
  `std/core` `release-safe`: `value-borrow` 8,270 to 7,782 (call-struct 742 to 660, call-string-slice
  1,227 to 1,144, entry-struct 434 to 388, entry-string-slice 1,089 to 1,032). `aoc2017` `release-safe`
  stays at about 4 s: its hot calls are not write-free. Not proven: any function writing through a
  pointer, slice or global, calls through interfaces or closures, foreign code without
  `Swag.ReadOnly`, error-managed bodies, and inline bodies the scan cannot read. Tests:
  `bin/unittests/native/functions/value_borrow_write_free.swg` and the `GuardReport` C++ cases.
- Early-read parameters: a by-value parameter needs no borrow, at the function's entry or at its
  callers, when the body reads it only before it can write memory a caller can see
  (`SymbolFunction::readsParamBeforeWrites`, a per-parameter bitmask next to `writesNothingVisible`,
  exported as `earlyReadParams` in `Swag.BorrowSummary`). The scan follows textual evaluation order
  with one flag, set by the first pointer, slice or global write, call not proven write-free
  (indirect, interface, closure, foreign without `ReadOnly`, unknown or not yet final), writing
  intrinsic, `#move` or `#relocate`; the argument and receiver expressions of a call are read before
  the call sets it, writes to the function's own locals do not set it, and a write-free function is
  early for every parameter. A read after the flag, an address taken of the parameter (`ref`,
  `&`, closure capture, a pointer or `ref` argument, `#move`), a read in a loop whose body holds a
  flagging operation, a `defer` that reads it while the function has any flagging operation, and
  `try`/`catch`/`throw` or any node kind the scan does not know, leave the parameter guarded.
  Sibling operands of one expression have no order, so one that holds an effect puts every read of
  the expression after it. Passing the parameter by value to a callee counts as a read; that callee
  keeps its own registration unless it is early for that parameter. At a call site (and for an
  inline expansion's argument bindings) the skip needs the same condition as the write-free one: no
  other argument expression holds a call or another effect. Operands an implicit conversion
  replaced are walked under their own reference, because a walker that resolved them through the
  substitution found the conversion again and skipped the operand, hiding calls under a widening.
  This also corrects the write-free scan, which had the same hole. `Core.Memory.alloc` and
  `Core.Memory.free` now skip the `allocator` descriptor (read, then an interface call); `hint` and
  `loc` stay guarded in `alloc` because they are read after that call, `addBytes`, `Core.Format`
  and `String.append` write through pointers before they finish reading their parameters.
  `aoc2017` `release-safe`: `__valueBorrowEnter` about 14.5M to 11.0M, best of five runs 1.05 s to
  0.92 s; `std/core` `value-borrow` 7,738 to 7,697. What is lost: a free of storage that a caller
  lent by value is no longer reported when the callee read it before freeing
  (`value_borrow_allocator_capabilities.swg` now asserts that, and keeps the report for a read after
  the free), and a write by another thread inside the window before the last read is no longer
  seen. Tests: `bin/unittests/native/functions/value_borrow_early_read.swg` (the allocator shape as
  positive; reads after a pointer write, after an indirect or interface call, in a writing loop,
  passed on after a write, beside an argument that writes, with the address taken, and behind a
  widening conversion as negatives).
- Early-read refinements (second round): a parameter is early when its reads come before the
  first write on every path, so a branch that always returns no longer carries its writes to the
  code after it (a `defer` still sees them); a single operand has no sibling its effect could
  precede (a cast around an inline call put every read of the call's arguments after it); a
  value known at compile time, a node naming a type and the base of a field access on existing
  storage run no hook; a local declared without initializer runs none at its declaration (its drop
  comes after every read; loops still count it); an inline expansion of a plain function only reads
  the caller's argument at its root, since the expansion registers or proves its own borrow;
  an implicit conversion that only reshapes a nullable or same-kind value, or takes the address of
  a value, does not keep the operand's address; `Swag.init`, `drop`, `postcopy` and `postmove`
  write through their pointer and a multiple assignment's targets are judged by their assignment
  instead of being unknown. The call-argument walker accepts type arguments, `orelse` and
  ranges, and rejects any node of a type with copy, move or drop hooks except one that only names
  storage (a `#copy` of such a value runs its hook while a borrow is open; this was missing).
  `aoc2017` `release-safe`: `__valueBorrowEnter` about 11.0M to 7.2M, best of five runs 0.92 s to
  0.66 s; `std/core` `value-borrow` 7,697 to 7,448. `Memory.new!{T}`, `Memory.alloc`'s
  `allocator` and `ConcatBuffer.grow`'s call of `new` are gone, as are `String.append`'s entry
  (its source now reads `value!.buffer` before it grows, which it did through a pointer after) and
  `ConcatBuffer.toString`'s `alloc`. What stays, and why: `alloc`'s `hint` and `loc` are read after
  the allocator fast path writes through a pointer (`Core.Format.append` reads `fmt` between
  `addBytes` calls, `ConcatBuffer.addBytes` copies through pointers that may alias its input),
  `StrConv.convertAny` and `convertInt` use `expect`, and `convertIntAny` passes `value` after
  `setFormat` writes a local through a pointer. A callee summary of "writes only through pointer
  parameters", with a caller whose pointer arguments are private locals, would take the last one.
- Block filter: measured on `std/core` in `release-safe`, the cost of the guard was not the checks
  or the registrations alone (each removed alone gives about 5.6x on `encode zstd-balanced`, 510 ms
  to 90 ms) but their interaction: one borrow of static data drags `extent.low` down and the single
  interval then covers the whole address space, so nearly every write called the slow path. The
  extent now also holds a process-wide table of 64K counters indexed by a hash of the 64-byte block
  (a borrow marks its blocks and the one before the first; one of 16 blocks or more, or wrapping,
  goes to a `wide` counter). After the interval test, a write of at most 64 bytes with a constant
  size reads `wide` and the counter of its first block and skips the call when both are zero.
  `encode zstd-balanced` 510 ms to 140 ms; unit tests and the native suite pass in devmode and
  `release-safe`. Writes of non-constant size still take the slow path inside the interval.
- Redundant write checks: writes through `me` and pointer parameters (2,110 sites) cannot be proven
  disjoint from a borrow by the callee or by its callers without a closed world (unknown and
  indirect callees, sub-objects the language allows to be written while a sibling is borrowed), and
  removing all of them gains about 15% (122 to 104 ms) on `encode zstd-balanced`. What is sound
  locally: a check dominated by a kept check of the same SSA address and a range that covers it,
  with no `__valueBorrowEnter` on any path between them, leaves the same borrows open. The
  backend drops those (`Pass.ValueBorrowFastPath`): 1,359 checks in `std/core`, unit tests and the
  native suite pass in devmode and `release-safe`. No speed-up is measurable on the benchmark
  (the hot checks are not dominated by another). Counting the slow calls that remain: about
  25,000 in all, nearly all from the `Swag.memcpy` of `memory.swg:15`, against 16 million before
  the block filter.
- Registration cost: on `bin/examples/modules/aoc2017` in `release-safe` the run is dominated by
  about 20 million `__valueBorrowEnter` calls of 16-byte string and slice descriptors (3.9 s
  against 0.12 s in `release`). A micro-benchmark of a non-inlined call taking a runtime slice by
  value costs 153 ns in `release-safe` (the same call with static data, or with nothing to
  register, 1 ns). `gettid()` was 98 ns of it: on Linux it is a system call each time, and
  `__valueBorrowEnter` asked for the thread id on every registration. `__hostCurrentThreadId` now
  returns the thread descriptor address (`pthread_self`), which reads the thread pointer: the
  call falls to 52 ns and `aoc2017` to 1.5 s. What remains per registration is about five locked
  instructions (sequence counter, shard lock, block counters) and the shard lock list.
  The per-shard counting filter (512 cells and an epoch seqlock) is gone: the process-wide block
  table answers the inline test and the slow check walks the shard list, which was already the
  cost of a filter miss. That removes 17% of the instructions per registration (385 to 320 per
  registered call, measured with callgrind); the wall time is unchanged within the noise, and
  taking out the sequence counter or the block counters alone does not move it either, so the time
  is spread over the whole path (about 100 instructions in `__valueBorrowEnter`, 45 in
  `__valueBorrowLeave`, 65 for the block counters of each). Fewer registrations is the lever left.
- Existing fact: `Swag.ReadOnly` already promises that a call writes no memory visible to its
  caller, which is the fact a value argument needs, so no attribute is added. Infer it from the
  function summaries the compiler computes, let a call to a function that has it register
  nothing, and keep the annotation for callees the compiler cannot inspect (foreign, interface,
  indirect). A wrong annotation is caught by the guard in the configurations that keep it.
- Owner decision: run-time performance is never traded for a compiler gap or a missing
  annotation, not even a little. A copy inserted because a proof failed is therefore ruled out,
  and so is any residual guard that costs in `release`. The cost of a missing fact is paid by
  writing the fact: an annotation, which is cheap because the language is written first by AIs
  and must stay readable and clean for humans. The `std` source states what the compiler cannot
  derive, and the compiler checks it where it can.
- Copy semantics: a copy protects nothing for `string` and slice parameters. The guard watches
  the 16-byte header, never the content pointed to. A string's content is read-only, and the
  elements of a slice stay visible to any write. A header copy can even turn a visible change
  into a dangling pointer, when the caller reassigns the owner and frees the old buffer. Only
  by-value structs of plain data gain a real stability from a copy. Decide whether header types
  leave the guard altogether (a language decision: it narrows what `.ValueBorrow` promises and
  changes `bin/unittests/native/functions/value_borrow_edges.swg`).
- Next: keep adding proofs at the call (struct literal and `try` results, inline results, casts,
  receivers by value), and for what a proof cannot reach, let the code state the disjointness
  with an annotation checked in the configurations that guard, with no cost in `release`. The
  `.ValueBorrow` registry stays out of the optimized path.
- Unexplained failure: once, in a full `std` campaign built `devmode`, `video`'s
  `image.heif.444.swg:14` panicked with a value-borrow report: a 3,168,816-byte write by
  `Decoder.swagLifecycleDropWrapper` (called from `Reader.close`) conflicted with the 16 bytes a
  call of `Core.Memory.realloc` borrowed for its `allocator` argument (`array.swg:294`). The
  same test alone, and the whole `video` module, passed afterwards with the same compiler, so
  the report looks address- or timing-dependent: a borrow registered for a call that already
  returned, or one thread's entry seen by another's write. Reproduce under load before
  trusting the registry. Not reproduced since: twelve decodes of `ffmpeg-hevc-main444-8.mp4` in a
  row, in JIT and native runs, on every core kept busy. `Swag.Executor.close` joins its thread, and
  the lane executors the HEVC decoder owns are closed by `opDrop` before the drop wrapper
  poisons the stream, so the check is whether a lane thread can still hold a borrow then.
- Done when: a value argument is either proven stable or copied, in every configuration, the
  `.ValueBorrow` registry is no longer needed for sites the compiler classified, and the
  reference states the rule beside the borrow rules.
- Related: compiler.safety.030, compiler.safety.036, language.design.058, language.design.071.

### compiler.safety.038 — An index does not carry the collection it is valid for

- Evidence: bound proofs are range proofs on integers (compiler.safety.008). An index obtained
  from a loop over a collection, from a search, or from `count` is a plain integer afterwards;
  its validity is re-derived at each use or guarded. View and iterator invalidation already track
  which storage a view depends on and which methods shrink or reallocate it.
- Proposed contract: treat a checked index as a borrow of the collection's extent. An index
  produced by `for i in a`, by a successful bound test, or by a container's own search stays
  proven for `a` until a method that can shrink `a` runs — the same event that invalidates a
  view. Growth does not invalidate it. No new type is written; the fact lives in the analysis.
- Next: prototype on `Core.Array` and slices: carry the index-to-extent fact through locals and
  immutable copies, kill it on the invalidating summaries that already exist, and count the
  `.BoundCheck` obligations it removes in `bin/std`. Check that two collections of proven equal
  count can share an index before considering any syntax.
- Done when: an index proven once for a collection needs no guard and no second test while the
  collection cannot have shrunk, and a use after a shrinking call is diagnosed or falls back to
  an obligation.
- Related: compiler.safety.008, compiler.safety.036, language.design.067.

### compiler.safety.039 — A dependency can use any raw or foreign operation without its importer agreeing

- Evidence: once compiler.safety.033 fixes the unsafe operation list, the marker is still local
  to the code that uses it. A workspace importing a module learns nothing about whether that
  module forges pointers, calls foreign code, or touches the file system from a `#run` block at
  compile time.
- Proposed contract: the operation classes of compiler.safety.033 are named capabilities. A
  module's manifest declares the ones it uses, the compiler rejects a use that is not declared,
  and an importing workspace can state which capabilities it grants its dependencies.
  Compile-time execution is held to the same grants.
- Next: after the compiler.safety.033 inventory, tabulate which `bin/std` modules need which
  class. If most modules need none, specify the manifest field and the diagnostic; if most need
  several, the grain is wrong and the classes must be split first.
- Done when: a module using an undeclared capability does not compile, an importer can refuse a
  capability, and compile-time code cannot reach the host beyond what its module declares.
- Related: compiler.safety.033, compiler.safety.007.

### compiler.safety.040 — Stack depth has no compile-time bound

- Evidence: [013_002_safety.swg](../bin/reference/modules/language/src/013_002_safety.swg) treats
  stack exhaustion at run time. The compiler knows every frame size and the static call graph;
  recursion, indirect calls and foreign callbacks are the only unbounded parts.
- Next: compute a per-entry-point worst-case depth over the direct call graph and report the
  functions that make it unbounded (recursive cycles, indirect and foreign calls). Use the report
  to decide whether a recursion needs a declared bound or only a diagnostic on request.
- Done when: a program without unbounded constructs gets a stated stack bound, and the constructs
  that prevent one are listed by the compiler.
- Related: compiler.safety.036, language.design.071.
