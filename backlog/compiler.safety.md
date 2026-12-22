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

The fault-class entries use [bin/unittests/safety/corpus](../bin/unittests/safety/corpus):
one file per CWE, a fault half that names the diagnostic it expects and a sound half that must
stay silent. Unsafe gap examples are commented out and tagged with their owning entry; safe
wrong-value probes may remain executable. Analysis, API, performance, and documentation entries
also name their own evidence below; they do not all have a CWE reproducer. `rg "GAP " bin/unittests/safety/corpus`
is the current scorecard.

[README.md](README.md) defines the shared backlog conventions.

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

### compiler.safety.008 — Runtime bound guards still impose measurable hot-loop cost

- Evidence: late global and rooted member checks can be hoisted after the zero-trip test only
  for unfiltered loops with a simple unconditional first read. Filtered loops, conditional
  reads, other loop forms and late fields retain checks. Bound-check measurements on all of
  aoc2024 were inconclusive; compiler.safety.030 owns its value-borrow cost.
- Next: check additional unconditional first-read forms and find the first accepted iteration
  in filtered loops. Extend range proofs for remaining bounded indices, including reloaded counts.
- Done when: eligible loops avoid repeated guards, zero-trip paths and failed checks keep their
  behavior, and focused workloads quantify the residual cost.

### compiler.safety.010 — Validate closed-enum migrations in GUI consumers

- Evidence: casts and deserialization now check closed enum members. Swag Capture’s functional
  `surface.swg` exercises enum-valued user data. The storage and user-data paths still need
  a recorded GUI run that covers the rejection as well as a valid stored value.
- Next: run application tests in a GUI-capable environment, including the Swag Capture enum
  storage and user-data paths.
- Done when: those paths reopen valid stored values and reject undeclared closed-enum members,
  while open enums and flag combinations retain their declared behavior.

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

### compiler.safety.030 — Measure the runtime cost of value-borrow guards

- Evidence: `value_borrow_cost.swg` isolates small arguments and block-sum calls. Earlier
  application runs show the need for fresh attribution: `aoc2024` Release with guards took
  2585 ms versus 545 ms with only `.ValueBorrow` disabled. Later early-read and write-free
  proofs remove eligible registrations, and block filtering and dominance remove some guard
  calls. The conservative address extent remains widened after the last borrow closes.
- Next: repeat paired timings with an unchanged-compiler control and report guard-site counts
  using `--guard-report` and `--guard-sites`. Attribute residual cost to registration, argument
  copies, shard contention, or writes after the last borrow closes. Include a parallel small-value
  workload and an ordinary application run.
- Done when: quiet-host comparisons bound runtime overhead by workload and configuration, and
  any further optimization preserves the cross-thread and panic-path guard semantics.
- Related: compiler.safety.033, compiler.safety.037, language.parallelism.015.

### compiler.safety.031 — Preserve inline-string views across interface calls

- Evidence: passing a local inline `String` view through a local `string` variable to
  `ILogWriter.print` produced fourteen zero bytes despite the owner remaining in scope. Passing
  `rendered.toString()` directly avoided it. Linux native tests pass. Statically known interface
  targets use concrete escape summaries, including unaddressed mutable local bindings with
  assignment and capture invalidation.
- Next: reproduce the exact `StringBuilder` and writer path on Windows and trace the borrow and
  liveness facts through code generation. Check that genuinely escaping interface views still
  get the diagnostic.
- Done when: Windows preserves the valid inline view and rejects the invalid lifetime, with
  positive and negative regressions.

### compiler.safety.033 — Give unchecked memory operations a common opt-in

- Evidence: casts, raw views, pointer arithmetic, reinterpretation, byte copying, lifecycle bypasses
  and foreign calls have no common unchecked-operation boundary. Fixed-array bounds and some
  immutable address aliases are already known to the compiler, while pointer-derived offsets
  and mutable or complex aliases often carry no extent. [Rust distinguishes declaring a caller
  obligation from discharging one at an unsafe operation](https://doc.rust-lang.org/reference/unsafe-keyword.html).
- Next: classify production raw operations as proven checks, wrappers with stated preconditions
  or trust boundaries. Include foreign declarations and callers, and settle the operation classes
  and required conditions. Retain the distinct meanings of checked, expected and assumed casts.
- Done when: checked and proven operations stay accepted, unchecked operations require a visible
  opt-in under the documented safe subset, and the compiler identifies which condition must hold.
- Related: language.design.055, language.design.067, compiler.safety.007, compiler.safety.034,
  compiler.safety.039.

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

### compiler.safety.036 — Classify guards on target-neutral typed functions

- Evidence: `--guard-report` and `--guard-sites` count emitted, located guards. Coverage still
  omits `.Bool`, `.Memory`, lifecycle poison, explicit assumptions/assertions, and unlocated guards.
  The earlier `std/core` census was dominated by value-borrow and overflow.
- Next: clear `CodeGenLoweringPayload::hasRuntimeSafety` from typed-function proofs using ranges,
  dominating tests, loop bounds and index-to-extent facts. Keep acceptance decisions on the typed
  function and name missing facts. Prioritize value-borrow, bounded table shifts and `offset <= count`
  relations; `crypto/rsa.swg` also needs a bound for `context.limbCount`.
- Done when: the reference defines proven, caller-checked and explicitly assumed sites; the
  report covers every guard class; and proofs remove guards across configurations and optimization
  levels without adding instructions to guard-free builds.
- Related: compiler.safety.008, compiler.safety.030, compiler.safety.034, compiler.safety.038

### compiler.safety.037 — Prove remaining value-argument borrows at the call

- Evidence: remaining shapes include struct literals, `try` and inline results, casts, and by-value
  receivers. A string/slice header copy can outlive freed backing storage; decide whether those
  headers belong in the `.ValueBorrow` contract using `value_borrow_edges.swg`.
- Next: intersect callee and later argument writes with the borrowed bytes. Add an explicit
  disjointness annotation for cases beyond inference, checked in guarded configurations, with
  zero optimized-build cost. Require the caller to state facts that inference cannot establish.
  Start by reproducing the DevMode `image.heif.444.swg:14` failure. The decoder drop wrote 3,168,816
  bytes and overlapped a registered 16-byte allocator borrow from `Core.Memory.realloc`. Check
  whether the entry survives return or a lane join before the wrapper poisons storage.
- Done when: classified arguments follow a documented stability rule in every configuration
  and the optimized path avoids the borrow registry for proven or annotated sites.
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

### compiler.safety.042 — An element read by a loop survives its removal from the collection

- Evidence: Swag Scope moved a viewer choice to the front of its array with this code, and the
  compiler said nothing. `let` keeps the loop variable's view of the element, `removeAtOrdered`
  destroys that element and shifts the next one into its slot, and `insertAt` reads the slot:

  ```swag
  for choice, index in deref list where choice.key == "hex"
  {
      let bytes = choice
      list.removeAtOrdered(index)
      list.insertAt(0, bytes)
      return
  }
  ```

  On `text, hex, image` it yields `image, text, image` in `release` and in `devmode`: `hex` is lost
  without any report. On the last element it reads a destroyed string, which only the `devmode`
  poison exposed. `let bytes = list[1]` copies the element and gives the right order.
- The binding is a view: for a structure that owns a `String`, writing `list[1].key` shows through
  both `choice` and `let seen = choice`, and `var seen = choice` behaves the same. After
  `list.reserve(4096)`, `seen` still reads the released buffer. A plain structure of five `u64` was
  copied instead, so the hazard depends on the element type.
- Impact: silent wrong data, or a use after drop, in a program with no pointer in sight.
- Two gaps meet here. Replacing `removeAtOrdered` with `reserve(4096)` compiles too, although the
  array moves and the reference rejects a view read after such a change: the element a loop binds is
  not tracked as a view of the collection. And a method is summarized as invalidating views only
  when it hands what its receiver owns to the allocator, while `removeAtOrdered` drops and shifts
  elements in place.
- Next: give the loop variable, and a `let` bound to it, the borrow of the visited collection. Then
  summarize the methods that drop or overwrite owned elements in place (`removeAt`,
  `removeAtOrdered`, `removeBack`, `clear`, `insertAt`, `sort`). Count the new reports over `bin/`
  after each step. Leaving the loop right after the change stays legal when nothing reads the
  element again.
- Done when: neither form of the example compiles, the message suggests `#copy`, the correct loops of
  `bin/` still compile, and the reference states the rule beside the growing collections.
- Related: compiler.safety.037, compiler.safety.038.

### compiler.safety.043 — A reference to a field of a temporary outlives the temporary undiagnosed

- Evidence: the borrow rules say a view of a temporary is dead at the end of its statement
  ([013_004_borrowing.swg](../bin/reference/modules/language/src/013_004_borrowing.swg)), and
  `let whole = ref make()` is rejected by `sema_err_take_address_not_lvalue`. Selecting a field
  bypasses both. With `struct Outer { items: Array!{String}; }` and `func make()->Outer`,
  `let items = ref make().items` compiles without a diagnostic and `items.count` then reads zero
  instead of one. `let items = ref outers.back().items` followed by `items[0]` stops on an
  out-of-range index in `devmode` and on an access violation in `release`.
- Evidence: `make().items.toSlice()` bound to a local is also accepted. Its count is copied with
  the slice, so the stale storage only shows when an element is read.
- Impact: found in the Swag Scope file search, where `Array.back`, which returns a copy, was
  written for `backPtr`. The dropped copy released strings the original still used, and an
  unrelated Lens row title was overwritten. Nothing pointed at the faulty line.
- Evidence: in that module, `back()` was also accepted on an `Array` whose element is not copyable.
  A script with the same nesting is rejected by `sema_err_cannot_copy_owning`, as it should be.
  The condition that lets the module through is not known.
- Next: treat a field selected from a call result as part of the temporary when it is addressed,
  then report a stored view derived from it with a note naming the temporary. Suggest a named owner.
  Reduce the accepted owning copy from a module that imports Core before changing that check.
- Done when: the field reference and the slice above are rejected at compile time in every
  configuration, a view consumed inside the same statement stays legal, and an owning element
  cannot be copied through `Array.back` from a module or a script.
- Related: compiler.codegen.037.
