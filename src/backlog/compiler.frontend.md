# Compiler Frontend Backlog

This file owns lexer, parser, semantic analysis, type resolution, and diagnostic work. Workspace scheduling and reuse belong in [compiler.build.md](compiler.build.md); code emission belongs in [compiler.codegen.md](compiler.codegen.md).

### compiler.frontend.001 — Imported generic bodies intermittently duplicate a binding

- Evidence: a six-worker DevMode script smoke (`python tools/tool.py scripts dm smoke`) once stopped
  while checking `asciiart.swgs`. The generated core API's `hashtable.swg` reported local
  `mask` as already defined, and the previous-definition note pointed at the same
  declaration, in specialization `HashTable(string, ConcatBufferPosition)`. Isolated and
  complete reruns passed, and the cause is unestablished.
- Next: the DevMode compiler stops when a conflict names two symbols of one declaration node
  (`SemaError::raiseSymbolConflict`), naming the function. When it fires, replay the cached
  script import alongside module builds from that report. Capture generic-instance
  ownership, parameter-scope restoration and semantic restarts around the binding, and
  compare with the parent compiler before attributing the failure to parsing, publication
  or scheduling.
- Done when: a bounded reproducer identifies the duplicate visitation or publication, the
  root cause is fixed, and the script passes repeated parallel imports with six workers.
- Related: compiler.frontend.004

### compiler.frontend.002 — Isolate a transient null-capture diagnosis in a macro binding

- Evidence: a Release native run once diagnosed twelve null dereferences at `total += seed`
  in `bin/unittests/native/inline/binding_visit_growth.swg`, a diagnostic emitted before the
  micro optimization loops. It failed once with the original session output and work roots,
  then passed with fresh roots and with the same source outside the checkout. Cache or
  work-directory state is therefore not yet separated from scheduling. Repeated filtered
  Release runs with six workers have not reproduced it. Neither did 180 fresh-work-root runs of
  that file alone with the DevMode compiler (2, 8 and 16 workers, `--rebuild`), nor 150 runs of
  `bin/unittests/native/inline` from six processes sharing one output directory; the only failures
  there were `cmd_err_native_artifact_start_failed` on the shared test executable, a collision of
  the concurrent runs themselves and not a null diagnosis.
- Next: when it reappears, preserve the failing pre-sanity capture lowering and its output
  and work roots. Then separate cache reuse from shared code-generation state when the
  macro's closure is cloned.
- Done when: a stable reproducer identifies the cause, the correction passes that reproducer
  repeatedly, and the full native suite remains green.

### compiler.frontend.003 — Aligned node references collapse semantic metadata partitions

- Evidence: `NodePayload` selects its shard with `nodeRef.get() % NODE_PAYLOAD_SHARD_NUM`
  (16 shards). The reference is an AST byte offset aligned
  to at least eight bytes, so only two shards receive payload storage or side-table entries.
  Side-table readers answer an absent entry from a per-node bit instead of their shard count
  (folded source symbols excepted). Payload storage writes (`storeMutex`, taken by every stored
  symbol, symbol list and substitute) and every side-table write still contend on those two
  shards.
- Failed attempt: hashing every selector kept generated code identical, but it raised peak
  committed memory (median +17% on `core`, +3% on `gui`) by spreading small payloads over more
  16 KiB pages, with no clear compile-time win.
- Next: separate payload-page allocation from the shard choice, or reduce initial storage
  without reducing the supported contiguous symbol-list size. Compare
  one-worker and parallel rebuilds on both modules under stable load.
- Done when: the partitioning improvement has concurrent read/write coverage and a measured
  compilation-time benefit with its memory cost explicitly bounded.

### compiler.frontend.004 — Preserve parameters when specializing an imported generic method

- Evidence: a forced standard-library rebuild once stopped with `unknown symbol 'arr'` inside
  `Array.opSet(arr: const [..] T) where Reflection.canCopy(T)` of the generated core API
  (`array.swg`), while checking `Array` with `T = u8` for a dependent rebuilt against a
  just-republished core API. The parameter is declared on the line above, and an unchanged
  rerun passed. Isolated replays, `--randomize` seeds and multi-process rounds never
  reproduced it, so the race looks internal to sema of a generic method instantiated from an
  imported API that several modules share. A warm Swag Capture build hit the same `Array.opSet`
  diagnostic with `T = FileInfo`; a forced dependency rebuild and the following warm build passed.
  On Linux, with Release and DevMode compilers, about 60 incremental Swag Capture and `gui`
  rebuilds (editing `gui` and application sources and tests, retained `core`, 4 to 32 workers)
  and 95 cycles of a reduced three-module workspace (a library
  `Vec!{T}.opSet(arr: [..] const T) where ...` with the aliasing self-call, a middle module
  storing `catch enumerate() orelse {}`, an application test, editing each level) never
  reproduced it.
- Next: the lookup fails only when the body walk lacks the parameter scope. Check whether any
  second walk of a cloned impl block or method body (a cached generic run keyed by task
  context, a paused walk resumed elsewhere) can re-enter the declaration without registering
  its parameters. The DevMode `Sema::waitIdentifier` check names a body that waits on its own
  parameter; preserve that report and the import state on recurrence, then replay with
  controlled scheduler seeds.
- Done when: the ordering is proved safe by construction or the race is reproduced and fixed
  with a regression case in the `workspace` suite covering retained and rebuilt dependencies.
- Related: compiler.frontend.001, compiler.build.119.

### compiler.frontend.005 — Reject invalid by-reference captures without a host exception

- Evidence: a Windows Swag Capture build raised a host exception while diagnosing a closure with
  a by-reference `let String` capture. The nearby implicit-receiver alias now resolves in the
  enclosing context, and generic value-capture and valid `.main` cases have native regressions.
  The by-reference rejection has its own diagnostic fixture, and
  `errors/sema/closure_capture_let_by_ref_lifecycle.swg` adds a lifecycle type captured from a
  free function, a method that names its receiver and a returning closure. On Linux, both
  compilers diagnose those shapes and 13 variants over the real `String` (inferred type,
  `catch` result, loop variable, renamed capture, nested closure) without a host exception.
- Next: reproduce on Windows only: build Swag Capture with the DevMode compiler, restore a
  by-reference `let` capture in a journey helper, and report the compiler frame of the exception.
- Done when: the reduced build rejects the invalid capture without a host exception in both
  compiler configurations, and valid enclosing-context captures still compile.

### compiler.frontend.007 — Suppress dependent errors while keeping independent diagnostics

- Evidence: [the semantic wait checker](../Compiler/Sema/Helpers/SemaCycle.cpp)
  suppresses stalled dependency reports once an error is known. Failed constants, aliases,
  field types, return types, impl blocks, enums, generic bodies and `#static if` conditions
  leave each a single report beside an independent error
  (`errors/sema/cascade_independent_errors.swg`). A failed `using` still hides an independent
  unknown name that follows it, since it could have supplied the name. A module that fails to compile stops its importers from being analyzed.
- Next: find a cascade from a generic, imported or generated declaration that reports a second
  error. Probe an imported generic instance of a failed declaration and a mixin declaration
  that names a failed one. Only then decide whether a failed `using` may keep hiding every
  later unknown name in its scope.
- Done when: the primary and independent diagnostics remain visible, with no secondary
  report caused by the failed declaration in that fixture.
- Related: compiler.query.001, compiler.query.003.

### compiler.frontend.015 — A native suite run once ended on a Sema error without a diagnostic

- Evidence: a Linux Release `swc` running `tools/linux-tests.py native --build-cfg devmode
  --execution native` stopped three times in semantic analysis with
  `cmd_err_job_failed_silently` ("job 'Sema' returned an error without a diagnostic"), after
  more than 1200 files and no test; every direct rerun, with the DevMode compiler too, passed.
  A job fails silently when a symbol it waits on is ignored (`shouldAbortWait`) and no error
  is recorded yet. `SemaError::ignoreFailedSymbol` now records the error before it ignores
  the duplicate in `addSingleSymbolOrError` and in the overload duplicate check, as
  `ignoreCurrentFunctionOnError` already did. No run reproduced the report, so this window is
  the suspected cause, not a proven one. The report carries the node where the Sema job stopped.
- Next: when the report reappears, read its node. Look for another place that ignores a symbol
  (`setIgnored`) before the diagnostic that explains it is reported, or that returns
  `Result::Error` on an ignored dependency with no error recorded.
- Done when: the silent error is reduced to a cause and a reproducer, and fixed; or a long loop of
  the native stage shows no failure.

### compiler.frontend.017 — Attach precise source replacements to actionable diagnostics

- Evidence: a diagnostic now carries `DiagnosticEdit` (view, physical byte range, replacement) and
  prints it as an `edit` record with a digest of the source it was measured on. A uniquely
  resolved misspelled name (an unknown name, an unknown member) and the exact parser
  corrections (`&&`/`||`/`!` for `and`/`or`/`not`, `func` for `mtd` in an interface) offer one; a tie between names
  and generated, expanded or imported source offer none. [Clang attaches bounded edits through
  `FixItHint`](https://github.com/llvm/llvm-project/blob/main/clang/include/clang/Basic/Diagnostic.h#L78).
- Next: offer an insertion for a missing closing token only when the compiler can place it
  exactly; the token found instead says where the construct ends in no reliable way today, so
  `addReplaceEdit` still accepts no zero-length span. Removals are done: a stray `var` in a struct
  and a repeated access modifier remove the token and the blanks after it (`Diagnostic::addRemoveEdit`).
  `swc fix --edits <saved output>` applies the `edit` records of a run after checking each file's
  digest, previews with `--dry-run`, and refuses every file when one is stale; a query or MCP
  surface for the same records is open (compiler.query.003).
- Done when: selecting a suggestion repairs the diagnosed source span on the matching version,
  and a stale file is refused.
- Related: compiler.query.003, compiler.query.004, compiler.command.002.

### compiler.frontend.027 — An inlined argument is sometimes not a value

- Evidence: on 2026-12-22 one Release build of Prism on Windows, with four other builds running, stopped on
  `softgpu/spirv/decoder.swg:238`, in the inline method `typeOf(index)` that returns `ref .mod.types[index]`:
  `'__inline_arg_66284' is not a value expression`, with the note that it is an integer. The same
  sources and compiler had built twenty minutes earlier, and 43 forced analyses since then passed,
  16 of them with the processor busy.
- Lead: the home of an inlined argument, wider since 7bbb6542c3, is read through a pre-resolved identifier
  whose value flag comes from `setSymbol`. Something clears or replaces that payload while the
  index expression waits for another type.
- Impact: a correct program is rejected, rarely, depending on the order of the semantic jobs.
- Next: make the diagnostic of this case print the payload kind and flags of the node, then repeat
  `sema --rebuild-module` on Prism with several `--num-cores` values until it occurs again.
- Done when: the cause is found and a test forces the job order that exposes it.

### compiler.frontend.030 — A method named without a call crashes the compiler as a variadic argument

- Evidence: the published Linux Release compiler stops with a segmentation fault after `sema ok` on this
  program. Passed to a `u32` parameter, the same expression is refused with a diagnostic.

  ```swag
  struct Rate { value: u32 }
  impl Rate { mtd const numerator()->u32 => .value }
  func sink(values: ...)->u64 => values.count
  #main { let rate: Rate; Swag.require(sink(rate.numerator) == 1) }
  ```

- Impact: forgetting the parentheses in a `Format.toString` argument crashes the build without a location.
  Through `let x = rate.numerator`, the same argument compiles: `x` is a function that has lost `rate`,
  and the program crashed when it formatted such a value.
- Next: refuse a method reached through a value and not called as a variadic argument, and decide whether
  an untyped `let` may drop the receiver without a message.
- Done when: the program above gets a diagnostic that suggests the call, with a sema test.

### compiler.frontend.031 — A returned conditional leaks the fields of its aggregate arm

- Evidence: with `struct H { p: maybe *u32 }` counting its owners in `opPostCopy` and `opDrop`, and
  `struct W { h: H }`, a function `=> e ? {} : {H.make(c)}` answers a value counted twice, and one
  owner is never dropped. `return e ? W{} : W{H.make(c)}` and `e ? {} : {h}` with a local `h` do the
  same. The count is right when the arm is a call, moves its field (`{#move h}`), when the
  conditional initializes a local first, or when an `if` returns each value.
- Lead: the arm is built in a temporary, copied into the return storage, and the temporary is left
  without its drop.
- Impact: silent leaks, and a shared owner that never looks unique again. `slidetheme.swg:99` of Swag
  Scope has the shape.
- Next: compare the lowering of the returned conditional with that of the initialized local, which is
  correct.
- Done when: a native test counts the owners of every form above, in both configurations.

### compiler.frontend.032 — The help on number suffixes shows a retired spelling

- Evidence: `let a = 12abc` reports `lex_err_invalid_number_suffix` with the help "use an apostrophe for
  a literal suffix as in '10'u32'". This spelling is gone: the suffix is written `10_u32`.
- Next: correct the message in `src/Support/Report/Msg/Errors.Lex.msg`, and check the other messages
  for the retired marks of suffixes and of generic arguments.
- Done when: every help of a lexer or parser message shows source that compiles.
- Related: language.design.076.

### compiler.frontend.033 — A `let` array converts to a mutable slice

- Evidence: a function that takes `[..] u8` accepts `a` from `let a = make(n)` without a message, and its
  writes change `a`. When the compiler knows the value, as for `let a: [4] u8 = [1, 2, 3, 4]`, the array is
  in constant storage: the write is lost in a JIT test, and the executable stops on an access violation.
- Evidence: about 20 calls of `Crypto.secureClear` under `bin/std/modules/core/src/crypto` depend on the
  first behaviour to clear secrets that are declared with `let`. A conversion that copies the array
  would leave these secrets in memory without a message.
- Next: declare these secrets with `var`, then reject the conversion of an immutable array to a slice of
  mutable elements, with a note that names the declaration.
- Done when: both forms above are errors, and `core` compiles without them.
- Related: language.design.073.

### compiler.frontend.034 — Refuse a function value that reads a variable it does not capture

- Evidence: `swc` accepts the program below. In devmode the executable stops on an access violation (exit
  code 139). In release the build ends with `cmd_err_native_constant_storage_unsupported`, which names a
  generated function and no source line. `sema_err_local_function_outer_scope_variable` covers a named
  local function, but not this form.

  ```swag
  #[Swag.NoInline]
  func call(f: func(s32)->s32, x: s32)->s32 => f(x)
  #main
  {
      var n = cast(s32, Swag.args().count) + 2
      n += 1
      let r = call(func(x) => x + n, 10)
      Swag.print("n ", n, " r ", r, "\n")
  }
  ```

- Next: report the same error for a function expression without a capture list, with its help about
  closures.
- Done when: the program is an error at `n`, for a `var`, a `let` and a parameter, and a constant of the
  outer function is still accepted.

### compiler.frontend.035 — Refuse to write a field in a `const` method

- Evidence: `struct S { x: s32 }` with `mtd const set() { .x = 5 }` compiles. A call on `let s = S{1}` writes in
  constant storage, and the executable stops on an access violation (exit code 139). The reference
  (`006_002_impl.swg`) says that `mtd const` has a read-only receiver.
- Evidence: `native/specops/operator_cast.swg` counts its calls in a field from a `const` method, so it
  depends on the defect.
- Evidence: the compiler written in Swag follows the reference, and rejects these other sources for that reason, on
  2026-12-23: `jit/compiler/generic_specialization_drop_isolation.swg:165`, and under `native/`
  `compiler/generic_specialization_drop_isolation.swg:165`, `operators/self_pointer_literal.swg:33` and
  `specops/operator_slice_extra.swg:137`. Each one takes the address of a field, or a slice of it, that can be written.
- Next: treat the receiver of a `const` method as read-only storage for assignments, `ref` and calls of
  methods that are not `const`, then correct the sources that this rejects.
- Done when: the method above is an error at the assignment, and `core` and the unit tests compile.

### compiler.frontend.036 — Keep the attributes of a struct off its fields

- Evidence: the assertion of this program fails, as the field shows `OnlyStruct`. The compiler refuses the
  same attribute when the source writes it on the field, with `sema_err_attribute_usage`.

  ```swag
  #[Swag.AttrUsage(Swag.AttributeUsage.Struct)]
  attr OnlyStruct()

  #[OnlyStruct]
  struct Point { x: s32 }

  #main { Swag.assert(#typeof(Point).fields![0].attributes() == null) }
  ```

- Next: give a field only the attributes that are written on it, then check enum values and function
  parameters, where the same was observed without a reduced program.
- Done when: the assertion holds, and a test covers fields, enum values and parameters.

### compiler.frontend.037 — Evaluate `#defined` on a member of an unknown name

- Evidence: `#main { Swag.print(#defined(Zork.a.b), "\n") }` ends with "internal compiler error: job 'Sema'
  returned an error without a diagnostic".
- Next: treat a failure on any part of the path as "not defined", as for a single name.
- Done when: the program prints `false`, and a test covers an unknown first, middle and last part.

### compiler.frontend.038 — Keep the tag of a generic tagged union

- Evidence: a specialization of `union Maybe!{T}(Kind)` is refused with `sema_err_tagged_case_outside_tagged_union`
  on its own `case`, while the same union without a parameter is accepted.

  ```swag
  enum Kind { None, Number }
  union Maybe!{T}(Kind) { case .Number: value: T }
  func get(v: Maybe!{f64})->f64
  {
      Swag.assert(v is .Number)
      return v.value
  }
  #main { Swag.print(get(.Number{1.5}), "\n") }
  ```

- Next: see whether the copy of the declaration for a specialization keeps the type between parentheses.
- Done when: the program prints `1.50000000`, and a test covers a generic tagged union with one and with
  two specializations.

### compiler.frontend.039 — End the proof of `unwrap` with its block in a function literal

- Evidence: in a function literal, `unwrap` inside an `if` still proves its path after the `if`. The same code
  in a named function is refused with `sema_err_cannot_cast`.

  ```swag
  struct Item { value: s32 }
  struct Holder { item: maybe *Item }
  func show(item: *Item) { Swag.print(item.value) }

  #main
  {
      let test = func(holder: *Holder, flag: bool)
      {
          if flag { show(unwrap holder.item) }
          show(holder.item)     // Accepted, though nothing proves it when `flag` is false
      }

      var holder: Holder
      test(ref holder, false)
  }
  ```

- Next: compare how the frames that hold the narrowing facts are opened for the body of a function literal and
  of a named function.
- Done when: the second call is refused in both, and a test covers a function literal and a closure.

### compiler.frontend.040 — Refuse a method that writes a literal whatever the literal holds

- Evidence: read on Linux, 2026-12-23, `swc sema`. A method without `const` is refused on a literal of constants
  and on the result of a function, and accepted on a literal that holds a run-time value. What it writes is lost
  in the three cases.

  ```swag
  struct S { x: s32 }
  impl S { mtd put()->s32 { .x = 1; return .x } }

  func constant()->s32 { return S{3}.put() }          // Refused: 'put' needs a receiver of type '*S'
  func given(k: s32)->s32 { return S{k}.put() }       // Accepted
  ```

- Next: give a literal the same rule in both cases. The proposal is to refuse both, as the compiler written in
  Swag does: the receiver must then be a variable, which shows that it changes.
- Done when: both functions get the same answer, and a test covers a literal and the result of a function.

### compiler.frontend.041 — Assigning a moved String copies its bytes

- Evidence: `target = #move source` between two `String` values keeps the buffer of `source` when it
  declares `target`, but calls `String.opSet(value: maybe string)` through the implicit `opCast` when
  `target` already exists, for locals and fields alike. The bytes are copied and `source` keeps its text.
  A `String` field of an aggregate literal copies too. `Array`, which no `opSet` accepts, moves.
  The ODT reader copied its whole projection twice for each note that way, and spent most of the load
  of a long text there. It now exchanges the strings with `Core.swap`.
- Next: resolve an assignment marked `#move` whose value has the exact type of its target as a move, as the
  storage modifiers `#nodrop` and `#relocate` already do (`bin/unittests/native/operators/lifecycle_move.swg`).
  Then search `bin/` for `= #move` on strings.
- Done when: the four forms (local or field on each side) and the aggregate literal keep the buffer and empty the
  source, in JIT and native execution.
- Related: language.design.057, language.design.058.

### compiler.frontend.042 — A generic method is also specialized with the type of a later pointer argument

- Evidence: this program fails to compile with "while checking generic function 'put' with T = H". The argument
  that gives `T` is `[*] f32`. The method has the right `T` when its body compiles for both types, or when the
  call names it (`put!{f32}`).

  ```swag
  struct H { a: u32 }
  struct D { x: u32 }
  impl D { mtd put!{T}(output: [*] T, header: *const H) { #assert(#typeof(T) == f32) } }
  #main { var d: D; var h: H; var o: [4] f32; d.put(cast([*] f32, ref o), ref h) }
  ```

- Impact: a correct call is refused, with an error inside a specialization that nothing asked for.
- Lead: the receiver is not in the argument list, so one of the attempts pairs each parameter with the argument
  after its own, and the body of that attempt is checked. Start at `src/Compiler/Sema/Generic/SemaGeneric.Deduce.cpp`.
- Next: find the attempt that pairs `output` with `header`, and drop it before its body is checked.
- Done when: the program above compiles, with a sema test.

### compiler.frontend.043 — A recursion of generic functions called with constants never ends the analysis

- Evidence: this valid program keeps `swc` busy forever, in `devmode` and `release` alike:

  ```swag
  func even!{T}(n: T)->T => n == 0 ? 1 : odd!{T}(0)
  func odd!{T}(n: T)->T => n == 0 ? 0 : even!{T}(0)

  #main
  {
      discard odd!{s32}(1)
  }
  ```

  The same program without the generic parameters runs. A call with constant arguments waits for the purity
  of its callee through `Sema::waitSemaCompletedOptional`, and the body of a generic instance is analyzed by a
  nested `Sema` that shares the task of its parent. `releaseOptionalWaits` releases the wait on the `Sema` of
  the job, while the nested one keeps an empty `releasedOptionalWaits_` and waits again. A debugger shows the
  two addresses alternate. The loop also hides ordinary errors: with a duplicate `struct` in a large module, the
  compiler ran until the cycle check was forced, and then printed the error.
- Next: release the wait on the `Sema` that asked, or keep the released symbols where nested ones share
  them, in the task context for example. `Sema::waitPostCopyDecided` waits the same way.
- Done when: the program above runs, an unknown name added to it is reported, and a test covers both.

### compiler.frontend.044 — An inferred function literal body fails without a diagnostic in a generic call

- Evidence: this program stops on `internal compiler error: job 'Sema' returned an error without a diagnostic`
  at the `return`:

  ```swag
  func apply!{T}(value: T, change: func(T)->s32)->s32 => change(value)

  #main
  {
      discard apply(1, func(a) { return a })
  }
  ```

  It compiles with `func(a)->s32 { return a }`, with `func(a) => a`, and when `apply` is not generic.
  `Slice.sort(items, func(a, b) { return a.x <=> b.x })` fails for the same reason.
- Next: find what the body is analyzed against before `T` is known, and either wait for the type of the
  parameter or infer the result from the `return`, as the arrow form does.
- Done when: the program runs and a test covers it, and a body whose result does not fit reports an error.

### compiler.frontend.045 — Refuse a read-only field as a writable interface

- Evidence: in `struct H { s: S }`, `func f(p: *const H) { let i: I = p.s }` compiles, and so does `let i: I = .s`
  in a `mtd const`. A method of `I` can then write the field. `p.l[1]`, `deref p` and a field of a `let` are
  refused with `sema_err_cannot_cast_const`, as they should be.
- Evidence: `swcs` refuses the field of a read-only place. It accepts the field of a `let`, which is the
  opposite mistake.
- Next: give the field of a read-only place the `const` that an element of an array already gets.
- Done when: both compilers refuse the two forms, unless the interface is `const`.

### compiler.frontend.046 — A `using` of an imported module fails from time to time

- Evidence: on 2026-12-24, on Windows 11, `swc build --rebuild --module tools/compiler/swcs -bc release` failed 1 time in
  14 on the same sources, and once more just before, whose message was not kept. It stops at
  `tools/compiler/swcs/src/main.swg:1:13` with `sema_err_using_not_scope`: `'using' needs a namespace, struct, or enum,
  but 'Compiler' is neither`. The other runs pass, so `Compiler` is resolved before the import has published its
  namespace, or to another symbol of that name.
- Next: print the kind of the symbol that was found. Then make a `using` wait for the namespaces of the imports.
- Done when: 200 builds in a row pass.
- Related: std.compiler.020, whose first `swcs` comes from this build.

### compiler.frontend.047 — Give an imported struct one identity in a type test

- Evidence: on 2026-12-24, on Windows 11 in release, `bin/apps/modules/swagscope/tests/cases/functional/viewers/markdown/links.swg:23`
  fails each time. The interface under the pointer holds an `InlineView`, whose name `Swag.kindOf` gives, but
  `w is Markdown.InlineView` is false. It fails since `InlineView` of
  `bin/std/modules/gui/src/controls/markdown/inlineview.swg` is public (commit `e2f2644e88`). It passes with `swcs`.
- Next: compare the descriptor of the type that `gui` stores in the interface with the one that `swagscope` tests.
- Done when: the test passes with `swc`, or `src/` is removed.
- Related: compiler.codegen.017

### compiler.frontend.048 — The parameter types of a generic method are looked up where it is called

- Evidence: this program stops on `unknown name 'Box'`, at the parameter of `put`:

  ```swag
  namespace Inner
  {
      struct Box!{T} { value: T }
      struct Tool { used: u32 }

      impl Tool
      {
          mtd put!{T}(box: *Box!{T}, value: T) { box.value = value }
      }
  }

  #main
  {
      var box: Inner.Box!{s32}
      var tool: Inner.Tool
      tool.put(ref box, 5)
  }
  ```

  It runs with `tool.put!{s32}(ref box, 5)`, and when the call is in `Inner`. `soundfile.decode.swg` of the audio
  module gives the argument of `Ac3DecodePipeline.prepare` for that reason.
- Next: resolve the names of the signature in the scope of its declaration while the arguments are inferred.
- Done when: the program runs and a test covers it.
