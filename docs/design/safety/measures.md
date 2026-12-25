# Measures of strict safety

The results of [step 0](migration.md#step-0-measure-before-building) of the migration, taken on 2026-12-24 on the 13
modules of `std` and `apps` that hold the most code. The language did not change.

| Question | Answer | Limit | Holds |
| --- | --- | --- | --- |
| 1. Functions with a clause | 14% of `core`, 44% of `gui`, 58% of `swagvault`, 32% of all | 20% | No |
| 2. Cost of the checker of places and events | 11 to 25% of the instructions of today's analyses | 50% | Yes, for this part |
| 3. Tests of indices and integers kept in `release` | 17% on the median of the codecs, the video and `swc`, 75% on the worst one | 3% and 10% | No |
| 4. `ends any` in `gui`, and what it refuses | 8% of the functions, and 0.6% more of them refused | None | See below |

Two of the limits did not hold, and the design changed before step 1: see its [decisions](README.md#taken). What the
numbers suggested is at the end of each section.

## How it was measured

A prototype of the memory checker ran after the analyses of today, inside `sema`, in a compiler that is not in this
repository. For each function, it reads the summaries of the analyses as if they were signatures, joins the variables
that are copied to each other, and checks each read after what ends it, in two walks. It writes one line for each
function: its signature, its calls, what it refuses. It covers memory only: neither threads, nor levels, nor values,
nor moves, nor messages.

What it finds was compared with `tests/sanity`. It refuses the function of 306 of the 368 memory errors that the tests
expect, and 50 of the 657 other functions. The 62 others are mostly views that escape through a closure, an interface
or a value that is dropped by another function, and collections changed while they are visited. Its cost is thus the
one of a checker that works, but not of a complete one.

## 1. Functions that need a clause

One function of the source counts once, with all its instances. A function needs a clause when its summary says
something else than the default of the [table](README.md#clauses).

| Module | Functions | As the design says | Memory only | With the changes below |
| --- | --- | --- | --- | --- |
| `core` | 5,300 | 14% | 9% | 11% |
| `truetype` | 475 | 28% | 21% | 20% |
| `net` | 161 | 7% | 4% | 4% |
| `pixel` | 8,514 | 14% | 11% | 10% |
| `audio` | 1,938 | 20% | 9% | 9% |
| `video` | 4,712 | 22% | 14% | 12% |
| `screen` | 73 | 6% | 1% | 0% |
| `gui` | 5,378 | 44% | 24% | 30% |
| `prism` | 8,067 | 34% | 24% | 26% |
| `compiler` | 6,618 | 42% | 27% | 29% |
| `swagvault` | 647 | 58% | 21% | 38% |
| `swagcapture` | 1,734 | 51% | 23% | 32% |
| `swagscope` | 9,742 | 46% | 19% | 23% |
| **All** | **53,359** | **32%** | **18%** | **21%** |

By clause, over all: `locks` 18%, `ends` 13%, `ends any` 5%, `keeps` 3%, `waits` 3%, `result from` 1%. A function can
have several.

- **`locks` costs the most, for nothing.** In `gui`, 28% of the functions take a lock somewhere below them, mostly
  the caches of fonts of `truetype` and `pixel`. What a module imports is above its own levels already, so the locks
  of an import can never close a circle with those of the caller.
- **`ends` is mostly `ends` of its own receiver:** 9% of the functions.
- **`result from` and `keeps`, which are the lifetimes of Rust, are rare:** 4% together.

These numbers are low estimates. The analyses of today know nothing of 9% of the functions, most of all because they
call a closure or an interface. If each of them had a clause, the memory would go from 18 to 27%. `lends`, `holds`, `on`
and `drops` are not counted, and a join of the tasks of the runtime is not counted as a wait.

**Changes to consider:** the locks of the imported modules need no clause, and the compiler infers the clauses of
private functions (22% of the functions) in their file. Together they give the last column. `gui`, `prism`, `compiler`
and the three applications stay over the limit. So either the limit moves, since `swc fix --clauses` writes the
clauses, or `ends` of the receiver also becomes a default for the methods that are not `const`. This last change would
refuse more callers, and was not measured.

**What was chosen:** the idea on the locks had a hole. A callback of an application can take a lock of `gui`, and `gui`
can call it with this lock held. So a function says what it locks only when something calls it with a lock held. Counted as
every function below one that takes a lock, which is more than what really runs under it: 13% of the functions, without
the private ones. With the memory, 24.5% of all need a clause: 11% of `core`, 27% of `gui`, 29% of `swagvault`, 16% of
`swagscope`, 38% of `prism` and 56% of `compiler`, where one function holds a lock around most of the work.

## 2. Cost of a checker with two walks

Instructions of the prototype against the ones of the analyses that it would replace, counted by `callgrind` with one
thread. The time is the best of five runs of the prototype against one run of the analyses.

| Module | Analyses of today | Prototype | Instructions | Time |
| --- | --- | --- | --- | --- |
| `net` | 153 M | 17 M | 11% | |
| `core` | 1,053 M | 159 M | 15% | 15% |
| `swagvault` | 5,260 M | 738 M | 14% | 15% |
| `pixel` | 3,560 M | 904 M | 25% | 18 to 19% |
| `compiler` | | | | 13% |
| `gui` | | | | 14 to 16% |
| `swagcapture` | | | | 17 to 24% |
| `swagscope` | | | | 16 to 21% |

The reading of the summaries, which stands for the one of the signatures, is included. `ends any` was off, except in
`net`, `core` and `swagscope`, and adds less than 1% in `core`. The threads, the levels, the values and the moves have
to fit in what is left, a quarter to a third of today's analyses. Nothing says yet that they do.

## 3. Tests that stay in release

The same programs, built in `release` with some of the tests of `release-safe` and nothing else changed. Best user time
of three or five runs, alone on the machine.

| Program | Indices and integers |
| --- | --- |
| `zlib` | -5% encoding, +18% decoding |
| `zstd`, two levels | +15 and +21% encoding, +9 and +3% decoding |
| `lz4` | +9% encoding, +36% decoding |
| `snappy` | +14% encoding, +2% decoding |
| Video: `vp9`, `h265`, `vp8` | +21%, +29%, +30% |
| Video: `h264`, `mpeg4`, `mpeg2` | +53%, +72%, +75% |
| `swc sema` on `core` and on `pixel` | +8%, +9% |

The median of these 18 measures is 17%. A part of these sources turns its tests off by attribute or reads through
`[*] T`, which has no bound, so strict code would pay more.

On small loops the cost is much higher. Of 14 kernels that run with both tests, three show no change, the median takes
4 times the time, and `saxpy` 32 times, since its loop is no longer computed with vectors. Four others stop on an
overflow, because they count on `+` to wrap: strict code writes `#wrap` there. The whole of `release-safe` costs still
more: two to five and a half times the time on the programs that were tried.

Most of these tests are the ones of a loop against its own bound, that std.compiler.050 would prove. How many of them
stay after it is the number that decides, and it is not known.

**Changes to consider:** std.compiler.050 before anything else, then this measure again. Until it holds, the
guarantee goes to `release-safe`, and `release` keeps its speed and says that it has no guarantee.

## 4. Classes, and correct functions that are refused

**`ends any T.f` as the summaries give it.** 8% of the functions of `gui` need it, mostly for the buffer of an `Array`
and the fonts of a theme. It makes the checker refuse 35 more functions of `gui`, 10 of `swagvault`, 14 of `core`.

**`ends any Wnd` in the handlers.** Two cases were compared: any indirect call may release a window at once, or the
windows are released only where `gui` does it today.

| | Functions with the clause | That still use a window after it | Without the ones of their parameters |
| --- | --- | --- | --- |
| `gui`, released at once | 1,918 | 763 | 90 |
| `gui`, released at the end of the frame | 102 | 19 | 3 |
| `swagvault`, released at once | 288 | 36 | 36 |
| `swagvault`, released at the end of the frame | 61 | 27 | 6 |
| `swagcapture`, released at once | 750 | 137 | 137 |
| `swagcapture`, released at the end of the frame | 125 | 52 | 11 |

`gui` already keeps each destroyed window until the end of the frame, in `Application.deletePointers`. It
releases nothing there while a modal loop runs, but the checker does not see this test. So the handlers need
no clause: only the functions that run a frame do. The remaining ones open a dialog.

**Correct functions that are refused.** The analyses of today accept the 13 modules. The prototype refuses 3% of their
61,856 functions, instances included: 1.6% of `core`, 2% of `pixel`, `prism` and `video`, 4.3% of `swagscope`, 5.8% of
`swagvault`, 7.2% of `gui`, 8% of `swagcapture`. In 26 of them read by hand, nearly all the code is correct. The causes
are:

- A tree whose nodes know their parent becomes one place, so what one widget ends reaches the others. This is most of
  `gui` and of the applications.
- A function that creates a widget returns what its parent also keeps.
- Containers that move their own buffer, which would be trusted code.

Which part comes from the joining of variables alone was not separated.

**Changes to consider:** decision 3 can take the end of the frame as the rule for windows. `Up` for the link to the
parent has to come with the first checker, since most of the refusals come from this link.

## 5. Time of the checkers at each change

Milliseconds of the three checkers and of what they share, with every source of the module strict, on one thread: least of three runs, before and
after the change, on a loaded machine. The sources that are measured stay the same.

| Date | Change | `core` | `compiler` | `gui` | `swagvault` |
| --- | --- | --- | --- | --- | --- |
| 2026-12-25 | Objects of owned lists that end through a closure | 134, 149 | 995, 1,084 | 8,347, 8,339 | 2,071, 1,968 |
