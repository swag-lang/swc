# Migration to strict safety

How the [design](README.md) enters the compiler and then the workspaces, with several agents at once. The state of
each step is in [design.safety.md](../../../backlog/design.safety.md).

## What there is to migrate

Counted in the sources on 2026-12-24, without the tests. Patterns of text find these numbers: they give a size, and
miss some forms.

| Module | Functions | Pointer fields | Fields with another view | Uses of locks | Starts of tasks | Atomics | Mutable globals |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `runtime` | 1,635 | 91 | 88 | 60 | 22 | 146 | 30 |
| `linux`, `win32` | 815 | 86 | 0 | 0 | 0 | 0 | 0 |
| `core` | 5,899 | 68 | 66 | 60 | 26 | 96 | 63 |
| `truetype`, `net` | 664 | 15 | 31 | 13 | 4 | 5 | 3 |
| `compiler` | 6,700 | 159 | 201 | 15 | 22 | 54 | 8 |
| `audio` | 1,978 | 88 | 32 | 36 | 13 | 0 | 54 |
| `pixel` | 8,786 | 154 | 227 | 33 | 135 | 11 | 37 |
| `video`, `screen` | 4,830 | 85 | 45 | 17 | 45 | 0 | 0 |
| `gui` | 5,344 | 169 | 312 | 41 | 22 | 11 | 28 |
| `prism` | 7,872 | 584 | 252 | 259 | 116 | 68 | 22 |
| `swagvault` | 691 | 145 | 233 | 45 | 5 | 0 | 8 |
| `swagcapture` | 1,567 | 187 | 717 | 38 | 15 | 1 | 39 |
| `swagscope` | 8,124 | 674 | 3,901 | 67 | 49 | 1 | 91 |
| **All** | **54,905** | **2,505** | **6,105** | **684** | **474** | **393** | **383** |

Three things follow:

- Most functions should need no clause, and a tool writes the others. The size of the program is not the work.
- The work that needs judgment is in the fields with a pointer, the locks and the globals: about 3,600 places. The
  views in fields are mostly texts of `swagscope`, which show constants.
- `swagscope` has the most fields and globals, and `prism` the most locks. They come at the end, once the rest is
  stable.

## Rules for the whole campaign

- `master` stays green. A module becomes strict file by file, with `#[Swag.StrictSafety]` at the top of the file, and then
  with one line in its `module.swg`. A strict file that calls one that is not uses what the analyses of today infer,
  and the audit counts this call.
- The program does the same thing before and after. A change that corrects a defect is a commit of its own, with its
  test.
- No test, image or limit is relaxed. A correct program that the checker refuses is a defect of the checker: it goes
  back to the agent of the checker with a small example, and the module waits or takes another file.
- Trusted blocks are the exception. Each batch gives how many it adds, by module, and somebody else reads them.
- The speed is measured at each step with the same commands, in instructions rather than in seconds. A step that goes
  over a limit of the design stops there.

## Agents

Four agents at most write code at the same time. The machine has four cores: two heavy commands at once, as `heavy`
does today, and each agent runs the focused tests of its own files in between.

| Role | Owns | Never touches |
| --- | --- | --- |
| **Lead** | The design, the grammar, the table of the signatures, the order of the batches, the merges | |
| **Memory** | `semantic/strict/memory/*.swg`: owners, views, events | The other checkers |
| **Threads** | `semantic/strict/threads/*.swg`: what tasks reach, guarded storage, partitions, levels and waits | The other checkers |
| **Values** | `semantic/strict/values/*.swg`: conditions, integers, tests that stay in `release`, effects | The other checkers |
| **Attacker** | The [counterexamples](counterexamples.md) of the design, `tests/strict`, the generator, the interpreter that watches | The checkers. Gets the rules, never the code that checks them |
| **Module agents** | One module at a time, with its tests | The compiler, and the modules of the others |

- Each agent works in its own clone and pushes small batches to `master`, after a merge and the checks of
  `validate-swag-changes`.
- What two agents need is written first by the Lead: the table of the signatures, and the interface of a checker.
  After that, a change of these files is announced before it is pushed.
- The roles of the steps 2 and 4 are not the same people at work twice: an agent that wrote a checker becomes a module
  agent only when the Attacker has no open hole in it.
- Findings go to the backlog, not to messages: another agent can then take the entry.

## Order

```text
0 Measure ── 1 Foundation ─┬─ 2a Memory ──┐
   (Lead)       (Lead)     ├─ 2b Threads ─┼─ 3 Runtime and core ─┬─ 4a pixel, truetype, net
                           ├─ 2c Values ──┤                      ├─ 4b audio, video, screen
                           └─ 2d Attacker ┴──── goes on ─────────├─ 4c compiler
                                                                 └─ 4d gui ─┬─ 5a swagvault, swagcapture
                                                                            ├─ 5b swagscope
                                                                            ├─ 5c prism
                                                                            └─ 5d documentation, examples
                                                                                        └─ 6 Strict by default
```

### Step 0: measure before building

One agent, no change of the language. It answers the questions that can stop everything:

1. How many functions of `core`, `gui` and `swagvault` have a clause that is not the default? The summaries of today
   tell.
2. What does a checker with two walks cost, on places and events only, with these summaries as signatures? This is the
   prototype of 2a, without messages.
3. What do the tests cost that stay in `release`? `bench` in `release` against `release-safe` tells, then with only
   the indices and the integers.
4. How many functions of `gui` need `ends any`, for an object or for a field, and how many of their callers hold a
   view across the call? How many correct functions does the joining of copied variables refuse?

**Gate:** the owner reads the four numbers and takes the [decisions](README.md#decisions). If the prototype is
not under half of today's analyses, or if more than one function in five needs a clause, the design changes before
anything else.

**Result:** measured on 2026-12-24, in [measures.md](measures.md). The prototype is well under half, but 32% of the
functions needed a clause and the tests in `release` cost 17% on the median. The design was then changed, and the owner
opened the gate the same day: the limits and the choices are in [Decisions](README.md#taken).

### Step 1: foundation

The Lead alone, since everything else depends on it.

- The clauses in the parser, the formatter, the documentation and the reference, without a meaning yet.
- The table of the signatures: one word of effects and a short list of places for each function, in the interface of a
  module too, and what the end of each type does.
- `Own`, `Children`, `Handle`, `Up`, the marks of fields, `#[Swag.Trusted]`, `#[Swag.StrictSafety]`.
- `swc fix --clauses`, from the analyses of today, and `swc audit`.

**Gate:** clauses written by the tool in `swagvault` and `core`, the same program after as before, and `sema` not
slower.

**Result:** done on 2026-12-24, and for all the modules of `std` and `apps`. `design.safety.003` has the numbers.

### Step 2: the checkers

`src/semantic/strict/strict.swg` runs the three checkers on the functions of the sources with `Swag.StrictSafety`, and
`signature.swg` holds what their callers know. A program without such a source has no cost. The cases, and the names of the
errors, are in [tests/strict](../../../tests/strict/README.md).

Three checkers that read the same table and do not know each other, and the Attacker from the first day. Each one goes
through the same path: the corpus says what to refuse and to accept, the checker follows, then `swagvault` gives the
first real code. Kept results for each function come with the checker, since its key is the body and the signatures
that it read.

**Gate for each checker:** the corpus passes, no hole known, no correct function of the pilot refused without an entry
that says why, and the limits of speed held.

**The sources of the pilot.** `swagvault` has 65 sources. The gate counts 48 of them, and 17 become strict in step 5, when a library
takes the code of the system that they have:

| Sources of `apps/modules/swagvault/src` | Why they wait |
| --- | --- |
| `fuse/callbacks.linux`, `fuse/mount.linux` | They receive and call the functions of FUSE, with addresses that the system gives |
| `winfsp/abi`, `bridge`, `callbacks`, `guardian`, `install`, `mount`, `mountedvolume`, `mountpoints`, `runtime`, all `win32` | The same with WinFsp and its process |
| `session/sessionwatch.linux`, `autounmount.win32` | They listen to the session, by D-Bus and by the messages of Windows |
| `launchrequest.linux`, `launchrequest.win32`, `volume/volumestorage.linux` | They call the system with handles and addresses |
| `mounting` | It waits for the code of the system under its lock |

On 2026-12-26, 26 of the 48 are strict. `volume/volume.metadata` waits for `bytestream` of `core`, and `mcp` for an encoder that owns its
output. The other 20 are the windows. They wait for `gui`, and for the rule of `design.safety.004` on a part that another module declares.

`std.compiler.050`, which removes the tests that a loop repeats, belongs to Values. It started with step 1.

### Step 3: runtime and core

Two agents: one for `runtime`, `linux` and `win32`, one for `core`. Everything rests on them, so they come before the
others and have most of the trusted code. Tasks, groups, locks, channels, collections and allocators get their final
signatures here. The defects of threads already known (language.parallelism.003, 014, 015, 016) close here or say what
is left.

It starts with the operations that only a trusted block can make. On 2026-12-25 the checker finds 1,987 of them in 729 functions of
`core`. A function can be in several lines:

| Operation | Functions |
| --- | --- |
| The element of a `[*] T` that is a parameter | 167 |
| A slice or a text made from an address and a count | 141 |
| The call of a foreign function | 137 |
| An address read as one of another type | 111 |
| The element of a `[*] T` that a call returned | 89 |
| The element of a `[*] T` that comes from a slice or a fixed array | 67 |
| The element of a `[*] T` from elsewhere | 86 |
| The element of a `[*] T` in a field, mostly the block of a collection | 45 |
| A write that `#unconst` opens | 16 |
| An address made from a number | 10 |

An address with its length beside it becomes a slice first, in `core` itself, with a measure of the speed, since these functions are the
kernels. A collection reads its own block in one trusted block for each operation. Following the block back to a slice in the same function
would settle 39 functions at most, and is not done. About 650 functions keep a trusted block before the parameters change.

**Gate:** another agent has read each trusted block, and the Attacker has used the public interface of both modules.

### Step 4: the libraries

Four agents, one column each. For each file:

1. `swc fix --clauses`, then read what it proposes.
2. Mark the pointer fields: owner, view, `Up` or `Handle`. This is the decision that takes thought.
3. Give a level and a guard to each lock, and a case of the table to each global.
4. Replace indices computed by hand in partitions with splitters.
5. `#[Swag.StrictSafety]`, the tests of the module, its goldens, its speed.

A module becomes strict after those that it imports: `core`, then `pixel`, then `gui`. The fields of a source that is not strict say less.
`FileStream` keeps its handle in a `*const void`, which can be anything there, so that every type that owns a stream can own anything too:
`Painter`, `Surface` and `Image` among them. In a strict source, such a field shows nothing. On 2026-12-26, with every source of the module
checked, the errors are:

| Fields read as strict | Errors of `gui` | Places | Errors of `pixel` |
| --- | --- | --- | --- |
| None | 76,009 | 8,011 | 26,963 |
| Those of the module | 75,368 | | 26,963 |
| With `core` and `runtime` | 70,602 | 7,798 | 26,925 |
| With `pixel` | 68,648 | 7,791 | |
| All of them | 68,638 | 7,791 | 26,912 |

So `gui` waits for `core` above all. `pixel` gains almost nothing from `core`, and can be written at the same time.

`gui` starts with the tree of windows, which decides for the applications. `compiler` is a good judge of the rules, as
it shares large tables between threads.

**Gate for each module:** strict as a whole, tests and goldens unchanged, `bench` inside the limit.

### Step 5: applications and prism

Four agents. `swagvault` is already partly done, as the pilot. `swagscope` is cut by viewer, since they do not know
each other. No trusted block in the applications: what needs one goes to a library.

**Gate:** the three applications pass their tests, close cleanly, and the attack tests run on their tasks with several
orders.

### Step 6: strict by default

- New modules are strict. The ones that are not say so.
- The analyses of today go, except what `swc fix --clauses` needs.
- The reference gets the page of std.compiler.047: what a program without trusted code cannot do, with the test behind
  each line.

**Gate:** `swc audit` on each application gives its trusted blocks, all read, and no module that is not strict.

## What can go wrong

| Risk | Seen when | Answer |
| --- | --- | --- |
| The rules have a hole | The Attacker, at any time | The hole stops new batches that rely on the rule, not the ones before |
| Too many correct functions are refused | Step 0, then the pilot | A more precise rule if it is cheap, a clause otherwise |
| `gui` does not fit, or aliases end too many views | Question 4 of step 0: with the releases at the end of the frame, 19 functions of `gui` | The end of the frame as the rule, and `Up` for the link to the parent |
| The tests of values cost too much | Question 3 of step 0: seen, 17% on the median | `release-safe` has the guarantee, and `release` after std.compiler.050 if the cost allows it |
| Clauses that say too much to pass | `swc audit` | A list to reduce for each module before its gate |
| Another campaign changes the same files | At each merge | A module is announced in the backlog when an agent takes it, and given back at its gate |

The campaign can stop after each step and leave something useful: step 1 gives readable signatures and an audit, step
2 better messages in the files that ask for them, step 3 a safe base for every program.
