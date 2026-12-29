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

## 5. The time of each change of a checker

Instructions of `checkStrict`, which holds the three checkers and the tables that they share, in millions. They are counted by
`callgrind`, with one thread, in a build of the compiler with symbols, on `sema` of a module with every source strict, those that it
imports too. Seconds change by a factor of two with what else the machine runs, so that nothing is judged by them. Each push that
touches a checker adds a line. The sources that are measured stay the same from line to line.

| After | `core` | `compiler` | `swagvault` | `gui` |
| --- | --- | --- | --- | --- |
| Limit: half of the analyses that the checkers replace | 530 | 1,795 | 2,638 | 4,074 |
| `8f2422a269`: the largest functions are judged | 2,011 | 16,438 | 26,949 | 110,682 |
| Only what relied on a field is judged again, only the ways whose regions changed are followed again | 1,818 | | 13,255 | |
| Ended views are followed from the first event on, what a type has inside is found once | | 12,698 | 12,105 | |
| The questions on a field are answered once, a store is followed when it ties something new | 1,354 | 10,046 | 11,001 | |
| The addresses of a type are read in place | 1,348 | 9,781 | 10,997 | 63,340 |
| `8d764955c7`, on the sources of that day | 1,391 | 22,506 | 11,908 | 77,492 |
| What a call found is tied as sets, and each search is done once | 1,382 | 11,537 | 6,641 | 75,783 |
| `475e6908f2`: an object that the function made is judged with the views that it carries | 1,416 | 11,951 | 6,678 | 81,877 |
| A clause and what a private function tells have one distance | 1,459 | 8,787 | 7,068 | 82,812 |
| `fed6c19a49`: what a call leaves in an object that a list shows is in this object under each name, on the sources of that day | 1,460 | 9,199 | 7,068 | 82,908 |
| `4cdfddc526`, on other sources: those of `23245199e` | 1,439 | 7,914 | 6,356 | 74,226 |
| No clause for storage that no signature shows, on the same ones | 1,624 | 10,167 | 8,071 | 79,418 |
| `559c2545a2`, on its own sources | 1,650 | 14,521 | 8,930 | 88,150 |
| `x keeps y` names `y` and what it owns, and not what its views show, on the same ones | 1,645 | 23,044 | 7,904 | 53,704 |
| Each thread has its own checkers, on the same ones | 1,648 | 23,295 | 7,995 | 54,078 |
| The same, on the sources of this push | | 12,012 | | |
| The changes of the other checkers since then, on the sources of `559c2545a2` | 1,653 | 23,335 | 8,011 | 54,360 |
| `result keeps y`: what the object that a function gives keeps, on the same ones | 1,654 | 23,354 | 8,020 | 54,405 |

An empty cell was not measured. The limit of `gui` comes from its analyses of today: 6,519 for the views and 1,629 for the releases.

The sources that are measured changed once, since the language did and old ones no longer compile: a line compares with the one before it, and the four
lines before that of `fed6c19a49` have the same sources. The last push does not change the number of steps of the checker: the compiler takes more there
because its sources have grown. The compiler that is measured takes the other changes of `master` too: just before `475e6908f2`, it was at
1,407, 11,874, 6,583 and 75,490, and just before the line after it at 1,418, 11,984, 6,709 and 82,321. The compiler has five more functions that give all the state of the checkers to a closure, which took close to half of
its 22,506.

**`x keeps y` as the name of one object** takes 39% off `gui` and 11% off `swagvault`, since a call ties less. The compiler takes 59% more, for
one cause: `checkStrict`, `checkUnits` and `checkAgain` give the state of all the checkers, some 2,000 addresses, to a closure. They took 29.1 of the
39.3 M steps of the memory checker in the compiler, and take 40.6 of 53.2 now: the other 10,900 judgments went from 10.2 to 12.6. The object
that a clause names is now apart from the ones that its views show, so that this state has more regions. The checker also counts each word that it reads in a
search, which it left out before. `strictwatch` with 25 seeds: 4,275 right programs refused and 8,483 accepted, and no wrong one accepted.

The other 10,900 judgments take more for two reasons. 924 functions are judged one time more, for 1.9 of the 2.4 M steps: a clause names less, so
that fewer places are shown by a signature, more of them end in silence, and a function that holds a view of one is judged again. The rest comes
from the regions that are now apart, and from the words that are counted.

**Each thread has its own checkers** takes the compiler from 23,295 to 12,012, and only by its sources: on the same sources, the checkers take 0.2%
to 1.1% more. `checkStrict` no longer gives the state of the checkers to its closures, so it takes 10.3 M steps in place of 33.4. A closure with a
large state costs as much as before in the code of others: `design.safety.004` keeps this. The errors are the same, with one thread and with
four, and so is the time: 5.2 s for `sema` of the compiler.

**The limit is not met**: the checkers are at 3.1 times the limit in `core`, 6.7 times in the compiler of this push, 3 times in `swagvault` and 13.3 times in `gui`.

**The rule on hidden storage made the checkers slower**: 13% in `core`, 28% in the compiler, 27% in `swagvault` and 7% in `gui`. It closes a
hole, and the owner's rule of 10% is not kept in the first three: `design.safety.004` says what is left to do. In the compiler it adds 2,253 M:

- 1,416 M in the second judgments: 849 more judgments, for functions with a call that can end a view of theirs;
- 775 M in the first ones. In both, what the calls can end takes 602 M, what a function shows 357 M, and what it ends in silence 250 M.

On the whole `sema` this is 3,702 to 3,806 M in `core`, 9,916 to 11,108 in the compiler, 12,079 to 12,872 in `swagvault` and 50,720 to 53,308 in
`gui`: 3%, 12%, 7% and 5%.

Every line but the last eight gives the same errors as the one before it, on the compiler, `pixel`, `swagvault` and `gui`. The first of these
eight closes three holes, and its other changes keep the errors:

- What is stored through the result of a call is in the variable that this result is a part of (`memory.found_variable.swg`), and what one
  name of an object received is read by a call that has another name (`memory.stored_in_owned.swg`).
- A view under five owners or more is followed (`memory.deep_ways.swg`).
- What a call wrote in a region that it found reaches each place that this region can be (`memory.chained_ways.swg`).

The others only close holes. The two after it, against the compiler just before the first one, cost 3.5% in `core`, 6.9% in `swagvault` and 9.1% in
`gui`, and the compiler takes 26% less:

- `475e6908f2` follows what an object made by the function carries, each time that a store leaves this object to the callers. This is a part of the
  checker that did not exist, and `gui` makes many such objects.
- The next one says exactly where a private function stores, in a place or in the objects that the place shows. Its callers tie less, which
  is what the compiler gains: the state of the checkers has some 2,000 addresses, and each call of a private function read them all.

**Each body with its judge**, the function values of constants, first values, default arguments and macros, costs nothing: 1,624 to 1,619 in `core`,
10,167 to 10,127 in the compiler and 8,071 to 8,064 in `swagvault`, on the sources of `23245199e`.

**Closures that are stored, lists of trees, and sources dealt by weight**, against the compiler just before, on the same sources: 1,659 to 1,663 in `core`,
11,831 to 11,848 in the compiler, 7,152 to 7,171 in `swagvault`. The weights change no work, but the slowest thread has less of it. `checkStrict` in
milliseconds, least of three runs on a loaded machine whose heavy commands have two cores each:

| Threads | `core` | `compiler` | `swagvault` | `gui` |
| --- | --- | --- | --- | --- |
| 1 | 387, 318 | 2,010, 2,132 | 1,296, 1,109 | 9,735, 9,157 |
| 2 | 212, 256 | 1,413, 1,362 | 1,053, 1,166 | 6,198, 5,619 |
| 4 | 249, 216 | 1,507, 1,295 | 932, 917 | 5,576, 4,560 |

What the second judgments take was measured by function, on one thread. In the compiler it is 676 ms of 2,265, for 1,307 functions. 329 ms are nine
functions with the state of all the checkers. 197 ms are 966 functions whose answer does not change, half of them because no call can reach the view.
In `gui` it is 2,142 ms of 11,859, for 931 functions; the answer of 449 of them changes. To tell the first group apart before
the second judgment would take the regions that each call can reach, which the first judgment would pay for all functions, to gain 4% at best in the compiler.

**One name for an element that a call gives, and the ends in a chain of objects**, in M instructions of the whole `sema`, every source strict:
3,758 to 3,761 in `core`, 11,873 to 11,927 in the compiler, 12,317 to 12,320 in `swagvault` and 39,141 to 39,146 in `gui`.

**What a call reads behind the views that it receives** (`memory.kept_far.swg`), in the same count: 3,698 to 3,701 in `core`, 15,524 to 15,829 in the
compiler and 12,156 to 12,547 in `swagvault`. In `gui` it was 39,152 to 40,495 before what an argument leads to was found only once; the last
form was counted there for the whole command, together with the ends in a chain: 55,324 to 59,384, or 7%. Without this, the compiler took 53% more.

**One change was measured in milliseconds**, before and after it: least of three runs, on one thread and a loaded machine.

| Date | Change | `core` | `compiler` | `gui` | `swagvault` |
| --- | --- | --- | --- | --- | --- |
| 2026-12-25 | Objects of owned lists that end through a closure | 134, 149 | 995, 1,084 | 8,347, 8,339 | 2,071, 1,968 |
| 2026-12-25 | Groups of clauses, and the clauses that the checkers read stay in place | 139, 138 | 1,415, 1,413 | 6,873, 6,992 | 1,018, 1,004 |

**One change was measured on the whole `sema`**, before and after it, in millions of instructions, with every source strict:

| Date | Change | `core` | `compiler` | `swagvault` | `gui` |
| --- | --- | --- | --- | --- | --- |
| 2026-12-25 | Threads: writes behind a `const` view, tiles, pointers that move in a part, and no signature read for nothing | 3,495, 3,511 | 10,187, 10,244 | 13,020, 12,998 | 40,534, 40,561 |
| 2026-12-25 | Threads: lanes, the part that a call shows, views in a table, and what is below a `const` | 3,659, 3,661 | 9,887, 9,893 | 11,952, 11,953 | 50,304, 50,309 |
| 2026-12-25 | Threads: the bodies of private callees, the types, the order of the writes, and a first part that is shorter | 3,725, 3,731 | 11,763, 11,773 | 12,269, 12,276 | 37,651, 37,666 |
| 2026-12-25 | Memory: the object of an `any` that a call gives | 6,754, 6,749 | 22,927, 22,917 | 22,537, 22,531 | 72,747, 72,733 |
| 2026-12-26 | Memory: the check of the clauses asks for the narrowest clause | 3,742, 3,744 | 11,715, 11,659 | 12,665, 12,531 | 37,888, 37,787 |
| 2026-12-26 | Memory: closures that a call only stores, and where the code finds a closure | 3,692, 3,698 | 17,458, 15,111 | 12,367, 12,648 | 39,234, 39,735 |
| 2026-12-26 | Memory: a cast reads what an `any` shows, and a copy of bytes asks for its size | 6,755, 6,733 | 22,815, 22,785 | 22,414, 22,371 | 72,256, 72,233 |
| 2026-12-26 | Memory: the check of the clauses knows new objects, and where a class was found | 3,747, 3,748 | 11,734, 11,748 | 13,195, 13,195 | 38,703, 38,714 |
| 2026-12-26 | Memory: the functions of `Core.Memory` that count bytes ask for their size | 6,739, 6,756 | 22,801, 22,813 | 22,541, 22,544 | 73,520, 73,528 |
| 2026-12-26 | Memory: what a global keeps, and what a new object shows | 6,756, 6,761 | 22,813, 22,834 | 22,544, 22,537 | 73,527, 73,774 |
| 2026-12-26 | Memory: the address of a variable, objects given to a call, results that name numbers | 6,761, 6,792 | 22,834, 22,870 | 22,537, 22,556 | 73,774, 74,077 |
| 2026-12-26 | Memory: objects that a call can find once they are stored, bytes behind two private calls, and `keeps` of a variable of the program | 3,754, 3,759 | 11,752, 11,873 | 12,456, 12,465 | 38,877, 39,141 |
| 2026-12-26 | Threads: rectangles over a buffer, closures that several tasks can run, the wait of a `Task.take` that returns a structure | 3,779, 3,781 | 11,894, 11,896 | 12,597, 12,599 | 39,308, 39,288 |
| 2026-12-26 | Memory: a stored closure captures only what outlives it | 3,933, 3,940 | 13,565, 13,600 | 12,133, 12,141 | 53,817, 53,912 |
| 2026-12-26 | Threads: the level of an allocator, containers that never lock whatever their values do at their end, calls that never return | 3,704, 3,712 | 15,407, 15,428 | 12,179, 12,190 | 53,463, 53,464 |
| 2026-12-26 | Threads: loops whose body can fail, `lends` that says less than the body does, closures that several tasks can run | 3,914, 3,919 | 16,460, 16,462 | 14,718, 14,719 | 74,638, 74,638 |

The first is 1.2% of `checkStrict` in `core`, and less elsewhere. The signatures that are no longer read save 25 M of 7,159 M of `sema` on
`clock.swgs`, and leave 2,160 functions out of its program. With the second, `strictwatch` with 25 seeds accepts no fault, and refuses
4,166 of the right programs for 8,530 accepted.

The third, in `checkStrict` alone: 1,666 to 1,664 in `core`, 11,972 to 11,968 in the compiler, 7,242 to 7,241 in `swagvault` and 46,661 to 46,654 in
`gui`. It is measured with the four modules compiled as they are in its commit, so its figures do not compare with the lines above. The refusal of
a slice made from a pointer came after this measure. It adds one mark for each such slice.

The closures, in `checkStrict` alone: 1,324 to 1,329 in `core`, 12,297 to 9,961 in the compiler, 7,360 to 7,648 in `swagvault` and
30,019 to 30,541 in `gui`. The bodies are read once by each thread, for 0.2% of `swagvault`. `strictwatch` with 25 seeds refused
4,529 right programs before it and accepted 8,239, with the shapes of closures that it adds: now 4,364 and 8,404, and no wrong one. In `gui`, with
every source strict, 76,918 errors at 8,080 places become 76,471 at 8,005: 83 places are gone and 8 are new. The new ones come from what is now found:
the end of a value that runs a closure, and a closure behind another name of its place.

The cast of an `any` and the copies of bytes, in `checkStrict` alone: 1,672 to 1,664 in `core`, 11,867 to 11,892 in the compiler, 7,167 to 7,163 in
`swagvault` and 46,207 to 46,283 in `gui`, measured on master before the closures above.

The functions of `Core.Memory`, in `checkStrict` alone: 1,670 to 1,676 in `core`, 11,909 to 11,911 in the compiler, 7,332 in `swagvault` and
47,569 in `gui` before and after.

What a global keeps and what a new object shows, in `checkStrict` alone: 1,676 to 1,680 in `core`, 11,910 to 11,932 in the compiler, 7,332 to
7,325 in `swagvault` and 47,569 to 47,816 in `gui`. The first version took 52,621 there: it computed the type of each word to know its owner.

The address of a variable, the objects given to a call and the results that name numbers, in `checkStrict` alone: 1,680 to 1,711 in `core`,
11,932 to 11,967 in the compiler, 7,325 to 7,344 in `swagvault` and 47,816 to 48,118 in `gui`.

**`8f2422a269` was slower, and why.** Before it, a function above a limit of work was refused. All functions are now judged to the
end. The time went to three things:

- Ten functions that make windows took 82% of the time of the memory checker in `swagvault`, and 41% in `gui`.
- In these, 77 to 99% went to `tieWays`: each object that a call made is compared with each place that can hold it.
- A source with a field that can show its own object had all its functions judged twice: 49% of the steps in `swagvault`, 50% in `gui`,
  38% in `core`, 24% in the compiler.

The regions of a function do not depend on what such a field shows, so that the second judgement starts from the regions that are
already tied. Deciding the fields before any judgement, from the stores of the source alone, was tried: taking all of those that could
show their object as if they did changes hundreds of errors in the compiler, so this can only be a guess to verify.

**Where it goes now**, in the memory checker, with what each part calls:

| Part | `compiler` | `swagvault` | `gui` |
| --- | --- | --- | --- |
| `tieWays` | 1,009 | 2,167 | 20,120 |
| `readAll` | 2,857 | 1,647 | 18,537 |
| `followViews` | 1,771 | 881 | 9,442 |
| `findSelfStores` | 1,836 | 171 | 4,844 |
| `judgeStores` | 1,117 | 309 | 4,901 |
| `spread` | 727 | 536 | 8,916 |

What stays is in [design.safety.004](../../../backlog/design.safety.md).

A structure with an `opDrop` is a view when one of its fields borrows (`isView` in `signature.swg`), and the clause `apart from` is read. Same
compiler on both sides, before the clause: `core` 6,798 to 6,801 million instructions, the compiler 23,129 to 23,137, `swagvault` 22,820 to 22,827,
`gui` 74,479 to 74,494. `checkStrict` alone: 1,718 to 1,722, 12,226 to 12,234, 7,608 to 7,616 and 48,519 to 48,535. No error changes in `core`,
`pixel`, the compiler, `swagvault` and `gui`.

Strict code keeps the tests that the memory depends on, and the clauses of foreign functions with a calling convention are read. Whole command, one
thread, every source strict: `core` 6,720 to 6,728 million instructions, `swagvault` 22,234 to 22,242, the compiler 30,286 to 30,334, and `gui` 106,723
to 106,782. `checkStrict` alone: 1,757 to 1,758, 8,528 to 8,531, 18,307 to 18,319 and 84,798 to 84,841. Eight sources of `core` and of the runtime no longer name a test that they need, and
their functions give the same bits in the three configurations.

A view that goes from one part of a parameter to another one is a `keeps`, and the instances for types that are not strict are left out. Whole command,
one thread, every source strict: `core` 6,828 to 7,043 million instructions, `swagvault` 22,302 to 26,601. This is 3% and 19%. The entry
design.safety.004 says where the 19% come from, and how it is paid back. Before the last corrections, which add 2% to `core` and 1% to `swagvault`,
the compiler went from 30,428 to 31,250, and `gui` from 4,039 to 4,369 MB and from 13.5 to 14.3 s; both were not measured again.
`strictwatch` with 25 seeds accepts no fault, and refuses 4,346 of the right programs for 8,422 accepted.

**The moves that callers assume, and the elements of a block**, both changes together. The whole command `sema --module <module> -bc release --rebuild -j 1`
in a compiler built with `-bc release --debug`, under `callgrind`, with every source strict and without the text of the errors (`SWC_ALL_STRICT` and
`SWC_QUIET`, two switches that are not in this repository). The figures above have this text, which is some 400 million instructions in `core`: they
cannot be compared with these. In millions of instructions, before and after:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 6,640 / 6,671 | 1,754 / 1,778 |
| the compiler | 32,128 / 32,219 | 20,541 / 20,629 |
| `swagvault` | 28,123 / 27,757 | 14,200 / 13,831 |
| `gui` | 154,977 / not counted | 133,031 / not counted |

Time of two runs each, in ms: `gui` 16,313 and 16,969 before, 16,544 and 16,641 after; the compiler 3,761 and 3,956, then 3,825 and 3,951; `swagvault`
3,488 and 3,828, then 3,270 and 3,363. With every source strict, the errors go from 3,186 to 3,169 in `core`, 1,659 to 1,588 in `swagvault` and
9,255 to 9,233 in the compiler.

## 6. The three checkers, on the code of today

Taken on 2026-12-25 for the gate of [step 2](migration.md#step-2-the-checkers), before the changes of section 5, when a function above
a limit of work was still refused. A switch that is not in this repository made every source strict, and did not print the errors.
Instructions are counted by `callgrind`, with one thread.

**`sema` as a whole.** What the strict functions do not need of today's analyses does not run for them: only the functions that
are not strict, and those that they call, are analyzed. `ValueAnalyzer` still runs, since nothing replaces its errors.

| `sema` on | Today | Its own sources strict |
| --- | --- | --- |
| `core` | 5,417 M | 5,731 M, 6% more |
| `compiler` | 12,019 M | 14,369 M, 20% more |
| `swagvault` | 14,612 M | 19,229 M, 32% more |

**Where it goes**, in millions of instructions, with the sources of the module strict:

| Part | `core` | `compiler` | `swagvault` |
| --- | --- | --- | --- |
| Today's analyses of the views and the releases | 1,059 | 3,590 | 5,276 |
| What is left of them | 206 | 853 | 5,024 |
| All that is strict | 1,093 | 4,910 | 4,857 |
| Memory | 750 | 4,223 | 4,507 |
| Threads, one function at a time | 153 | 226 | 25 |
| Threads, summaries of the program | 123 | 292 | 150 |
| Values | 13 | 17 | 1 |
| Signatures, globals, order of the functions and of the errors | 53 | 152 | 174 |
| `ValueAnalyzer`, which stays | 541 | 832 | 650 |

What is left of today's analyses comes from the runtime in `core`, and from `gui` in `swagvault`. The marks that the lowering
adds for the checkers take about 75 M in `core` and 180 M in the compiler.

**A program without a strict source pays nothing**: `checkStrict` takes 1.2 M, 2.7 M and 2.4 M, which is 0.02%.

**One strict source.** `collections/array.swg` of `core` alone costs 7 ms of memory, 2 of threads, 1 of values, and 9 to 12 ms
of tables for the whole program. `vaultlist.swg` of `swagvault` costs 120 to 150 ms of memory, for one source of windows.

**The slowest functions of each checker**, with what they call, in millions, on `core` and on the compiler:

| Memory | | Threads | | Values | |
| --- | --- | --- | --- | --- | --- |
| `readCode` | 239, 1,747 | `ThreadEffects.read` | 100, 238 | `EffectReader.check` | 7, 7 |
| `readCall` | 143, 1,503 | `walk` | 83, 95 | `checkHiddenEnds` | 6, 11 |
| `showParts` | 51, 1,170 | `nextCall` | 52, 133 | `prove` | 5, 4 |
| `addShownParts` | 30, 1,031 | `visit` | 52, 62 | `buildGraph` | 1, 1 |
| `finish` | 98, 1,000 | `search` | 52, 119 | `findCalls` | 1, 1 |
| `followViews` | 156, 895 | `ThreadPlaces.read` | 48, 58 | `effectsAlone` | 0, 1 |
| `show` | 31, 780 | `readClosure` | 46, 57 | `effectsOf` | 0, 1 |
| `follow` | 94, 685 | `readUse` | 34, 42 | | |
| `readMarks` | 57, 104 | `visitCall` | 31, 42 | | |
| `readScopes` | 55, 72 | `isStated` | 25, 50 | | |

**After an edit in one body.** Nothing keeps the results of the checkers today, nor those of the front end: `sema` keeps no
record, and reads every source again. Kept with a hash of the body and of the signatures that it read, the results of a
strict function would save the time of the three checkers for all the functions that did not change: about 0.35 s of 1.4 s in
the compiler with one thread, and 0.1 s with four. The hash would take 5 to 10 ms, and the tables of the whole program, about 60 ms, stay.
The functions of the source that changed take half a millisecond in `compiler`, and up to 0.1 s for a source of windows. So this
gives a quarter at most: the other three quarters are the reading and the lowering, which are not a matter of safety.

**What the checkers could take over from `ValueAnalyzer`: very little today.** It is 10% of `sema` in `core`, 7% in the compiler and
4% in `swagvault`. Its errors prove that an operation always fails: a division by zero, an overflow, an index out of bounds, a null
address read or called, an argument that the runtime refuses, and a value read or written after it moved.

- In a function that `never panics`, the values checker proves that the operations that can panic do not fail. The other strict
  functions have nothing else that gives these errors.
- The memory checker had taken over the moved values only for a type that owns one object, as `Own` does. With `ValueAnalyzer` left
  out, the six sources of `tests/sanity` about moved values, made strict, had none of their 22 errors. Since then it also refuses
  an address read after its value moved (`tests/strict/memory/memory.moved_address.swg`), and this count was not taken again.

## 7. What the tests see of the memory checker

Each function of `memory*.swg` that returns nothing or a `bool` is broken on purpose, one at a time: it returns at once, or always
true, or always false. The strict cases then run, and the programs that `strictwatch` and `strictways` write. This gives 516 breaks, of
which 125 were tried on 2026-12-25, in the order of the sources. 140 functions return something else and are not covered.

105 of the 125 were seen at once. Six more are seen since by a case that was written for them:

| Part | Case |
| --- | --- |
| `isWithoutResult`, `copyClosure` | `memory.closure_returned.swg` |
| `addCaptured` | `memory.closure_copied.swg` |
| `readCases` | `memory.union_replaced.swg` |

No test sees these thirteen:

| Part | Broken to | What it does |
| --- | --- | --- |
| `isIn`, `isInside`, `isWritten`, `isCapture`, `canReturn` | true | Each leaves something out: without it, more would be refused, or more work done |
| `isInClosure`, `areClosures` | true | Errors change in the compiler and `pixel`, and a case is to write |
| `hasLoop` | false | One more error in `pixel`, and a case is to write |
| `hasClimbGoal` | false | Stops a search sooner. No error changes |
| `joinFar` | nothing | Bounds the work. Without it, errors change in the compiler, `swagvault` and `pixel` |
| `isIndex` | false | Finds that a number leads to another element of a long array. No error changes |
| `findNamed` | nothing | Lists the regions that keep the words of a shared list. No error changes |
| `bindWord` | nothing | Tells what the words of an interface show. No error changes |

"No error changes" is for `core`, the compiler, `swagvault` and `pixel`. `isIndex`, `findNamed` and `bindWord` go, or get a case, with the
next change of their sources. `pushItem`, further in the list, is seen by no error of `core`,
the compiler, `gui`, `pixel`, `swagvault` and `swagscope`, and by no case that was tried.

`quiet.swg` and `reach.swg` were broken in another way, one condition at a time: 29 breaks, all seen by a case but two, on the lists that the search
of closures keeps. They are made again for each function, and when a call keeps one more closure. Each is a part of the key of these lists, which
has to say all that they are made from.

**The struct that has another one as a part.** A pointer to a struct leads to another struct only through a part that a program can cast back,
`#[Swag.DynCast]` and lent by value, and such a cast shows the whole. Same commands, same switches, on the merge of c5991409, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 6,998 / 6,976 | 1,896 / 1,874 |
| the compiler | 31,732 / 30,239 | 19,422 / 17,928 |
| `swagvault` | 29,741 / 30,280 | 14,514 / 15,056 |

Time of two runs each, in ms: `gui` 17,310 and 16,778 before, 16,184 and 15,286 after. `strictwatch` with 25 seeds accepts no fault, and refuses 4,546 of the
right programs for 7,597 accepted, in 1 min 37 s.

**`Swag.NeedsTrust`, and the numbers beside a block.** Same commands, same switches, on the same sources as the measure before, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 6,976 / 7,055 | 1,874 / 1,873 |
| the compiler | 30,239 / 30,234 | 17,928 / 17,928 |
| `swagvault` | 30,280 / 30,277 | 15,056 / 15,053 |

The 1% of `core` is the search, in the sources of its module, of what believes the fields of a struct with a block. It is done once for each such struct that
strict code writes. Time of two runs each, in ms: `gui` 16,420 and 14,663 before, 14,850 and 16,226 after. `strictwatch` with 25 seeds accepts no fault,
and refuses 4,546 of the right programs for 7,597 accepted, in 1 min 32 s.

**The addresses that the compiler uses itself, casts to functions, and unions without a tag.** Same commands, same switches, on the same sources as
the measure before, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,055 / 7,067 | 1,873 / 1,878 |
| the compiler | 30,234 / 30,262 | 17,928 / 17,943 |
| `swagvault` | 30,277 / 30,312 | 15,053 / 15,064 |

Time of three runs each, in ms, on a machine that did other work: `gui` 23,201, 19,186 and 16,924 before, 22,627, 17,169 and 15,797 after.
`strictwatch` with 25 seeds accepts no fault, and refuses 4,546 of the right programs for 7,597 accepted, in 1 min 24 s.

**The second step of the facts of a private function, and the facts about one object read together.** Same commands, same switches, on the same
sources as the two measures before, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,067 / 7,067 | 1,878 / 1,878 |
| the compiler | 30,262 / 30,185 | 17,943 / 17,866 |
| `swagvault` | 30,312 / 25,601 | 15,064 / 10,357 |

Without any fact about two parts of the same parameter, `swagvault` takes 24,720 and 9,473: these facts cost 3.6% of the whole command. Time of three
runs each, in ms: `gui` 16,072, 15,788 and 15,729 before, 14,501, 14,396 and 14,159 after. `strictwatch` with
25 seeds accepts no fault, and refuses 4,505 of the right programs for 7,645 accepted, in 1 min 25 s. It also writes private functions that make several
objects now, so these two numbers are not those of the same programs as before. With such functions only, 5 seeds give 1,435 wrong programs, all refused.

**What a call ends beside its arguments, parts of larger objects, and objects made of bytes.** Same commands, same switches, on the same sources as the
measure before, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,067 / 7,045 | 1,878 / 1,883 |
| the compiler | 30,185 / 30,142 | 17,866 / 17,827 |
| `swagvault` | 25,601 / 25,287 | 10,357 / 10,290 |

With every source strict, these rules add 5 errors in `core`, 24 in the compiler, 15 in `swagvault` and 56 in `gui`, and take 3, 13, 0 and 15 away. Time
of three runs each, in ms: `gui` 14,144, 13,673 and 13,586 before, 13,861, 13,430 and 13,735 after. `strictwatch` with 25 seeds accepts no fault, and
refuses 4,518 of the right programs for 7,632 accepted, in 1 min 20 s.

The facts about two parts of the same parameter, which the measure before counts, are a debt: in `swagvault` they cost 4.1% of the whole command, 24,589 to
25,601, and 12% of `checkStrict`, 9,243 to 10,357.

**A call does not receive an object that shows what it ends, nor a view of a variable of the module.** Same commands, same switches, on the same
sources as the measure before, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,045 / 7,050 | 1,883 / 1,885 |
| the compiler | 30,142 / 30,233 | 17,827 / 17,908 |
| `swagvault` | 25,287 / 25,390 | 10,290 / 10,375 |

With every source strict, these rules add 7 errors in `core`, 16 in the compiler, 101 in `swagvault` and 430 in `gui`, and take 0, 2, 0 and 4 away. Time
of three runs each, in ms: `gui` 14,275, 14,880 and 13,904 before, 14,332, 14,166 and 13,657 after. `strictwatch` with 25 seeds accepts no
fault, and refuses 4,518 of the right programs for 7,632 accepted, in 1 min 23 s.

**Guarded storage that a function without the lock receives, and the views that a wait on a condition ends.** Same commands and sources, in millions
of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,050 / 7,063 | 1,885 / 1,897 |
| the compiler | 30,233 / 30,311 | 17,908 / 17,987 |
| `swagvault` | 25,390 / 25,395 | 10,375 / 10,381 |

No error more or less with every source strict. Time of three runs each, in ms: `gui` 13,725, 13,992 and 13,688 before, 14,057, 14,174 and 13,726 after.

**Numbers that the tasks read (C32).** Sources as they are, in millions of instructions of the whole command, before / after: `core` 3,914.1 / 3,914.2,
`pixel` 10,800 / 10,802. The strict suite has one program more, and `strictwatch` with 25 seeds accepts no fault.

**`apart from`, the variables of a loop, and an end in a new object.** Same commands and sources, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,063 / 7,110 | 1,897 / 1,944 |
| the compiler | 30,311 / 30,765 | 17,987 / 18,440 |
| `swagvault` | 25,395 / 25,478 | 10,381 / 10,463 |

With every source strict, these rules add 58 errors in `core`, 87 in the compiler, 1 in `swagvault` and 81 in `gui`, and take 76, 157, 1 and 98 away.
Time of three runs each, in ms, on a machine that did other work: `gui` 18,436, 17,721 and 17,597 before, 18,555, 18,482 and 17,763 after.

**A name shows a hidden field only where it can be a field.** Same commands and sources, in millions of instructions:

| Module | Whole command | `checkStrict` alone |
| --- | --- | --- |
| `core` | 7,117 / 7,196 | 1,944 / 2,019 |
| the compiler | 30,777 / 30,783 | 18,440 / 18,447 |
| `swagvault` | 25,506 / 25,516 | 10,463 / 10,472 |

More fields are hidden, so that 21 functions of `core` are judged once more. With every source strict, it adds 4 errors in `core`, 11 in the compiler and 10 in
`gui`, and takes 3, 11 and 12 away.
Time of three runs each, in ms, on the same machine: `gui` 17,717, 18,687 and 18,514 before, 18,486, 18,554 and 18,518 after. `strictwatch` with 25 seeds
accepts no fault, and refuses 4,513 of the right programs for 7,637 accepted, in 1 min 47 s.

**Elements that show the same storage (C41), quiet methods of an interface (C43).** Same sources and unit, before / after: `core` 3,936.3 / 3,935.4, `pixel`
10,792 / 10,837. One function of `pixel` and two of `audio` owed a clause or another shape. Nothing else in std and the applications is refused.

**Runs of tiles of an array of the function (C45).** Same command and unit, before / after: `pixel` 10,844 / 10,843.

**Every instance of a generic of the compiled module is judged (C51).** Same command and unit, before / after: `pixel` 12,109 / 12,103.

**A whole write of a variable, and `apart from` behind an interface (C46, C42).** `swc sema --module <module> -bc release -j 1 --rebuild` under
callgrind, whole command in millions of instructions, before / after: `core` 3,953.5 / 3,954.5, the compiler 12,238.2 / 12,238.3, `gui` 18,473 /
18,476, `swagvault` 10,539 / 10,541.

**No assignment over a lock or an atomic (design.safety.010, C49).** Same command and unit, before / after: `core` 3,954.5 / 3,955.7, the compiler
12,238.7 / 12,239.1, `gui` 18,493 / 18,496, `swagvault` 10,540 / 10,541. One block of `Core` is trusted, in `Shared.create`; nothing else in std and the
applications is refused.

**A view that shows one of two storages, and a variable that is filled again (C44).** Same command and unit, before / after: `core` 3,954.5 / 3,955.5,
the compiler 12,240.1 / 12,240.5, `gui` 18,492.9 / 18,492.8, `swagvault` 10,539.9 / 10,542.1.

**The container rule.** Same command and unit, before / after: `core` 3,955.6 / 3,958.7, the compiler 12,248.9 / 12,249.7, `gui` 18,494.4 /
18,504.6, `swagvault` 10,540.7 / 10,545.3.

**The search of what an object owns sees each region once.** With every source strict, `sema` of `gui` did not end after 10 min, in `isHolderOf`; it
takes 7 s, with 12,359 errors. Same command and unit as above on the sources as they are, before / after: `core` 3,958.7 / 3,959.8, the compiler 12,251.0 /
12,251.4, `gui` 18,520 / 18,522, `swagvault` 10,536 / 10,537.

**The elements of a short array of structures that own (C40).** An array of 5 elements or more, or of 2 or more structures that hold a structure, does
not tell its elements apart. Same command and unit as above, before / after: `core` 3,960.3 / 3,957.8, the compiler 12,248.0 / 12,246.7, `gui` 18,611 /
18,595, `swagvault` 10,550 / 10,549. With every source strict, the errors go from 1,524 to 1,524 in `core`, 9,642 to 9,621 in the compiler, 1,926 to 1,774
in `swagvault` and 12,370 to 10,915 in `gui`.

**A read through a field that received a view.** What a call reads through such a field was not checked. Same command and unit as above, before /
after: `core` 3,957.9 / 3,958.0, the compiler 12,246.8 / 12,246.7, `gui` 18,612.8 / 18,613.0, `swagvault` 10,555.0 / 10,556.7.

**A result clause that cannot be said.** The help no longer proposes `result from any T`. Same command and unit as above, before / after: `core`
3,972.0 / 3,972.0, the compiler 12,248.1 / 12,248.2, `gui` 18,621.2 / 18,621.2, `swagvault` 10,554.9 / 10,554.9.

**Moving a lock or an atomic through a pointer or a capture needs trust.** Millions of instructions of `sema`, before / after: `core` 3,966.9 /
3,966.8, `gui` 18,641 / 18,642.

**Enumerations read from a number need trust, and a cancellable wait ends no loan.** Two rules of the typed code and of a table of the runtime,
with no walk added: not measured.

**Groups that move, fields of the group's variable, lends through a value or in an object (design.safety.014 to 017).** Millions of instructions of
`sema`, before / after: `core` 3,984.4 / 3,983.6, `gui` 18,628 / 18,632.

**No condition on an `opEquals` that the compiler calls.** One test by condition of a function, with no walk: not measured.

**The help for what a new object shows.** Only `result keeps` is proposed. Same command and unit as above, before / after: `core` 3,971.9 / 3,971.9,
the compiler 12,250.0 / 12,249.9, `gui` 18,629.4 / 18,627.7, `swagvault` 10,557.8 / 10,558.0.

**A lock or an atomic that a task has is not moved.** Millions of instructions of `sema`, before / after: `core` 3,983.8 / 3,986.6, `gui` 18,633 / 18,642.

**Closures prove their captures apart (design.safety.009).** The body of a closure says which captured values it needs apart, and the function
that makes it proves this. Same command and unit as above, before / after: `core` 3 974M / 3 974M, the compiler 12 288M / 12 288M, `gui`
18 638M / 18 636M, `swagvault` 10 562M / 10 561M.

**The copy of a value that holds a lock needs trust.** No source of the workspaces copies one; `sema` is not measured again, the test runs only on a copy of an aggregate.

**A wait on a condition ends what was read under its lock, also without a time limit.** One entry in a list at the wait; no walk is added.

**The first field of a global that is a lock has the level of the field.** It had the one of the variable. No walk is added.

**Trusted blocks around a lost test.** The attributes of the program are read once, and not once for each `Swag.Safety` of a strict source. Same command and unit as
above, before / after: `core` 3,973.6 / 3,963.5, `swagvault` 10,567 / 10,528, `gui` 18,591 / 18,532. With every source strict, the errors of `core`, the compiler,
`swagvault` and `gui` are the same.

**The entry of a thread can wait.** A function value that waits is looked for in the calls that start a thread, only in a function that gives such a value. No walk
is added to the others.

**A closure proves apart what a call ends in a variable that it captured by reference.** One more case of an existing test, no new walk: not
measured.

**The proof of a closure creation lists what its ends end.** The events that it adds had no region, so that a real link into what an object owns
was only refused where the closure runs. Same command and unit as above, before / after: `core` 3 971M / 3 971M, the compiler 12 275M / 12 275M,
`gui` 18 626M / 18 626M, `swagvault` 10 574M / 10 575M.

**An exchange of two values that the checker cannot tell apart.** The code of each function of two pointers of one type that returns nothing is
followed once, and a finding on it stops at the first operation that an exchange cannot have. `sema`, before / after: `core` 4,000.2 / 4,001.6,
`gui` 38,076 / 38,099.

**Exchanges of values with a move hook, and `core` `swap` made strict.** A hook that only writes its own object no
longer stops the exchange from being read. `sema`, before / after: `core` 4,001.6 / 4,002.9, `gui` 38,099 / 38,070.

**What the functions of an imported source store is known to their callers.** The fields of an imported struct that show nothing of their object are no longer
taken as showing it, so that more functions rely on a field and are judged again when one stores such a view. No walk is added. `sema`, release,
millions of instructions: `core` 4,001.0 to 4,001.2, `pixel` 19,715 to 19,756, `gui` 38,025 to 38,065, `swagvault` 10,600 to 10,599.

**`value keeps value` gives an object no view of itself.** For an object, or the elements of a slice, that owns no block, a call with this clause
only moves the views that the object has, as a callee that gives it a view of its own fields is refused. It accepts the sorts' contract on elements
that have a view and a number. `sema`, release, millions of instructions: `core` 3,979.8 to 3,979.8, `compiler` 12,310.7 to 12,310.9,
`gui` 18,750.9 to 18,753.1, `swagvault` 10,682.0 to 10,683.5.

**An offset before a value is not inside it.** The test added 8 to an offset that had wrapped, which stopped a `devmode` compiler on `sema` of
`prism`. `sema`, release, millions of instructions: `core` 3,980.0 to 3,980.0, `compiler` 12,335.2 to 12,335.1, `gui` 18,783.2 to 18,783.3,
`swagvault` 10,706.5 to 10,706.3.

**A sealed interface.** `Swag.SelfContained` on an interface, and the check of the strict types that implement it. No source of the workspaces
marks one yet. `sema`, release, millions of instructions: `core` 3,980.2 to 3,979.4, `compiler` 12,337.5 to 12,338.7, `gui` 18,784.7 to
18,786.6, `swagvault` 10,712.7 to 10,713.9.

**A sealed object keeps nothing of a caller.** The writes are judged, not the field types; the types that implement a marked interface are
collected once. `sema`, release, millions of instructions: `core` 3,979.4 to 3,979.5, `compiler` 12,337.8 to 12,337.8, `gui` 18,926.6 to
18,928.5, `swagvault` 10,768.1 to 10,768.2.

**A view of the block of another element is an inferred effect.** A function tells its callers that it gives an element such a view, and
`values keeps values` only moves views. `sema`, release, millions of instructions: `core` 3,979.4 to 3,986.1, `compiler` 12,343.0 to
12,358.7, `gui` 18,912.7 to 18,942.3, `swagvault` 10,785.4 to 10,799.1.
