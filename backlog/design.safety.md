# Strict safety

These entries follow the [strict safety design](../docs/design/safety/README.md) and its
[migration](../docs/design/safety/migration.md). A step gets its entries when the one before it has passed its gate.

## Entries

### design.safety.001 — Measure what strict safety would cost

- Evidence: the design rests on goals and not on measures. The analysis of the views adds 14 to 18% to the
  instructions of the semantic pass, 8 to 9% without the summaries of the calls (std.compiler.029). The workspaces
  have 54,905 functions, 2,505 pointer fields, 684 uses of locks and 383 mutable globals.
- Next: answer the four questions of [step 0](../docs/design/safety/migration.md#step-0-measure-before-building)
  without a change of the language: the share of functions that need a clause, the cost of a checker with two walks,
  the cost of the tests that stay in `release`, and the callbacks of `gui` that can release a window.
- Done when: the four numbers are in this entry, with the commands that give them.
- Related: std.compiler.029, std.compiler.046, std.compiler.047, std.compiler.050, language.design.067,
  language.design.071, language.parallelism.014, language.parallelism.015, language.parallelism.016

### design.safety.002 — Take the decisions of the strict safety design

- Evidence: the design lists six [decisions](../docs/design/safety/README.md#decisions-to-take): the clauses after
  `where`, the tests in `release`, `ends any`, `Up` in a collection, the clauses on private functions, and the end of
  the old rules.
- Next: the owner chooses, with the numbers of design.safety.001.
- Done when: each decision is in the design as a choice and no longer as a question.
- Related: design.safety.001
