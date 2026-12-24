# Strict safety

These entries follow the [strict safety design](../docs/design/safety/README.md) and its
[migration](../docs/design/safety/migration.md). A step gets its entries when the one before it has passed its gate.

## Entries

### design.safety.001 — Measure what strict safety would cost

- Evidence: the design rests on goals and not on measures. The analysis of the views adds 14 to 18% to the
  instructions of the semantic pass, 8 to 9% without the summaries of the calls (std.compiler.029). The workspaces
  have 54,905 functions, 2,505 pointer fields, 684 uses of locks and 383 mutable globals.
- Evidence: measured on 2026-12-24 ([measures](../docs/design/safety/measures.md)). A clause is needed by 14% of the
  functions of `core`, 44% of `gui`, 58% of `swagvault` and 32% of all, for a limit of 20%. The memory checker takes 11
  to 25% of the instructions of today's analyses, for a limit of 50%. The tests of indices and integers cost 17% on the
  median and 75% on the worst program, for limits of 3% and 10%. `ends any` is needed by 8% of the functions of `gui`,
  and 3% of the functions of the 13 modules are refused, nearly all correct in a sample of 26.
- Evidence: the commands were `sema --module <module> -bc release -j 1 --rebuild` with the prototype, under
  `valgrind --tool=callgrind` for the instructions, and `bench/compression-benchmark`, `bench/video-benchmark` and
  `sema` built with the tests of `Swag.SafetyWhat.BoundCheck` and `Overflow` only. The prototype is not in the
  repository, so these commands cannot be repeated without it.
- Next: measure the cost of the threads, the levels and the values with their own step, and the one of the tests after
  std.compiler.050.
- Done when: the cost of the threads, the levels, the values and the remaining tests is in this entry.
- Related: std.compiler.029, std.compiler.046, std.compiler.047, std.compiler.050, language.design.067,
  language.design.071, language.parallelism.014, language.parallelism.015, language.parallelism.016

### design.safety.002 — Take the decisions that are left in the strict safety design

- Evidence: seven [decisions](../docs/design/safety/README.md#taken) were taken on 2026-12-24. One is left: whether code
  that is not strict stays in the language at the end.
- Next: the owner chooses before step 6.
- Done when: each decision is in the design as a choice and no longer as a question.
- Related: design.safety.001, design.safety.003

### design.safety.003 — Build the foundation of strict safety

- Evidence: every checker of the [migration](../docs/design/safety/migration.md#step-1-foundation) reads the same table of
  signatures, which does not exist. `where` already takes a condition on the type of a generic parameter.
- Evidence: a function can have clauses since 2026-12-24. `src/semantic/clause.swg` reads them with the signature into
  `Program.clauses`, where each place is a parameter, a global or a type followed by its fields, `using` ones included.
  The interface of a module has them as they are written. Nothing uses them yet.
- Evidence: left out of the clauses for now: a type `func` or closure cannot have one, `where <condition>` on a value
  that is only known when the program runs is still refused, and the names after `locks`, `waits` and `on` are not looked
  for, since levels and executors do not exist. The first one is for the memory checker, the second one for the values,
  the third one for the threads.
- Evidence: `#[Swag.View]`, `#[Swag.Up]`, `#[Swag.Trusted("...")]` and `#[Swag.StrictSafety]` exist since 2026-12-24, and
  `swc audit` counts them with the clauses: `swc audit --workspace std` finds 2,204 pointer fields without a mark in 0.14 s.
  The compiler refuses a mark on a field that cannot have it, and nothing else. `Swag.Strict` was taken: it keeps an alias
  apart from its target. `Swag.Owns` stays for what an `opDrop` releases by hand.
- Evidence: `Core.Own`, `Core.Children`, `Core.Handle` and `Core.HandleTable` exist since 2026-12-24. The links of
  `Children` follow an owner that moves. An insertion that would make a circle panics in every configuration, but only
  when the owner and the child have the same type. Two rules need the compiler: nothing else than `Children` holds an
  object with an `Up` field, and the links are cleared before the first field of the owner is released, where today they
  are when the field `Children` is.
- Next, in this order: what the end of each type does, in the table; `swc fix --clauses`;
  in `swc audit`, the tests that stay in the program (std.compiler.050 counts them) and the modules that are imported.
- Done when: the tool has written the clauses of `swagvault` and `core`, both programs are the same as before, and `sema`
  is not slower.
- Related: design.safety.001, std.compiler.046, std.compiler.047
