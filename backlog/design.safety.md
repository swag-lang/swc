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
- Next: the owner reads the numbers in design.safety.002. The cost of threads, levels and values, and the cost of the tests
  after std.compiler.050, remain to be measured with their own step.
- Done when: the decisions of design.safety.002 are taken from these numbers.
- Related: std.compiler.029, std.compiler.046, std.compiler.047, std.compiler.050, language.design.067,
  language.design.071, language.parallelism.014, language.parallelism.015, language.parallelism.016

### design.safety.002 — Take the decisions of the strict safety design

- Evidence: the design lists six [decisions](../docs/design/safety/README.md#decisions-to-take): the clauses after
  `where`, the tests in `release`, `ends any`, `Up` in a collection, the clauses on private functions, and the end of
  the old rules.
- Evidence: two limits do not hold, so the design changes before step 1. The [measures](../docs/design/safety/measures.md)
  suggest four changes: no clause for the locks of the imported modules, clauses of private functions inferred in their
  file, the guarantee in `release-safe` until std.compiler.050 is done, and windows released at the end of the frame. With
  the first two, 21% of the functions still need a clause, and 30% in `gui`: the limit has to move, or `ends` of the
  receiver becomes a default.
- Next: the owner chooses, with the numbers of design.safety.001.
- Done when: each decision is in the design as a choice and no longer as a question.
- Related: design.safety.001
