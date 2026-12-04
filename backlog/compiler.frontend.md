# Compiler Frontend Backlog

This file owns lexer, parser, semantic analysis, type resolution, and diagnostic work. Workspace scheduling and reuse belong in [compiler.build.md](compiler.build.md); code emission belongs in [compiler.codegen.md](compiler.codegen.md).

### compiler.frontend.001 — Imported generic bodies intermittently duplicate a binding

- Evidence: a six-worker DevMode script smoke (`tools/scripts.bat dm smoke`) once stopped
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
  Release runs with six workers have not reproduced it.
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

### compiler.frontend.004 — An imported generic method once lost its own parameter

- Evidence: a forced standard-library rebuild once stopped with `unknown symbol 'arr'` inside
  `Array.opSet(arr: const [..] T) where Reflection.canCopy(T)` of the generated core API
  (`array.swg`), while checking `Array` with `T = u8` for a dependent rebuilt against a
  just-republished core API. The parameter is declared on the line above, and an unchanged
  rerun passed. Isolated replays, `--randomize` seeds and multi-process rounds never
  reproduced it, so the race looks internal to sema of a generic method instantiated from an
  imported API that several modules share.
- Next: the DevMode compiler stops at the wait itself when a body waits on one of its own
  parameters (`Sema::waitIdentifier`), naming the function. When it fires, keep the failing
  process's full log and rerun that exact command under `--randomize --seed` sweeps.
- Done when: the ordering is proved safe by construction or the race is reproduced and fixed
  with a regression case in the `workspace` suite.
- Related: compiler.frontend.001

### compiler.frontend.005 — Reject invalid closure captures without a host exception

- Evidence: while compiling a Swag Capture journey with both a by-reference capture of a `let String` and an unqualified `.main` capture expression, `swc.exe` reported the source diagnostics but also raised `0xC0000005` during semantic parsing at the capture expression. Correcting the source removed the exception.
- Evidence: Linux Release also faults in `buildClosureCaptureSymbols` while resolving
  `func|layout = .layout, target|` passed directly to the generic print worker. The closure
  has only value captures. A standalone native test reproduced the fault as an assertion on an
  invalid capture type when `.value` was captured through an explicit alias in a generic callback.
  Closure capture initializers now resolve in the enclosing function context before entering the
  closure body; the regression passes in JIT and native execution with both DevMode and Release
  compilers. Binding `.layout` to a named local before capturing it avoids the original fault.
- Reductions: the by-reference capture of a `let string` remains an expected-diagnostic fixture.
  Resolving closure capture initializers in the enclosing scope makes the former `.main` negative
  case valid; it now runs as a positive native regression beside the generic `.value` capture.
- Next: recover the original Swag Capture journey and reduce its by-reference `let String` capture
  to explain the remaining host exception.
- Done when: the remaining by-reference failure is explained and regression coverage verifies its
  intended behavior under both compiler executables.

### compiler.frontend.006 — Verify runtime fault evidence across Windows run modes

- Evidence: the [bounds and panic fixtures](../src/Unittest/Compiler/Test.Compiler.Failure.cpp)
  exercise index, slice and count faults in scripts, JIT tests and native tests on Linux.
  Windows needs execution coverage for the same diagnostics and termination paths.
- Next: run the DevMode filesystem tests on Windows. Check that the native runner records
  the failed test and that a script reports the fault once and runs its drop hooks.
- Done when: the decisive values and original source location agree across the three modes,
  and a compile-time panic remains distinguishable from a script runtime panic.
- Related: compiler.command.test.001, compiler.command.002, compiler.safety.032.

### compiler.frontend.007 — Suppress dependent errors while keeping independent diagnostics

- Evidence: [the semantic wait checker](../src/Compiler/Sema/Helpers/SemaCycle.cpp)
  suppresses stalled dependency reports once an error is known. Pending identifier lookups
  still report individually. Ordinary failed aliases, initializers and function signatures
  already leave independent errors visible.
- Next: reduce a cascading error from generic, imported or generated declarations to a
  fixture alongside an independent error. Suppress the dependent lookup only when it can
  be linked to the failed declaration or publication.
- Done when: the primary and independent diagnostics remain visible, with no secondary
  report caused by the failed declaration in that fixture.
- Related: compiler.frontend.006, compiler.query.001, compiler.query.003.

### compiler.frontend.008 — Read every node reference through the syntax tree that owns it

- Evidence: a node reference is an offset local to one Ast, and `Ast::node` does not check
  ownership, so a reference read through another file's tree silently names an unrelated node
  (commit 99598d64 fixed one such read for explicit generic arguments).
  Three paths remain, found by reading; none is observable with today's compilers (release
  and DevMode pass every reproducer below):
  - A generic type parameter deduced only from a float default (`func(T) f(x: T = 1.5)`,
    called as `f()` from another file) records the default's clone as `diagRef`: the clone is
    made in the declaration's tree (`deduceGenericFunctionArgs`,
    [SemaGeneric.Deduce.cpp](../src/Compiler/Sema/Generic/SemaGeneric.Deduce.cpp), defaults
    loop). Since 99598d64, `materializeGenericArgs` hands `finalizeResolvedGenericType` the
    caller's Sema, which reads that `diagRef` in the caller's tree and may `setConstant` an
    unrelated caller node. Before 99598d64 the default case was right and the deduced-argument
    case was wrong: a `GenericResolvedArg` does not record which tree its `diagRef` belongs to.
  - `Sema::tryCreateDeclSema` ([Sema.cpp](../src/Compiler/Sema/Core/Sema.cpp)) picks the tree
    from the symbol's source view, which every generic, `where` and deduction path reaches
    through `tryCreateSemaForGenericDecl`, `tryCreateSemaForSymbolDecl` and
    `SemaDeclHelpers::tryCreateForSymbol`. `resolveFunctionDecl`
    ([SemaInline.cpp](../src/Compiler/Sema/Helpers/SemaInline.cpp)) documents why that is wrong
    for a declaration cloned by an expansion: the clone keeps its source location but lives in
    the tree it was expanded into. A generic declared inside a macro or mixin body would read
    its declaration at a foreign offset; compiler.frontend.009 currently hides this path.
  - `SemaAstLookup::resolveValidNodeAst` ([SemaAstLookup.h](../src/Compiler/Sema/Helpers/SemaAstLookup.h))
    guesses the owner by bounds and prefers the clone source. In two large trees most
    references are in bounds in both, so a caller-tree reference cloned with a foreign
    `sourceAst` would clone a source node. Every caller in `SemaClone.cpp` and `SemaInline.cpp`
    is safe only while it passes source-tree references; the one caller-tree reference
    (`binding->exprRef` under `resolveBindingExprWithParentBindings`) is dead code today.
    `cloneIdentifier` already finds its node by pointer (`tryFindNodeRef`), which is exact.
- Next: store the owning `Ast*` beside `GenericResolvedArg::diagRef` and read it through that
  tree, with a regression pair in `errors/sema` or `sema` like
  `sema_err_generic_cross_file_args_*` (a float default deducing `T`). Then make
  `tryCreateDeclSema` choose the tree that holds the declaration pointer, as
  `resolveFunctionDecl` does, and have `resolveValidNodeAst` callers pass the owning tree
  instead of guessing it from bounds.
- Done when: generic instantiation, deduction and cloning read each reference through the
  tree that owns it, no tree is chosen from a source view or from bounds, and the
  cross-file default fixture passes.
- Related: compiler.frontend.004, compiler.frontend.009.

### compiler.frontend.009 — A generic function declared in a macro or mixin body hangs the compiler

- Evidence: this file, compiled alone with `swc test -d`, prints nothing and never finishes
  (release and DevMode, killed after 20-40 s, also with `-j 1`). The same body with
  `#[Swag.Mixin]` hangs; a non-generic local function and an `#[Swag.Inline]` callee pass.

  ```swag
  #[Swag.Macro]
  func macTwice(v: s32)->s32
  {
      func(T) twice(x: T)->T => x + x
      return twice(v)
  }

  #test
  {
      Swag.require(macTwice(21) == 42)
  }
  ```

- Next: run the DevMode compiler under a debugger on that file and read which wait the
  instantiation of `twice` blocks on; the semantic wait checker reports nothing.
- Done when: the case compiles or reports a diagnostic, with a `sema` fixture for both the
  macro and the mixin form.
- Related: compiler.frontend.008.

### compiler.frontend.010 — A paused macro local function restarts its whole expansion forever

- Follows: compiler.frontend.009 (generic local function in a `#[Swag.Macro]` body hangs).
- Evidence: the reproducer spins one core with no output while RSS grows about 10 MB/s. Three
  `gdb` samples of the DevMode compiler all sit under one `Sema::exec` →
  `semaCallExprCommon` → `SemaInline::tryInlineCall`: the clone, `createInlineResultVariable`,
  and `predeclareInlineLocalFunctions` → `Sema::prepareFunctionSignature`. Breakpoints show
  `prepareFunctionSignature` returning `Pause` from
  [SemaInline.cpp](../src/Compiler/Sema/Helpers/SemaInline.cpp) line 2342 after
  `Sema::waitIdentifier` on the parameter type `T` (`Match::match` from
  `AstIdentifier::semaPostNode`).
- Cause 1, generics dropped: `tryInlineCall` clones the macro body with
  `CloneContext{bindings, {}, false, declAst, false, true}` (line 3214), so
  `preserveFunctionGenerics` is false and `AstFunctionDecl::semaClone`
  ([SemaClone.cpp](../src/Compiler/Sema/Helpers/SemaClone.cpp) lines 1746-1754) clears
  `spanGenericParamsRef`. The cloned `twice` is an ordinary function whose `x: T` names an
  undeclared `T`. Generic instantiation passes `true` instead
  ([SemaGeneric.Instance.cpp](../src/Compiler/Sema/Generic/SemaGeneric.Instance.cpp) line 444).
- Cause 2, livelock instead of a diagnostic: `predeclareInlineLocalFunctions` runs at line 3383,
  after the body clone, the `__inline_result` local, the payload and the pushed scopes. A pause
  there resumes the call node, and `tryInlineCall` starts again with a fresh clone and fresh
  symbols. Those symbols set the compiler's changed flag, so `Sema::waitDone`
  ([Sema.cpp](../src/Compiler/Sema/Core/Sema.cpp) line 2198) takes `consumeChanged()`, resets
  the loop guard and wakes every sleeper. The wait checker is never reached. A non-generic
  local `func twice(x: Undeclared)->s32 => 0` in a macro hangs the same way, while the same
  declaration in an ordinary function reports `sema_err_unknown_symbol` at once. A generic
  local that is declared but never called in an expanded macro also hangs.
- Next: preserve function generics for local function declarations in the inline clone (pass
  `true` or set `cloneContext.preserveFunctionGenerics` for macro and mixin bodies), so
  `AstFunctionDecl::semaPreNode` skips the generic root. Make the expansion restart-safe: on a
  pause, either retry `predeclareInlineLocalFunctions` on the existing substitute instead of
  re-cloning, or predeclare before any symbol is created. Then an unresolved signature name
  reaches the wait checker and reports once.
- Done when: the compiler.frontend.009 reproducer passes for `#[Swag.Macro]` and
  `#[Swag.Mixin]`, and a macro local function with an unknown parameter type reports
  `sema_err_unknown_symbol` without hanging, under both compiler executables.
- Related: compiler.frontend.009, compiler.frontend.007.

### compiler.frontend.011 — A nested function inherits its parent's Inline, NoInline, Macro and Mixin

- Evidence: an `#[Swag.Mixin]` local function inside an `#[Swag.Inline]` function is rejected,
  although the two attributes sit on different declarations:
  ```swag
  #[Swag.Inline]
  func outer(x: s32)->s32
  {
      #[Swag.Mixin]
      func inc(v: s32)->s32 { return v + 1; }
      return inc(x)
  }
  ```
  `swc test -f a.swg` reports `a.swg:4:7-17: error[sema_err_attribute_inline_macro_mixin_conflict]:
  'Swag.Inline', 'Swag.Macro', and 'Swag.Mixin' are mutually exclusive`. A `#[Swag.Macro]` local
  in an `#[Swag.Inline]` function fails the same way, and an `#[Swag.Inline]` local in an
  `#[Swag.NoInline]` function reports `sema_err_attribute_inline_noinline_conflict`. Without a
  conflicting attribute the local function silently takes its parent's Inline or NoInline. The
  language reference (`010_002_predefined_attributes.swg`) describes these attributes per
  function and states no inheritance by nested declarations, so this is not by design. Found
  while optimizing `bin/std/modules/core/src/text/atod.swg`.
- Cause: `AstFunctionDecl` body entry
  ([Sema.Function.cpp](../src/Compiler/Sema/Ast/Sema.Function.cpp) lines 703-705) seeds the body
  frame with the whole `sym.attributes()` and strips only `Propagate`
  (`keepPropagateOutOfNestedDeclarations`, line 475). A nested declaration then starts from
  that list: `Symbol::registerAttributes`
  ([Symbol.cpp](../src/Compiler/Sema/Symbol/Symbol.cpp) line 370) publishes it, and
  `validateRtAttributeConstraints`
  ([Sema.Attributes.cpp](../src/Compiler/Sema/Ast/Sema.Attributes.cpp) lines 174-197) checks the
  local's own attribute against the inherited flags. The compiler-body frames
  ([Sema.Compiler.Body.cpp](../src/Compiler/Sema/Ast/Sema.Compiler.Body.cpp) lines 465 and 516)
  copy the attributes the same way.
- Next: generalize `keepPropagateOutOfNestedDeclarations` into a filter that also removes the
  flags and instances describing one function's own call contract (`Inline`, `NoInline`,
  `Macro`, `Mixin`, `CalleeReturn`; review `NoReturn`, `Discardable`, `PlaceHolder`) while
  keeping scoped ones (safety, sanity, optimization, call convention). The frame readers of
  `currentAttributes()` only test safety, sanity and call convention, so the filter changes only
  what nested declarations inherit. Apply it at the compiler-body frames too, and add a language
  test with the reproducer above and the NoInline/Inline pair.
- Done when: the reproducer compiles and asserts `outer(1) == 2`, an `#[Swag.Inline]` local
  inside an `#[Swag.NoInline]` function compiles, and a plain local function in an
  `#[Swag.Inline]` function is not itself marked Inline, under both compiler executables.
