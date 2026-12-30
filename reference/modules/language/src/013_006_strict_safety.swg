#global #[Swag.StrictSafety]
#global private

/**
# Strict Safety

Put `#global #[Swag.StrictSafety]` at the start of a source file to enable strict
checking for that file. The compiler checks the file in `devmode`, `release`
and `release-safe`. It checks how a function body uses storage and synchronization
against the signature clauses that tell its callers about those effects.

Runtime guards still follow the build configuration. They are enabled by default
in `devmode` and `release-safe` and disabled by default in `release`.
See [Runtime Safety Checks](#_013_002_safety_swg_Runtime_Safety_Checks) for settings, assertions and
value argument stability.

## What the tests check

| Check | Verification |
| --- | --- |
| A view used after the call that ends its storage is refused. Replacing an owned child allows the caller to use the new child. | [Ended views](https://github.com/swag-lang/swc/blob/master/tests/strict/memory/memory.release.swg), [replacement](https://github.com/swag-lang/swc/blob/master/tests/strict/memory/memory.end_before_new.swg) |
| Reading a value after moving it is refused. | [Moved values](https://github.com/swag-lang/swc/blob/master/tests/strict/memory/memory.move.swg) |
| Indexing an unbounded pointer and copying a range of unproven length require a proof or a trusted boundary. | [Raw operations](https://github.com/swag-lang/swc/blob/master/tests/strict/memory/memory.raw_operations.swg) |
| Access to guarded storage requires the corresponding lock. Two tasks that can run concurrently cannot both capture the same local by reference for writes. | [Guarded storage](https://github.com/swag-lang/swc/blob/master/tests/strict/threads/threads.guarded.swg), [task writes](https://github.com/swag-lang/swc/blob/master/tests/strict/threads/threads.two_tasks.swg) |
| A caller must establish the checked conditions of the function it calls. | [Checked conditions](https://github.com/swag-lang/swc/blob/master/tests/strict/values/values.conditions.swg) |
| An enabled bounds guard traps a runtime index or range outside a sized array, slice or string. | [Bounds guard](https://github.com/swag-lang/swc/blob/master/tests/safety/corpus/cwe125_out_of_bounds_read.swg) |

## Where the checks stop

A strict caller relies on the signature of a function defined in another file.
When that file has no strict marker, the compiler does not compare the clauses
with the body under the strict rules. A foreign function has no Swag body to
verify. A `#[Swag.Trusted(reason)]` scope records a proof obligation for the
reader. A `#[Swag.NeedsTrust(reason)]` declaration tells callers what they must
establish in such a scope. Use `swc audit` to locate unmarked files and these
trust boundaries.

The [safety corpus](https://github.com/swag-lang/swc/tree/master/tests/safety/corpus)
records remaining gaps, including limits on which allocation lifetimes the
compiler and instrumented runtime can follow.
*/
