# Test Command Backlog

This file owns test selection and failure reports provided by compiler test commands.

### compiler.command.test.001 — Rerun one failed test by stable identity

- Evidence: file and tag filters and per-test events already exist. An
  [anonymous JIT test](../src/Main/Command/Command.Test.cpp#L675) is reported with its source
  location, but moving it changes that identity and a file filter can rerun its neighbors. The existing no-match diagnostic covers file and tag filters.
- Next: add an explicit test name or stable ID, with exact selection and a printed
  reproduction command carrying its workspace, module, effective preset, backend and
  explicit test inputs. Summarize selected, executed, failed and unexecuted tests,
  distinguishing a failed test from later tests skipped when the run had to stop.
- Done when: a printed command reruns one reported failure after a line-only edit and
  the result clearly identifies unmatched selections and incomplete runs in JIT and native.
- Related: compiler.command.test.002, compiler.command.002.

### compiler.command.test.002 — Show both values of a failed test comparison

- Evidence: `Swag.check(actual == expected)` reports the expression but gives no values
  for a failure such as 11 versus 10. [Existing verdicts](../bin/runtime/intrinsics.swg#L14)
  already distinguish stopping at a failure from recording it and continuing.
- Next: add a comparison assertion or a lowering of comparisons in test checks that
  captures each operand once and prints bounded values on failure. Start with scalars and
  strings, then locate the first differing element of a sequence.
- Done when: the report includes actual and expected values at the same source location
  in JIT and native tests, and evaluation-order tests prove operands and overloaded
  comparisons execute exactly once.
- Related: compiler.command.test.001.

### compiler.command.test.003 — List tests selected for a configuration

- Evidence: `--test-file` and `--test-tag` influence execution, but the command has no discovery mode
  that lists their selected tests before running their bodies. [Go exposes `go test -list`](https://pkg.go.dev/cmd/go#hdr-Testing_flags).
- Next: expose the normal discovery and filtering path as a list operation. Report stable identity,
  file, tags, backend and configuration; state the compile-time work that discovery requires.
- Done when: list and execution agree for the same workspace, target, backend and filters, listing
  never runs a test body, and a blocked read-only listing identifies the required compile-time phase.
- Related: compiler.command.test.001, compiler.command.001.

### compiler.command.test.004 — Reproduce test order and repeat stateful suites

- Evidence: the development `--randomize` flag perturbs compiler scheduling, while the JIT
  runner iterates the selected test functions as collected. There is no supported seed for
  test execution order or repeat count. [Go documents `-shuffle` and `-count`](https://pkg.go.dev/cmd/go#hdr-Testing_flags).
- Next: define a reproducible test permutation and an explicit repeat count for JIT and native runs.
  Record the effective seed and specify initialization, teardown and abort behavior for each repetition.
- Done when: a suite that fails only in one order can be replayed from its seed, and repetition
  reliably runs the requested complete trials or reports the trial where execution stopped.
- Related: compiler.command.test.001.
