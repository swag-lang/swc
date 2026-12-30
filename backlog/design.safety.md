# Strict safety

These entries follow the [strict safety design](../docs/design/safety/README.md) and its
[migration](../docs/design/safety/migration.md). A step gets its entries when the one before it has passed its gate.

## Entries

### design.safety.001 — Measure what strict safety would cost

- Tags: #optim #design #safety #language #compiler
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

- Tags: #design #safety #language
- Evidence: ten [decisions](../docs/design/safety/README.md#taken) were taken on 2026-12-24. One is left: whether code
  that is not strict stays in the language at the end.
- Next: the owner chooses before step 6.
- Done when: each decision is in the design as a choice and no longer as a question.
- Related: design.safety.001, design.safety.003

### design.safety.003 — Build the foundation of strict safety

- Tags: #feature #safety #language #compiler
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
- Evidence: `src/semantic/types/typeend.swg` tells what the end of a type ends, through its fields, its arrays, its owned pointers
  and the `drops` clauses. An `Own!{T}` can hold an object that only starts with a `T`: its other fields are not there.
- Evidence: `swc fix --clauses` exists since 2026-12-24. It wrote 325 clauses in 244 functions of `core` in 0.7 s, and 147 in
  102 functions of `swagvault` in 1.5 s. `swagvault` is then the same program but for the date in it, and `sema` takes
  the same time (medians of 12 runs, before and after: `core` 0.62 and 0.61 s, `gui` 2.66 and 2.53 s, `swagvault` 1.59 and
  1.60 s).
- Evidence: it does not know 60 functions of `core` and 102 of `swagvault`, whose body calls through a `func` or an interface,
  and leaves out 41 and 9, with a place that has no name. Today's analyses do not see that an assignment to a `String` of an
  element ends its text, nor a lock, a wait or an effect.
- Evidence: a string, a slice, an `any` and an interface take two parameters in the code. The prototype behind
  [measures](../docs/design/safety/measures.md) ignored it, so its numbers of `result from` and `keeps` are not exact.
- Evidence: the names of private fields are in the clauses of public functions, such as `.decoder.stream.stream keeps buffer`.
  The memory checker needs a way to say it without them, or to accept a shorter place.
- Decided: the tests that stay in a program are not in `swc audit`, which reads the syntax only: `build --show-checks` counts
  them. `swc audit --workspace` covers the imported modules.
- Evidence: every module of `std` and `apps` has its clauses since 2026-12-24: 7,302 of them, written for Linux and then for
  Windows (`--os`). `swagcapture`, `swagscope`, `swagvault` and `swc` are the same programs as before, but for the date.
  The published compiler 0.1.1200 cannot read them, so `step` in `tools/compiler/swc-base.json` names the commits that lead
  from it to the sources, each one built by the one before. The next release empties it.
- Evidence: a clause that names a field of a struct that differs by system is refused on the other one: one case, in `prism`.
- Done when: the compiler enforces the two rules of `Children` given above.
- Related: design.safety.001, std.compiler.046, std.compiler.047

### design.safety.004 — Check owners and views in strict sources

- Tags: #feature #design #safety #language #compiler
- Evidence: `src/semantic/strict/memory/*.swg` checks each strict function in two walks, with no body of a callee except those of private
  functions of the same file, in the order of their calls. It judges ended and moved views, views that leave, the clauses `ends`,
  `ends any`, `keeps`, `result from` and `drops` against the body, the arguments that reach what a call ends, the ends of types,
  closures, methods of interfaces, and values that can go inside themselves. The cases are in `tests/strict/memory`. A strict
  function no longer has the errors of today's analyses on views, releases and changes.
- Decided: strict code that makes a `Swag.IAllocator` from an object, to install it or to give it, needs a trusted block, since this allocator
  can release at once all that it gave (`memory.installed_allocator.swg`). A dynamic cast to it, from an `any` or from another interface, is
  such a conversion, as a `case` or an `is` that looks for it.
- Decided: in a structure with a field `[*] T`, strict code writes this field, whole numbers and interfaces only in the source of the type or
  in trusted code (`memory.block_fields.swg`), and it calls a function with `Swag.NeedsTrust` only in trusted code (`memory.needs_trust.swg`).
- Decided: only trusted code takes an address without a type for a function (`memory.function_cast.swg`), and uses a field of a union without a tag that
  does not take any bytes (`memory.plain_union.swg`). A union of this kind that shows something is refused when a function returns it as it came
  (`tests/strict/open/memory.union_copied.swg`).
- Decided: `ends html.buffer` with `html.buffer apart from target` keeps the views of `target` after the end, and each call proves it
  (`memory.apart_from.swg`, `memory.apart_call.swg`). The body of a private function says it without the clause (`memory.apart_private.swg`).
- Decided: two parts of one object, and what each part owns, are apart for such a call (`memory.apart_parts.swg`). What a field without an owner shows is
  not: it can be anywhere.
- Decided: a function that keeps a value of a generic type in a list that it ends says no `apart from`, and each call proves that the views of the
  value do not lead there (`memory.apart_kept.swg`). The value itself, which a call can give by its address, is judged as before.
- Open: an element of each of two lists is refused, since both lists can show the same one (`memory.two_lists.swg`).
- Decided: a variable of a loop is another object at each turn. What only it had is good again at the next one, and a view kept out of the loop is not
  (`memory.loop_turns.swg`). In a source with `Swag.NeverLocks`, a function with a `parallel for` still owes `ends tls`, and this is right: such a
  promise tells the callers that no other task runs on this thread. Without it, the function owes nothing.
- Decided: an end in an object that the function made, where nothing was put since, leaves what is older than this object (`memory.new_end.swg`).
- Open: `Memory.delete(.next)`, then `.next = copy`, is refused in a function that also gives `.next orelse me`: the checker takes both for one object
  and asks for `ends me` (`tests/strict/open/memory.end_before_new.swg`). Expected: `ends .next` is enough.
- Decided: with `ends any`, the body answers for the objects that it received, and the caller for the texts, the slices and what it gives up
  (`memory.any_beside.swg`). The caller also answers for a part of a larger struct that the module of the callee cannot name
  (`driver.strictlarger.swg` in the tests of the compiler). Only a call from a strict source is judged so.
- Decided: a part of guarded storage given to a call that asks for no lock stays hidden, whatever parts the call ends (`memory.guarded_part.swg`). The
  `opDrop` of an object can also delete a guarded field and leave it, although its lock is released after this.
- Decided: a public generic, macro or mixin shows a field when its name is after a dot, before the value of an argument or in a pattern. A name alone
  counts only in a mixin and in code that has a `using`: before, a local variable `item` of a macro of `pixel` made each field `item` of the module
  shown, and the names of arguments and patterns were not seen at all (`memory.hidden_same_name.swg`).
- Decided: when a call ends a view because its signature does not say that it ends nothing, the error proposes `never writes`
  (`memory.never_writes_said.swg`).
- Decided: an array of 5 elements or more does not tell its elements apart, nor does a shorter one of structures that hold a structure, such as a
  list: an element with an unknown number has a place for each field (`memory.short_array.swg`). Before, only an array of more than 8 did, and an
  unknown element of a shorter one was any part of any of them. Telling apart no element of any array of two or more refuses 8 right places of `core`
  and changes a refusal of `memory.closure_read_first.swg` and one of `memory.loop_turns.swg`.
- Decided: a wait on a condition ends the views of what its lock guards (`memory.guarded_wait.swg`). Before, only the lock was looked for in the
  condition itself, and a view taken before the wait was read after it.
- Open: `old = .face`, `.face = new`, `Memory.delete(old)` owes `ends .face`, although nothing shows this private field. Expected: no clause.
- Open: the same storage without a lock is shown by such a call, since a variable of another module, as the callbacks of a window, can lead back to
  the object. A function that ends several parts of it owes a clause.
- Decided: a call does not receive a view of a variable of the module that it ends (`memory.global_argument.swg`). Before, a text of a variable
  given to a function that says `ends` with this variable was accepted, and the function read freed storage.
- Decided: an object given to a call shows nothing of what this call ends, also where neither function reads the view (`memory.view_passed.swg`).
  Before, a view and its own picture given to a function that grows the picture, then gives the view to another one, read freed storage.
- Open: this refuses right calls of windows whose fields lead to objects of a type that is not known, 92 in `swagvault` and 429 in `gui` with
  every source strict, and none in the strict sources.
- Open: right code is refused when an object has a handle or an interface and also storage of its own that a function changes: what the handle or
  the interface has behind it can show this storage (`tests/strict/open/memory.borrowed_interface.swg`). With every source strict, `gui` has 1,030
  errors that say that a field still shows ended storage, mostly fields such as `.cursor.native`, `.wnd.itf`, `.wnd.id` and `.renderer`. A rule
  that a handle or an interface of an object never shows what the object owns, proven at each store and assumed at the entry of a function, is a
  decision of the language.
  The owner decided this rule on 2026-12-29. Only interfaces are concerned, since a pointer, a handle or a slice field is already taken so, and
  reading through it is checked where it is read. Taking an interface so, without a proof at each store, is wrong: a caller does not catch two
  functions that give a painter an object that shows its list, and then a function that ends the list and calls through the interface
  (`tests/strict/memory/memory.interface_after_end.swg`). With every source strict it removes 51 of 10,908 errors of `gui`. Not done. Next: what a
  store into an interface has to prove, which no clause says today.
  Proposed on 2026-12-29, not decided. A proof at the store into the interface field is not enough: the object behind it can receive a view
  later, in a function that does not know that the two are linked. The fact has to be about the types that can be behind it: a mark on the
  interface, such as `#[Swag.SelfContained]`, under which the view fields of a type that implements it never receive data of a caller.
  They take what the object owns, a variable of the program or a constant, or the object of another marked interface, and only the source
  of the type writes them, as for a view of its own field. It is checked at each store of this source, so `Viewer` of
  `memory.interface_after_end.swg` is refused at `viewer.seen = ...`, and an entry of a function assumes that such an interface shows
  nothing of what its holder owns. An interface without the mark keeps today's refusal. For `pixel` it asks the mark on `Gpu.IDevice` and on
  `IShaderStore`, which `CpuDevice.shaderCache` shows; `VulkanDevice.loader` can come from a caller and needs an answer (own it, or a trusted
  store). It removes the 12 refusals of `.device` in `rendergpu{,.interface,.video}.swg` and 8 trusted blocks; not checked on a prototype.
  Prototyped on 2026-12-29, not committed. The half that assumes is small: the attribute, a flag on the region that such a field shows, this
  region left out of what an end reaches (`MemoryChecker.spreadDown`), and the field left out of `judgeUnnamed`. With `Gpu.IDevice` marked,
  the three GPU files of `pixel` go from 52 errors to 39, the 12 on `.device` gone, and its 7 trusted blocks on the device are not needed.
  An interface that shows an element of an own list, or a local, is still refused. The half that proves is not written: without it
  `memory.interface_after_end.swg` with the mark loses one of its two errors. Next: check the types that implement a marked interface.
  Written on 2026-12-29, on the owner's request (`memory.sealed_interface.swg`): the check is on the writes. A strict function never keeps
  data of a caller in an object that implements a marked interface, or in what this object owns. No interface of the workspaces is marked
  yet, so `rendergpu` waits. With `Gpu.IDevice` marked and its two devices made strict (4,651 errors, they are far from it), 22 writes are
  refused. Some keep what a caller gave (`observePipelines`), others are driver handles that the check takes for that. Next: settle these
  22 writes while `gpu` becomes strict, then mark the interface. Marking it before would be a claim that nothing checks.
- Open: writing the missing clauses of `gui` does not lower its count of errors. With every source strict it has 10,910 errors, 3,349 of them
  missing clauses. Inserting the clauses that the compiler proposes, in rounds until no new place is found, gives 15,499 errors after twelve
  rounds and 7,914 clauses: `drops` and `ends` clauses reach the lists of the whole application (`Application.timersToDelete`,
  `Application.hookOnEvent`, the font caches), and each caller that holds a view is then refused. The `waits` clauses alone give 11,090 errors, of
  which 509 still say that something waits, mostly closures stored as callbacks in a type that says no clause. None of these clauses is committed.
  Next: the refusals of a view held across a call that ends a list of the application, and what a callback type of `gui` says.
  A first reading of these refusals (2026-12-29) found no error of the checker that can be reduced. The broad clauses come from calls that run
  event handlers (`Application.createSurface` and the frame loops end any `Application`) or that release render targets
  (`PaintLayer.releaseImmediate`). Twelve sampled refusals of the sources as they are, after a container operation, all pass a view that no
  signature keeps apart from what ends, for example `button` after `evt.name` is assigned in `AppearanceButton.update`. Each needs a copy, an
  `apart from` clause (which an interface must say for its implementations) or a mark on a field, in `gui` itself. Simple programs with a pointer
  field to an unrelated struct and a clause `ends any` are accepted. The sample is too small to say that none of the others is wrong.
- Decided: a part of a larger object is not released, nor given to an owner, also through an interface (`memory.released_part.swg`). An object that a
  `maybe IText` marked `Swag.Owns` receives new from `Memory.new` is still refused, as before: this right program needs a trusted block.
- Evidence: a typed object made from the bytes of an owner ends with these bytes (`memory.made_of_bytes.swg`). No right place of `std` and `apps` is
  refused. Open: a function without trusted code that passes on such an object, when the object has a view of its own room; and blocks of `f32` or
  `f64`, which do not count as numbers here.
- Open: `readonly using value: union` does not hold for the fields that it lends, in any code: `Uuid` (`core/src/system/guid128.swg`) says it, and
  `filestore.swg` (5), `filestorecatalog.swg`, `scc.swg` and `tagbin/wire.swg` write its `bytes` from outside. Making it hold refuses these 8 places and none
  in the other modules, the applications and the examples. `Uuid` has to give a function that takes the 16 bytes first.
- Open: a structure without `[*] T` whose trusted functions believe a public field, such as a count beside a slice or an index into a table, has
  the same hole. No rule sees it. The question for the reader of trusted blocks is: a trusted block believes no field that strict code can write.
- Next, at the start of step 3: `Arena` in `core`, the allocator of this kind that strict code can install without such a block. What a call in
  its block returns or can write shows the arena (language.design.074). The case stays in `tests/strict/open` (`memory.arena.later.swg`).
  One thing comes with it. A function that lets an owner of the program grow without `useProcessAllocator()` is refused, with a wrong case
  that is called from the block of an arena.
- Evidence: a task and a thread start from the default allocator, also in a block that installed another one
  (`tests/native/runtime/task_allocator.swg`). It costs 24 instructions for each task.
  `Swag.pin` waits for `gui`, in step 5: it needs the runtime to hold back the release of one object (`memory.pin.later.swg`).
- Evidence: an `Up` field outside `Children` is refused where it is declared or written (`memory.up.swg`).
- Decided: the operation that needs a trusted block is the access, and not the arithmetic: a `[*] T` can be moved, returned and kept, and its
  element is refused, read or given as a `*T` (`memory.trusted.swg`, `memory.raw_operations.swg`, `memory.foreign.swg`). The block is not
  followed back to a slice of the same function: this would settle 39 of the 729 functions of `core`. The count by operation is in step 3 of
  the [migration](../docs/design/safety/migration.md#step-3-runtime-and-core).
- Evidence: a pointer field without a mark is refused in a strict source (`memory.pointer_field.swg`). A `*void` needs no mark, since it shows
  nothing.
- Decided: a value moved with `#move` or `#relocate` is not read again, whatever its type. Two kinds of types can be read: one that the
  language gives its default value, since its end runs something, and one that is empty after its move, as `Array` and `String`. The
  fields of a small value are followed one by one, so each can receive a value alone. An address of a plain value taken before its move is an
  ended view. Made strict, the six sources of `tests/sanity` about moves get an error of this checker at each of the 22 places that today's
  analysis refuses. What is refused beside them has a view of itself: `opPostMove` that writes `.cursor = ref .value`, or two addresses of which one
  is inside the value that moves (`memory.moved_plain.swg`, `memory.moved_address.swg`).
- Evidence: a value that a call takes with `#move` ends with the call, for the caller: what its end does to what it shows is an event of
  the call, and the callee needs no clause for it. A callee that keeps the value costs its callers these views too.
- Evidence: what a closure or a private function ends through an interface has no type in its body. Its callers receive the way to it, and end
  the object that they know there, or all that this way leads to when it is longer than one address (`memory.closure_interface.swg`,
  `memory.inner_interface.swg`).
- Evidence: a region says all that a variable can show in a function, whenever that is. The variables that also receive a constant are followed
  apart, 64 for a function at most, and an event ends nothing of one that shows only a constant then (`memory/fresh.swg`,
  `memory.replaced_view.swg`, `memory.shown_constant.swg`). Replaced by a view of another owner, a variable is still refused.
- Decided: a call of a function `where drops T` ends what the values of type `T` own in what its arguments have, and leaves the places of these
  values: `let first = ref numbers[0]` stays good after a sort of numbers. In a body, `drops T` alone covers an assignment over a `T`, its
  drop and its move (`memory.drops_places.swg`).
- Evidence: the count of a view is a number. `return text.count` reads it before the variables of the function end
  (`memory.returned_count.swg`).
- Evidence: a branch on a variable that only receives constants goes one way when a single value can come there, which `return result`
  needs beside a `defer` that closes `result` unless a flag is set (`memory/flags.swg`, `memory.kept_flag.swg`).
- Decided: `way keeps name` does not cover a view left behind a view of `way`, as `way.plain.text = name.toString()`. The clause names the field
  that leads there, `way.plain keeps name`, and the caller then follows the object that this field shows (`memory.keeps_behind.swg`).
- Decided: a plain value that leaves an element of a block, as in a `swap` or a sort, says nothing of the other elements, and may stay out of its
  place at the end of the function. The elements of a block are not told apart, so a read of the element itself is accepted.
- Evidence: an event can end some addresses of a region and not the others (`memory/case.swg`): those of the case of a union, and those
  that a call found inside an object that the same variable can show (`memory.found_part.swg`). The end of a value with an `opDrop` reads
  what this value shows (`memory/drop.swg`). The result is read again at the end of the function (`memory.deferred_end.swg`).
- Evidence: the addresses of a type count in the work of a function, and arrays inside arrays no longer list each one of their elements
  (`memory.nested_arrays.swg`).
- Decided: a text never shows a field that is one number of 8 bits, so that two records with a text and such a number can change places
  (`memory.swapped_records.swg`). Two records with a text and an array of bytes cannot.
- Evidence: a call through an interface reads the method that the compiler wrote down for this call (`memory.interface_view.swg`). The checker
  looked for it in the code before, and did not find it for an interface that a variable holds in two registers.
- Evidence: what a call finds in an object can be a part of several places. Its addresses are tied to those of each place that only the
  function reaches (`memory/ways.swg`, `memory.two_ways.swg`), and the events look by type at the places that others reach. A search
  behind addresses follows types for 4 addresses, and after them what the code wrote. `strictways.swg`, a test of the compiler module,
  writes 3,456 functions: a chain of 1 to 6 objects, by a view, an `Own`, an `Array` or a field, with one or two fields of the same
  type, from a parameter or a local, each wrong function beside a right one. Of 174 wrong reads of locals tried before, 60 were accepted.
- Evidence: four wrong programs were accepted on 2026-12-25 and are refused now. What a call wrote in an object that nothing else read was not
  followed to the variables behind it (`memory.chained_ways.swg`, `memory.untyped_way.swg`). A variable kept its first value after a
  store through the result of a call (`memory.found_variable.swg`). A view behind five owned levels was forgotten (`memory.deep_ways.swg`).
- Evidence: a call that receives an object also reads each region that a call found in it, and a call that receives such a region reads the part of
  the object that it is (`readReachable` of `memory/flow.swg`, `memory.stored_in_owned.swg`). Nothing is tied for it, and it costs nothing in `gui`. With
  every source strict, five more functions are refused in the compiler, `pixel` and `gui`, and none is accepted that was not.
- Evidence: a view that goes from one part of a parameter to another one was not looked at, so that `way.far = way.near` was accepted without a clause
  and its callers missed the end of `near`. It is a `keeps` now, as between two parameters, and a private function says it by its body
  (`memory.kept_same_parameter.swg`, `memory.kept_same_list.swg`, `memory.kept_same_made.swg`). No strict source needed a clause.
- Decided: a fact of a private function names its place and its source with their second step, when one view of the parameter leads there
  (`memory.kept_two_ways.swg`, `memory.kept_along_list.swg`). `.program.added keeps .program.libraries` no longer reads as all that `.program` shows.
  A caller reads together the facts about the objects that the callee made (`memory.kept_several_made.swg`): read one by one, they were most of
  the time of `swagvault`. `lexer.run()` in a reduced form (`memory.kept_by_walker.swg`) is a right case now.
- Open: `importOf` of `pe.linker.swg` stays refused. Its parameter can show a text that `.imports` drops, which `apart from` will say. It also reads
  `library` again from `.program.libraries`, which no clause can keep apart from `.imports`: both are parts of the same parameter.
- Evidence: what a view kept in one element of a block shows is known for all the elements together (`memory.element_places.swg`). An element with
  a constant place after the first one was read as if nothing had come there, so `s[1].text` was accepted after the end of what it showed, and so was
  an element that a call had moved. A value given to one element repairs none, unless the function names no other element.
- Next: `tools/repo/clauses.txt` accepts 37 clauses that the check finds without reason, or that a wider clause says: a move inside one parameter whose
  places it does not tell apart. They are `.tess keeps me` where `Painter` cuts polygons (`fillRect`, `fillRoundRect`, `fillCircle`, `fillEllipse`,
  `fillPath`, `fillPolygon`, `drawTexture`, `drawMath`, `drawMathCenter`, and `BackdropEffect.draw`, `ImageCanvas.toImage`, `Svg.Drawing.paint`);
  `font keeps font` where a text looks for a fallback font (`measureString`, `measureStringSnapped`, `elideString`, `elideStringMiddle`, `shapeRun`, `drawString`,
  `drawStringCenter`, `drawStringWithColorGlyphs`, `drawMath`, `drawMathCenter`, `drawMathLatex`, `MathExpression.measure`); the three `Svg.Drawing.parse*`;
  `HashTable.add` and `Slice.sort`. `Painter.fillShadow` has more places than the checker can follow. `pixel` cannot be strict before the check
  is precise there, since the bodies ask the same clauses.
- Next: `fix --clauses` reads a clause that names two parts of one parameter, and writes none: it takes what it writes from the analyses of the sources
  that are not strict.
- Evidence: the bytes of numbers leave a function only when its signature names the view of the numbers (`lostBytes` of `memory/event.swg`,
  `memory.result_bytes.swg`, `memory.copied_bytes.swg`). A region keeps the type of each address that it received, so a copy hides nothing.
  A number read from a union is no view, whatever another case has at its place (`memory.union_element.swg`).
- Evidence: `ends .target.buffer` says nothing of the other fields of the object, and its body cannot know whether they show the
  same bytes. Who puts the two views in the object answers for it: the caller of the method when it has the object, and else the
  function that gives the object to somebody (`memory/share.swg`, `memory.shared_fields.swg`). A call that takes the object by `#move`, keeps it
  or returns it is such a somebody (`memory.shared_given.swg`): until 2026-12-26, `Own.create` or a function that returns what it receives lost
  the two views. This gives no new error in `core`, `swagvault` and the compiler.
- Refused though right: a union that owns something and gets another case (`tests/strict/open/memory.union_owner.swg`).
- Evidence: a variable that has the address of another variable when a call ends the content of a list keeps a good address, though it can have
  an address of the list at another time (`memory.address_replaced.swg`). This changes no error of `core`, `swagvault` and `gui`.
- Refused though right: a view of an object made here, taken before a call that ends what a global shows, when the global receives this object
  only after the call. A parameter does the same, since a place has one region for the old object and the new one. Without such a view the
  function is accepted.
- Evidence: an object that a function made, with a view of a parameter, left the function without a clause until 2026-12-25, by a store, an
  `add`, a result, a closure or a method of an interface, and callers forgot what a clause said of the objects of a list. Of 884 wrong
  functions that `StrictWriter` wrote with such objects, the checkers accepted 612, and now none (`memory.made_object.swg`,
  `memory.made_object_clause.swg`). With every source strict, 16 functions of `core`, `pixel` and `gui` need one more clause `keeps`, and
  the results of 52 functions show a parameter that their clause does not name.
- Decided on 2026-12-25: `x keeps y` names `y` and what it owns, and no longer what a view of `y` leads to (decision 15 of the
  [design](../docs/design/safety/README.md)). The clauses of eight functions of `pixel` and `gui` changed, and
  `poly2tri.swg` has its basin in a variable. The cases are `memory.kept_field.swg`, `memory.kept_behind_other.swg` and `memory.kept_value.swg`.
- Refused though right, since that change. No source below is strict yet, and each one gets a clause or another form before it is:
  - `RichString.computeLayout`, `drawRichString`, `shapeRunInto` and `drawShapedRun` of `pixel/src/painter/drawstring.swg`, and
    `StringPainter.draw`: the glyphs keep the fonts that `Font.resolveRune` finds. Such a font is the font itself, or one that its `FontCache`
    owns, so that `result from me` says too much. With `result from me or .owner`, two clauses `keeps` would say it.
  - `Array.add` for `NameTerm` of `core`: the element has a view of an expression, and an expression of its own of the same type.
  - `applyNoteVisual` of `gui`: the icon of a theme is five addresses behind the control. A theme that gives
    its icons as handles, or a parameter for the list of images, says it.
  - `readUses` and `followIn` of `threads/closures.swg` in the compiler: a call receives the program and one of its functions, which the checker joins
    with what the program shows.
  - `Wnd.stopTimer` of `gui`: the parameter is the address of the field that has the timer.
- Refused though right: `mtd keep(other: *List) where .shown keeps other { .shown = ref other.items[0] }`, when an item has a view of another item,
  as `next` does. `Array.opIndex` says `result from me`, which also means what the views of an item show. A generic function cannot read
  the fields of its argument `T`. So a result `*T` can only be a value that the collection has, and never something behind one.
  Proposal: the caller of a generic function whose result is a `*T` looks at the values of type `T` that the arguments own, and stops there.
  It needs the proof that no operation of `T` that the function can call gives such an address.
- Question for the owner, from the same change: right code is refused when the result can also be found behind the parameter. In
  `create(window: *MainWindow)->*Page`, the page shows the window, and a window leads to its pages, so that `result from window` reads as "one
  of its pages". No clause says "a new object that shows the window". To say it for each such result refuses 35 more right functions, and
  costs 23% in `gui`. If `result from x` names `x` itself or what it owns, as proposed for `keeps`, most of these functions are right as
  they are (`tests/strict/open/memory.result_behind.swg`).
- Refused though right: a chain that a loop builds and leaves in a field, since no clause names all the notes of the chain. The smallest one is
  `for n { let note = Memory.new!{Note}(); note.leaf = leaf; note.next = desk.last; desk.last = note }` (`inALoop` of
  `memory.kept_distance.swg`). A search of the sources finds no function with this shape in `core`, the compiler, `swagvault` and `gui`,
  and one in `pixel` (`clipper.swg`).
- Evidence: the attacks on this change found twelve other forms. Eleven are closed: an object that another function made or that a structure or an
  address brought (`memory.made_elsewhere.swg`), a clause that names a global (`memory.global_behind.swg`), a store one step too far, a
  chain made in a loop, a clause for one of two places (`memory.kept_distance.swg`, `memory.kept_ways.swg`), the bytes of numbers in an object
  (`memory.bytes_in_object.swg`). A moved value that a global keeps was accepted too (`memory.moved_kept.swg`).
- Refused though right: two locals that show each other by a call that says `keeps`, in a scope that runs again
  (`tests/strict/open/memory.tied_locals.swg`). This is the price of `memory.kept_far.swg`: a call now reads what is behind the views of what it
  receives, and the checker does not forget what the locals of the turn before showed. The smallest rewrite gives the turn a function. No
  function of `core`, `pixel`, the compiler, `swagvault` and `gui` is newly refused for this shape, with every source strict. A cure: forget what
  ended with a scope, once all its locals have left and all its drops have run, in the regions that can only be the inline storage of its
  locals. What a local owned, or a local that was moved, can live longer and is left out.
- Refused though right: with every source strict, the same reading refuses five functions more, which only read such objects:
  - `readJpegLevels` of `oldjpeg.swg` in `pixel`: `me`, after the end of a `header` that only read a stream;
  - `found` of `borrowtable.swg` in the compiler: `me`, after `.only` ended lists of numbers of the same object;
  - `dropUnused` of `nativeprogram.swg` in the compiler: `exports`, whose names no call before it ends;
  - `serve` of `clipboard.linux.swg` in `gui`: a local list of numbers, in the loop that adds to it;
  - `create` of `themestyle.swg` in `gui`: a new theme, after a copy of another one replaced its content.
- Evidence: an object that the function makes shows nothing before something is put in it, so that an earlier change of what it shows later ends
  nothing there. `followMade` of `memory/fresh.swg` knows it for the objects, and the storage of lists, that only the function has
  (`memory.made_after.swg`). With every source strict, this removes 11 false errors of `core`, the compiler and `gui`, and shows 5 right ones
  that they hid.
- Refused though right: the same object, when something that the function received leads to it. A new control of `gui` is such an object: its
  parent owns it, and the fields of the new one are not told apart from those of the older ones. On all sources taken as strict, 48 to 79
  functions of `gui` are refused for this. A cure: a region for each instruction that makes an object. Another form that is refused is the
  storage of a list whose end deletes its objects (`tests/strict/open/memory.made_after_list.swg`).
- Refused though right: a call ends what a variable of the program shows, then the function stores its new object in this variable
  (`tests/strict/open/memory.stored_after.swg`). What the variable shows is one region for the whole function, so that a view of the new object
  ends too. The order of the calls and the stores is known only for the objects that others reach after a store.
- Evidence: an object that a call made, and that shows something, goes in a list that owns it: `result keeps x` says that it is new
  (`memory.given_new.swg`).
- Evidence: the 31 clauses of `gui` that named a list which no signature shows, such as `ends any FontCache.fonts`, are gone. With every source
  strict, this removes 201 errors of `gui` and 57 of `swagvault`. The strict checker asks for 139 other clauses of `gui` by no error, and they
  stay: many tell a real effect, as `me keeps view` of `Surface.setView`, which a handle or a field without a mark hides.
- Evidence: the marks of the variables `tls` and of the levels of local locks named other values once `devmode` and `release-safe` had added
  their guards, so that these builds refused right code and accepted wrong code (`threads.local_level.swg`, `memory.kept_by_global.swg`).
- Evidence: an address that a global keeps ends when the object that it shows ends, whoever ends it: the function, a callee, or a clause `ends`
  that names the global (`memory.kept_by_global.swg`).
- Hole: an object with two such fields that leaves in an `Own` made by a call, as `Own!{Stream}.create(Stream{...})`, is
  not looked at, since its regions are those of a result.
- Evidence: an `opDrop` cannot use, by a view, an object of a type that can own its own object, since the end of this owner can be what
  runs it (`memory.drop_parent.swg`). An `Up` is empty by then.
- Refused on purpose: `swap` and the sorts of `core`, for a type that owns an object. The two addresses can be the same one, and the elements of a
  block are not told apart, so that nothing proves that the value read was not moved. They need trusted blocks in `core`.
- Decided: `Swag.Owns` is accepted on a list of pointers, which then owns their objects (`memory/list.swg`, `memory.owned_list.swg`).
  `ends .items` says nothing of the objects: with `drops Item` they end too. `ends .items.text` says what ends inside the objects of this
  list, and `ends any Item.text` inside any object of this type. A pointer
  goes in the list once, from a call that makes the object or takes it out of such a list, and only such a pointer can be deleted.
  A loop that deletes the elements in place is refused: `while not .items.isEmpty()` with `popBack` is the way, or `ArrayPtr`.
- Decided: `ends item` with `drops T`, for a parameter `*T`, says that the call releases the object itself, as `Memory.delete`
  (`memory.raw_delete.swg`).
- Question, from `core`: `Decoder.readAll` says `ends any Array!{UnknownField}`, since a decoder of TagBin can keep the address of such a list,
  and each strict function that reads a document must say it too. The object that it fills is new, so the callers have no view of it.
- Evidence for the next question, from `pixel`: its bodies ask for 1030 clauses that they do not have. 204 are about storage that a program
  that imports it can see, and are written. The others name internal functions, or private lists as `FontCache.fonts` and `Image.workingBuffer`.
- Decided by the owner on 2026-12-25 (decision 12 of the design): no clause is owed for storage that no signature shows, and a function that
  holds a view of it loses this view at the calls that can end it. `strict/memory/hidden.swg` computes who shows and who ends it, and
  `strict/memory/held.swg` which functions this concerns: these are judged once more, so that the result does not depend on their order nor
  on the threads. Cases:
  `memory.hidden_list.swg`, `memory.hidden_calls.swg`, `memory.hidden_ways.swg`, `memory.hidden_macro.swg`. What it does not see is what
  `memory.closure_stored.swg` of `open` shows: a function of another module that runs a closure which it keeps.
- Right code refused by this rule: a public method counts as one that an imported generic runs as soon as this generic has the same name
  after a dot anywhere in its body, whatever the type of the object is. A method `add` that ends hidden storage thus makes each generic that
  names an `add` end the views of this storage, if the call can find the object. Exact would be the methods that the instance of the generic calls, which
  the program knows once the bodies are lowered. A method with such a name that ends nothing itself, but calls another module, also makes this
  call end all that the module ends in silence (`driver.hiddennames.swg` had to rename its `size` for this).
- Decided: a body is judged with the module that writes it, alone, and what only an instance or an expansion has is judged with the program that
  makes it. A function value written outside of the functions (a constant, a first value, a default argument, a field) thus owes its clauses
  like any function that others call, and a function named there cannot have an effect that its type does not say. `driver.strictbodies.swg` has one
  test for each place, wrong and right, for the three checkers. Left: a default argument, or a constant alone, that names a function by `ref` is
  only refused where it is used, so that the module that writes it is not told when it does not use it.
- Evidence: what the errors of `core` are, with every source strict and without the 2,038 `untrusted_operation`: 1,048, of which 20 of each diagnostic were
  read, taken at random, or all when there are fewer. A trusted block is for storage that `core` handles by hand.

  | Diagnostic | Errors | Read | Defect | Clause or mark to write | Trusted block | Right code refused |
  | --- | --- | --- | --- | --- | --- | --- |
  | `ended_view` | 232 | 20 | 0 | 8 | 6 | 6 |
  | `missing_clause` | 202 | 20 | 0 | 16 | 3 | 1 |
  | `shared_argument` | 186 | 20 | 0 | 8 | 2 | 10 |
  | `escaping_view` | 137 | 20 | 0 | 1 | 18 | 1 |
  | `lock_order` | 112 | 20 | 0 | 20 | 0 | 0 |
  | `unmarked_pointer` | 73 | 20 | 0 | 20 | 0 | 0 |
  | `effect` | 35 | 20 | 0 | 20 | 0 | 0 |
  | `wrong_result` | 33 | 20 | 0 | 12 | 5 | 3 |
  | `unguarded_storage` | 29 | 20 | 2 | 9 | 5 | 4 |
  | `moved_value` | 4 | 4 | 0 | 0 | 3 | 1 |
  | `unbounded_wait` | 4 | 4 | 0 | 0 | 4 | 0 |
  | `possible_circle` | 2 | 2 | 0 | 0 | 0 | 2 |
  | `shared_write` | 1 | 1 | 0 | 0 | 1 | 0 |

  The two defects are the current culture of `Globalization`, which every task can write. The 20 `untrusted_operation` that were read all need a block.
- Evidence: a slice made from a pointer, as `p[0 until n]`, was accepted until 2026-12-25 without a trusted block, so that `n` could be larger
  than what is there. It is now refused as `Swag.makeSlice` is (`memory.raw_operations.swg`). In `core` this refuses two more places, in
  `cultureinfo.swg` and `json.swg`, for 2,040 `untrusted_operation`.
- Evidence: until 2026-12-26 `Swag.memcpy`, `memset`, `memcmp` and `memmove` on numbers asked nothing of their size, so that strict code could write
  past a variable. The size must now be a constant that fits in what each address shows, or the operation is a trusted one. `Slice.copy`,
  `copyOverlapping`, `fill` and `clear` are the safe forms. Of the 29 calls that this refused in the sources that were strict, 23 use these forms or
  `Slice.equals` without a trusted block, and 6 of `blake3.swg` keep one: 3 read words as bytes and 3 copy to an address. In `core`,
  with every source strict, there are 113 `untrusted_operation` more, for 2,153. On messages of 20 to 120 bytes, a call
  of AES-CCM runs 48 instructions more (2.5%) and one of BLAKE3 14 (1.6%): the comparison of the counts and the bounds of each slice.
- Hole: a function that takes a `[*] T` counts on its caller for its length, and nothing asks the caller to prove it
  (`tests/strict/open/memory.given_count.swg`). The rule is decided: this call needs a trusted block. Its
  cost, with every source strict, as functions to trust in addition to those that hold an untrusted operation already:

  | Module | Functions with one today | Calls that give a `[*] T` | Functions to trust in addition | Of these, for `Memory` only |
  |---|---|---|---|---|
  | `core` | 826 | 1,900 | 392 | 70 |
  | `pixel` | 1,276 | 6,557 | 810 | 212 |
  | `gui` | 263 | 324 | 68 | 20 |
  | `compiler` | 291 | 285 | 81 | 36 |

  `Memory.copy`, `copyOverlapping`, `set`, `clear` and `compare` have it since 2026-12-26 (`memory.counted_bytes.swg`), under the rule of `Swag.memcpy`
  for a constant. The other `[*] T` wait until `pixel` becomes strict. About 650 of the 873 calls of these five functions can take a slice as they
  are, and 130 more when a parameter becomes one: an estimate from 24 calls read among the 515 that have a computed size. A `*void` asks nothing of the call, since most of them are handles: a function that counts bytes takes a
  `[*] void`. A `*T` becomes a `[*] T` by a written cast at 281 places: 116 in `core`, 114 in `pixel`, 24 in `gui`, 27 in the compiler.
- Decision needed: what a view of one parameter shows is taken as perhaps the storage of another parameter that the function ends, so that
  `result.append(info.symbol)` is refused with `where ends result.buffer`. The callers already refuse to give both when they know that `info.symbol`
  shows `result`. To take them as apart removes 67 of these errors (34 `ended_view`, 33 `shared_argument`) and adds none in `core`. But a call then has to
  refuse two parts of one parameter, such as `append(both.far, ref both.text)`, when a view of the first can lead to what the second loses: nothing
  tells them apart, and it is accepted today since the body of the callee is refused. Three expectations of `tests/strict/memory` say the
  rule of today: `memory.handle.swg:24`, `memory.joined_types.swg:90`, `memory.self_view_ways.swg:119`.
- Right code refused: in a tree whose nodes own a list of nodes, `root.pages.add(Memory.new!{Page}())` ends a view of a child of a child of
  `root`. The new object and the elements of the list are one region, whose place is not known, so that the list of an element can be
  the one that grows. A mark on a region that only has objects made by the function would tell them apart.
- Time of this rule, to take back: `checkStrict` went from 7,914 to 10,167 M instructions in the compiler (+28%), from 6,356 to 8,071 in
  `swagvault` (+27%), from 1,439 to 1,624 in `core` (+13%) and from 74,226 to 79,418 in `gui` (+7%). In the compiler, the second judgments take
  1,416 M of the 2,253. What the calls can end takes 602 M, and what a function shows 357 M, in both judgments. Next: judge the second time only the
  parts of a body that hold a view across such a call, if no error is lost.
- Cost, open for the code of others: a function that gives a large state to a closure, or to a call that nothing describes, is slow to check. Each
  address of the state is one that the call can read and change: with 2,000 of them, `checkStrict` of the compiler took 33 of the 53 M
  steps of its module. Its sources were changed: each thread now has its state as a variable of its closure. A program that keeps such a state in one place
  still pays it. Next: tie the places of a large object that no instruction of the function names as one place.
- Evidence: in a function as large as `Svg.Parser.parseContent`, a local list cannot be told apart from the object that it is moved into
  later, so that a change of its objects before the move asks `ends any`. A private function that builds the list solves it.
- `Voice.codec` of `audio` can take `Swag.Owns` once `ICodec` has a method that says `drops ICodec`. Each codec has to write it.
- Refused on purpose: `Memory.delete(.item)` then `.item = Memory.new!{Item}()`, for a field with `Swag.Owns`. The program can have a handle or
  a closure that leads to the struct, so that the second call could read the field. Make the new object first, or write null before.
- Next: declare `released` in `gui` with `Swag.EndsGroup`, once the clauses for storage that no signature shows are gone, and use it in the
  five public functions that release what closed (decision 14 of the design). `runFrame` and `runHostedFrame` release nothing
  inside a modal loop, by a test at run time: the check of a caller has to refuse them in a handler.
- The help of `strict_err_missing_clause` can propose `where any Run.f keeps l`, for a store through an address that a parameter shows. The
  parser refuses this clause. `t.r.f keeps l` says it when a field leads there. No clause does for an element of a list, so that the store
  has to be in the function that owns the list. The help has to name the path, or say that there is no clause. The help of
  `strict_err_wrong_result` has the same mistake: it proposes `where result from any Leaf`.
- Evidence: the address in a `Swag.RWLock` and in a `Swag.Condition` shows nothing, as the one in a `Swag.Mutex`.
- Evidence: the writes of a variable that keeps an address are told apart (`memory.turns.swg`). A variable whose address is taken, or
  that is a field, still joins its views.
- Next, asked by 005 in place of a second analysis of the origins: two events that end views, for `threads.guarded_views.swg` and
  `threads.tls.swg` of `open`. The checker of the tasks can already tell both: the call that gives back a lock
  (`effects.callOf(callee)` is `.Unlock` or `.UnlockTwo`, and `.WaitLimited` or `.WaitUntil` for a wait that
  gives it back) ends the views of the fields that `levels.guardOf` binds to this lock, and
  a call that waits (`effects.of(program, callee).waits`, or `.Wait`, `.Meet`, `.Join` and `parallel for`) ends the views of `tls`.
- Evidence: the regions of one type share their words from the first address on that a search follows by its type (`MaxPaths`), and the
  addresses of two regions are compared through lists by offset and type (`memory/ways.swg`). A function can use 16 million steps, and no
  function of `core`, `compiler`, `pixel`, `gui` and `swagvault` needs more than 10. The checker takes 2.7 s of one thread on
  `swagvault` and 12 s on `gui`, mostly to tie the objects that calls made to the places that they can be.
- Evidence: a call ends the objects of a list with `Swag.Owns` that it reaches through a closure, a private function or a view, as
  `drops` says (`memory.owned_closure.swg`).
- Evidence: the copies of the variables that a debugger reads (`--debug`) say nothing to the memory checker. `strict` with `--debug` passes, but for
  `values.writes_new.swg:49` and `values.wrong_callee.swg:10`, where the checker of the values gives another answer.
- Evidence: right code is refused: `node.name = value` on the result of `Memory.new!{Node}()` asks for `ends any Node.name`.
- Evidence: right code is refused: a variable that can have one of two closures joins what they captured, so that a call of one of them ends
  what the other captured too (`tests/strict/open/memory.two_closures.swg`). No source of `std`, `apps`, `examples`
  or `runtime` gives two closures to one variable on 2026-12-26, so this waits.
- Evidence: when the signature of a strict function names only numbers or bytes for its result, a view of a struct in this result shows no
  object of the caller: numbers lead to none (`memory.result_numbers.swg`). A reader with a `writeBuffer`, as the one of `ByteStream.openRead`,
  is no longer refused after the end of another list.
- Evidence: `result keeps y` says what a new object shows (`memory.result_keeps.swg`, `memory.result_keeps_made.swg`, `memory.result_owned.swg`).
  It is written in `gui` for `Application.addTimer`, `ListCtrl.createLine` with a parent line, `ListCtrl.setItem`, `MenuCtrl.addWidget`,
  `MenuCtrl.createBar`, `ToolDock.addTool`, `EditBox.create`, `Header.addColumn` and `Tab.addItem`. The other functions of `gui` and
  `swagvault` that return a new object wait for one of these:
  - A tree whose nodes have views, where one region stands for all the windows (`tests/strict/open/memory.tree_views.swg`): `Wnd.create` and
    the `create` of the controls, dialogs and pages that call it, `createSurface`, `createPopup`, `createCommandMenu`, `addNoteRow`,
    `addButton`, `addRowAction`, `addTextField`, and `ListCtrl.createLine` with an icon, for the tree of the lines.
  - The result is an object that the graph already has, so the clause is `result from`: `TaskGraph.spawn` and `TaskGraph.spawnCaller`.
  - `id` shows a string of the new item itself: `addItem` of `MenuCtrl`, `PopupListCtrl` and `ComboBox`, and `MenuCtrl.addPopup`.
  - The result is an old object or a new one, held by a table as a pointer without a type: `FontCache.getGlyphMetrics`.
- Evidence: right code is refused: a new object that gets an `Own!{T}` whose object shows `y` is refused with `result keeps y`, though the clause
  says it. The way through the owner is not followed as a part of the new object.
- Next: the events that are left, then `swagvault` as the pilot, and the measure of the instructions.
- Done when: the gate of [step 2](../docs/design/safety/migration.md#step-2-the-checkers) holds, with `swagvault` as the pilot.
- Evidence: a stored closure captures only values, constants and what it owns (`memory.closure_stays.swg`, `memory.closure_in_field.swg`). An
  object that a group ends waits for the sweep: with the group alone, a program that keeps the closure after the end of the window was
  accepted. With every source strict, 46 closures of `gui` capture an object and wait for the sweep and the group, or take a number that finds
  the object again (`std.gui.081`), and 26 received ones need a clause or `Swag.View` on the field. `core` has 6 such places, the compiler 16
  and `swagvault` 2.
- Tried and left out: to count a closure in a field without `Swag.View` as a view. The errors of `swagvault` go from 17,304 to 26,715, its time
  grows with them, and `gui` needs more than 12 GB. The rule on the captures closes the same hole without this cost.
- Tried and left out: lists that show nothing because their field is private. With every source of `gui` strict, eight such lists take the first
  round from 66,575 to 68,362 errors, and to hide all of them takes it from 74,517 to 108,758: an address that is hidden becomes unknown,
  and what is unknown is refused.
- Tried and left out: to read the body of a function of the same module where its signature says less. It saves at most 5 places of 118.
- Evidence: right code is refused, and a prototype accepts it: a call that ends a field of `gui` refuses each window of an application that is
  among its arguments, since the object of `gui` could show a part of this window. A part of an object that belongs to a strict struct of the
  module, whose type is of another module, is shown only by code that this module wrote: a store, a call with `keeps`, a closure, a copy, or a
  method that others call by its address. Without one of these the call ends nothing of it. `swagvault` goes from 1,684 to 1,630 errors and
  `swagcapture` from 5,562 to 5,424 with every source strict. The other half is missing: what a function of `gui` received as a `*Wnd` leads
  to this window and not to the object around it.
- Evidence: right code is refused, and a prototype accepts it: the checker takes a pointer to a struct as one to any struct that starts with it,
  for the elements of a block too. A block has whole elements, one after the other, so an element starts nothing larger. Without this, 172 of the
  8,592 errors of `gui` go, all those of `drawIconText` and `paintCaption` with them.
- Tried and left out: which part of its object a field shows. `Wnd.id` shows what `Wnd.idStorage` has, so the end of the storage of another
  field could leave it alone. Every strict case passes with this rule, of 200 lines. With every source of `gui` strict it takes away 2,066
  errors of 76,013, but only 4 of the 8,015 places that have one, because most of these places have another cause too. It takes away 91 errors
  of 25,480 in `compiler`, 140 of 26,963 in `pixel`, and none in `core` and `swagvault`. The time is the same. On top of the three rules that
  are still to be decided (a window that only its group ends, an interface that only its implementations end, a closure that only its group
  ends), it takes away 71 places of 7,302. Without any field that shows its own object, 104 would go: no better rule of this kind can do more.
- Evidence: what stops `gui`, from three sources corrected by hand in a trial, with every source strict and prototypes of the rules that wait.
  The check box and its two helpers went from 32 errors to none. The tab went from 102 to 76 with clauses, and to 49 with prototypes. The
  dialogs `dialog`, `editdlg` and `messagedlg` went from 47, 27 and 44 to 22, 16 and about 40. Clauses alone do not make `gui` strict: each
  of three rounds of them raised the number of errors of the whole module. The causes, the heaviest first by judgment, since only some have a
  count:
  1. `Wnd.create` ends `parent.children`, so each control that a dialog creates ends what the dialog and the control before show. This is 35
     of the lines left in `messagedlg` (`tests/strict/open/memory.tree_views.swg`). Only the slots of the list move, not the windows.
  2. A cache that only grows, such as the one of the fonts, ends what every window shows. No count of its own.
  3. An object that keeps a window, such as the theme of a tab, leads to all that this window leads to. No count of its own. `Swag.Up` keeps
     the link to a parent right, but does not say that a function leaves alone what is behind it.
  4. Nothing says that a text lives as long as the program, such as the identifier of a command: 324 errors.
  5. An address of the elements of a block counts as one of any struct that starts with such an element: 172 of 8,592 errors. A rule is
     written, and not merged.
- Next: causes 1 and 2 are one question, since a list that grows ends its block and not the objects that its elements own. Compare a word for
  it, `ends` for the block only, and nothing written, on the same dialogs and tab. A new word is a decision of the owner of the language.
- Related: design.safety.003, design.safety.007
- Problem: a function can give an address that it received to an allocator, by a request, and say nothing: `tests/strict/open/memory.raw_release.swg`.

### design.safety.005 — Check tasks, locks and waits in strict sources

- Tags: #feature #design #safety #concurrency #language #compiler
- Evidence: `src/semantic/strict/threads/*.swg` checks the locks: the storage of `Swag.GuardedBy`, the levels in each function and across
  modules, the clauses `holds`, `locks`, `waits` and `never locks`, the locks by hand, and the waits without a limit. The cases are in
  `tests/strict/threads`. It also checks what a task receives, what is used before its `join`, the forms of the index of a parallel
  loop, and the globals that code can write. It also refuses the stale values and the split updates (`threads.stale.swg`). It
  follows the executors: the storage of `Swag.BoundTo`, the clause `on`, and who waits for whom. It follows the ends of the
  promises and of the channels.
- Evidence: the stale values are followed in one function, through its variables and the results of its calls. A value that goes through
  another object is not followed, nor what a loop decides for its next turn, since a loop that stops when nothing is left is right.
- Evidence: the elements that `opIndexPtr` of `Core.Array` and `Core.StaticArray` gives are taken as apart, by the names of these types.
  Question: any other collection needs a way to say it. Proposal: a clause of the runtime and `core` only.
- Evidence: two parts of one array that a constant does not separate are refused in one loop, since nothing compares their bounds.
- Evidence: a view of guarded storage that outlives the scope of its lock needs an event of the checker of the memory (design.safety.004):
  `tests/strict/open/threads.guarded_views.swg`. The end of the scope is the call of `unlock` in the code of `Swag.scopedLock`.
- Evidence: a lock without a level that a function takes is below every level of its module. The locks
  that an allocator of the program takes count at each request of memory.
- Evidence: a turn of a loop that calls a closure captured from outside is refused, unless the closure can write nothing, since its
  type does not say what it writes.
- Evidence: an atomic field stays usable while a task has its object, unless the task writes something in the object without an
  atomic operation: the checker does not know then which field.
- Evidence: the end of an `Own!{T}` counts for the locks that the end of a `T` takes. An object that only starts with a `T`, and whose end takes a
  lock or waits when the one of `T` does not, is refused where the owner takes it (`threads.drops_hidden.swg`).
- Evidence: `never locks` beside `drops T` leaves out the end of `T` (`threads.drops_lock.swg`). A container
  says `never locks` for its copies too, and needs no new word: an instance whose `T` takes a lock in its copy is refused. On 2026-12-26, no
  copy in `std` and `apps` took a lock of its own. Of 3,901 types, 201 count as if they did, since they hold an `Error`, a `Task` or a
  `TaskGroup`, and three of them are in an `Array`: `CompressedBlock`, `ViewerSession` and `VulkanPipeline`. The copies made with a lock held
  are in 54 places. Proposal: keep this form. A clause `copies T` is only needed by a container of values whose copy locks.
- Evidence: a `parallel for` whose body can fail was not judged until 2026-12-26 (`threads.fallible_loop.swg`): the checker did not know the
  function of the runtime that it calls. The random programs of `strictwatch` have loops since, which find it.
- Evidence: `Swag.splitAt(values, position)` gives two sides that are apart (`threads.split_at.swg`), which two slices with bounds that are not
  constants are not. When the cut runs again in a loop, both sides have to come from its last run, by variables that are written once. The
  tasks of a group can only have the sides of a cut that runs once.
- Evidence: a task that has a list of views uses what they show, as the elements of `Array!{[..] u32}` (`threads.list_views.swg`). The list of
  `tests/strict/support/core.swg` does not say that `add` keeps its value, as the one of `core` does, so that `tests/strict/open/threads.list_borrows.swg`
  still passes. With this clause, three right cases of the memory are refused: `memory.made_after.swg`, `memory.own_view.swg` and `memory.self_view.swg`.
- Evidence: `Mutex.waitUntil(condition, milliseconds)` is in the runtime. The condition is written in the call, and only reads what the
  lock guards. The limit is a number: only the constant `Swag.InfiniteWait` is refused for `Condition.waitFor`.
- Evidence: `waitUntil` looks again after 1 to 8 milliseconds, and nothing wakes it. 100 threads that wait for 10 seconds take 0.7 seconds of
  processor in all, on the Linux machine of 2026-12-24.
- Later: it could wake at once without any cost for the other locks, with a flag in the word that the lock already has, which only the
  slow path of `unlock` looks at. On Linux this is the word of the futex. On Windows `SRWLOCK` is opaque, so it needs a lock
  written on `WaitOnAddress`.
- Evidence: the lock of a local that no task has needs no clause, neither in the function that takes it nor in its callers.
- Decided: `submit` to an executor that was not started, or that was closed, is a panic in a strict source, with the name of the executor
  (`__requireStarted`, `tests/native/runtime/executor_strict.swg`). The other sources still run the task inside `submit`.
- Decided: a closure given to a parameter `func||` that the callee neither keeps, nor shows by its result, nor gives to a task runs during the
  call, on the thread of the caller. For 004 (`memory.closure_argument.swg`) and 006 (a closure under `never`), one function answers whether a
  parameter does so: `function.effects.runsDuringCall(callee, param)`, with the number of the function and the one of the parameter.
  `function.effects.closureUseOf(body)` gives where a closure is given, when nothing else can run it. Both are known before the checks of the
  functions start. `threads/closures.swg` follows the parameter in each body, and refuses a strict function that lets it run later without
  a clause. The cases are in `threads.callback.swg`.
- Next: refused until it is worth the work: a closure that captures the closure of a parameter by `ref` can take any lock, a parameter `func||`
  put in a field of a local structure needs `keeps`, and a plain `func` never has the executor of its caller.
- Evidence: `Swag.promise!{T}()` is in the runtime, and `threads.promise.swg` has the cases. The checker follows each end that gives, from
  where it is made or received to where it is given, dropped or handed over. A wait while one is left is refused, whatever the wait is.
- Limit: a promise has no level. So who owes one cannot wait for another one, even when both are in a fixed order. Proposal: keep it until
  a program needs it, since a level needs a place to be written, on the type or on the variable.
- Limit: a promise of a type that has views is refused, `string` included: `give` would need to say what the other end shows.
- Evidence: `Swag.channel!{T}(places)` is in the runtime, and `threads.channel.swg` has the cases. Each end follows the rules of a promise, and
  its own `send` or `receive` can wait while no other end is left in the function.
- Decided: `Swag.Level` on the field, the parameter or the variable that holds an end gives its channel a level (`threads.channel_levels.swg`).
  Who receives from one channel sends to a higher one, and an end that goes to a place with another level is refused.
- Decided: a function with several sending ends can wait for each one, and a function with several receiving ends cannot wait to receive.
  The design has the example of the two tasks that both do it. A stage with two sources receives both kinds from one channel, or has a task
  for each source, as the message says.
- Evidence: a view of guarded storage ends with the lock (`threads.guarded_views.swg`, `threads.guarded_places.swg`), and one of a `tls`
  variable ends when another task can run on the thread (`threads.tls.swg`). A function that takes the lock of a variable itself does not
  need `ends` for it: nobody who calls it can have a view.
- Decided meanwhile: a function without `locks` nor `never locks` counts as one that can run another task, instead of asking for `ends tls` on
  each function that calls a function value. Only a function that says what it locks has to say `ends tls` as well.
- Limit: an end inside an array or a generic type, and one given through a function value or an interface, has no level or is refused.
- Limit: a call that receives an end by pointer and waits is refused in the function that has this end, since nothing tells that it waits for
  this channel only. The helper takes the end with `#move`.
- Limit: a task of a group cannot send nor receive, since it can occupy every thread of the pool. A channel is useful between threads that the
  program makes, until language.parallelism.002.
- Evidence: the end of an error is judged where a function fails (`threads.error_end.swg`), so that a `catch` under a lock is accepted. The
  functions that are not strict are not judged there.
- For design.safety.004: the closure of a task cannot move what it captured with `#move` in a variable of its own (`strict_err_moved_value`),
  as in `memory.move_capture.swg`. It has to use the promise where it is.
- Evidence: `Swag.partsOf(values, size)` and `Swag.Partition` are in the runtime, and `threads.partition_order.swg` has their cases. A
  method that gives a part of what a closure captured by value was no access of the turn: it is one now.
- Evidence: `reduce sum with +` is in the language, for every source. A read of the part in the loop is `sema_err_reduction_read` and not
  `strict_err_shared_write`: nothing else needs this syntax to be free there.
- Evidence: with every source strict, the summaries and the checks of the threads take 88 M instructions in `core` and 178 M in
  `compiler`, for 284 M and 537 M before. A function whose calls neither lock, wait, start a task nor receive a closure is read once.
  Measured again with what a `const` view owns and the tiles: 197 M of 3,246 M in `core` and 454 M of 6,589 M in `compiler`, that is 6 and
  7% of the whole `sema` with every source strict. The summaries take 117 M and 352 M of it, the checks 80 M and 102 M.
- Evidence: what a closure of a turn writes counts where the turn calls it or gives it to a call, and so does what a structure of the turn
  shows (`threads.closure_turn.swg`). A closure that writes one element of a captured array is refused: it captures the element.
- Decided: a closure cannot start a task that keeps something captured in a group that was captured too, since nothing tells the function
  that made the closure. The function starts the task itself.
- For design.safety.004: a view of what a lock guards, kept across `waitUntil`, is `viewAcrossTheWait` in `threads.guarded_views.swg` of `open`.
- A reduction takes no floating-point number, since the order of the parts would change a sum. A minimum and a maximum wait for a need
  (language.parallelism.013).
- Limit: two slices in fields of one variable that a loop captures count as the same storage, so that a turn cannot read one and write
  the other. Capture them apart: the loop then knows that they are two.
- Limit: `Swag.Barrier.arrive` is refused (`threads.barrier.swg`), since nothing counts the tasks that still have to arrive. The design has a
  barrier with parts that move and that arrive when they are dropped. No module uses a barrier.
- Evidence: the pilot made each source that uses tasks or locks strict alone, and counted the errors of `threads*.swg` only, on 2026-12-25.
  `core` had 206 and has about 95. `pixel` has 365 in 61 sources, `video` 158, and `swagcapture` 89. They are sorted by the kind of the
  error, and the code was read for a part of them only. What was read is nearly always right code, to write in the forms of the design.
- Evidence: of the 612 errors of the three modules, 222 are clauses to write (`waits`, `lends`), and 126 are turns that reach their part
  by the arithmetic of raw pointers, which `Swag.partsOf` replaces. 82 are locks by hand, nearly all with their `unlock` in a `defer`.
  71 are calls under a lock to functions that do not say what they lock. 31 leave to a task what another argument shows, and 37
  use what is lent or give what others can reach: some of these were a gap about the result, corrected since. 35 are globals: 20 of them
  are the functions of one C library, written once under a lock. 6 are waits without a limit, and 2 are views that leave.
- Evidence: the pilot found real defects, corrected with their tests where a test can show them. The tables that the process shares (plans of
  the serialization, presets of the curves, reflection, typefaces, installed fonts) took the allocator of their first caller, and
  dangled when it ended. The plan of `TagBin` ran the `opDrop` of the program under its lock, which never came back when
  this `opDrop` used `TagBin`. `g_SilentMode` of the console, the access to the fonts of the system, and the two flags of
  the library of `swagcapture` were plain globals that several threads write.
- Evidence: 6 sources of `core` and 3 of `pixel` are strict now. `reflection.swg` has its guards, clauses and levels, and is not strict: see the
  question below.
- Evidence: the result that a function makes is lent to its tasks as a local is, when it joins them (`threads.lent_result.swg`).
- Evidence: a lock taken shared lets no one write, and a pointer that a call gives from the storage is followed (`threads.shared_lock.swg`).
- Evidence: the result of a call through a function value can show what its closure captured and what the call received
  (`threads.closure_result.swg`).
- Evidence: the registries of codecs and importers (`pixel`, `video`, `audio`, `prism`, and the property editors of `gui`) gave the address of an
  entry of a table that could grow, and had no lock. They are a `Core.SharedList` now: entries never move, one thread adds at a time,
  and the others read without a lock. The decoders of glTF, which can be replaced and removed, have a lock and give a copy.
- Limit: an error that a source which is not strict gives to `fail` is not judged, even when its `opPostCopy` or its `opDrop` takes a lock.
- Evidence: `Swag.Once!{T}` is in the runtime, and `threads.once.swg` has its cases. The presets of the curves, and the font and the
  shapes of the debug view of `prism`, use it. The tables of reflection, of typefaces and of plans grow with each key: `Once` does not fit them.
- Evidence: a `const` view shared by tasks let its functions write behind it, in what the value owns or shows. `threads/ways.swg`
  refuses it (`threads.const_ways.swg`). With every source strict, `core` has 13 more refusals of this kind, `pixel` 35 and `video` 2. Those
  read are a `const` receiver that writes through `storage()` or through its own pointer: `Thread` and `TagBin` are for step 3.
- Evidence: `Swag.tilesOf` gives each turn a tile or a column (`threads.tiles.swg`). The strips of the compressed Fujifilm sensors need it:
  they are columns of the picture. A turn can give its part or its tile to a function, which was refused, and a part of a copy of the
  splitter is refused, which was accepted.
- Limit: the values that a closure captures take 64 bytes in all, and a splitter takes 32 or 40 of them.
- Evidence: a turn can move a pointer inside its own part, and `Parts.fromEnd(index)` gives the parts from the last one, for the pictures
  whose rows are stored from the bottom (`threads.partition_order.swg`).
- Evidence: for the question on the collections above, no refusal needs a clause that says that the elements are apart. With every source
  strict, `core` has 8 loops that are refused for what two turns write, `pixel` 91 and `video` 24. None of them reads the element of a
  collection other than `Array` and `StaticArray`. They write through raw pointers with a computed offset, split the work in uneven
  ranges, or give a whole object to each task.
- Evidence: 27 sources of `pixel` give their rows to the turns of a loop with `Swag.partsOf` or `Swag.tilesOf`. With every source strict, `pixel`
  went from 150 such refusals in 71 sources to 91 in 50. The pictures have the same checksums on 434 filters, decoders and planar
  conversions. The instructions of 125 filters were counted before and after: the worst are `crop` and `flip`, whose turns copy one row. `Parts`
  costs them 22 instructions for each call, and 2 for each row, which test the index: 0.7% of a copy of rows of 2,800 bytes.
  Nothing is left to win in the splitter. A turn that writes bytes copies first in local variables what the closure captured: a write
  of a byte could change it, so that it is read again for each pixel.
- Evidence: `fix --clauses` proposes clauses for 68 functions of `pixel`. The 24 `never writes` are in the sources. The clauses `ends` and `keeps`
  are not: those of the glyphs name private fields of the font reader, such as `any Face.glyph.bitmap.pitch`, which is a number, in public
  signatures. The proposal has to name the storage and not its first field (design.safety.004).
- Evidence: `Image.transformPixels` gives a turn its own pixel, with the size and the format of the picture. The filters use it.
  `visitPixels` stays for a picture that nothing writes. The smart fill of `swagcapture` keeps it, since it writes masks beside.
- Evidence: `Swag.lanesOf(values, unit, lanes)` gives ranges of whole rows, whose sizes differ by one row, for a `parallel for` or for the
  tasks of a group, one by one with `take`. The checker proves two lanes apart and refuses each way to have one twice
  (`threads.lanes.swg`). Some turns can skip the task of the lane that they took.
- Evidence: three ways to reach the same storage twice were accepted, and are refused: the part that a call shows
  (`threads.shown_part.swg`), a view read from a table at an unknown index (`threads.table_of_views.swg`), and what a value takes from
  below a `const` (`threads.const_holder.swg`).
- Evidence: with every source strict, the loops refused for what two turns write went from 91 to 44 in `pixel`, from 24 to 12 in
  `video` and from 8 to 1 in `core`. The next lines give the reason of each one that is left.
- Evidence: the checksums of 1,440 encoders, decoders, filters and ciphers did not change, and `callgrind` counted them on one core. Since the
  sources before `partsOf`, the 419 cases of `pixel` have 1.7% fewer instructions in all, and `video` and `core` stay the same.
  The worst are `HdrPlanarView.convertToImage` (1.4%), `convertToLinear` (1.0%), the scalar filters (0.6%) and `aesCtrCrypt` (0.3%). A turn of
  `aesgcm`, `poly1305` or `aesctr` gets its own part of the output, in place as before.
- Evidence: the task checker takes what a variable shows where a task starts, and not what the code only writes there after the task or the
  loop: `threads.shown_later.swg`, for `outputs` of `jp2writer.swg` and `rows` of `hdrcolor.swg`. In a loop, the end of the loop counts.
- Evidence: a value that comes from a `const` parameter and that has storage of its own can write it, when the type of the parameter cannot
  lead to what is written (`threads.source_type.swg`, for the planes and the blocks of `encode/exr/channels.swg`). The same case showed a
  wrong program that was accepted, and is refused: a function that receives a `const` source, and gives a value whose field lets write
  what this source owns.
- Evidence: the body of a private function of the same source tells that it only reads behind its `const` parameters, although it writes its
  output, so that `never writes` does not fit (`threads.private_callee.swg`, for the planes of `jpg`). The bodies of the private functions
  that it calls are read too, each one once. A function that is not private has to say it.
- Evidence: a captured value that lets write one thing, as an allocator, does not count as a write of what it only shows with a `const`
  view (`threads.const_beside.swg`, for the plans of `jp2writer.swg`).
- Evidence: a turn can have an empty view instead of a part, for a plane that is not there (`threads.optional_part.swg`).
- Evidence: a container whose elements show nothing keeps a copy, which is not what it was copied from (`threads.kept_copies.swg`, for
  `rewriteReferenceStore` of `core`). The same case showed another wrong program that was accepted: a view that a function reads again from a container.
- Evidence: a turn can put its part of several slices in a structure and give it to a function (`threads.parts_in_struct.swg`).
- Evidence: a tile of a splitter that is in an array was not looked at, so a turn could give the same tile as the others (`threads.parts_in_array.swg`).
  Splitters in an array are refused now, also when each index is right: each one needs a name of its own.
- Open: splitters in the named fields of one structure are refused too since then. The loop would have to know that the fields show places that are
  apart, which only the function that made the structure knows, and no trusted block answers for a turn. The planes of `jxr` (`low.swg` of `pixel`)
  need one buffer with a part for each turn, or a closure that several tasks run, which a trusted block can answer for.
- Decided: the segments of `jpg` (`sequentialsegments`) copy an encoder to give it another output, and would need to say that a function
  writes nothing behind one of its parameters. There is no word for one loop: it stays refused.
- Decided: `rendercpu.swg` is cut in what a band reads and one target for each band, and one loop, `TargetPlanes.drawParts`, runs all the
  bands. The checker accepts this loop. The call that gives it the planes of the target stays refused, since fields of one structure count
  as the same storage: it needs a trusted block when this source becomes strict, in step 5.
- Evidence: `tiles.runs(count)` cuts tiles in ranges, for a turn or a task that keeps a scratch from one tile to the next
  (`threads.tile_runs.swg`). The compressed tiles of the DNG and Sony sensors use it. The blocks of TIFF use it with the fifth argument of
  `Swag.tilesOf`: their rows are stored from the bottom, so that the first row of tiles is the shorter one. The checksums of the 419 cases of
  `pixel` are the same, and so are the instructions, but for 370 more in each TIFF.
- Evidence: a structure that holds a lane, and is given to a function while a task has another lane, was refused, because the test of
  borrows that some configurations add receives its address. `threads.lanes.swg` has the case.
- Evidence: `Swag.rectsOf(values, stride, rects)` gives rectangles from a table that comes from a file (`threads.rects.swg`). It copies the
  table, and fails with `Swag.PartsMeet` when a rectangle leaves the rows or meets another one, as `Swag.Partition.from` does now when an
  index comes twice. One sweep finds it, in n log n, with sums that cannot wrap. The tiles of Panasonic C8 and of the DNG previews, and
  the restart intervals and the rows of JPEG, use it: a damaged file gives the error of its format. The three form one type, and not one
  for the grids with uneven steps and one for the rows of uneven height.
- Limit: `rectsOf` was read against these loops, and does not fit them. `exr` 1805 cuts its chunks in batches with uneven ends, by their
  packed size. `exr/channels` 379 and `jxr/low` 878 write several planes for each chunk or tile, so a number of splitters that is not known.
  `exr/deep` 582 has pixels with any number of samples. The code blocks of `jp2` are rectangles, but a lane takes the next one when it is
  free: more runs than lanes could do the same, to be measured.
- Evidence: a turn could take a tile of a run, or a row of a tile, that another turn has, and give it to a function: the write was not seen
  (`threads.tile_runs.swg`, `threads.tiles.swg`).
- Evidence: a structure that a condition gives, as `isFirst ? tiles[0] : tiles[index]`, was not followed, and two turns could write one
  tile (`threads.tiles.swg`). The same variable is named in both branches, and a pointer that can lead to several variables is followed now.
- Evidence: the first argument of a call that returns a structure is the place of the result. `Task.take` and `Channel.receive` were followed by
  this place, so that a wait under a lock was accepted, and what the task had was refused after its end (`threads.taken_result.swg`).
- For design.safety.004: a structure with an `opDrop` was trusted to own all that it shows (`isView` of `signature.swg`). When it also borrows a
  slice, two tasks could write this slice, one through the structure and one through the slice. `Swag.Rects` keeps its table in a type of
  its own, and is a view.
- Evidence: `Threading.Wavefront` of `core` runs the cells of a grid, each one after its left neighbor and after the one above its right
  neighbor, and gives each cell its area of a buffer, which goes over the cells before it. The loop filter of `vp9` uses it: the 30 streams of
  the tests give the same pictures with 1 and 4 workers, for 0.05% more instructions on the whole decoding. A test marks each area
  while others run, with random delays: a wait that is one cell too short makes it fail. Next: the same filter of `h264`, and the slabs
  of `lossless.rows` of `webp`.
- Done: `where lends work` alone, for a closure, says that several tasks can run it, and `where lends work to group` that one task does (decision 22 of the
  design). The cases are in `threads.lends_many.swg` for a strict callee, and in `threads.many_tasks.swg` for one that is not.
  - The closure is judged as the body of a loop, but its first number is no index: `[index] = 1` is refused. The error has the identifier of an operation that is
    not proven, so that a trusted block can say why the writes are apart. A race in a `parallel for` has no such way out.
  - A private function needs the clause too: `runPieces` of `mikktspace.swg` and `runDeepBatches` of `exr/deep.swg` will write it.
  - Limit: a closure does not fit in another one (72 bytes for 64), so `lends work to group` only serves `group.spawn(work)`. A task that captures the address of the
    closure is refused, since the caller can end it first.
  - Limit: a closure that a condition chooses, or that a structure holds, has no known body, and is refused outside of a trusted block.
  - For step 5: the 60 closures of `forEachIndex` and `forEachGroup` of the compiler (45), of `runPieces` of `fbx/numbers.swg` (8) and of `mikktspace.swg` (5), and
    of `runDeepBatches` (2) write something that they captured. These calls become loops over `Swag.partsOf`, or get trusted blocks. A type that only its
    module makes, as `WaveCell`, could be a part.
  - The area of a cell of `Wavefront` can also be kept after its cell, which nothing says yet.
  - The areas do not lead to the `Wavefront` any more, only to the values, so that strict code gives them to its lanes
    (`wavefront.strict.swg` in the tests of `core`).
  - Next: a function literal that waits is refused, since a type `func` does not say it, and the help asks for `where waits`, which a
    literal cannot have. The help has to name what works: a method of an interface that says `where waits`, or a call by name.
- Evidence: `where lends total` alone, which says that the task ends before the call returns, was believed when the body gives `total` to a group of the
  caller. A private function with one clause `lends` also hid from its callers what its body lends of the other parameters
  (`threads.lends_said.swg`). The random programs write both now: without the correction, 194 races of 25 seeds are accepted. The same shapes
  for `locks`, `never locks`, `waits`, `never waits` and `holds`, false or silent, private or public, were all refused already.
- Evidence: the allocators that are not strict, read by hand on 2026-12-26. The checker believes that a request has the level "Swag", and `swc audit`
  lists them. There are five.
  - `Allocator` of the runtime: takes its locks in one order, `mutex`, then `segmentMutex`, then those of the headers. Under `segmentMutex` or a header
    lock it calls the system and itself, and never the code of the program. It waits for no task. With the diagnostic modes, a check that
    fails calls `panic`, so the hook of the program, with `mutex` held: a hook that allocates from the same allocator waits forever, and
    `Swag.catchPanic` leaves the lock held (runtime.allocator.022).
  - `ScratchAllocator` of the runtime: has no lock, and belongs to one thread. It gives what does not fit to its `allocator`, any `IAllocator`. Its
    `releaseHook`, which only the runtime sets, runs when it is released and not in a request.
  - `HeldMemory` of the compiler: its lock `turn` has no level. It only covers its own lists and a request for pages to the system. It gives a request to
    the allocator of the process without this lock.
  - `__Heap`, of the code that the compiler runs: has no lock, and one thread runs it.
  - `AllocationPanicBufferAllocator` of `core`: gives nothing, and has no lock.
  - Believed without a proof: the order of the three locks of `Allocator`, and that the hook of a panic does not allocate from it.
- Decided: no queue of elements in the runtime. Only `encodeTiles` of `jp2writer.swg` could use one, and a `parallel for` over a batch gives
  its turns one by one already. It does so now: the bytes are the same, and the peak memory of a picture of 6,000 by 4,100 pixels is
  the same or lower with 8 tiles at the same time instead of 4 (between 469 and 535 MB before and after). `jp2.swg` takes jobs that it only reads, and its problem is the rectangles that they write.
- Limit: these loops get their places from the bytes of the file, so that only a test of the program knows that they are apart: the
  chunks of `exr` (3).
- Decided: what is left in `av1/decoder`, `vp9/decoder`, `jpg/scans` and `hevc/stream` (the lanes of pictures) becomes trusted when these
  sources become strict, in step 5: one function for each, with its reason.
- Limit: `fits/tiles` and `jxr/low` (2) write rectangles in many ranges, and need decoders that write a `Swag.Tile` row by row.
- Limit: these tasks take their work from an atomic counter, or wait for the row above: `jpg/scans`, `lossless.rows` of `webp`,
  the tiles of `av1` and `vp9`, the loop filters of `h264` and `vp9`, and the lanes of pictures of `hevc/stream`.
- Limit: the edge filters of `hevc` (`filterEdges`) and of `av1` (`deblockEdges`) read a state that leads to the picture that they write, so
  that parts of this picture are refused. Views taken from two fields are apart once the pointers of these structures say who
  owns what they show, so this waits for the marks of `video`, in step 5. The parts are known: in `hevc`, horizontal edges are 8 rows apart and
  change 4 rows above, so that parts of rows start 4 rows higher. In `av1`, edges 4 rows apart cross any cut between rows, so that the edges
  between rows need parts of columns.
- Limit: these write several storages or both ends of one: `jxl/filter`, `nikonhe`, `webp/lossless` and `textureblocks` (decode).
- Limit: these tasks share one object and keep to their rows with numbers: the two passes of the lossy encoder
  of `h264`, whose slices also read each other's rows, the bands of `svg/scanfill` (2), and the tiles of `svg/parse` (2).
- Limit: the slices of the exact encoder of `h264` have their scratch in the encoder that they all read.
- Limit: `HdrPlanar.convertToPlanes` has public raw pointers without lengths.
- Limit: in `core`, the lanes of `argon2` read the blocks of the others, which the algorithm keeps apart in time.
- Limit: the slices of paths of `svg` (2) hold pointers, and what they show is not owned by the slice, so that two turns could have one path.
- Evidence: `Globalization.currentCulture` gives a culture that nothing changes, and `setCurrentCulture` replaces it whole
  ([decision 17](../docs/design/safety/README.md#decisions)). The address goes through a `Swag.AtomicValue!{u64}`, so that one trusted block of
  `cultureinfo.swg` makes a pointer of it again. A number that is parsed or formatted costs 4 to 9 instructions more, for the atomic read and the
  test of the first use.
- Evidence: the checkers leave the program as they found it. They resolved the signatures of all the methods of all the implementations,
  which added 2,160 functions to `clock.swgs`. `knownInterfaceMethod` only reads what is known, with the same errors on `core`, the
  compiler, `gui` and `swagvault`, every source strict. An assert in `checkStrict` holds it for the functions, the instances, the
  structs, the code and the data.
- Next: `resolveEnds` (`strict/values/end.swg`) and `endOf` still resolve the end of types that nothing ends, which adds at most 20 types
  to `gui` and 2 to `clock.swgs`. Once they only read what is known, the assert also takes the types and their fields.
- Decided: an allocator only takes locks of the level "Swag", the one of the runtime, and nothing is taken under such a lock
  (`threads.allocator_lock.swg`, `driver.strictallocator.swg`). A request had the level of the locks of each allocator of the program. So a
  function of `core` that never locks was refused as soon as the workspace had `heldmemory.swg` of the compiler, and accepted alone.
- Limit: an allocator of a source that is not strict answers for itself. `swc audit` lists them.
- For step 3: these locks of the runtime do not fit, because something else runs under them. `TaskGroup.failureLock` and `ParallelFailure.mutex` cover
  the copy of an error, which allocates and runs its `opPostCopy`: the copy can be made before the lock. `Once.lock` covers the closure
  that makes the value, and has its own level for that. `waitUntilWork` calls its condition under the lock of the scheduler.
- For step 3: these locks of the runtime are taken one under the other, and need an order of levels there: the diagnostic lock of the allocator, then the
  one of its segments or of its lists of blocks, then the one of the arenas. The one of the scheduler comes before those of its lists of
  tasks. The one of the debug symbols comes before the one of their files on Linux.
- Limit: `Condition.wait` without a limit in `thread.linux.swg`, `process.reaper` and `taskgraph.swg` is trusted code of step 3.
- Next: `wait`, `waitFor`, `join` and `run` of `Core.TaskGraph` get `where waits` in step 3. The compiler that `swc-base.json` starts from
  refuses this clause alone, and `core` has to be read by it. Their bodies tell it to a strict caller meanwhile.
- Limit: a call through a function of a C library can take any lock. The aliases of `std/modules/linux` need `never locks`, about 233 of them.
- Decided: `#global #[Swag.NeverLocks]` gives `never locks` to each function of the source that has no clause about locks or waits
  (`threads.never_locks.swg`). `core` can use it in step 3, once the compiler that builds `swc` first knows this attribute.
- Question for the owner (C50): a parallel loop that captures one struct of several `Swag.Rects` and writes through two of its fields is refused, because nothing
  says that the fields show storages apart. It is right to refuse: the same loop over two local `Rects` is accepted only because the loop and the caller prove
  them apart, and two fields of a struct can be cut from one storage. `pixel/src/image/decode/jxr/low.swg` is in this case. Either a struct can say that its
  views are apart, and whoever makes it proves it, or that file keeps a trusted block at each loop.
- Done when: the gate of [step 2](../docs/design/safety/migration.md#step-2-the-checkers) holds.
- Related: design.safety.003, design.safety.007, language.parallelism.002

### design.safety.006 — Check values and effects in strict sources

- Tags: #feature #safety #language #compiler
- Evidence: `values/effect.swg` checks `never`, and `values/circle.swg` finds the functions that call each other. A call does all that its
  callee does not deny, and only the body of a function that its source alone can call is read.
- Evidence: a condition after `where` can depend on the arguments. Each call tests it, and a strict source proves it there, as
  a step of `Swag.prove`: no test stays. `values/memory.swg` finds the reads that give the same value, and `GuardProver` does the
  rest, on the code as it was written.
- Evidence: a function with such a condition has no address and implements no method of an interface, and an `opDrop` cannot have
  one. A condition that writes is refused.
- Evidence: a call through a function value does what its function does when the caller always puts the same one there, and is
  refused under `never` otherwise. A call through an interface has the clauses of its method, and the body of each implementation is
  checked against them. The implementation repeats `never panics`, since its tests are only written where its source says it.
- Evidence: `Swag.Safety` does not turn off a test of a function that never panics, except in a block of trusted code.
- Evidence: a function that never writes can write its own variables, its result, its error, what its closures captured of these by reference,
  and what a value owns that a call with `result from nothing` just made. `result from .object` gives the last one when `.object` has
  `Swag.Owns` and its content shows nothing else. This trusts the `result` clauses, which the checker of the memory has to verify.
- Evidence: `values/end.swg` adds the end of the real type to `never writes` beside `drops T`, and refuses the call that hides an object whose
  end writes in an owner of its first part. In `core`, the collections, `String` and `Own` promise it. `Shared` does not, since its count is
  seen by others.
- Decided: `never writes` leaves out the state of the allocators. `allocatorstate.swg` marks it, each call makes it forgotten, and a condition on
  it is refused. The address of a field of an allocator that is given to another function as `*u64` is not followed there.
- Evidence: the calls of `Array.opIndexPtr` and `opIndexSet`, with `where index < .count` in place of the test, were counted in code that has no
  clause. In `std/modules/compiler`, 10894 of 11157 are not proven. 1170 of these are proven once each function that writes nothing
  promises it, and 412 more if no call ever made anything forgotten. In `core` it is 290 of 328, then 40 and 17. So one refusal in seven
  comes only from a call before it, and the clause answers three quarters of them. The others are indexes that come from memory or from another function.
- Evidence: `writesproposal.swg` finds these functions for `swc fix --clauses`, and an unproven condition names the call that made it
  forgotten. In the code of today, a test of a caller needs the clause on few of them: 11 clauses in `core`, and 51 in
  `std/modules/compiler`. The checker refuses none, in the 28 sources where it was tried.
- Evidence: a strict caller needs `never writes` on what only reads in `core` (`Own.get`, `Array.opIndexPtr`, `String.toString`), as in
  `tests/strict/support`.
- Evidence: `count() < n` says nothing of the field that `count` returns: a condition has to name the same place as the test.
- Evidence: `never varies` refuses an address read as a number. The order of two pointers `[*] T` is not refused.
- Decided: no notation tells what a closure given to a parameter never does. The function that calls it promises for itself only, and the one
  that gives it adds its effects (`values/callbacks.swg`, `values.callback.swg`). The closure has to be written in the call or in a variable
  with this value only, or be a parameter that is passed on. Refused under `never` until it is worth the work: a closure that captures
  the closure of a parameter, a parameter `func||` that receives closures itself, and `null` for a `maybe func||`.
- Evidence: `swc fix --clauses` knows which closures only run during a call, and proposes `never writes` for a function that calls its
  parameter. On `core`, `compiler`, `gui` and `gpu` it proposes the same clauses as before: no caller there needs one more.
- Done when: the gate of [step 2](../docs/design/safety/migration.md#step-2-the-checkers) holds.
- Related: design.safety.003, std.compiler.050

### design.safety.007 — Attack the checkers of strict safety

- Tags: #test #safety #language #compiler
- Evidence: the cases are in `tests/strict/open`, wrong functions and the nearest right ones, with the errors that they should have.
  `tests/strict/support` stands for `core`, which a suite cannot import.
- Question: the design refuses "a pointer field without a mark", and `swc audit` counts `*T` and `[*] T` only. The cases do the
  same: a field `string` or `[..] T` without a mark makes its struct a view, and is no error.
- Evidence: every counterexample has a case. The 14 files `*.later.swg` wait for syntax or attributes that do not exist: they were
  only read with stand-ins for these names.
- Evidence: `strictwatch.swg` compares the checkers with `StrictWatcher` on functions written at random, with owners, views, closures, tasks,
  levels of locks, handles, interfaces and guarded storage, and every fault is judged. Half of the functions have no lock and no task. The
  test leaves out the forms with a known hole, closures as values and what they give or keep (`StrictWriter.isWide`), and passes. Of 9,600 such functions
  with 64 runs each, 13 accepted ones have a fault: `memory.closure_field.swg`, `memory.interface_view.swg` and
  `threads.guarded_local.swg`. With all the forms, 46 of 4,000 have one, all with a closure as a value. `SWAG_TEST_SEEDS=25` writes
  all the forms, and fails until these are corrected. Then `isWide` goes.
- Evidence: 130 variants tried on the checkers of the locks and of the effects (aliases, structures, arrays, loops, closures,
  interfaces, generics, operators, copies, drops) gave the hole and the refusals recorded in 005 and 006.
- Evidence: before the handles, the interfaces and the guarded storage, of 4000 functions, the checkers refuse 409 in which 64 runs of the watcher show nothing. Each error was compared with the
  source: is a lock taken under one that is not below it, does a task and the rest reach one storage, does one write it. 279 have two
  locks in a wrong order. 47 have a real conflict, with a write,
  that no run reaches: in a branch, on an empty list, or after a test that stops. 14 lend a whole structure
  and use its other field, where a pointer to one field is accepted. 63 capture with `ref` what both only read: right by the design,
  where a view or a pointer is accepted today and `const name` will be (`threads.const_capture.later.swg`). One spawns two
  writers in a loop, and one captures what ends before its group. The last 4 are wrong, and of one kind, which is in 005.
- Evidence: with them, 671 are refused in which the runs show nothing. They were not all compared one by one: 84 have only the
  end of an `Own` under a lock, and 7 only the lock of a structure that a task has. Both are wrong refusals, in 005.
- Evidence: each row of the tables "How memory is held", "What ends a view", "Clauses", "What a task can reach", "Waits", "Values" and
  "Effects" was compared with the cases on 2026-12-24. The rows without one were `Swag.Owns`, a `const` receiver that ends, the
  promises and the splitters. The null, the uninitialized storage and the indices keep the tests of the language.
- Evidence: 15 wrong variants on the captures with `const` and `#move` and on the calls of closures: all are refused, except the moved view (005).
- Evidence: 33 wrong variants on the conditions about values and memory (aliases, elements, drops, locks, tasks, closures, interfaces,
  atomics, conversions, branches) are all refused, and the 5 right functions next to them are accepted.
- Evidence: about 190 wrong variants on the memory (generics, arrays, tuples, slices, pointers to pointers, unions, operators, defers, loops, moves,
  errors, drops, private and recursive functions) and about 75 right functions gave the holes and the refusals of 004. The others are judged well.
- Evidence: `strictwatch.swg` with 25 seeds and every form still finds 5 functions accepted with an ended view, all with a closure held as a
  value (004).
- Evidence: some verdicts changed from one run to the next, until 2450512d94. The attacks are scripts with the real `core`, and one that is the
  same as an accepted one was refused. Six runs of one script gave three different texts, and `gdb` showed a clause read from a list that had
  moved. The checkers kept a slice of the clauses of the program, and a signature that they resolve later adds its own to them. It took a new
  process, a script, and `core`: neither a module nor a test inside the process of the tests shows it. `semaclauses.swg` fails without the
  correction, and `strictwatch.swg` compares the errors of each source on one thread and on four.
- To look for it again: copy one accepted and one refused script 16 times, each copy with another comment at its end, since the verdict of a script
  is kept. Run each copy in its own process, and compare the texts without the name of the file. Without the correction, 13 of 16 gave the wrong text.
- Evidence: 297 wrong programs with chains of three to six calls that give a place in an owned object, about 30 with the streams, the decoders, `any` and the
  lists of texts of `core`, and 17 with unions, bases and interfaces, are all refused. A view of a `String` stays after `clear`, `remove` and `trim`,
  which keep the storage.
- Evidence: 604 wrong programs with chains of 2 to 8 owned or shown objects, reached by names on one side and by calls on the other, are all
  refused, and about 65 on `#move`.
- Next: the same attack again when 004 and 005 correct their cases, with `isWide` always on.
- Done when: the cases cover each row of the tables of the design, and no accepted program breaks one of them.
- Related: design.safety.004, design.safety.005, design.safety.006

### design.safety.008 — Make the libraries strict

- Tags: #safety #language #migration
- A file is strict when it starts with `#global #[Swag.StrictSafety]` and `sema` accepts it for Linux and for Windows. `swc audit --workspace std`
  gives the strict files and the trusted blocks of each module: this entry holds only what waits, and why.
- Order: `runtime`, `linux`, `win32` and `core`, with `net`, `truetype` and the image decoders of `pixel` beside them, then `audio`, `video` and
  `screen`. `gui` and the applications wait for `core`.
- Decided: a generic function is only judged in its instances. A module of containers shows no error by itself: check it with
  `--file tests/cases/functional/clauses.swg`, with its tests, and with the workspaces that use it.
- Decided: a leaf file without locks and without allocations is `#global #[Swag.StrictSafety, Swag.NeverLocks]`. `swc build --workspace std` refuses it on
  a function that allocates or reads the context, which `sema` does not show. A strict function without a
  clause can take any lock for its callers, where one of a file that is not strict was read.
- Decided: `Slice.loadAt`, `Slice.storeAt`, `Slice.asBytes` and `Slice.asMutableBytes` hold the trusted blocks of the loops that read numbers
  or vectors in a slice, so that the loops need none.
- Decided: the compiler holds the runtime with which it was built. `sema -d runtime` judges only its bodies: build `swc` again, then run the strict
  suites and the workspaces, which also judge its macros and its generic functions in their instances. `iteration.swg`, `sync.swg` and `thread.swg` wait for that.
- Decided: `buffer`, `count` (`length`), `capacity` and `allocator` of `Array` and `String` become `readonly`, since a count that the storage does not have
  makes the next write go out of bounds. First the functions that replace the writes, then each module, `readonly` last. 444 places write them from
  outside: `core` 136, `pixel` 102, `prism` 69, `video` 59, `gui` 29, `truetype` 18, `audio` 18, `compiler` 11. `Array` and `String` wait for this.
- Decided: a value made from bytes is a number, an array or a struct of them (`Slice.isRecordValue`): `Reflection.isPod` accepts addresses.
- Decided: a function that forwards an address and a count of its caller to the system is not trusted for its callers: it says 'Swag.NeedsTrust'.
  `Array.emplaceSlice` and `resizeUninitialized`, whose values nobody wrote, need the same mark.
- `HANDLE` of `win32` is `maybe *const void`, so that safe code can give any address as a handle. The searches, the views and the timers of the
  system keep their state at it, and their functions say `Swag.NeedsTrust`. A type of its own for each sort of handle would let most of these go.
  The wrappers of `kernel32` that wait (`WaitForSingleObject`, `WaitForMultipleObjects`, `GetOverlappedResult`) do not say `waits`.
- Next: the memory functions of `core/src/memory` (`alloc`, `free`, `new`, `delete`) say `never writes` and what they end, since each container calls them
  from its `opDrop`.
- Open decisions of the owner, from `audio`: a release method in the public interfaces `ICodec` and `IPacketCodec` (the readers and writers of `video` need the same), and
  a handle or a shared owner for `Voice` and `Bus`. Eight sources of `audio` wait for them, and most of its tests (std.audio.041).
- Files whose code is ready, and that only wait for the checker or for a release:
  - `core/src/thread/thread.linux.swg`: the entry of a thread can wait since the checker of this source tree, which the compiler of the last step does
    not have. `sema` accepts it with `#global #[Swag.StrictSafety]` alone, but `tool.py swc` fails: add it with the next release.
  - `core/src/serialization/read/xml.swg`: `apart from me` is lost once a method of `me` returned a view. `serialization/write/xml.swg`: it is lost by a value that
    is a choice. `serialization/tagbin/codec.swg` and `filesystem/tweakfile.swg`: it is lost by a value that goes through a local array.
  - `pixel/src/image/decode/jxr/low.swg`: several `Swag.Rects` in one value, each taken at the index of the turn, are not seen as apart.
- Checking the tests: `sema` leaves the bodies of `#test` out, and `test` has no `--os`, so that no command judges the body of a test for the
  other target. For the test files of `core`, the bodies of the Windows and integration tests were judged by writing them as functions in a copy
  of the sources. Before that, a mark on such a file proves nothing.
- Waiting files of `core`: a closure that is passed on (`system/commands`, `compress/zip/payload`, `compress/deflate/stream`), the tasks of a `parallel for` that
  write parts of one buffer at positions that a plan gives (`snappy/frame`, `lz4/frame`, `zstd/frame`: a trusted block does not lift the
  refusal, so that a function that splits a buffer in parts apart is what they miss), an entry given to the system that waits or takes a lock (`system/desktop.cursor.linux`, `system/environment.chooser.linux`), the swap of two owners (`priorityqueue`, `orderedmap`, `algorithms/generic`, `rng`, `slice/treat`), and a view field beside an owner field of the same object (`serialization/bytesource`, `serialization/read/json.index`).
- Read again on 2026-12-29, the threads refusals of `core` are of three sorts, and none is a defect of the source. (1) Limit of the checker:
  `decompressStream` of `compress/deflate/stream.swg` holds its two closures in a local struct whose address goes to its methods, and a closure is not followed
  into a struct. `compress/zip/payload.swg` only waits for it. What it takes, which is more than following the address: every effect of a
  closure (locks, shared writes, promises, `never` clauses) is counted through the parameter of the callee that receives it, and a field has
  none. It needs (a) a walk of the address of the structure that lists each operation of the IR that can read it and refuses the others, since
  the walk of `ClosureUses` lets the unknown ones pass, which only holds for the closure alone; (b) effects keyed by a parameter and the place
  of a field in it, carried through every callee in `effects.swg`, `threads.swg`, `promises.swg` and `values/callbacks.swg`. Not done: it is a
  large change for one function, and `stream.swg` can only be marked after a new step of the bootstrap. The other way is for the source to hand
  `read` and `write` as parameters down to the methods that call them, for the owner to choose. (2) Missing notation, for the owner: `Commands.Binding` calls a closure of type `Invoke` and
  gives it `receive`, and no type of function can say that its closures only run what they receive during the call. (3) Missing annotation: the parallel
  decoders of `snappy`, `lz4` and `zstd` write at positions that are sums of the sizes before, which needs a splitter, and `deflate/parallel` needs clauses.
  `system/desktop.cursor.linux` and `system/environment.chooser.linux` need trusted blocks around their foreign calls, a level for their lock and types of
  functions that say `never locks`.
- Decided: a source whose functions already make a strict caller answer for an address, by `Swag.NeedsTrust` or by a parameter without a type, is strict
  with trusted bodies that say so: the three `*.address.swg` sources and `text/parsevalue.swg`.
- Evidence (2026-12-29, each unmarked source of `core` marked alone): a source with no error can still fail in its instances, since only they judge a
  generic. It is the case of `deque`, `list`, `orderedmap`, `priorityqueue`, `sharedlist`, `staticarray`, `memory/children`, `rand/rng` and `slice/treat`,
  which the tests of `core` show.
- Left to read, function by function: the calls of the system in `system/environment.window.{win32,linux}.swg`; the capacity arithmetic of
  `serialization/tagbin/fast.{writer,reader}.swg`. `serialization/read/sequence.swg` still waits: its `beginSequence` need trust, but `replaceArray` is said to let a view of its local `values` escape, in a trusted block too.
  The generic `parse` of `system/command{arguments,line}.parse.swg` writes through addresses, and needs clauses that reach its callers.
- Read on 2026-12-29 after the step of the bootstrap that has `strict/exchange.swg`: what holds `slice/sort.swg`, and `priorityqueue.swg` with it, is a
  false refusal of the checker of the memory that older builds give too. With `struct F { v: [..] const u32, id: u32 }`, `func inner(value: *F) where value
  keeps value`, then `func rec(value: *F) { inner(value) }` gives `strict_err_escaping_view`. Without `id` it is accepted, as with a `string` or a pointer in
  place of the slice. The sorts say `where values keeps values`, so that a strict instance on such elements (`TagBinPlanField`, whose `Swag.TypeValue` has a
  slice) is refused in every module that imports `core`. The checker accepts it since `tests/strict/memory/memory.self_keeps.swg`. Next: apply the recipe to `sort.swg`: `where values keeps values`, `drops T` and
  `never locks` on every function (`precedes` and `isSorted` only `never locks`), and `insertionSort` lifts a value out only under
  `#static if isRecordValue(#typeof(T))`, and exchanges with `swap` otherwise. `sema` of `std` and `apps` must then be run, since only the importers of
  `core` show these refusals, and the tests of `core`. A script shows them only when it starts with `#global #[Swag.StrictSafety]`. `exchange.swg` now
  follows objects of 4096 bytes and hooks 16 deep, for the `CaptionService` of `video`.
- Tried on 2026-12-29 after `memory.self_keeps.swg`: the recipe still cannot be applied. That rule leaves out the object itself only when it owns no
  block. With `struct Thing { text: String, view: maybe string }`, which `tests/cases/functional/clauses.swg` of `core` sorts,
  `func inner(values: [..] Thing) where values keeps values {}` called by `func rec(values: [..] Thing) { inner(values) }` is still refused, and so are
  `heapSort`, `quickSort`, `sortIn` and `sort` marked strict. `priorityqueue.swg` marked alone gives three `strict_err_ended_view` on the same element
  (`add`, `swap`). A tried rule, which left the object out when `factOf` says `Elsewhere` for the field, accepted the sorts but made `clauses` report
  `me keeps .buffer` on `StaticArray.insertAt` and `insertBorrowedAt`. `slice/treat.swg` has views
  of its closures said to escape in `transform`, `reduce` and `fold`.
- Decided: a source of `core` that the compiler imports can only use a new rule of the checker after a step or a release has it, since the compiler of the
  last step judges it too.
- Read on 2026-12-29 with the collections of `core` marked and `--file tests/cases/functional/clauses.swg`: two limits of the checker of the memory, that no
  source gets around, hold them. (1) Values that change places inside one slice: three `#relocate` between `values[a]`, a local and `values[b]`, under
  `where values keeps values`, in a generic function whose element holds views, give "shows storage that 'values' ended" and "keeps something far behind
  'values'", and a whole function with `Swag.Trusted` does not remove the second one for its callers. It holds `algorithms/generic`, `slice/sort`, the
  `reverse` of `slice/treat`, `rand/rng`, `priorityqueue`, and part of `staticarray`, `orderedmap` and `deque`. (2) The end of a lock ends the views of `me`
  in `SharedList!{maybe *Thing}`: `return .elementAt(index)` after the scope that locked is refused. `sharedlist` has no other error that its source cannot
  answer: trusted blocks around the places of its blocks, `total.add(1)` for the store of its own load, `addOnce` calling `isSame` without the lock.
- Tried on 2026-12-29 on the two limits above. (1) Reduced: `swap!{T}(x, y: *T)` of three `#relocate`, with `T` a struct of a `String` and a `maybe string`,
  is refused in its instance and for its callers. A view field alone, or an owner alone, is accepted. A move out of `x` ends the views of what `x`
  owns, and nothing in the signature says that the two values only change places, so that a caller cannot tell an exchange inside one block,
  which ends nothing, from one between two owners, which moves a buffer to another one. A rule inside one function helps no caller of `swap`. It needs
  a fact of the signature that says that two places are exchanged, inferred or written, which the owner of the language decides.
  (2) `SharedList.add` has a source answer: a method that locks, adds and returns the index, then `return .elementAt(index)` in `add`, which the
  checker accepts. The file then still has `addOnce`, which calls `isSame` under the lock: no type of function says `never locks`. Calling `isSame`
  without the lock and adding in a second method, only when the count did not change, needs that method to move the value out of a pointer, which
  is limit (1) again. So the file is not changed.
- Done on 2026-12-29: `slice/sort.swg` is strict. A value that is relocated out of the block of a parameter and back ends nothing
  (`memory.value_taken_back.swg`), and its private functions say no `drops T`, which had their callers refuse the views of the elements.
  `priorityqueue.swg` is design.safety.026.
- Tried on 2026-12-29 with every source of `core/src/{serialization,compress}` marked: 555 errors in 33 files, and none became strict. Two limits of the
  memory checker block most codecs. A `parallel for` closure forgets that the local array that it fills is apart from the slice that it reads
  (`compress/{snappy/codec,snappy/frame,zstd/encoder,lz4/frame,deflate/parallel}`), also with `where result apart from` on the callee. In `serialization`, the readers and writers take an address and a type:
  the `beginSequence` of the backends and the writes of `IEncoder` say `NeedsTrust` since, `replaceArray` needs a form that takes its values away from a local, and
  `plan.swg` and `tagbin/plan.swg` keep views of their own fields and return views of guarded tables that live as long as the program.
- Read again on 2026-12-29 for the two limits above. A closure now takes what a call ends in a variable that it captured by reference as
  apart from a view that it captured by value, which its function proves.
- A closure that captures the allocator of its caller for `Memory.withAllocator` can fill a captured list: the function that
  makes the closure proves the two apart. It cannot prove it for an allocator that it read from the context, which it must
  take as a parameter instead (`compress/deflate/parallel.swg`). A call of a method of the captured interface itself after
  the list changed is still refused.
- Waiting files of `pixel`: `sccimage.swg` and `metafile/{wmf,plus,decoder}` meet refusals that the owner of the checker has.
  `image/decode/tiff/tiff.swg` waits for the end of the `where waits` clauses that came from the JPEG and JPEG 2000 decoders. The painter, the
  GPU devices and `device/cpu/rendercpu.swg` are not converted.
- Waiting in `pixel` for a choice or a rule: `text/typeface.swg` needs `ends .work` on methods that are `const`, since the callee ends the
  glyph slot of the face under its mutex, and `Swag.Trusted` does not remove a clause that is missing: the methods cannot stay `const` without a
  rule for what only a lock reaches. `encode/jpg/sequentialsegments.swg`: the writers of the parts view the pixels of `me`, and the append of a
  part ends the stream of `me`, which no clause can set apart from these pixels.
- Problem: in a method, `where ends .lists` does not cover `.lists[index].clear()` on a fixed array of owners
  (`tests/strict/open/memory.fixed_array_element_end.swg`); a function that takes the array as `*[4] Array!{u32}` is accepted, which
  `device/cpu/scancoverage.swg` uses. The `help` of a missing clause also proposes `where ends rows.overflow` for a slice `rows`, which
  is refused: the clause that is accepted is `where ends rows`.
- Waiting in the JPEG 2000 codec: `decode/jp2/{sampled,jp2packets,jp2container,jp2}.swg` and `encode/jp2/jp2writer.swg`; its other files are strict.
  `jp2.swg` has its slices and the rectangles of its block lanes, and waits for two refusals.
- Problem: `TileData.append` of `jp2.swg` is refused: `.first`, a view of the input, is said to show what `.parameters = #move fresh` and the `add` of
  `.progression` and `.joined` end, and no clause says otherwise. `reconstructSycc`: after a loop that resizes `samples[channel]`, a `[4] [..] Sample`
  made of the views of the four arrays is said to show what `resize` ended.
- Problem: checker refusals of the JPEG 2000 codec. `jp2packets`: with `struct Bits { #[Swag.View] source: *Cursor }`, a method `readBand(bits: *Bits)` that does
  `.pending.add(bits.source.at)`, called with `ref bits` made from `Bits{ref .body}`, gives "this argument cannot show what 'readBand' ends". `jp2writer`: tasks on
  `Swag.lanesOf(packets[until 8], 2, workers)` that move a local into `outputs[i]` pass with `Array!{u8}` and are refused with `ConcatBuffer` (lent storage, shared
  write, view ended by `opDrop`). `sampled`: in a loop, `views[i].samples = owned[i].toSlice()` is said to be ended by the next `owned[i] = #move fresh`.
  `jp2container` is not reduced: its cursor over the input is said to show what `readMainHeader(ref data, ref result)` ends. The clause
  `where result from me.quantization or me.componentQuantities or main` on `ParameterMarkers.resolve` removes its first error.
- Problem: a view of a local array, stored in an element of an array of views inside a loop, is said to show ended storage. A view kept by an element of an owned array is
  confused with the arrays that this element owns, as in `struct Job { #[Swag.View] stream: [..] const u8; bytes: Array!{u8} }`. A slice of objects that only have
  locks and atomics cannot go to two tasks, although one such object can.
- Defect, first of all: the body of a generic is not judged when its type argument has a field of a generic type. `func touch!{F}(value: *F) { cast([*] u8, value)[900] = 1; }`
  is accepted for `struct Owner { bytes: Array!{u8} }`, and refused when this field is a number. Strict generics prove nothing for such types until it is fixed.
- Waiting files of `video`: of the picture codecs, only H.264 has strict pixel kernels. Their callers make the slices from plane pointers: `frame.swg`, `recon.swg` and `deblock.schedule.swg` are not converted. The readers of ASF, AVI, FLV, MPEG-PS and MXF need to say who owns a layout that a source kept in the same decoder reads
  through. `progressive`, `timedindex` and `framelanes` only have generics that the defect above leaves unjudged. `screen` is not started.
- `pixel/src/poly/poly2tri.swg` is ready and not marked: once it is strict, `image/filter/applykernel.gpu.swg` and `image/stats/histogram.gpu.swg` are refused
  with `strict_err_ended_view` on the device that they close, although dropping a local `Image` is all that their callee needs to do to meet it.
- Read again on 2026-12-29, with each file made strict alone. `pixel`: `sccimage.swg` (the reader is said to show what `TagBin.decodeTyped` ends), `text/typeface.swg`
  (`const` methods end the cache `.work`), `metafile/decoder.swg` (the method of `IImageDecoder` has no `ends` clause), `metafile/wmf.swg` (a tile read from the record
  cannot be proven apart from the canvas), `svg/{filter,mask}` (the painter is said to lose what `addImage` ends), `exr/batches.swg` (turns write one image, which needs
  a splitter). `net`: design.safety.027. `audio`: the driver is a global that every task can write, on top of the open decision on `Voice` and `Bus`.
- Speed against the sources before the change: most decoders keep their time or gain (JPEG 0.5 to 1.0, camera RAW 1.0). Slower: Cineon and XWD decoding (1.5 to 2),
  JPEG XR (1.1 to 1.4, to measure again), FITS (1.3), EXR RLE and PIZ (1.2 to 1.3), TIFF with short words (1.1 to 1.36), and several encoders (1.1 to 1.3).
- Picture decoders of `video`, 2026-12-30: a sample that `PacketTrack.readPacket` lends can, as the signatures say, show what the borrowed bytes of the
  source show, and `me apart from source` covers the source, not what it views. The decoder that receives the sample is refused with `shared_argument`.
  `reorderedstream.swg` and the VP8 and VP9 tracks call their decoder under a trusted block. No notation says "apart from what the source views".
  The checker also leaves the shared arguments of the calls inside a trusted block unjudged, so such a block is checked by hand.
- VC-1 (`decode/vc1/frame.swg`), right code refused: a struct literal with `[..] u8` views of `Array!{u8}` fields of `me`, whose other field is an
  `Array!{Vector}`, gives "the bytes of 'Vector' leave the function"; a function that returns each view, `where result from plane`, passes.
- VP9 `decoder.swg` and `tile.swg` wait: the presented picture is a view of a sibling field of the decoder, and tile tasks write one frame by columns.
- Tried on 2026-12-29, in `core`, and left unmarked. A file that `sema` accepts can still be refused in the instances of its generics: run the tests of
  the module. `system/commandarguments.parse.swg` takes trusted blocks around its reads through an address, then `parse!{T}` is refused in its instances,
  where the arguments and the names are said to show what a write through `st` ends, also with `where st apart from arguments`.
  `system/commandline.parse.swg`: `appendOptions` cannot add an option whose name received a view of the description of the type, and no `apart from`
  says so. `text/names.swg`: what `expression.findAll` keeps goes through a pointer that `expressionForUse` returns, which no `keeps` clause names.
- Tried again on 2026-12-29, each unmarked source of `core` outside `collections` and `compress` marked alone: only the two `time/timer` sources became
  strict. `algorithms/generic` is accepted alone with `where never locks` on `swap`, and is still refused in its instances by limit (1) above.
  `thread/wavefront` takes `where ends .done.buffer` on `init`, and then `run` gives `me` to several tasks: the mutators of `AtomicValue` are not
  `const`, so that `runLane` cannot take a `const` `me`.
- Read on 2026-12-29, three refusals that block `pixel`. (1) A method `where ends .table` of a struct with `device: maybe IDevice` is refused rightly: the
  object behind an interface can show the list, which `memory.interface_after_end.swg` holds. Accepting it needs a new fact, that a view never shows
  storage of its own object, for the owner to choose. The trusted blocks of `rendergpu` stay. (2) `owned[i] = fill()` and `views[i] = owned[i].toSlice()`
  in one loop are refused because nothing says that a turn assigns an element that no earlier view shows. Two loops say it, as `jp2/sampled.swg` does
  now (`memory.owned_then_views.swg`). (3) Two `Swag.Rects` of one value, in fields or in an array, are the question C50 of design.safety.005.
- Measured on 2026-12-29, each file marked alone: most of the files that wait have at most 40 errors. The `help` lines that add a clause, applied until nothing changes,
  finish nothing alone (`swagvault/src/driverinstall.swg` passes on Linux only): the clauses reach an interface or a function type that cannot say them, or end on an
  `unmarked_pointer`, an `ended_view` or a foreign call. `swagvault`: several windows wait for `.mcpOperation.status`, said to still show what `opSet` ended,
  in one shared function, which is the first one to read.
- Read on 2026-12-29: the refusal shared by the windows of `swagvault`, `.mcpOperation.status` "still shows storage that ... ended", is not one field nor a
  limit of the checker alone. Any view field of `MainWindow` may show what a call ends in the window while its sources and `gui` are not strict: typed as a
  `String`, the same refusal moves to `.wnd`. It stays with the clauses `where waits` and `where ends` that these windows miss, so they follow `gui`.
  `driverinstall.swg` only lacks two `where waits` on Linux, and is refused on Windows by that shared refusal.
- Files with foreign calls that trusted blocks alone do not make strict, tried on 2026-12-29: `apps/swagvault` `autounmount.win32`, whose window
  procedure waits and cannot be given to the system, which can call it while the caller holds a lock; `audio` `driver/xaudio2`, whose callback
  context and table are globals that every task can write; `core` `system/environment.chooser.linux`, where a call of a `libsystemd` function
  under its lock takes any lock until the function types of `linux` say `never locks`; `core` `system/process.reaper.linux`, whose queue is
  walked through addresses of its links between a `lock` and an `unlock` by hand, to rewrite first.
- Measured on `gui` with its 281 files marked (2026-12-29): 10,484 errors, 3,407 missing clauses, 3,188 ended views, 1,473 shared arguments,
  1,260 operations that need trust. The first root is a view field that an object of `gui` keeps: `Wnd.id` (its own `idStorage`), the interface
  `Wnd.itf` (the window itself), the renderers and painters of the application, `focusDelegate`, `returnFocus`. After a call that ends something in
  the object, each may show what ended. One field is named at each place, so that removing one root alone changes no count: the linux cursor kept as
  a value instead of a view into a table removed 518 messages and left the total. It takes a fact that says that a view field never shows storage
  that its object ends, which is a choice of the owner, or owners in place of these views.
- `swc fix --clauses` writes 439 clauses in 92 files of `gui`, without errors in `std` and `apps`, and the count of the marked module rises to 11,614,
  since each clause asks its callers to answer. Apply it once the first root is gone.
- Studied on 2026-12-29, not implemented: a mark on a view field, "this view never shows storage that its object ends", chosen by the owner
  to be checked at each write of the field. Checking these writes proves nothing. In `memory.interface_after_end.swg`, the write of the field
  (`link`) is right when it runs, and `fill`, which never names the field, gives the viewer a view of the list later: a function that trusted
  the mark would then read ended storage, with a pointer as with an interface. Proving it takes a rule on each write of a view into every type
  that the field can reach, which in `gui` is every widget. It is also false for some of the roots: `focusDelegate` shows a child of its own
  window. The choice of the owner: (1) a mark that is trusted, with its reason, counted by `swc audit`; (2) no mark, and the sources of `gui`
  keep handles or owned values where they keep views; (3) only a field that shows the object that has it, as `Wnd.itf`, which is checked at
  each write and is sound.
- Measured before the mark of (3) was written, with a compiler changed only to take view fields of `gui` as never ended, on `gui` with every file marked
  (2026-12-29, 10,584 errors): `itf` alone gives 10,501, and `itf`, `renderer`, `painter`, `returnFocus`, `focusDelegate`, `id`, `app` and `native`
  together give 10,259, since the next view field of the same value is reported instead. These fields are not the first root of the count: neither
  the mark nor handles in their place are worth their price for it. The mark is not written, and the choice goes back to the owner.
- Read on 2026-12-29, the 1485 refusals "shared argument" of `gui` with every file marked (10584 errors): 1411 are "this argument cannot show what
  'x' ends", led by `drawSubRect` 105, `add` 66, `String.opSet` 45, `create` 37, `paint` and `drawString` 32. `Theme.drawSubRect` stays refused at
  its calls when its `ends painter` is narrowed to the four lists that `Painter.fillRect` ends, and when the region is copied first: the theme, got
  from the widget, is what is said to show ended storage, after an earlier call of the same function. Small programs with the same calls are accepted.
  Next: reduce one paint function of `gui` (`controls/composite/popupanchor.swg` has this error alone) until the refusal goes, which names the fact
  that is missing.
- Done when: every file of the libraries is strict, and each trusted block was read by someone else than its author.
- Related: design.safety.004, design.safety.005, design.safety.006
- `gpu` (2026-12-29) waits on: provider registration of a function that says `waits` (`parallel{fill,extreme}`), a waiting `requireFreeDescriptors` interface (`vulkan/descriptortables`), a view field beside an owner (`cpu/textures`, `pipelinestore`, `ShaderSources` from a linked pair), raw texel and interpreter memory (`texel`, `cpu/softgpu`), and Vulkan structure fills. Test helpers and tests also wait on: a function with a clause given as a provider or a builder (`ray`, `parallelfill.gpu`), a `func||` release closure that captures a `*CpuDevice` (placement tests), a waiting closure given to `submitTransferWork`, and counters that driver callbacks write (`streampools`, `descriptorreservation`, `rayqueries`).

### design.safety.013 — `never recurses` is not checked through an interface

- Tags: #safety #values #soundness
- Problem: A method that says `never recurses` can call itself through an interface value: the call takes the word of the interface method, and no circle is looked for through it.
- Evidence: `impl I for S { mtd impl f() { let i: I = me; i.f() } }` with `mtd f() where never recurses` in `I` is accepted and overflows the stack. `strict/values/circle.swg` only follows direct calls.
- Next: refusing the dispatch in the implementation alone is not enough, since a function that it calls can dispatch for it, also in another module. Either a
  signature tells that a function calls through an interface, or no implementation of such a method can do so, directly or not. Nothing in the repository uses
  `never recurses` today: the owner can choose which.
- Done when: the program above is refused.
- Related: design.safety.007

### design.safety.019 — Two right programs that the threads checker refuses

- Tags: #safety #threads #false-refusal
- Problem: Two forms that lose nothing are refused, and each has a way around.
- Evidence: (1) `return cell` of a local that holds a `Swag.Mutex` is a copy, so that it needs trust: `return #move cell` says the same without it. No
  source of the workspaces has the first form. (2) A group cannot receive on loan a field of its own variable, also when the data is declared before the
  group in one struct, where the end of the group comes first. A rule by positions was wrong for arrays, whose elements end in the order of their
  declaration, so that a narrower rule has to follow the types: the two places part at fields of a struct, never at elements, the field of the data
  comes first, and no struct on the way has an `opDrop` of its own.
- Next: nothing until a source needs one of the two.
- Done when: the form that a source needs is accepted, and the same with an array, an `opDrop` or a group declared first is refused.
- Related: design.safety.005

### design.safety.020 — A closure made in a closure cannot prove its captures apart

- Problem: a closure that a closure makes can need two captured values apart. The outer closure has no clause and does not say in its turn that
  its own captured values are, so the creation is refused with `strict_err_shared_capture`, although the function says `apart from`.
- Evidence: `tests/strict/open/memory.nested_closure_apart.swg`. No source of the workspaces has the form.
- Next: nothing until a source needs it.
- Done when: that program is accepted, and the same without the clause of the function is refused.
- Related: design.safety.004

### design.safety.024 — A list that ends can end an object with no type that it cannot own

- Tags: #safety #compiler
- Problem: in the sources of `gui`, most of the views that `create` ends are refused through an object that has no type, such as the one behind an
  interface or a `*void`: the end of the list of the children of a window is guessed to own it, then what calls found in it ends too.
- Evidence: in a strict source, a structure has `name: Array!{*Win}` and `actions: Array!{IAct}`. A function has `where result from win` and
  `where ends win.name`. A caller that ignores its result cannot pass `win` to another function after it: `strict_err_ended_view`.
- Evidence: with every file of `gui` strict, limiting such guesses to contents that have a structure, a block of numbers or an address with no
  type removes 190 of 3026 ended views, but it is not shown sound: a `*void` can show an element of a block of addresses. Filtering what the
  parts of the ended place have, as what the other objects show, removed more, and four cases of `tests/strict` stopped being refused: a list
  can own the objects of its pointers without a mark.
- Next: tell an object behind an interface, which is a structure, from an address with no type, and know the lists that own their objects.
- Done when: the program of the first evidence is accepted, and the corpus and `gui` say that nothing that ends is missed.
- Related: design.safety.004

### design.safety.026 — `PriorityQueue` of elements with an owned block and a view is still refused

- Tags: #safety #memory #false-refusal
- Problem: `priorityqueue.swg` of `core` cannot be strict.
- Evidence: put `#global #[Swag.StrictSafety]` on it and run `python3 tools/tool.py std test core -bc release`: three `strict_err_ended_view`
  with `T = Thing` of `clauses.swg`. `push` reads `me` after `items.add`, and `pop` reads it after `items.swap` and `items.popBack`. `Array.swap`
  says `drops T` for the elements that are unions, and `pop` gives away a block that a view of another element can show.
- Next: tell a caller of `swap` that two values only change places when their type has no union, and decide what `pop` may assume of the
  views of the elements that stay.
- Done when: `priorityqueue.swg` is strict and the tests of `core` pass.
- Related: design.safety.004, design.safety.008

### design.safety.027 — What keeps the last files of `net` out of strict

- Tags: #safety #migration
- Problem: three sources and five test files of `std/modules/net` are not strict (2026-12-29).
- Evidence, `src/http/client.linux.swg`: libcurl receives `receiveBody` and `receiveHeader`, which add to the response that they reach through the
  `user` address, so that they `end` something. A function with a clause cannot be given by its address, also in a trusted block. `Http.BodyHandler` and
  `Http.BodyReader` say no clause. `acquire` and `release` of the session need `ends session`, which rises to `Client.request`. `swap` of
  `TransferHandle` or `NativeLibrary` under a lock is refused, since its `drops T` counts the end of the type, although a swap ends no value.
- Evidence, `src/release.selfupdate.swg`: `selfPrepare` ends any `Http.Cancellation` through `downloadAsset`, and the type of `prepare` in
  `Env.UpdateSteps` of `core` says none. `DownloadOptions.progress` also needs `#[Swag.View]` there.
- Evidence, `src/http/fetchqueue.swg`: the lock is taken by hand, and jobs and threads are behind raw pointers.
- Evidence, tests: `functional/http.swg` and `helpers/helpers.swg` (`receiveHttpBody`): a function that a thread or a request calls, and that writes a
  `String` behind the address that it receives, ends it, and the types `func||(*const Thread)` and `Http.BodyHandler` say no clause. A trusted function
  still owes the clause `ends` (it does not owe `waits`). `functional/client.swg`, `release.swg` and `fetchqueue.swg`: design.safety.024, since a local
  `Threading.Thread`, or a `Release` with its `allocator`, shows an object with no type, which each call `ends any` is said to end.
- Next: decide, with the owner of the language, what a type of function says about the data behind an address that it receives (a thread entry, a
  callback of a library), then design.safety.024.
- Done when: every file of `net` is strict.
- Related: design.safety.008, design.safety.024

### design.safety.028 — A fill at an unknown index closes the hole that a relocation left in another element

- Tags: #safety #memory #soundness
- Problem: the checker takes the elements of a block as one place for what fills them.
- Evidence: in a strict function with `values: [..] Thing`, where `Thing` has a `String`: `values[1] = #relocate values[0]`, then
  `values[i] = #nodrop make()` with an unknown `i`, then `values[0] = make()` is accepted, and releases what `values[1]` owns.
- Next: keep apart the indexes that the checker can compare, without refusing the sorts, which fill `values[j]` after `j -= 1`.
- Done when: the program above is refused and `core/src/slice/sort.swg` stays strict.
- Related: design.safety.004

### design.safety.029 — An interface value cannot be given to parallel tasks

- Tags: #design #language #safety
- Evidence: `audio/src/file/soundfile.decode.swg` passed a `SoundSourceLayout`, which holds an interface value, to its
  FLAC tasks. `sema` answered `strict_err_shared_write` even when no task used it. The parameter is gone: each task
  asks `input.file` for the layout.
- Next: say whether a task can receive an interface value that nothing writes through, and if not, what the
  diagnostic tells the writer to do.
- Done when: `tests/strict` holds an accepted case and a refused one, or the diagnostic states the rule.
- Related: design.safety.001

### design.safety.030 — `swap` of two elements of a struct that holds an array of strings is refused

- Tags: #safety #memory #false-refusal
- Problem: `swap(ref values[i], ref values[j])` of a slice is refused (`strict_err_shared_argument`, then "add 'where ends
  values.names'") when the element is a struct with a field such as `names: [2] String`. A `String` alone, a field of one `String` and a
  bare `[5] String` are accepted, and so is the same exchange written with three `#relocate`.
- Evidence: in a strict source, a function `where values keeps values` with `values: [..] S`, `struct S { names: [2] Core.String }` and
  `swap(ref values[i], ref values[j])`. The compilers of 2026-12-29 all refused it. The sorts of `core` no longer call `swap` for this
  reason (`slice/sort.swg`).
- Next: the `drops T` of `swap` counts the end of what `T` owns, although a swap ends no value: see also the note on `TransferHandle` in
  design.safety.027.
- Done when: the call above is accepted.
- Related: design.safety.027, design.safety.026

### design.safety.031 — Safe code can close what another value owns

- Tags: #safety #design #win32
- Problem: a handle is a number. A strict caller of a trusted wrapper of `win32` can destroy or release what another value
  owns: `DeleteDC`, `DestroyIcon`, `UnregisterHotKey`, `ReleaseMutex`, and `SetEvent` or `ResetEvent` on an event that
  another part waits for. The system checks the number and refuses a dead one, so that no memory of the program is
  touched. But it gives a number again, and then the owner closes or signals another object.
- Evidence: the closing calls that are foreign, such as `CloseHandle`, need trust because every foreign call does.
  `DuplicateHandle` says `Swag.NeedsTrust` for `DUPLICATE_CLOSE_SOURCE`, and `DeleteObject` for the bits of a DIB section.
- Next: the owner chooses whether closing what a number names needs trust. It would mark these wrappers, or give each
  sort of handle a type of its own that only its owner closes (design.safety.008).
- Done when: the design says the rule, and the wrappers follow it.
- Related: design.safety.008

### design.safety.032 — A callee can keep the context allocator, or fill an owner of the program from it

- Tags: #safety #design #memory #language #compiler
- Problem: the checker takes an `IAllocator` read in the context for one that lasts, and no signature says that a call allocates. A strict
  function can store `Swag.getContext().allocator` in a `tls` variable or in a field that it received, or grow such an owner, and the checker
  accepts it. When the caller has installed an arena of its own, or the temporary allocator, the owner outlives it.
- Evidence: `tls var g_Allocator: maybe IAllocator = null` and `func keeps() { g_Allocator = Swag.getContext().allocator }` pass in a strict
  source, and so does `func fill(box: *Box) { box.text = String.from("x") }`.
- Limit: strict code cannot install such an allocator by itself: a conversion of an object to `IAllocator` needs a trusted block. The hole is
  only reached below such a block, or below code that is not strict. Its reason then answers for every function called in the block, which their
  signatures do not tell it.
- Evidence: on 2026-12-30, `std` and `apps` read the allocator of the context 64 times outside tests, 27 of them in 22 strict files, and
  install an allocator on 21 lines. 11 of the reads store it at once in a field or a named value, which the containers of `core` do at their
  first growth.
- Options, for the owner:
  - The rules of step 3 (design.safety.004, language.design.074): `Arena` with `withArena`, a call in its block gives the arena to what it
    returns or can write, `never allocates` frees a call from it, and a function that lets an owner of the program grow does it under
    `Memory.useProcessAllocator()`. It needs the new library surface. As written it closes only the growth shape: a kept `IAllocator` is
    not an owner, so the rule must also count it as one. Measured on 2026-12-30 with a static prototype (approximate): the growth rule
    refuses 7 places today, the arena rules none, since no code uses `withArena`.
  - A read of `.allocator` in the context shows the context, as its address does. No new notation, but it refuses 21 of the 27 reads of strict files, mostly
    containers that keep the allocator, and the owners that a callee fills are still not seen. Not enough alone.
  - Keep it as it is, and say in the design that a trusted block which installs an allocator answers for what every function called in it
    keeps.
- Next: the owner chooses; the first option is the one that the design already has.
- Done when: an owner of the program cannot outlive the allocator that filled it, or the design says who answers.
- Related: design.safety.004, language.design.074

