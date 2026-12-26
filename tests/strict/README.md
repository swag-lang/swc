# Strict safety corpus

Programs for the checkers of [strict safety](../../docs/design/safety/README.md), in sources that start with
`#global #[Swag.StrictSafety]`. A wrong program says each error that it expects, as in `tests/errors`. A right one says none:
it shows that the checker does not refuse too much, and counts as much.

| Directory | Holds |
| --- | --- |
| `memory` | Owners, views, what ends them, and the clauses about them |
| `threads` | What tasks reach, lending, guarded storage, levels and waits |
| `values` | Conditions on values, integers and effects |
| `open` | Cases that the compiler does not judge well yet, with the error that they should have |
| `support` | What the cases need of `core`, with the same names and clauses, since a suite imports no module. It is not strict: it stands for trusted code |

```text
swc suite -d tests/strict/support -d tests/strict/memory -d tests/strict/threads -d tests/strict/values
```

The first three directories always pass. A case starts in `open`, and whoever makes the compiler judge it moves it. A case in `open`
is not a defect that is tolerated: it is the list of what is left, and it is empty when step 2 of the
[migration](../../docs/design/safety/migration.md) ends.

## How a case is written

- One file holds one rule: `<checker>.<rule>.swg`, with the wrong functions first and then the nearest right ones, each after a
  comment that starts with `Right`. A source is `#global public` when a clause is expected, since a private function needs none.
  A file moves as a whole. When only a part of it is judged, cut it in two.
- An error is on the line that does the wrong thing: the read of the view, the event that no clause says, the call. It is not on the
  declaration of the function, except when the signature alone is wrong.
- A name with `.later` at its end is the one of a case that uses syntax or attributes that do not exist yet, as the design writes them.
- The compiler counts a case as `refused` as long as the name of its error is not declared. This is not a failure.

## Names of the errors

The checkers and the cases share these names. A case that needs another one adds it here first.

| Error | When |
| --- | --- |
| `strict_err_ended_view` | A view is read after an event that ended what it shows |
| `strict_err_moved_value` | A value is read after it was moved out |
| `strict_err_escaping_view` | A view leaves for a place that outlives what it shows |
| `strict_err_missing_clause` | The body does what its signature does not say: `ends`, `keeps`, `drops`, `lends`, `locks`, `waits`, `on` |
| `strict_err_one_value` | A slice of several values made from a `*T`, which shows one: a trusted block does not hide it |
| `strict_err_wrong_result` | The result shows something else than the signature says, or the signature must say which parameter |
| `strict_err_shared_argument` | What a call ends or lends can be reached by another of its arguments |
| `strict_err_unmarked_pointer` | A pointer field has no mark |
| `strict_err_up_outside_children` | An object with an `Up` field is held by something else than `Children` |
| `strict_err_possible_circle` | An owner that is found through a handle receives an object that can hold it, and no `Up` field tells |
| `strict_err_lent_storage` | Storage that a task can still reach is used |
| `strict_err_not_sendable` | A value goes to a task that cannot have it |
| `strict_err_shared_write` | Two tasks, or two parts of a parallel loop, can write the same storage |
| `strict_err_unguarded_storage` | Storage that a lock guards is used without this lock, or a global has no case of the table |
| `strict_err_lock_order` | A task waits for a level that is not above what it owes |
| `strict_err_unbounded_wait` | A wait that nobody owes has no time limit |
| `strict_err_stale_value` | A value that was read under a lock decides of a write under another one |
| `strict_err_unproven_condition` | A condition of the callee is not shown at the call |
| `strict_err_effect` | A function does what it says that it never does |
| `strict_err_untrusted_operation` | An operation that only a trusted block can make |

## Programs written at random

`strictwatch.swg`, in the functional tests of the compiler, writes strict functions at random with `StrictWriter`, asks the checkers
about them, and runs them in `StrictWatcher`: an interpreter for tests, which knows which event ended each byte and which task
used it last. A function that the checkers accept and that the watcher stops is a hole. The test fails for the faults that its list
`Judged` says that the checkers find; whoever makes them find another one changes this list.

```text
SWAG_TEST_SEEDS=25 swc test --module std/modules/compiler -bc release -e jit --test-file strictwatch.swg
```

This tries 25 times more programs, and prints the first accepted one of each fault. The watcher learns from `watchView` and
`watchEnd`, in `support`, where a view starts and where an event is.
