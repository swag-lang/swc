# Language Backlog

This backlog covers deliberate changes to Swag language semantics and syntax. Comparative
examples describe specific documented alternatives, not an exhaustive ranking of languages.
The compiler that implements it is `std/modules/compiler`.

Defects of the compiler belong in [std.compiler.md](std.compiler.md). Module API changes belong in the module backlog. [language.parallelism.md](language.parallelism.md)
owns native concurrency. The proof machinery belongs in [std.compiler.md](std.compiler.md) too;
propose language declarations where they can express facts that the compiler cannot infer.

### language.design.015 — `#[Swag.EnumFlags]` changes implicitly assigned member values

- Tags: #design #language
- Evidence: adding the attribute changes `A` from 0 to 1, `B` from 1 to 2, `C` from 2 to 4
  ([004_004_enum.swg](../reference/modules/language/src/004_004_enum.swg)).
  The attribute reads as a statement about how the values are *used*; it is in fact a statement
  about what the values *are*. On a serialized, persisted, or ABI-visible enum, adding it is a
  silent wire-format break, and the first member loses the zero that a flag set needs for "none".
- Evidence: the reference's own example asserts `MyFlags.A == 0b00000001` for an enum declared
  `{ A, B, C, D }`.
- Elsewhere: C# documents explicit powers-of-two member values alongside its `Flags` attribute
  ([C# enumeration types](https://learn.microsoft.com/en-us/dotnet/csharp/language-reference/builtin-types/enum)).
  The attribute itself does not assign those powers of two.
- Proposed contract: Flag sets already exist. Decide whether their semantic identity should be a dedicated
  declaration form rather than an attribute changing an ordinary enum's implicit values.
  Distinguish an empty set, individual flags and combinations; do not conflate flags with the
  closed mutually exclusive variants in language.design.055. Any new spelling must replace
  the old mechanism, not permanently duplicate it.
- Next: Compare the existing attributed declaration with a direct flags declaration on public
  and serialized types. Specify zero, automatic bit allocation, combined constants, masks and
  explicit ABI values. A source edit that changes representation must be visible in the schema
  or API review; choose whether stable representations require explicit values.
- Done when: the selected declaration and representation contract is documented and migrated, and
  tests cover empty sets, combinations, reflection, serialization and public numeric stability.

### language.design.022 — The cost of value-dependent float inference is unmeasured

- Tags: #optim #design #investigate #language
- Evidence: an unconstrained literal takes `f32` when the parsed value fits
  without further rounding, otherwise `f64`. The number-literals reference now states that rule
  and tests `1.5`, `0.1`, `16777216.0`, `16777217.0` and an explicitly rounded `f32`.
- Proposed contract: Choose one stable default width for unconstrained floating literals instead of using
  exact representability to choose f32 or f64. Prefer evaluating f64 as the default candidate;
  contextual f32 and explicit suffixes remain supported. This is a type-default change, not a
  claim that decimal fractions can all be represented exactly.
- Next: Compare the resulting types, overloads, storage and arithmetic for 1.5, 0.1, 16777216.0
  and 16777217.0 under a fixed default. Measure numeric kernels and serialized/public fields;
  migrate intentional f32 data explicitly and define rounding at contextual conversion.
- Done when: the default no longer depends on the literal's exact representability, its cost and
  migration are recorded, and contextual/suffixed/defaulted literals have executable rules.

### language.design.027 — Loop index types follow different count, range, and collection rules

- Tags: #design #language
- Evidence: a literal count is unsigned, while a count held by a variable and a range keep the type of
  their expression: `for i in 3` gives `u32`, `for i in 0 to 2` gives `s32`, and `for i in n` with
  an `s64` gives `s64`. The index of a collection is ordinarily `u64`, but an enum-indexed array supplies
  its enum index type. Custom `opVisit` code defines its own bindings. The source is
  [loop.swg](../std/modules/compiler/src/semantic/loop.swg).
- Evidence: these are examples rather than fixed per-form types. Existing
  [for.swg](../tests/sema/flow/for.swg) checks a runtime `s32` count, and
  [for_elements.swg](../tests/sema/flow/for_elements.swg) checks enum-indexed arrays.
  The reference explains the count/range distinction and includes executable assertions for it.
- Elsewhere: Go array/slice indices are `int`, while integer-range values take the integer
  expression's type when it has one ([Go range clauses](https://go.dev/ref/spec#For_range)).
  Thus Go also distinguishes collection and integer iteration; the old uniformity claim was false.
- Next: measure whether the existing count/range rules cause real migration or arithmetic
  problems before proposing a common type. Include typed counts, large constants, enum-indexed
  arrays, and custom iterators rather than extrapolating from three small literals.
- Done when: a measured policy decision retains or changes these rules and compiler and
  reference tests cover each selected boundary.

### language.design.029 — Make payload buffer nullability match the runtime contract

- Tags: #design #safety #language #compiler
- Evidence: `.buffer` carries the `maybe` of its value, whether that is a text, an `any` or an interface
  ([expression.swg](../std/modules/compiler/src/semantic/expression.swg), `bufferOf`).
  `Swag.makeAny` of a `maybe` pointer gives a `maybe const any`, so its buffer is `maybe` too. An interface
  whose `obj` was never set is the case left: its type does not say it, and its buffer is null.
  `encoder.swg` and `decoder.swg` test the raw `itf.obj` field because `.buffer` cannot ask. A raw
  inventory finds about 4,000 `.buffer` occurrences in the Swag workspaces. That is an upper bound, because receiver
  types are not yet classified.
- Elsewhere: Rust represents an optional borrowed reference with `Option<&T>`
  ([Rust Option](https://doc.rust-lang.org/std/option/)).
- Next: decide whether a non-null interface promises an object, or whether its payload pointer is always
  `maybe`. Classify the inventory by receiver type before estimating the migration.
- Done when: `.buffer` uses are classified by receiver type, the payload-pointer nullability
  contract is documented, and the resulting migration plus compiler and module tests agree.

### language.design.045 — A scalar `is/as` binding reads like a value but binds a pointer

- Tags: #design #language
- Evidence: the language reference writes `if value is s32 as number where deref number > 0 do`
  ([005_001_if.swg](../reference/modules/language/src/005_001_if.swg)). The name `number`
  suggests an `s32`, yet the binding has pointer type and needs `[]` even for a comparison.
- Elsewhere: Rust identifier patterns copy or move a matched value by default; `ref` requests a
  borrow explicitly ([Rust patterns](https://doc.rust-lang.org/reference/patterns.html#identifier-patterns)).
- Next: decide whether scalar `is/as` bindings should copy the value while aggregate bindings
  keep borrowing, and how a caller requests a mutable view. Check `where` guards, `const any`
  sources, and pointer-valued payloads before choosing syntax.
- Done when: the binding type and mutation rules are explicit in the reference and JIT/native tests,
  and the example can compare a scalar without an unexplained dereference.

### language.design.048 — Flag side effects inside a disabled-by-configuration assertion

- Tags: #feature #design #safety #language #compiler #tooling
- Evidence: release disables `.Assert` outside `swc test`, so an assertion's argument is not
  evaluated there. `Swag.assert(re.match(deref l))` in `examples/modules/aoc2017` silently
  skipped its regex in release (fixed in f995a79ae), and nothing diagnosed the dependence on
  the argument's effect.
- Proposed contract: diagnose an assertion argument that calls a non-`const` method, assigns,
  or otherwise writes observable state. Reject provable observable effects, including writes through aliases and transitive
  callees. Treat a non-const receiver as a lead for effect analysis rather than proof of a write.
- Next: add an `errors/sema` case for a call with an observable effect inside `Swag.assert`, measure how many
  existing assertions in the Swag workspaces the rule would flag, and pick the severity from that count.
- Done when: a call with proven observable effects in an assertion operand is rejected and the workspaces
  is clean.

### language.design.049 — Start new projects with guards and test the shipped configuration

- Tags: #design #test #safety #language #build #tooling
- Evidence: `release-safe` already enables runtime guards with release optimization. A
  `release` test enables `.Assert` by default even though a `release` program normally
  disables it. The assertions change with the command
  ([sourceprogram.swg](../std/modules/compiler/src/driver/sourceprogram.swg), `asserts`).
- Next: make `release-safe` the default for new script and module starters. Add a native
  delivery check that can run targeted tests with the actual shipped safety and optimization
  settings, including assertion elision when the application ships that way. Keep test verdicts
  on `Swag.require` and `Swag.check` and report the effective artifact settings.
- Done when: a new project starts guarded, the delivery check detects regressions hidden by
  a guard present only in tests, and explicit preset choices retain their defined behavior.
- Related: language.design.048, std.compiler.069.

### language.design.050 — Require a qualifier when a leading dot can rebind

- Tags: #design #language #compiler
- Evidence: the [leading-dot rules](../reference/modules/language/src/011_005_leading_dot.swg)
  combine the contextually expected type, the innermost `with` target and the receiver. Two
  different members can share the spelling and the type, so an edit can change the binding
  without breaking type checking.
- Next: detect competing bindings on source in the Swag workspaces. Keep type-directed shorthand in
  unambiguous positions. Diagnose collisions with both targets and their explicit qualifications,
  then migrate existing calls without changing which member they select.
- Done when: a newly competing receiver, `with` target or contextual type asks for a qualifier
  instead of silently rebinding an existing access.
- Related: std.compiler.054, std.compiler.056.

### language.design.052 — Choose a consistent half-open convention for collection APIs

- Tags: #design #api #language
- Evidence: `opSlice` of `Array` and `String` receives an included upper endpoint, so `items[until 0]` and
  `items[items.count to]` have no valid form. Release returns an empty slice and devmode panics. Seen
  in the selected text of an edit box, in the worksheet reader of Swag Scope and twice in its sound markers
  (`paintMarks`, `loopLine`), and in the DTS-HD downmix of Audio.
- Next: classify collection slices and index loops in the Swag workspaces by whether their upper endpoint
  is a bound/count or an included index. Prefer `until` for the first and migrate coherent
  API families and examples. Pass an exclusive end to custom `opSlice` so empty slices can be
  expressed. Check for overflow before converting an inclusive maximum endpoint.
- Done when: the convention is documented and applied across collections, with empty, adjacent,
  inverted and maximum-endpoint cases covered using existing syntax.

### language.design.053 — Make units checkable at standard-library boundaries

- Tags: #design #safety #api #language
- Evidence: [string count and indexing](../reference/modules/language/src/003_003_string.swg)
  use bytes, while [UTF-8 operations](../std/modules/core/src/text/utf8.swg) also use rune
  indices. Equal integer types allow those units to be swapped. Similar pairs appear in time
  and geometry APIs.
- Next: start with byte offsets and rune indices. Use existing `Swag.Strict` aliases or
  domain types at public boundaries where interchanging the values would be a bug. Use
  unit-specific names and the existing types such as `Time.Duration` where they already fit.
  Migrate real callers and provide explicit conversions at mixed-unit boundaries.
- Done when: passing a rune index to a byte-offset operation is diagnosed and common callers
  can obtain and combine the right quantities without generic casts.
- Related: language.design.052.

### language.design.054 — Produce values directly from a switch

- Tags: #feature #design #language
- Evidence: the [switch reference](../reference/modules/language/src/005_005_switch.swg)
  and the [parser](../std/modules/compiler/src/syntax/parser.swg) expose a statement, and no
  switch expression. Ternaries and expression-bodied functions already produce values, so
  this request is specifically for multi-arm selection, not expression-oriented code in general.
- Proposed contract: evaluate the subject once, select one arm using the existing case/pattern
  rules, and use that arm's value as the result. Conceptually, `let label = switch kind { ... }`
  should replace an auxiliary mutable local assigned in every arm; this is illustrative proposed
  syntax, not accepted Swag. Every reachable path must yield a compatible value or exit.
  An unselected arm must not run effects, transfer ownership, allocate, or drop its payload.
- Decisions: choose how a multi-statement arm yields its value; keep return as a return from the
  enclosing function. Define contextual typing, non-returning arms, failure propagation and
  whether the result borrows or owns. Reject fallthrough in a value-producing switch unless a
  precise single-result rule is justified. Do not require tagged unions for the first version.
- Elsewhere: Rust [match expressions](https://doc.rust-lang.org/reference/expressions/match-expr.html)
  select an arm value and combine arm types. This is a comparison for value selection, not a
  requirement to import all Rust patterns or coercion rules.
- Next: prototype enum-to-string selection, an owning String factory and a borrowed pointer
  result using existing cases. Verify side-effect counters, a failing arm, a non-returning arm,
  and source lifetime before migrating real helpers. Reuse the statement switch coverage rules
  and the terminal failure contract of `expect` for non-returning arms.
- Done when: a local initializer and a function return can use a total multi-arm expression
  without a mutable relay; JIT/native tests cover type inference, evaluation order, cleanup and
  borrowed-result escapes, and the formatter/reference/editor agree on the chosen syntax.
- Related: language.design.055.

### language.design.055 — Describe a tagged union's tag in reflection

- Tags: #feature #design #language
- Evidence: tagged unions ship ([004_006_union.swg](../reference/modules/language/src/004_006_union.swg)):
  `union(Kind)` and `union Name(Kind)` with case-labelled members, `.Case`/`.Case{...}`
  construction, `switch`, `is`, `Swag.kindOf`, flow proofs and the postfix `!`, and lifecycle and
  equality dispatched on the tag. `EditBox`, `Pixel.Command` and `TrueType.OutlineCommand` use
  them. Reflection does not know them: `TypeInfoStruct` lists the members at their payload offset
  and says nothing about the tag, so a reflection-driven serializer writes every member and cannot
  restore which one is active.
- Consequence: `Scc.MetadataValue` stays a wide struct, because the SCC header is TagBin-encoded
  through reflection ([scc.swg](../std/modules/core/src/filesystem/scc.swg)).
- Proposed contract: a tagged union's type info publishes its tag type and, for each member, the
  tag values that select it. TagBin writes the tag and only the active member, and refuses on
  decode a tag that no value of the tag type names.
- Decisions: where the case sets live in `TypeInfoStruct` and in the type table of the compiler, and how the runtime
  cache identity moves with that layout; whether TagBin's wire format grows a tagged-union record
  or writes the tag as an ordinary enum field. Separately, whether `?.` should also skip a payload
  access when another case is active; `if u is .Case` covers that need today.
- Next: add the tag type and per-member case sets to `TypeInfoStruct`, then teach the TagBin
  encoder and decoder to write the tag and the active member, and migrate `Scc.MetadataValue`.
- Done when: a tagged union round-trips through TagBin with only its active member, a forged tag
  is rejected on decode, and `Scc.MetadataValue` is a tagged union.
- Related: std.gui.pdf.043, std.core.036.

### language.design.057 — Move a non-defaultable owner without resetting its consumed source

- Tags: #feature #design #safety #language
- Evidence: safe definite initialization and non-defaultable fields already exist. The remaining
  obstacle is [sema_err_nonull_move_source_no_default.swg](../tests/errors/sema/sema_err_nonull_move_source_no_default.swg):
  an owner with opDrop and a required non-null field rejects assignment, initialization and call
  transfers with #move, plus #fwd, because the source cannot be reset. The
  [copy/move reference](../reference/modules/language/src/006_009_custom_copy_and_move.swg)
  documents this contract. A dummy default weakens the type's invariant just to make it movable.
- Evidence: a move-return from a non-defaultable field copied ownership into the result without
  resetting the field, so JIT and native runs both counted two drops. Move-returns from fields,
  indexed elements, pointees and globals now require a moved-from default, as moves through
  `#move` parameters do. Lowering also rejects the move when a closure or defer still observes
  storage that cannot be reset. A whole local with no observer transfers its only drop to the
  result.
- Proposed contract: a consuming move transfers ownership and leaves the source uninitialized,
  unavailable to reads or drop until assigned a complete replacement. It does not construct a
  new empty owner behind the caller's back. Use the existing definite-initialization and borrow
  machinery to describe that state. Keep an explicit replace/take operation when a caller really
  needs the source immediately reset to a chosen valid value.
- Decisions: start with whole locals. Specify branch merges, deferred/captured observations,
  aliases, failure after a completed transfer, and exactly-once destruction. Moving a field or
  array element is a separate capability: either track partially consumed storage or reject it
  until whole-value restoration is proven. opPostMove invariant repair is distinct from source
  reinitialization and must not be lost by changing the latter.
- Elsewhere: Rust's [moved values](https://doc.rust-lang.org/reference/expressions.html#moved-and-copied-types)
  leave the source location logically uninitialized. The comparison concerns the consumed state;
  it does not prescribe changing Swag's borrowed by-value parameters into consuming ones.
- Next: use the existing rejection fixture as the design witness and define the exact new
  accepted/rejected cases before changing it. Prototype whole-local transfers with a required
  non-null field and a counted resource; cover reinitialization, a conditional move, deferred
  observations, a throwing later operand and outstanding borrows in JIT and native execution.
- Done when: a valid non-defaultable owner can be transferred without a dummy default,
  consumed storage cannot be read/dropped twice, and failures/branch merges preserve ownership.
- Related: language.design.058 owns implicit copies at consuming boundaries. `expect` already
  accepts non-defaultable results; this entry concerns resetting consumed sources.

### language.design.058 — Make nontrivial copies explicit at owning call boundaries

- Tags: #design #language
- Evidence: an unmarked copyable argument to a consuming `#move` parameter silently invokes
  `opPostCopy` on a temporary. The Vector3 reference case distinguishes the extra copy by value.
- Next: decide where `#copy` must be explicit or transfer is the default across consuming
  arguments, assignments and initialization. Use String, Array and a copy-counting fixture,
  including callbacks, interfaces and deferred observations. Measure the migration of the workspaces.
- Done when: nontrivial duplication and intentional transfer are apparent at owning boundaries,
  while ordinary borrowed struct calls keep their existing construction and allocation behavior.

### language.design.059 — Declare recoverable error categories in public APIs

- Tags: #feature #design #robustness #api #language
- Evidence: `fail` exposes fallibility and the `as e` binding of [`catch`](../reference/modules/language/src/013_001_error_management.swg)
  exposes a borrowed `any`. A caller handling only a missing file must otherwise learn which
  payloads can occur outside the signature.
- Next: prototype declared error categories with file reading and parsing. Use existing
  `fail` and `try` propagation, with an explicit open case for dynamic or foreign error
  sources. Check propagation into declared contracts and coverage for handlers that claim
  to handle the entire closed set.
- Done when: consumers can recover from absence, propagate access errors and distinguish
  invalid input without guessing payloads or treating every error as the same outcome.
- Related: language.design.055, std.compiler.069.

### language.design.060 — Mixins resolve their body in the caller's scope

- Tags: #design #language
- Evidence: a mixin body names variables that do not exist where it is written and are expected
  to exist wherever it is called
  ([015_001_mixins.swg](../reference/modules/language/src/015_001_mixins.swg)).
  That is expansion-time lookup in the caller, in a language whose macros went to the trouble of being hygienic
  ([015_002_macros.swg](../reference/modules/language/src/015_002_macros.swg)).
  Free identifiers in a mixin cannot be fully resolved at its declaration, a typo in it is reported once per call site, and
  renaming a local in a *caller* can break a mixin declared in another file.
- Evidence: `#[Swag.Mixin] func myMixin() { a += 1 }` compiles with no `a` in sight and resolves to
  whatever `a` the call site has.
- Elsewhere: Rust macros have mixed-site hygiene: local variables and labels resolve at the definition
  site, while other symbols resolve at the invocation site
  ([Rust macro hygiene](https://doc.rust-lang.org/reference/macros-by-example.html#hygiene)).
  Hygiene is not a blanket claim that every identifier resolves in one scope.
- Proposed contract: Resolve ordinary metaprogram names lexically and require explicit parameters or
  declared captures for caller-owned state. Macros already have hygiene and #code parameters;
  the gap is mixin free-name lookup. Reuse that existing machinery instead of introducing a
  third expansion system. Declared intentional capture must remain distinguishable from a typo.
- Evidence: a mixin also gives names and control flow to its caller: after `setup()`, a local of the mixin
  is visible, and a `break` in `stop()` leaves the loop of the caller, while both read as plain calls.
- Next: Classify free-name mixins and rewrite representative cases with current parameters and
  block bindings. Specify any capture capability those cannot express. Test helper imports,
  shadowing and caller-local renames, and diagnose undeclared free names at the definition.
- Done when: a mixin cannot silently depend on an unrelated caller identifier, intentional captures
  are declared, and definition/call-site diagnostics preserve useful expansion provenance.
- Related: `#uniq0`..`#uniq9` exist precisely to work around the collisions this creates, and there
  are exactly ten of them.

### language.design.061 — A macro can redefine `break` and `continue` inside the block the caller wrote

- Tags: #design #language
- Evidence: `#inject(what, break = break to Outer, continue = break)` rewrites the meaning of
  two keywords in code the caller wrote and can see
  ([015_002_macros.swg](../reference/modules/language/src/015_002_macros.swg)).
  The caller's `break` is not shadowed or wrapped — it is replaced, with nothing at the call site
  indicating that the block's control flow is under someone else's control.
- Evidence: the reference's `repeatSquare` remaps `continue` to `break`, so a `continue` written in
  the user block exits the inner loop instead of continuing it — `continue` becomes an exit from that generated inner loop.
- Elsewhere: Rust macros can transcribe token trees and parsed blocks into surrounding control flow
  ([Rust macros](https://doc.rust-lang.org/reference/macros-by-example.html)). A captured bare
  `break` is not guaranteed to target a loop outside the expansion. Swag separately exposes explicit
  break/continue remapping through `#inject`.
- Proposed contract: Keep ordinary loop break/continue/return targets lexical. A general code-block API
  that deliberately intercepts control flow must expose that effect at its boundary. Existing
  opVisit relies on remapping; it cannot simply be prohibited before an alternative protocol
  has preserved its behavior. That provider protocol is owned by language.design.062.
- Next: Specify explicit control-flow capabilities for arbitrary #code blocks and classify current
  remaps as loop implementation or intentional interception. Coordinate the former with
  language.design.062; test nested loops, labeled exits, early return, fail and defer for both.
- Done when: callers can identify any nonlexical control-flow interception, ordinary iteration needs
  no hand-authored remapping, and regression tests observe the exact exit and cleanup targets.

### language.design.062 — Make custom iteration independent of manual control-flow injection

- Tags: #feature #design #language
- Evidence: [Array.opVisit](../std/modules/core/src/collections/array.swg) is a macro with
  #code bindings and pointer stepping specifically arranged to preserve continue. The
  [list visitor](../std/modules/core/src/collections/list.swg) supplies #scope labels and
  explicit break/continue remapping. These are provider implementation costs, not missing
  consumer features: for value/index, for &value, where, reversed() and pairs() already exist.
- Proposed contract: define a checked iteration provider whose step/visit operation supplies
  elements while the compiler owns ordinary loop control flow. Compare a pull cursor with a
  compiler-recognized visitor; neither alternative should require a user-defined macro to
  reinterpret the loop body's keywords. Preserve borrowed struct elements and explicit mutable
  iteration rather than copying elements to make a protocol easier to implement.
- Decisions: distinguish a yielded borrow valid until the next step from one valid for the
  collection's lifetime; define exhaustion, early exit, failure, source mutation and invalidation.
  Prove composition on one reversed traversal and one lazy filter/map view, without adding new
  filtering syntax or claiming all collection adapters are missing. Allocation-free means the
  adapter adds no allocation; the callback may still allocate deliberately.
- Elsewhere: Rust's [Iterator](https://doc.rust-lang.org/std/iter/trait.Iterator.html) has a next
  operation and composes adapters around it. Its ordinary Item contract is not by itself a
  complete model for a value borrowing the cursor until its next mutation; settle that boundary
  explicitly for Swag instead of assuming a direct transcription is sufficient.
- Next: implement equivalent experimental providers for Array, List and a fallible decoder.
  Compare inlining, allocations and generated loops with opVisit. Test nested break/continue,
  enclosing-function return, defer, failure and source invalidation before choosing a replacement.
- Done when: a custom collection needs no manual loop-keyword remapping, the existing
  consumer loop forms still behave correctly, and owning/borrowed/fallible providers have a
  tested lifetime and cost contract with a migration path for opVisit.
- Related: language.design.061; std.compiler.047.

### language.design.067 — A function cannot state what its arguments must satisfy

- Tags: #feature #design #safety #language
- Evidence: [`where`](../reference/modules/language/src/009_003_where_constraints.swg)
  constrains generic parameters at compile time. A requirement on a runtime value — an index below
  a count, a nonzero divisor, a non-negative `Swag.sqrt` argument, a finite float — is an
  assertion or a `.BoundCheck`/`.Math`/`.NaN` guard inside the callee, where the caller's
  knowledge is lost. A struct cannot state a relation between its fields either.
- Proposed contract: a value precondition on a function and an invariant on a struct, written as
  ordinary boolean expressions. A precondition is discharged at each call site by the existing
  range and flow proofs; an unproven one is the caller's obligation (std.compiler.046), so
  the test is written where the value is known. An invariant is assumed on entry to a method and
  owed at every public exit. A block that performs raw operations can state the same way what
  it restores (std.compiler.046).
- Decisions: the spelling (extending `where` to values, or a separate clause); whether a
  postcondition is in scope; what an unproven precondition costs in a build that has guards on.
  Because the compiler can execute Swag, decide whether it should also try a contract on small
  or boundary inputs at compile time to refute it, as a diagnostic and never as a proof.
- Next: prototype preconditions only, on `Core.Array` indexing and slicing, integer division and
  the math intrinsics with a domain. Measure how many call sites in `std` prove them with the
  current range analysis before adding any new proof power.
- Done when: a bound, divisor or domain requirement is declared once on the callee, proven or
  owed at the caller, and the corresponding guard inside the callee is gone.
- Related: std.compiler.046, std.compiler.050, language.design.072.

### language.design.068 — A type cannot state the order its operations must be called in

- Tags: #feature #design #safety #language
- Evidence: definite initialization already tracks two states of one variable through branches,
  loops and calls, with no annotation. Protocols with more states — open before read, begin
  before draw, end exactly once, no use after close — are documentation and runtime assertions.
- Proposed contract: a struct declares a small set of named states, and a method declares the
  state it requires and the state it leaves. The compiler tracks the state of each local owner
  with the definite-initialization flow, on the same variable: no phantom generic parameter and
  no rebinding. A value whose state is not statically known (a field, an element, an escaped
  pointer) falls back to a checked query.
- Next: pick two shipped protocols with real misuse potential (a file or socket handle, a
  begin/end painter or builder) and write the declarations by hand as comments to fix the
  vocabulary. Specify branch merges, failure paths (`try` leaving a call half-done), `defer`,
  and what a method taking the value by pointer may assume.
- Done when: calling an operation in the wrong state on a local owner is a compile error naming
  the state it has and the state required, with regressions for merges and failure paths.
- Related: language.design.057, language.design.069.

### language.design.069 — A value that must be finished can be silently dropped

- Tags: #feature #design #safety #language
- Evidence: `opDrop` gives a default ending to every owner, and the leak proof covers
  allocations. Nothing expresses that a default ending is wrong: a transaction that must be
  committed or rolled back, a task whose result must be joined, a lock guard, a native handle
  whose close can fail. `#[Swag.Discardable]` governs ignored return values, not ignored owners.
- Proposed contract: a type can be marked as requiring consumption. Every path must pass the
  value to a consuming parameter or return it; reaching the end of its scope otherwise is an
  error. This is linear rather than affine ownership, and it reuses the moved-source state of
  language.design.057.
- Decisions: the interaction with failure unwinding (a `throw` crossing a live must-consume
  value needs a declared fallback or is rejected), with containers, and with `defer`.
- Next: land language.design.057 for whole locals first. Then prototype the marker on a counted
  test resource and on `Swag.Task`, covering conditional consumption, loops and a throwing
  operand.
- Done when: forgetting to finish a marked value is a compile error on every path, including
  failure paths, and the allocation-leak proof is expressible as one instance of the rule.
- Related: language.design.057, language.design.068, language.parallelism.015.

### language.design.070 — Extend owning-pointer analysis to remaining release and chain cases

- Tags: #feature #safety #language #compiler
- Evidence: `#[Swag.Owns]` protects field-derived views, with release and read-after-release
  checked for frame-owned values. The summary still loses release/write order and misses
  `List.insertAfter`, where a new node joins through an unmarked link. A leak check based only
  on allocator-release summaries misclassified bootstrap-allocator cleanup.
- Next: summarize the parameter fields a function reads so a drop that omits an owning field
  can be diagnosed across allocator implementations. Track release/write order and owners behind
  pointers, and express the chain relationship of `insertAfter` results.
  For a temporary borrow stored through owned state such as `Deflate.state`, resolve
  deferred bodies and prove the last slot write clears it on every exit. Check intervening calls
  for copies or external observation and test a deferred write that reinstalls the borrow.
  Decide how explicit destroy-handler releases (`Theme.ownedImages`, viewer track/readers,
  and SVG work buffers) qualify once a module's functions have release summaries. Settle marker
  spelling, allocator identity, cursor treatment, and moving fields between owners.
- Done when: outstanding cases have focused release, double-release and escape coverage,
  owned chains behave as documented, and ordinary back-references stay silent.
- Related: language.parallelism.015, language.design.057, language.design.074.

### language.design.071 — What a function does besides returning is visible only to the analysis

- Tags: #feature #design #safety #api #language #compiler
- Evidence: summaries of what a function stores, frees and invalidates are inferred and drive the
  borrow rules; `#[Swag.BorrowSummary]` writes one by hand for a foreign declaration
  (std.compiler.044). They are not part of a public signature, so a new version of a module
  can start retaining a parameter and only its callers' diagnostics show it. Other effects that
  callers depend on — allocating, panicking, blocking, writing a global, calling foreign code,
  recursing — are not summarised at all.
- Proposed contract: effects stay inferred inside a module and are pinned at exported
  boundaries, so a changed effect is a detected compatibility change. A declaration can require
  the absence of one (no panic in `opDrop` and `defer` bodies, no allocation, no global write),
  checked against the inferred set of everything it calls.
- Next: extend the summary with three effects whose absence is most useful — may panic, may
  allocate, writes non-local storage — and report them through the query command for
  `std/modules/core` exports. Then decide which are worth pinning and how an indirect call
  or an interface method declares its bound.
- Done when: a function can require the absence of an effect and is rejected with the call chain
  that introduces it, and an exported function's effect change is reported against the
  previous build of its module.
- Related: std.compiler.044, std.compiler.049,
  language.parallelism.015, language.parallelism.016.

### language.design.072 — Integer arithmetic takes its operand type and guards the result

- Tags: #optim #design #safety #language #compiler
- Evidence: [Overflow Safety](../reference/modules/language/src/013_002_safety.swg) checks
  `.Overflow` at run time, with `#wrap` and promotion as the written alternatives. The sanity
  pass already carries value ranges.
- Proposed contract: the range of an arithmetic result is computed statically from its operand
  ranges, and the only place an obligation arises is where a value is stored into a type its
  range does not fit. That narrowing is proven, written (`#wrap`, `try cast`, a test), or owed
  (std.compiler.046). The storage types do not change; intermediate expressions stop
  overflowing by construction.
- Decisions: whether intermediates are evaluated in a wider machine type when the range needs
  it, and the cost of that in hot loops; how loop-carried accumulators, whose range is unbounded
  without an invariant, are handled.
- Next: measure first. Classify the `.Overflow` obligations of `std` into those a range
  computation already proves, those that become a narrowing at a store, and loop accumulators.
  Do not change expression typing before that split is known.
- Done when: an overflow obligation exists only at a narrowing store, and each one is proven,
  written or reported.
- Related: std.compiler.046, language.design.067, language.design.022.

### language.design.073 — Untrusted and secret data are typed like any other data

- Tags: #feature #design #security #safety #language
- Evidence: a length read from a file and a length computed by the program are both `u64`, and
  both reach `Swag.makeSlice`, an allocation size or an index the same way; the raw-operation
  inventory in std.compiler.046 shows how many such sinks exist. A key or passphrase in Swag
  Vault is a byte slice that can be logged, formatted, compared with an early-exit loop, or
  copied into storage that is never wiped.
- Proposed contract: two qualifiers tracked by the type checker and erased at code generation.
  Untrusted: produced by decoding external input, rejected at declared sinks until it passes a
  validating function. Secret: rejected by logging, formatting and ordinary comparison, copyable
  only into storage that is wiped on drop.
- Decisions: qualifier, `Swag.Strict` wrapper types, or attributes on parameters; where the
  sources and sinks are declared; how a secret-dependent branch is treated.
- Next: prototype with library wrapper types only, on one binary decoder under `std` and on
  Swag Vault's key handling, to learn how far existing strict aliases go before proposing a
  language qualifier.
- Done when: an unvalidated external length cannot reach an allocation size or a raw view, and
  a secret cannot reach a log or a format call, both as compile errors.
- Related: std.compiler.046, language.design.053.

### language.design.074 — An allocation's lifetime is unrelated to the scope that owns its allocator

- Tags: #feature #design #safety #memory #language
- Evidence: the allocator is carried by the context, and each allocation is released
  individually; use-after-free is proven per pointer and per path. Storage released all at once —
  a frame arena, a parse tree, a per-request pool — still gets the per-pointer treatment or
  none.
- Proposed contract: an allocation scope whose results are views of that scope. Everything
  allocated in it is borrowed from it under the existing escape rule and released when it ends,
  so no individual release exists to get wrong.
- Next: write a parse-and-discard workload both ways with the current allocators and check
  whether the escape rule already rejects a pointer leaving a block-local arena when the arena is
  an ordinary local owner. Specify syntax only for what that experiment cannot express.
- Done when: a pointer into a scoped arena cannot outlive the scope, with no annotation on the
  allocation sites, or the experiment shows the existing rules already give that.
- Related: language.design.070.

### language.design.075 — Preserve exhaustive matching when a public enum can grow

- Tags: #feature #design #api #language
- Evidence: a closed enum allows an exhaustive switch; `#[Swag.Incomplete]` permits unmatched
  values in both the defining module and its consumers. The semantic check has no declaration
  option that preserves exhaustive switches at the definition and requires a fallback only for
  callers. Public format and presentation enums such as `Pixel.ImageFrameKind` and
  `Gui.PageLabelStyle` expose this choice. [Rust provides this boundary through
  `#[non_exhaustive]`](https://doc.rust-lang.org/reference/attributes/type_system.html#the-non_exhaustive-attribute).
- Next: prototype an explicitly extensible public enum in a two-module test. Define how consumer
  switches receive a fallback obligation and preserve the declaration’s meaning through public
  API export, without widening the set of valid raw values.
- Done when: adding a case requires the defining module to cover it, unchanged consumers with
  an explicit fallback still compile, and serialization rejects invalid values under the same
  closed-enum rules as before.
- Related: language.design.015, language.design.054, std.compiler.067.

### language.design.076 — Give digit separators and literal suffixes distinct marks

- Tags: #design #language #compiler
- Evidence: `_` separates digits in `1_000` and starts a suffix in `10_u32`, so a lexer must look past
  it to know which one it reads. `skipDigits` in
  `std/modules/compiler/src/syntax/lexer.swg` compares the next characters with `f32` and `f64`,
  because both are also hexadecimal digits: `0x1_f32` has a suffix, while `0x1_f320` and `0x1_F32` are
  one number. User suffixes have no such exception. `10_deg` is an angle, but `0x10_deg` reports that
  `g` is not a hexadecimal digit, and a suffix made of the letters `a` to `f` would silently become
  part of the value.
- Evidence: the suffix is also known by the token before it, so blanks may separate them: `10 _u32` is
  one literal, while `_u32` alone is a name.
- Proposed contract: `'` separates digits, as in C++ (`1'000'000`, `0xFF'FF`, `1'000_u64`), and `_`
  after a literal always starts a suffix. The digits then end at the first character that is not one,
  in every base and without looking further. No character literal can directly follow a digit, so `'`
  is free there. The rule for characters and strings, such as `'a'_u8`, does not change.
  A suffix must touch its literal; one test of the lexer is the only source with a blank there.
- History: in earlier versions, `'` was the mark of suffixes and of generic arguments. Three roles for one mark
  led to `_` and `!{...}`, and `003_003_string.swg` now says that an apostrophe always delimits a
  character. The proposal gives it a second role again, but only between two digits, where the
  characters around it decide. The reference would have to say so.
- Alternatives: `'` for the suffix again (`10'u32`) keeps the usual `1_000`, but gives `'a''u8` for
  characters. In `.swg` and `.swgs` files, about 48400 literals have a suffix and 8300 numbers have a
  separator, so it also changes six times more code. Refusing a suffix after a hexadecimal number would
  need no new mark, but about 5200 numbers use one, mostly with integer types. Refusing only `f32` and
  `f64` there affects one test, and leaves the trap of the user suffixes.
- Next: decide between these forms. For the first one, accept both separators in the lexer, let
  `swc format` rewrite `_` to `'`, then report `_` between digits with a message that names the new form.
- Done when: the lexer neither looks past a `_` nor names a type to end a number, `0x10_deg` has the suffix
  `deg`, and the reference, the formatter and the editor grammars state the chosen form.

### language.design.077 — Give the dot of a number and the dot of a member distinct readings

- Tags: #design #language #compiler
- Evidence: the lexer takes a `.` after digits as the start of a fraction, whatever follows. `1.max(2)`
  reports that `max` is attached to a number, while `5.0.max` parses as a member access. A tool
  that receives incomplete text, such as `1..`, also loses the first dot to the number.
- Proposed contract: a `.` belongs to a number only when a digit follows it, so `1.` and `2.e3` are
  written `1.0` and `2.0e3`.
- Impact: no `.swg` or `.swgs` source writes a float that ends with its dot, apart from the test of
  `lex_err_leading_num_sep`.
- Next: reject `1.` and `2.e3` in the lexer with a message that shows the added zero, and measure
  whether anything outside the repository's tests depends on them.
- Done when: `1.max` reads as a member of `1`, and the lexer never takes a dot without a digit.
- Related: language.design.076.

### language.design.078 — Read an array type without scanning to its closing bracket

- Tags: #bug #design #language #compiler
- Evidence: `[N] s32` is a type and `[a, b]` is a value, so in an expression the parser searches for the
  closing `]`, then guesses from the next token of the same line (`isArrayType` in
  `std/modules/compiler/src/syntax/parser.swg`). The guess can be wrong: `[n] (4)` and `[n] * 3`
  report `expected a type here`, which hides the real error. The same tokens on two lines are a value,
  so a line break changes the kind of the expression. `[..] T`, `[*] T` and `[?] T` have no such doubt.
- Proposed contract: an expression that starts with `[` is always a value. A type at that place takes
  `#type`, as `#type [3] s32` already does. Places that only accept a type do not change.
- Evidence: an array literal cannot be indexed: after `let a = [10, 20][1]`, the parser reports
  `expected a type here` on the next line.
- Next: count the array types in expressions with the syntax tree, mostly in `#sizeof(...)`, casts and
  generic arguments, and list the ones where the grammar already expects a type and needs no mark.
- Done when: the parser knows what a `[` opens from the tokens before it, and `[n] (4)` reports what
  is wrong with it.

### language.design.079 — Give captures a delimiter that is not an operator

- Tags: #design #language #compiler
- Evidence: in `func|a, c = x | y|(z: s32)`, `|` opens the list, computes a value and closes the list.
  The parser decides that a `|` closes it by skipping the parentheses that follow and looking for
  `->`, `fail`, `=>` or `{` (`isCaptureEnd`). Captures with an initial value are common:
  about 1600 of the 4700 capture lists have one. `#code(a, b) { ... }` needs a similar scan to
  tell its names from an expression between parentheses.
- Proposed contract: `func[a, c = x | y](z: s32)`. Nothing else starts with `func[`, and `]` can only
  close it, so no scan is needed. Look for a form of `#code` with names that one token can tell too.
- Alternatives: keep `|` and ask for parentheses around a `|` operator inside the list. It costs almost
  nothing to migrate and is enough to remove the scan.
- Next: count the initial values that use `|`, then decide between the two forms.
- Done when: the parser never looks past the token that follows a capture list or a `#code`.

### language.design.080 — Let a line break mean the same thing before every operator

- Tags: #bug #design #language #compiler
- Evidence: a line that starts with a binary operator continues the previous one: `let x = 1`, then
  `- 2`, gives -1. A line that starts with `.` does not, because `.name` is also a member of the
  receiver. In a method, `let r = .f()` followed by a line `.f()` is then a second call on the
  receiver, not a chain. Only an unused result reports it, so a method without result, or
  `#[Swag.Discardable]`, gives no message. A chain on several lines needs its dot at the end of the line.
- Decisions: whether a statement may start with `.name`, or needs `me.name`; or else whether the
  compiler reports a line that starts with `.` below an expression that has such a member.
- Evidence: under `var i = 0`, a line `++i` is read `0 + +i` and reports that `i` is unknown.
- Next: count the statements that start with `.name` below a line that does not end its block. Then
  try the diagnostic alone, as it changes no valid source.
- Done when: the misread chain is either valid or reported in every case, and the chapter on statements
  states which tokens continue a line.
- Related: language.design.050.

### language.design.081 — Accept a blank before the colon of a named argument

- Tags: #design #language #compiler #tooling
- Evidence: `f(a: 1)` and `f(a:1)` name an argument, but `f(a :1)` and `f(a : 1)` report a missing comma,
  because the parser checks that the name touches the colon. Declarations have no such rule. The
  conditional operator does not need it: at the start of an argument, a name followed by `:` cannot be
  one of its parts, since its `?` always comes first.
- Proposed contract: a name followed by `:` at the start of an argument names it, whatever the blanks.
- Next: remove the check in the parser and let `swc format` write the usual form.
- Done when: the two spellings give the same tree, with tests that include `f(c ? a : b, b: 2)`.

### language.design.085 — Decide whether a declaration and a lent name of one scope clash

- Tags: #design #language #compiler
- Evidence: a scope keeps what it declares over what a `using` lends it, without a report. A module
  declares `Barrier` while its files write `using Swag`, which lends another one, and `Barrier` is the
  declared one. About 240 pairs of a source and a name of the workspaces do this, mostly types that a
  module shares with `Swag`, `Gui`, `Pixel`, or a sibling codec namespace. A lent name that would win
  over a declaration is already an error.
- Proposed contract: keep "declared comes first" in one scope, which a reader can tell without the
  lent scope, unless a case shows that it surprises.
- Next: decide between that rule and an error, which needs a qualifier at those uses.
- Done when: the rule is decided, and the reference keeps stating it.
- Related: language.design.086, std.compiler.056.

### language.design.086 — Keep a `using` to the file that writes it

- Tags: #design #language #compiler
- Evidence: with `using N` in `a.swg`, `b.swg` of the same module reads the members of `N` without any
  qualifier (`isLentTo` in [using.swg](../std/modules/compiler/src/semantic/using.swg)). The names of one
  file then depend on the headers of all the others, which also prevents checking a file alone.
- Proposed contract: a `using` lends its names to its file. A module-wide one, if it stays, is declared in
  one place that a reader knows, such as `module.swg`.
- Next: make it file-local, build the workspaces and count the files that need a `using` of their own.
- Done when: the two-file program is refused and the workspaces compile.

### language.design.088 — A `#run` value that writes a global depends on the file names

- Tags: #bug #design #language #compiler
- Evidence: with `const A = #run bump()` in `a.swg` and `const B = #run bump2()` in `b.swg`, both writing the
  global `G`, the values of `A`, `B` and `G` follow the names of the files. The check of the `#run` blocks
  (`checkSharedRuns` in [buildrun.swg](../std/modules/compiler/src/semantic/compiletime/buildrun.swg)) does not see them:
  they are evaluated when their value is first needed, and write through `keepWrites`.
- Proposed contract: a `#run` value cannot change a global that another file uses, or cannot change one at all.
- Next: count the `#run` values of the workspaces that change a global, then choose.
- Done when: renaming a source cannot change what a `#run` value returns or leaves in a global.

### language.design.089 — Check the code that nothing instantiates or selects

- Tags: #bug #feature #design #language #compiler
- Evidence: `func never!{T}(x: T) { x.doesNotExist(); totallyUnknown = 3 }` passes `swc test`, as do an
  unused macro or mixin with an unknown name, and `#static if false` around one. A wrong generic is only
  reported when a user of it compiles.
- Proposed contract: names and types that do not depend on a generic parameter are checked at the
  definition. Then check the rest against the `where` constraints.
- Next: resolve the independent names of generic bodies and count the reports in the workspaces.
- Done when: the generic above is reported without any instantiation.

### language.design.090 — The value of a `"""` string depends on the column of its quotes

- Tags: #design #language
- Evidence: the same two lines give two values after `const a = """x` and after `const abcdefgh = """x`,
  because the indentation removed is that of the opening quotes. Renaming a constant changes its data. A
  literal whose quotes end their line also keeps a first and a last newline.
- Proposed contract: the opening `"""` ends its line, the indentation of the closing one is removed, and
  the first and last newlines are not part of the value.
- Next: count the literals whose value the new rule changes, then let `swc format` rewrite them.
- Done when: moving or renaming the start of a literal cannot change its value.

### language.design.091 — A bare name in braces fills a field by its name, not by its place

- Tags: #design #language
- Evidence: with `Vec2 { x, y: s32 }` and locals `x` and `y`, `Vec2{y, x}` is not a swap: `y` goes to the
  field `y`. `Vec2{y + 0, x + 0}` swaps. `{5, a}` for `P { a, b }` reports that `a` is set twice. The
  reference documents the rule
  ([006_001_declaration.swg](../reference/modules/language/src/006_001_declaration.swg)).
- Proposed contract: a value in braces is named or placed by what is written. A shorthand has its own mark,
  or a bare name that matches another field than its place is an error.
- Next: report the initializers whose meaning differs between the two readings, and count them.
- Done when: `Vec2{y, x}` swaps or is refused.

### language.design.092 — Let `{` after a condition or a return type always open the body

- Tags: #design #language
- Evidence: `func f()->P{ return {1} }` and `if x{` read `{` as an initializer because it touches the name,
  then report `keyword 'return' does not belong here` or a missing block. With a blank, both are valid.
  `atGluedInitializer` is in [parser.swg](../std/modules/compiler/src/syntax/parser.swg).
- Proposed contract: in a return type and in the header of `if`, `while`, `for` and `switch`, `{` opens the
  body. An initializer there takes parentheses.
- Next: apply the rule in the two places and build the workspaces.
- Done when: the two spellings give the same tree.

### language.design.093 — A `?` that touches a name is read as the retired nullable suffix

- Tags: #bug #design #language
- Evidence: `let x = c? 1 : 2` reports that a nullable type is written with `maybe`, while `f()? 1 : 2` and
  `n > 2? 1 : 2` compile. `c ?.A : .B` is read as an optional access, because `?.` is one token.
- Proposed contract: an expression never looks for the old `T?` form, which stays reported in a type.
- Next: remove the recovery from expressions and decide how `? .A` is told from `?.`.
- Done when: the three conditions compile alike.

### language.design.094 — Remove the precedence traps of `not`, `orelse` and comparisons

- Tags: #design #doc #safety #language
- Evidence: `not n == 0` is `(not n) == 0`, `a is not s32` does not exist, `m?.n orelse 0 > 5` is
  `orelse (0 > 5)`, `a == b == c` chains on booleans, and `1 << a + 1` is `1 << (a + 1)`.
- Evidence: the table of the reference shows `ref` as a level where `&` belongs, and leaves `is` out
  ([003_006_operators.swg](../reference/modules/language/src/003_006_operators.swg)).
- Proposed contract: `not` binds looser than a comparison, `orelse` tighter, comparisons do not chain,
  `is not` exists, and mixing shifts or bit operators with arithmetic takes parentheses.
- Next: fix the table now. Then report each mixed form and count it in the workspaces before changing what
  any expression means.
- Done when: the table matches the parser, and no expression above has a meaning a reader can mistake.

### language.design.095 — Separate the items of every list by the same rule

- Tags: #design #language
- Evidence: a struct takes `,`, `;` or a line break, an enum refuses `;`, an interface refuses `,`, and
  arguments need `,`. A trailing comma is accepted in calls and literals but not in the parameters of a
  declaration nor in `[2,] s32`.
- Evidence: a field list `x: s32,` followed by `const`, `using`, `public` or `#[...]` on the next line
  reports `expected an identifier`, because a comma also continues a group `a: T = v, c: U`.
- Proposed contract: declarations are separated by a line break or `,`, values by `,` with a trailing one
  accepted everywhere, `;` stays only in the C form of `for`, and one declaration has one type.
- Next: count the groups with two types and the `;` of the workspaces.
- Done when: one table of the reference states the rule and every list follows it.

### language.design.096 — Keep one spelling per declaration and per loop

- Tags: #refactor #design #language
- Evidence: `public global var` and `global public var` compile, as do `#[A, B]` and `#[A] #[B]`,
  `func g(const me)` and `mtd const g()`, `{x: s32}` and `struct {x: s32}`, `for 3`, `for i in 3` and the C
  form of `for`, `for {}` and `while true`.
- Evidence: `010` is ten, and `0X`, `0B` and `1E2` repeat the lowercase prefixes.
- Proposed contract: one spelling for each, the others reported with the edit that writes it. A public
  function states its return type instead of inferring it from `=>`.
- Next: count each pair in the workspaces, choose the one to keep, and let `swc format` rewrite the other.
- Done when: the listed pairs have one accepted form.

### language.design.097 — A blank decides between a condition and a signature clause

- Tags: #design #language #compiler
- Evidence: with a constant `on`, `where on.x` is a condition and `where on .x` is the clause `on`.
  `startsClause` in [parser.swg](../std/modules/compiler/src/syntax/parser.swg) decides from words that are
  names elsewhere, the next token, the blank and the line break.
- Proposed contract: the first token tells a clause from a condition, with an introducer of its own.
- Next: choose the introducer while the clauses have few users.
- Done when: the parser no longer reads blanks to tell them apart.

### language.design.098 — `fail` after a function type binds to the inner type

- Tags: #design #language
- Evidence: in `func f()->func() fail => ref g`, `fail` belongs to the returned function, and a call of `f`
  needs no `try`. Making `f` fallible takes `(func()) fail`.
- Proposed contract: a function type written as a return type takes parentheses.
- Next: count such return types in the workspaces.
- Done when: the unparenthesized form is refused.

### language.design.099 — Decide each construct without scanning ahead

- Tags: #refactor #design #language #compiler
- Evidence: every `cast(` searches its parentheses for a comma (`hasTopLevelComma`), and a statement that
  starts with `{` or `(` searches for a later `=` to know whether it destructures (`atDestructuring`), both
  in [parser.swg](../std/modules/compiler/src/syntax/parser.swg).
- Proposed contract: the first tokens tell what a construct is, for example with a keyword before a
  destructuring into existing places.
- Next: count the destructuring statements without `let` or `var`, and the one-argument forms of `cast`.
- Done when: these two scans are gone.
- Related: language.design.078, language.design.079.

### language.design.100 — Reconsider `%` as the placeholder of formatted text

- Tags: #design #api #language
- Evidence: in [format.swg](../std/modules/core/src/text/format.swg) a single `%` takes the next argument
  and `%%` writes one `%`. `%` is ordinary text in addresses, percentages and CSS, and `"%%"` reads
  as two placeholders: `Format.toString("http://127.0.0.1:%%", port, path)` writes a `%` after the
  port and drops `path`. That mistake was made twice in one day while writing HTML and HTTP tests.
  Nothing reports it at compile time.
- Next: compare a placeholder that ordinary text does not contain, such as `{}`, with keeping `%` and
  having the compiler check a constant format string against its arguments.
- Done when: the placeholder is kept or replaced on stated grounds, and a constant format string whose
  placeholders do not match its arguments is refused.
- Related: std.core.037

### language.design.101 — Leave at once when a value fails its test

- Tags: #feature #design #language
- Evidence: the compiler often binds a value, tests it and leaves, as `lender` then `next.isError()` in
  [call.swg](../std/modules/compiler/src/semantic/call.swg) and `convert` then `item.isError()` in
  [conversion.swg](../std/modules/compiler/src/semantic/conversion.swg). `orelse return` is not accepted, and `try`
  only covers `fail`.
- Proposed contract: `let item = convert() orelse return item` binds the value or leaves the block. A type such as
  `Operand` states its own failed value.
- Decisions: how a type declares that value, how the exit names the rejected one, and whether `continue` and
  `break` are accepted too.
- Next: count the binding, test and exit sequences of the workspaces, and write ten of them in the proposed form.
- Done when: the form is accepted with tests of cleanup and evaluation order, or refused on stated grounds.
- Related: std.compiler.105, language.design.094.

### language.design.102 — Test a value against a set

- Tags: #feature #optim #design #language
- Evidence: a membership test repeats its subject, as the four tests of `next` in `parser.swg` before a variable
  declaration ([parser.swg](../std/modules/compiler/src/syntax/parser.swg)). A `case` list only exists in a
  `switch`, and a flags enum does not suit a large one such as the token kinds.
- Proposed contract: `value in (.A, .B)` and `value not in (.A, .B)` evaluate the value once, with the values and
  ranges that a `case` accepts.
- Decisions: the spelling, its precedence, and whether constant sets compile to a bit test.
- Next: count the chains of `==` with `or` and of `!=` with `and` on one subject.
- Done when: the form is accepted with its precedence in the reference, or refused on stated grounds.
- Related: language.design.094.

### language.design.103 — Set a value until the end of the scope

- Tags: #feature #design #language
- Evidence: saving a field, setting it and putting it back takes a local and two assignments, as in `parseHeader`
  of [parser.swg](../std/modules/compiler/src/syntax/parser.swg). `defer` shortens it to three lines, and nothing
  reports a restore that an early `return` skips.
- Proposed contract: one statement sets a place and restores it on every exit of the block. A returned value is
  computed before the restore, as with `defer`.
- Next: count the save and restore sequences, and check how many `defer` alone already covers well.
- Done when: the statement exists, or `defer` is retained as the one spelling.

### language.design.104 — Name several places in one clause

- Tags: #feature #design #safety #language
- Evidence: `ends` takes one place (`parseClause` in [parser.swg](../std/modules/compiler/src/syntax/parser.swg)), so
  `clear` and `reserve` of [syntaxtree.swg](../std/modules/compiler/src/syntax/syntaxtree.swg) repeat `where ends`. The
  compiler has about 1100 such lines.
- Proposed contract: `where ends .nodes, .pool` means the two clauses, and the other clauses that take one place
  accept a list the same way.
- Next: count the signatures with several clauses of the same word, then decide with language.design.097.
- Done when: the list is accepted, written by `swc fix --clauses` and formatted, or refused on stated grounds.
- Related: language.design.097.

### language.design.105 — Declare the absent value of an index type

- Tags: #feature #design #safety #language
- Evidence: the compiler marks an absent index with 0, `NoValue` or `NoToken` and tests it by hand, as `source` in
  [borrowanalyzer.swg](../std/modules/compiler/src/analysis/borrowanalyzer.swg). `maybe` and `orelse` only cover
  types that can be null.
- Proposed contract: an index type states its absent value, and `maybe` of it follows the flow proofs of a nullable
  pointer. A test forgotten before a use is an error, and the layout does not change.
- Decisions: how arithmetic, comparisons and indexing apply, and what an existing `if x` means on such a type.
- Next: take one id type of the compiler, list its operations, and count the uses that would need a test.
- Done when: the declaration is accepted with tests, or refused on stated grounds.

### language.design.106 — Read the slots of a packed node by pattern

- Tags: #feature #design #language #compiler
- Evidence: the compiler reads each slot by name, as `Slot.BinaryExpr.Left` then `Right` in
  [operator.swg](../std/modules/compiler/src/semantic/operator.swg). Nothing refuses the slot of another kind. A
  tagged union cannot describe a node whose lists are in a shared pool.
- Proposed contract: a type states how each kind maps to named parts, and `case .BinaryExpr{left, right}:` binds them.
- Decisions: whether a user-defined pattern is worth its cost in the language.
- Next: measure the slot reads that a generated accessor per kind would already make safe.
- Done when: a wrong slot for a kind cannot compile, by a pattern or by generated accessors.
