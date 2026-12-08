# Language Backlog

This backlog covers deliberate changes to Swag language semantics and syntax. Comparative
examples describe specific documented alternatives, not an exhaustive ranking of languages.
Its implementation spans [compiler.frontend.md](compiler.frontend.md), [compiler.codegen.md](compiler.codegen.md),
[compiler.optimization.md](compiler.optimization.md), and [compiler.build.md](compiler.build.md).

Frontend, code-generation, optimization, and build defects belong in their respective compiler files. This file keeps deliberate language design,
surprising but specified rules, their comparative evidence, and their next decisions together.


The design pass distinguishes missing capabilities from changes to an existing policy.
The following are already available and are not new feature requests:

- Non-null required fields and definite initialization, including rejection of incomplete
  aggregates: [the initialization fixture](../bin/unittests/errors/sema/sema_err_type_requires_init.swg).
  The remaining construction obstacle is moved-source reset (language.design.057), not the absence
  of constructors or safe initialization. `expect` accepts results without a default value.
- Aggregate literals and a local that every return in its scope returns construct directly in
  the return slot, and other eligible named-local returns transfer ownership. See
  [return storage](../bin/reference/modules/language/src/007_008_returntype.swg) and
  [copy/move](../bin/reference/modules/language/src/006_009_custom_copy_and_move.swg).
- Swag.Strict already supplies distinct aliases. No new nominal-type feature is requested merely
  to replace an attribute by a keyword; see the
  [strict-alias reference](../bin/reference/modules/language/src/003_008_alias.swg). Require a
  concrete usability gain before adding syntax.
- Optional chaining, orelse, dynamic is/as patterns, declaration-bound with, expression bodies,
  filtered/indexed loops, and zero-allocation reversed views already exist. The entries below
  target their remaining composition or policy gaps, not their reintroduction.

The language work in the AI-first migration is tracked in [language.design.md](language.design.md).
Public API consistency remains a module-by-module design requirement under
[design-swag-bin-modules](../.agents/skills/design-swag-bin-modules/SKILL.md): value returns,
options structs, slices and ownership contracts are available today. A concrete API defect belongs
in its module backlog; a general request for better names is not a missing language feature.

### language.design.015 — `#[Swag.EnumFlags]` changes implicitly assigned member values

- Evidence: adding the attribute changes `A` from 0 to 1, `B` from 1 to 2, `C` from 2 to 4
  ([004_004_enum.swg](../bin/reference/modules/language/src/004_004_enum.swg)).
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

- Evidence: `ApFloat::minBits` and scalar concretization select `f32` when the parsed value fits
  without further rounding, otherwise `f64`. The number-literals reference now states that rule
  and tests `1.5`, `0.1`, `16777216.0`, `16777217.0` and an explicitly rounded `f32`.
- Proposed contract: Choose one stable default width for unconstrained floating literals instead of using
  exact representability to choose f32 or f64. Prefer evaluating f64 as the default candidate;
  contextual f32 and explicit suffixes remain supported. This is a type-default change, not a
  claim that decimal fractions can all be represented exactly.
- Next: Compare the resulting types, overloads, storage and arithmetic for 1.5, 0.1, 16777216.0
  and 16777217.0 under a fixed default. Measure bin/ numeric kernels and serialized/public fields;
  migrate intentional f32 data explicitly and define rounding at contextual conversion.
- Done when: the default no longer depends on the literal's exact representability, its cost and
  migration are recorded, and contextual/suffixed/defaulted literals have executable rules.

### language.design.027 — Loop index types follow different count, range, and collection rules

- Evidence: `SemaHelpers::resolveCountOfResult` concretizes unsized integer counts with an
  unsigned preference but preserves a runtime integer's type. `AstForStmt` uses that count type
  or the range expression's type. `foreachElementTypes` ordinarily supplies `u64`, but an
  enum-indexed array supplies its enum index type. Custom `opVisit` code defines its own bindings.
  Sources: [Sema.Loop.cpp](../src/Compiler/Sema/Ast/Sema.Loop.cpp),
  [SemaHelpers.Symbol.cpp](../src/Compiler/Sema/Helpers/SemaHelpers.Symbol.cpp).
- Evidence: the old three-loop probe (`values`, `3`, `0 to 2`) gives `u64`, `u32`, `s32`, but
  these are examples rather than three fixed per-form types. Existing
  [for.swg](../bin/unittests/sema/flow/for.swg) checks a runtime `s32` count, and
  [for_elements.swg](../bin/unittests/sema/flow/for_elements.swg) checks enum-indexed arrays.
  The reference explains the count/range distinction and includes executable assertions for it.
- Elsewhere: Go array/slice indices are `int`, while integer-range values take the integer
  expression's type when it has one ([Go range clauses](https://go.dev/ref/spec#For_range)).
  Thus Go also distinguishes collection and integer iteration; the old uniformity claim was false.
- Next: measure whether the existing count/range rules cause real migration or arithmetic
  problems before proposing a common type. Include typed counts, large constants, enum-indexed
  arrays, and custom iterators rather than extrapolating from three small literals.
- Done when: a measured policy decision retains or changes these rules and compiler and
  reference tests cover each selected boundary.

### language.design.029 — '.buffer' answers a non-null pointer for a payload that can be absent

- Evidence: `.buffer` of a `string` or `cstring` carries the source's `?`, but the `any` and
  `interface` cases answer a non-null block pointer whatever the payload is.
  `semaIntrinsicDataOf` ([Sema.Intrinsic.cpp](../src/Compiler/Sema/Ast/Sema.Intrinsic.cpp))
  builds them with `TypeInfo::makeBlockPointer(typeVoid(), flags)`, where `flags` come from
  the container. A non-null `any` built by `Swag.makeAny(null, type)`, or an interface whose
  `obj` was never set, both hand back null. `encoder.swg` and `decoder.swg` test the raw
  `itf.obj` field because `.buffer` cannot ask, and `convertAny` reads its `any` through
  `[as any?]`. A raw inventory finds about 4,000 `.buffer` occurrences under `bin/`. That is
  an upper bound, because receiver types are not yet classified.
- Elsewhere: Rust represents an optional borrowed reference with `Option<&T>`
  ([Rust Option](https://doc.rust-lang.org/std/option/)).
- Next: decide whether the `any` and `interface` payload pointers are always
  nullable-capable, as the runtime behaves, or whether a non-null `any` should promise a
  payload, so that `Swag.makeAny(null, type)` needs `?`. Classify the inventory by receiver
  type before estimating the migration.
- Done when: `.buffer` uses are classified by receiver type, the payload-pointer nullability
  contract is documented, and the resulting migration plus compiler and module tests agree.

---

## Generic contracts and execution semantics

Native concurrency and parallel execution are covered in
[language.parallelism.md](language.parallelism.md#languageparallelism001--the-shipped-model-and-the-promises-it-does-not-yet-make).

Surprises in the language itself: rules that are consistent on their own page and stop being
consistent once two pages meet, spellings that carry more than one meaning, and defaults that
read one way and behave another. These are observations against the reference
([bin/reference/modules/language/src](../bin/reference/modules/language/src)), not compiler
defects — the compiler does what the reference says. What is in question is whether the reference
should say it.

Frontend, code-generation, optimization, and build defects belong in their respective compiler files.

Each comparative investigation carries an `Elsewhere` line: what the neighbouring languages do about the same
question. A wart no one else has and a convention half the industry shares are different problems,
and the line exists so the difference is on the page before anyone argues from taste. It is not an
argument that Swag should follow the majority — several entries record a rule Swag shares
with exactly one language and keeps deliberately.

### language.design.045 — A scalar `is/as` binding reads like a value but binds a pointer

- Evidence: the language reference writes `if value is s32 as number where deref number > 0 do`
  ([005_001_if.swg](../bin/reference/modules/language/src/005_001_if.swg)). The name `number`
  suggests an `s32`, yet the binding has pointer type and needs `[]` even for a comparison.
- Elsewhere: Rust identifier patterns copy or move a matched value by default; `ref` requests a
  borrow explicitly ([Rust patterns](https://doc.rust-lang.org/reference/patterns.html#identifier-patterns)).
- Next: decide whether scalar `is/as` bindings should copy the value while aggregate bindings
  keep borrowing, and how a caller requests a mutable view. Check `where` guards, `const any`
  sources, and pointer-valued payloads before choosing syntax.
- Done when: the binding type and mutation rules are explicit in the reference and JIT/native tests,
  and the example can compare a scalar without an unexplained dereference.

### language.design.048 — Flag side effects inside a disabled-by-configuration assertion

- Evidence: release disables `.Assert` outside `swc test`, so an assertion's argument is not
  evaluated there. `Swag.assert(re.match(deref l))` in `bin/examples/modules/aoc2017` silently
  skipped its regex in release (fixed in f995a79ae), and nothing diagnosed the dependence on
  the argument's effect.
- Proposed contract: diagnose an assertion argument that calls a non-`const` method, assigns,
  or otherwise writes observable state. Reject provable observable effects, including writes through aliases and transitive
  callees. Treat a non-const receiver as a lead for effect analysis rather than proof of a write.
- Next: add an `errors/sema` case for a call with an observable effect inside `Swag.assert`, measure how many
  existing assertions in `bin/` the rule would flag, and pick the severity from that count.
- Done when: a call with proven observable effects in an assertion operand is rejected and `bin/`
  is clean.

### language.design.049 — Start new projects with guards and test the shipped configuration

- Evidence: `release-safe` already enables runtime guards with release optimization. A
  `release` test enables `.Assert` by default even though a `release` program normally
  disables it. [The effective safety mask](../src/Compiler/Sema/Core/Sema.cpp#L34) changes with
  the command.
- Next: make `release-safe` the default for new script and module starters. Add a native
  delivery check that can run targeted tests with the actual shipped safety and optimization
  settings, including assertion elision when the application ships that way. Keep test verdicts
  on `Swag.require` and `Swag.check` and report the effective artifact settings.
- Done when: a new project starts guarded, the delivery check detects regressions hidden by
  a guard present only in tests, and explicit preset choices retain their defined behavior.
- Related: language.design.048, compiler.command.help.001.

### language.design.050 — Require a qualifier when a leading dot can rebind

- Evidence: the [leading-dot rules](../bin/reference/modules/language/src/011_005_leading_dot.swg)
  combine the contextually expected type, the innermost `with` target and the receiver. Two
  different members can share the spelling and the type, so an edit can change the binding
  without breaking type checking.
- Next: detect competing bindings on source in `bin/`. Keep type-directed shorthand in
  unambiguous positions. Diagnose collisions with both targets and their explicit qualifications,
  then migrate existing calls without changing which member they select.
- Done when: a newly competing receiver, `with` target or contextual type asks for a qualifier
  instead of silently rebinding an existing access.
- Related: language.design.051, compiler.query.001, compiler.query.002.

### language.design.051 — Keep a receiver method call in the receiver's overload family

- Evidence: [call resolution](../src/Compiler/Sema/Match/Match.Func.cpp#L2450) can select a
  free function from a lower-priority scope when its conversion ranks higher. An import can
  therefore change the target of an untouched dot call.
- Next: compare the current rule with a receiver-first rule on existing method and UFCS
  calls. Reserve `value.method(...)` for the receiver's method family when that family
  exists. Keep UFCS for names without a receiver method and allow qualified calls to a free
  function. Produce a checked migration for calls whose target would change.
- Done when: introducing a free function or import cannot redirect an existing receiver-method
  call, and a caller can still choose the free function explicitly.
- Related: language.design.050, compiler.query.002.

### language.design.052 — Choose a consistent half-open convention for collection APIs

- Evidence: `str[1 to 3]` is three elements, `str[1 until 3]` is two
  ([004_002_slice.swg](../bin/reference/modules/language/src/004_002_slice.swg)).
  There is no implicit endpoint choice here: the author writes `to` or `until`. Half-open
  intervals compose at adjacent boundaries and have length `high - low`; choosing that form
  consistently for collections is a convention decision, not missing functionality.
- Evidence: `s[1 to 3]` is `"tri"`, `s[1 until 3]` is `"tr"`. The empty and inverted cases then need
  their own paragraph and their own runtime guard
  ([004_002_slice.swg](../bin/reference/modules/language/src/004_002_slice.swg)),
  which remain necessary for inverted or out-of-bounds half-open ranges too. Equal half-open
  bounds are the empty case and already have reference tests.
- Elsewhere: Rust provides both half-open and inclusive ranges with distinct operators
  ([Rust range expressions](https://doc.rust-lang.org/reference/expressions/range-expr.html)).
  Swag also exposes both choices, using words rather than punctuation.
- Proposed contract: Both inclusive to and half-open until already exist, and each explicitly states its
  endpoint policy. The missing decision is a consistent collection convention, not a missing
  half-open range operator. Prefer until in slices and index loops when the upper value denotes
  a boundary/count. Keep to where an inclusive domain is the actual intent.
- Next: Classify bin/ slice and index-loop callers by boundary meaning. Migrate examples and
  coherent API families to until where they already operate on lengths or exclusive endpoints.
  Pass an exclusive end to custom `opSlice` implementations so empty slices are representable.
  Do not mechanically replace to: converting an inclusive last index to an exclusive endpoint
  can overflow at the maximum integer. Change grammar only if this audit finds a real gap.
- Done when: the collection convention is documented and represented consistently in examples and
  APIs, with empty, adjacent, inverted and maximum-endpoint cases covered using existing syntax.

### language.design.053 — Make units checkable at standard-library boundaries

- Evidence: [string count and indexing](../bin/reference/modules/language/src/003_003_string.swg)
  use bytes, while [UTF-8 operations](../bin/std/modules/core/src/text/utf8.swg) also use rune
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

- Evidence: the [switch reference](../bin/reference/modules/language/src/005_005_switch.swg)
  and [statement parser](../src/Compiler/Parser/Parser/Parser.Stmt.cpp) expose a statement;
  [expression parsing](../src/Compiler/Parser/Parser/Parser.Expression.cpp) does not introduce
  switch expressions. Ternaries and expression-bodied functions already produce values, so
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

- Evidence: tagged unions ship ([004_006_union.swg](../bin/reference/modules/language/src/004_006_union.swg)):
  `union(Kind)` and `union Name(Kind)` with case-labelled members, `.Case`/`.Case{...}`
  construction, `switch`, `is`, `Swag.kindOf`, flow proofs and the postfix `!`, and lifecycle and
  equality dispatched on the tag. `EditBox`, `Pixel.Command` and `TrueType.OutlineCommand` use
  them. Reflection does not know them: `TypeInfoStruct` lists the members at their payload offset
  and says nothing about the tag, so a reflection-driven serializer writes every member and cannot
  restore which one is active.
- Consequence: `Scc.MetadataValue` stays a wide struct, because the SCC header is TagBin-encoded
  through reflection ([scc.swg](../bin/std/modules/core/src/filesystem/scc.swg)).
- Proposed contract: a tagged union's type info publishes its tag type and, for each member, the
  tag values that select it. TagBin writes the tag and only the active member, and refuses on
  decode a tag that no value of the tag type names.
- Decisions: where the case sets live in `TypeInfoStruct` and its C++ mirror, and how the runtime
  cache identity moves with that layout; whether TagBin's wire format grows a tagged-union record
  or writes the tag as an ordinary enum field. Separately, whether `?.` should also skip a payload
  access when another case is active; `if u is .Case` covers that need today.
- Next: add the tag type and per-member case sets to `TypeInfoStruct`, then teach the TagBin
  encoder and decoder to write the tag and the active member, and migrate `Scc.MetadataValue`.
- Done when: a tagged union round-trips through TagBin with only its active member, a forged tag
  is rejected on decode, and `Scc.MetadataValue` is a tagged union.
- Related: std.gui.pdf.043, std.core.036. compiler.safety.010 owns forged tags coming
  from `Swag.memcpy`, `#relocate`, a binary read or a `#[Foreign]` call: the `!` check and the
  Switch guard catch them only when safety is enabled.

### language.design.057 — Move a non-defaultable owner without resetting its consumed source

- Evidence: safe definite initialization and non-defaultable fields already exist. The remaining
  obstacle is [sema_err_nonull_move_source_no_default.swg](../bin/unittests/errors/sema/sema_err_nonull_move_source_no_default.swg):
  an owner with opDrop and a required non-null field rejects assignment, initialization and call
  transfers with #move, plus #fwd, because the source cannot be reset. The
  [copy/move reference](../bin/reference/modules/language/src/006_009_custom_copy_and_move.swg)
  documents this contract. A dummy default weakens the type's invariant just to make it movable.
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

- Evidence: a `#move` parameter also accepts a plain copyable argument. The compiler copies it
  into a call-site temporary (`opPostCopy`) and moves that temporary. With `Vector3`, the call
  `assign(ref b, a)` through a `#move` parameter yields `4, 5, 6` (one copy, then one move), and
  `assign(ref b, #move a)` yields `3, 4, 5`
  ([006_009_custom_copy_and_move.swg](../bin/reference/modules/language/src/006_009_custom_copy_and_move.swg)).
  Nothing at the call site marks which call paid for the copy. `#copy value` now exists as
  an explicit copy expression, and `#fwd` avoids the temporary.
- Elsewhere: Rust copies values implementing `Copy` and otherwise moves them in value contexts
  ([Rust moved and copied values](https://doc.rust-lang.org/reference/expressions.html#moved-and-copied-types)).
- Proposed contract: make nontrivial duplication explicit at owning boundaries. Preserve what
  already holds: an opDrop type without opPostCopy is not copyable, by-value struct
  parameters borrow a const address, and unobserved named-local returns transfer. The open
  question is the implicit opPostCopy for an unmarked argument to a consuming parameter.
- Next: decide whether an unmarked copyable argument to a `#move` parameter, an owning
  assignment, or an initialization must be written `#copy`, against default transfer. Use
  String, Array and a copy-counting fixture, and include callbacks, interfaces and deferred
  observations. Measure the `bin/` migration, and never auto-insert `#move` to silence a
  diagnostic. Non-defaultable source reset is language.design.057.
- Done when: the selected owning-call contract exposes every nontrivial duplication and
  intentional transfer, without making ordinary borrowed struct calls consume or allocate.

### language.design.059 — Declare recoverable error categories in public APIs

- Evidence: `fail` exposes fallibility and the `as e` binding of [`catch`](../bin/reference/modules/language/src/013_001_error_management.swg)
  exposes a borrowed `any`. A caller handling only a missing file must otherwise learn which
  payloads can occur outside the signature.
- Next: prototype declared error categories with file reading and parsing. Use existing
  `fail` and `try` propagation, with an explicit open case for dynamic or foreign error
  sources. Check propagation into declared contracts and coverage for handlers that claim
  to handle the entire closed set.
- Done when: consumers can recover from absence, propagate access errors and distinguish
  invalid input without guessing payloads or treating every error as the same outcome.
- Related: language.design.055, compiler.command.doc.011.

### language.design.060 — Mixins resolve their body in the caller's scope

- Evidence: a mixin body names variables that do not exist where it is written and are expected
  to exist wherever it is called
  ([015_001_mixins.swg](../bin/reference/modules/language/src/015_001_mixins.swg)).
  That is expansion-time lookup in the caller, in a language whose macros went to the trouble of being hygienic
  ([015_002_macros.swg](../bin/reference/modules/language/src/015_002_macros.swg)).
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
- Next: Classify free-name mixins and rewrite representative cases with current parameters and
  block bindings. Specify any capture capability those cannot express. Test helper imports,
  shadowing and caller-local renames, and diagnose undeclared free names at the definition.
- Done when: a mixin cannot silently depend on an unrelated caller identifier, intentional captures
  are declared, and definition/call-site diagnostics preserve useful expansion provenance.
- Related: `#uniq0`..`#uniq9` exist precisely to work around the collisions this creates, and there
  are exactly ten of them.

### language.design.061 — A macro can redefine `break` and `continue` inside the block the caller wrote

- Evidence: `#inject(what, break = break to Outer, continue = break)` rewrites the meaning of
  two keywords in code the caller wrote and can see
  ([015_002_macros.swg](../bin/reference/modules/language/src/015_002_macros.swg)).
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

- Evidence: [Array.opVisit](../bin/std/modules/core/src/collections/array.swg) is a macro with
  #code bindings and pointer stepping specifically arranged to preserve continue. The
  [list visitor](../bin/std/modules/core/src/collections/list.swg) supplies #scope labels and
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
- Related: language.design.061; compiler.safety.034.

### language.design.063 — There are two metaprogramming systems and they do not meet

- Evidence: `#ast` generates code by returning a *string* of Swag source, built with `+` or a
  byte buffer
  ([015_003_generated_code_with_ast.swg](../bin/reference/modules/language/src/015_003_generated_code_with_ast.swg)),
  while macros and mixins generate code by injecting *parsed blocks* with declared, typed, hygienic
  parameters
  ([015_002_macros.swg](../bin/reference/modules/language/src/015_002_macros.swg)). The input representations differ: `#ast` reparses generated source text, whereas
  `#inject` expands parsed code. Macros can contain declarations in their expanded scope and
  can use `#ast`; the missing convenience is typed generation of repeated struct or enum members.
  `#ast(...)` already accepts text parts, so callers do not always need a concatenation buffer.
- Evidence: the reference's own real-world example builds struct fields by string-formatting a
  reflected field list into `"%: bool\n"`; a typo there surfaces as a parse error in generated
  source.
- Elsewhere: Rust macros accept parsed fragments as well as token trees, and can expand to items or
  expressions ([Rust macro fragments](https://doc.rust-lang.org/reference/macros-by-example.html#metavariables)).
  This is a useful comparison for which generated shapes share an input representation.
- Proposed contract: Add structured, typed generation for repeated declarations instead of formatting
  source strings. Existing #run, reflection, hygienic macros and #code injection remain useful.
  The concrete missing shape is generating fields/cases from reflected members with checked
  names, types and attributes; arbitrary text can remain an explicit escape hatch.
- Next: Classify #ast outputs, starting with
  [CommandLine.IsSet](../bin/std/modules/core/src/system/commandline.swg) and the reference's
  reflected-field example. Prototype one typed field-generation operation
  expressing that same transformation without a StringBuilder. Specify lexical lookup, duplicate
  names, source locations, generated docs and visibility before generalizing to all syntax.
- Done when: the reflected-field transformation uses checked declarations, errors identify both the
  generator and source member, and the implementation does not add a competing macro language.

## Safety by design

These entries change the language so that more of a program is provable at compile time, rather
than adding a guard. [compiler.safety.md](compiler.safety.md) owns the analyses and the contract
they serve (compiler.safety.036). The usual objection to proof obligations — that a person will
not write them — weighs less here: the code is written by an agent, so an obligation is
affordable as long as the compiler names the exact fact it lacks. Every entry must keep the
existing property that ordinary code needs no annotation; a declaration is paid only where it
buys a proof nothing can infer.

### language.design.067 — A function cannot state what its arguments must satisfy

- Evidence: [`where`](../bin/reference/modules/language/src/009_003_where_constraints.swg)
  constrains generic parameters at compile time. A requirement on a runtime value — an index below
  a count, a nonzero divisor, a non-negative `Swag.sqrt` argument, a finite float — is an
  assertion or a `.BoundCheck`/`.Math`/`.NaN` guard inside the callee, where the caller's
  knowledge is lost. A struct cannot state a relation between its fields either.
- Proposed contract: a value precondition on a function and an invariant on a struct, written as
  ordinary boolean expressions. A precondition is discharged at each call site by the existing
  range and flow proofs; an unproven one is the caller's obligation (compiler.safety.036), so
  the test is written where the value is known. An invariant is assumed on entry to a method and
  owed at every public exit. A block that performs raw operations can state the same way what
  it restores (compiler.safety.033).
- Decisions: the spelling (extending `where` to values, or a separate clause); whether a
  postcondition is in scope; what an unproven precondition costs in a build that has guards on.
  Because the compiler can execute Swag, decide whether it should also try a contract on small
  or boundary inputs at compile time to refute it, as a diagnostic and never as a proof.
- Next: prototype preconditions only, on `Core.Array` indexing and slicing, integer division and
  the math intrinsics with a domain. Measure how many call sites in `bin/std` prove them with the
  current range analysis before adding any new proof power.
- Done when: a bound, divisor or domain requirement is declared once on the callee, proven or
  owed at the caller, and the corresponding guard inside the callee is gone.
- Related: compiler.safety.036, compiler.safety.038, compiler.safety.008, language.design.072.

### language.design.068 — A type cannot state the order its operations must be called in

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

### language.design.070 — Nothing in a type says which pointer owns its pointee

- Evidence: the ownership analysis deliberately does not treat a plain `*T` field as owning,
  because parent and callback back-references have the same type (language.parallelism.015,
  linked-storage gap). The heap-side gaps listed in [compiler.safety.md](compiler.safety.md)
  begin with "the shape nothing marks as an owner at all". `bin/std/modules/core` declares 113
  pointer fields outside its tests. About 20 own their pointee, in two regular shapes: a buffer
  beside a capacity (`String.buffer`, `Array.buffer`, `BitArray.buffer`, `HashTable.table`,
  `HashSet.table`, `ConcatBufferBucket.data`), already owned as `[*] T`, and the head or link
  of a chain (`List.head`, `ListEntry.next`, `ConcatBuffer.firstBucket`,
  `ConcatBufferBucket.next`, `Deflate.state`, `MountPrivacy.reader`, `Event.state`). The rest
  are back-references and cursors (`List.tail`, `ListEntry.prev`, every `Reversed*.source`,
  `ConcatBuffer.curBucket`), views over storage owned elsewhere, and about 25 opaque `*void`
  native handles.
- Contract in place: `#[Swag.Owns]` on a pointer field makes it an owned payload of a struct
  that has a lifecycle of its own. A pointer read out of the field roots at the holder, and a
  method that releases or replaces the pointee invalidates it (`sanity_err_borrow_invalidated`);
  an unmarked `*T` keeps today's meaning and stays silent.
  [owns_pointer.swg](../bin/unittests/sanity/owns_pointer.swg) holds both cases.
- Decided: an owned chain is one storage held through its head. Links are not marked: a
  link belongs to a node, which has no lifecycle of its own, and marking it would say nothing.
  Emptying or dropping the holder invalidates every node; removing one node is a release of
  the pointer the caller passes, so it kills that pointer and no other. `Core.List` keeps its
  documented promise that a node pointer survives changes to the rest of the list
  ([list.swg](../bin/std/modules/core/src/tests/cases/functional/collections/list.swg)), and
  a node read after `clear` or after its own `remove` is rejected
  ([list_nodes.swg](../bin/unittests/workspace/modules/verify_expectations/src/tests/cases/functional/list_nodes.swg)).
- Decisions: whether the marker stays an attribute or becomes a type spelling once it has
  users. Whether an owning pointer names its allocator. Whether a marked field may be copied
  out into another owner without `#move`. Whether a cursor into owned storage, such as
  `List.tail`, gets a marker of its own; today it stays unmarked.
- First user: `List.head` is marked, and the exported module API carries the attribute.
  The `std`, `examples` and `apps` workspaces build with no
  new report, and `let node = unwrap list.head; list.clear(); node.value` is rejected.
  A local stored into a marked field becomes a view of the owner from that store on, so
  a method that returns the node it linked says so in its inferred summary: a node returned by
  `addFront` or `addBack` and read after `clear` is rejected. One limit remains in that shape:
  `insertAfter` never assigns `head`, the node reaches the list only through the unmarked
  `next` of another node, and its result stays untracked. A second limit is on the other side:
  a method that frees the pointer it read out of the marked field, a `removeFront` say, is
  summarized as changing the whole owned storage and would invalidate every node; `Core.List`
  has no such method, and one written that way should release through a parameter. `ConcatBuffer.firstBucket` is not marked: it also addresses the
  bucket embedded in the value, which the buffer does not release.
- Declaration checks: a marked field that is not a pointer is `sema_err_owns_needs_pointer`,
  and a marked field in a struct that declares no `opDrop` is `sema_err_owns_needs_drop`.
  The stronger leak rule, a drop that never releases the field, was measured and not adopted
  as written: the release summary only sees the language allocator, and `Swag.TaskGroup`
  releases its blocks through the bootstrap allocator, so the rule reported a correct type.
- Next: give a function a summary of the parameter fields it reads, so that a drop which never
  reads a marked field, directly or through what it calls, is a proven leak whatever allocator
  is used. Extend the release checks below to an owner reached through a pointer, and to a
  method whose release and rewrite of the field are ordered. Let `insertAfter` say its result
  joins the chain; the cursor decision above is one way.
- Release checks: the backend field checks skip a type that has its own drop, because its
  methods release under conditions a summary does not carry. A marked field is exempt from
  that skip. A method that frees it and neither clears nor rewrites it marks the field
  released in a caller that holds the owner in its frame: a second release is
  `sanity_err_double_free` and a read through the field is `sanity_err_use_after_free`
  ([owns_release.swg](../bin/unittests/sanity/owns_release.swg)). The owner's own drop is
  never counted as a second release, and a method that writes the field at all is trusted to
  have left it valid, since the summary keeps a release and a write without their order.
  `Swag.TaskGroup.blocks` is marked.
- Reach, measured: of about 1,900 pointer fields under `bin/std`, `bin/apps` and
  `bin/runtime`, some thirty are released by the type that holds them. Seventeen are marked.
  The rest are the two gaps below, the buffers of `Array` and `String` that the older
  dynamic-storage rules already cover, and work buffers that live for one call and are not
  owned at all (the PNG scanline and pixel buffers). On a counted block (`[*]`) in a type with
  a drop the mark documents the owner and changes no verdict
  ([owns_pointer.swg](../bin/unittests/sanity/owns_pointer.swg), `OwnsWords`): the coarse
  rule already ended such a view. The gain is on `*T` fields, which were silent before.
  Marking `LinePathList.fillCache` rejected three tests of `pixel` that held the cached list
  across a call able to rebuild it; they now keep its address.
- Wider marking: fifteen more owners carry the attribute, among them `BitArray.buffer` and
  `LinePathList.fillCacheRevisions`, in `core` (`MountPrivacy.reader`),
  `pixel` (`LinePathList.fillCache`, `Image.workingBuffer`, `ImageCanvas.renderer` and
  `target`), `video` (`FileIndex.progressive`, `Decoder.fileIndex`), `gui` (tooltip
  `State.pending`), Swag Capture and Swag Scope. Two rules came out of it. The declaration
  checks judge a type where it is declared, not where an importing module sees it. A
  reallocation summary that names no field, which is all a summary keeps across a module
  boundary, no longer ends a view of an owning pointer unless the callee is recorded as
  releasing, resetting or writing that very field: an owning pointer names one allocation that
  is never regrown.
- Gap, a parameter lent to owned state for one call: with `Deflate.state` marked, a store
  through the state is a store in the encoder, and `flushBlock` parks a cursor into the
  caller's destination array in `state.outputBufAddr` for the length of a block. The pointer is
  stale after the call and never read again, yet the callers in `gzip` and `zlib` are reported
  as `sanity_err_borrow_escape`. The scoped-store rule
  ([borrow_escape_reentrant_store.swg](../bin/unittests/sanity/borrow_escape_reentrant_store.swg))
  accepts a store cleared before return only when the slot is a field of the parameter itself
  and nothing in between can observe it. It does not follow a local copy of the owning pointer
  (`let d = unwrap .state`), and it rejects any call between the store and the clear, which is
  the whole point of parking the cursor. A `defer` that clears the slot is not enough either:
  a rule that accepted any store matched by a `defer ... = null` was tried and withdrawn,
  because it also accepted a second deferred statement that reinstalls the borrow on exit.
  `Deflate.state` stays unmarked until this is settled. What it needs: resolve the deferred
  bodies before the store is judged, prove that the last write of the slot on every exit is
  the clear, and accept the calls in between when they reach the slot only through the same
  owner and are not recorded as copying it elsewhere. The encoder no longer keeps the
  destination array itself, which was the other half of that report.
- Gap, an owner released by hand: `Theme.ownedImages`, `TimelineBar.audioReader` and
  `thumbReader`, `RecentWnd.readyCapture` and the Swag Scope `Panel.track` own their pointee
  but release it from a method the application calls, not from an `opDrop`, so
  `sema_err_owns_needs_drop` refuses the attribute. The svg `DeferredContours.paths` and
  `ScanFillWork.paths` are the same case. Most are windows released from a destroy
  handler, where a drop is not the natural place. The rule that fits is "a type with no drop
  needs a function of its module that releases the field"; it has to be judged once every
  function of the module is summarized, and no such pass exists yet.
- Done when: a child reached only through a marked pointer is visible to use-after-free,
  double-release and escape analysis, the chain containers of `core` are marked, and the
  unmarked back-reference case stays silent.
- Related: language.parallelism.015, language.design.057, language.design.074.

### language.design.071 — What a function does besides returning is visible only to the analysis

- Evidence: summaries of what a function stores, frees and invalidates are inferred and drive the
  borrow rules; `#[Swag.BorrowSummary]` writes one by hand for a foreign declaration
  (compiler.safety.007). They are not part of a public signature, so a new version of a module
  can start retaining a parameter and only its callers' diagnostics show it. Other effects that
  callers depend on — allocating, panicking, blocking, writing a global, calling foreign code,
  recursing — are not summarised at all.
- Proposed contract: effects stay inferred inside a module and are pinned at exported
  boundaries, so a changed effect is a detected compatibility change. A declaration can require
  the absence of one (no panic in `opDrop` and `defer` bodies, no allocation, no global write),
  checked against the inferred set of everything it calls.
- Next: extend the summary with three effects whose absence is most useful — may panic, may
  allocate, writes non-local storage — and report them through the query command for
  `bin/std/modules/core` exports. Then decide which are worth pinning and how an indirect call
  or an interface method declares its bound.
- Done when: a function can require the absence of an effect and is rejected with the call chain
  that introduces it, and an exported function's effect change is reported against the
  previous build of its module.
- Related: compiler.safety.007, compiler.safety.037, compiler.safety.040,
  language.parallelism.015, language.parallelism.016.

### language.design.072 — Integer arithmetic takes its operand type and guards the result

- Evidence: [Overflow Safety](../bin/reference/modules/language/src/013_002_safety.swg) checks
  `.Overflow` at run time, with `#wrap` and promotion as the written alternatives. The sanity
  pass already carries value ranges.
- Proposed contract: the range of an arithmetic result is computed statically from its operand
  ranges, and the only place an obligation arises is where a value is stored into a type its
  range does not fit. That narrowing is proven, written (`#wrap`, `try cast`, a test), or owed
  (compiler.safety.036). The storage types do not change; intermediate expressions stop
  overflowing by construction.
- Decisions: whether intermediates are evaluated in a wider machine type when the range needs
  it, and the cost of that in hot loops; how loop-carried accumulators, whose range is unbounded
  without an invariant, are handled.
- Next: measure first. Classify the `.Overflow` obligations of `bin/std` into those a range
  computation already proves, those that become a narrowing at a store, and loop accumulators.
  Do not change expression typing before that split is known.
- Done when: an overflow obligation exists only at a narrowing store, and each one is proven,
  written or reported.
- Related: compiler.safety.036, language.design.067, language.design.022.

### language.design.073 — Untrusted and secret data are typed like any other data

- Evidence: a length read from a file and a length computed by the program are both `u64`, and
  both reach `Swag.makeSlice`, an allocation size or an index the same way; the raw-operation
  inventory in compiler.safety.033 shows how many such sinks exist. A key or passphrase in Swag
  Vault is a byte slice that can be logged, formatted, compared with an early-exit loop, or
  copied into storage that is never wiped.
- Proposed contract: two qualifiers tracked by the type checker and erased at code generation.
  Untrusted: produced by decoding external input, rejected at declared sinks until it passes a
  validating function. Secret: rejected by logging, formatting and ordinary comparison, copyable
  only into storage that is wiped on drop.
- Decisions: qualifier, `Swag.Strict` wrapper types, or attributes on parameters; where the
  sources and sinks are declared; how a secret-dependent branch is treated.
- Next: prototype with library wrapper types only, on one binary decoder under `bin/std` and on
  Swag Vault's key handling, to learn how far existing strict aliases go before proposing a
  language qualifier.
- Done when: an unvalidated external length cannot reach an allocation size or a raw view, and
  a secret cannot reach a log or a format call, both as compile errors.
- Related: compiler.safety.033, compiler.safety.010, language.design.053.

### language.design.074 — An allocation's lifetime is unrelated to the scope that owns its allocator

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
