# Strict safety

Status: the memory, thread and value rules are checked in the sources that ask for them, and the libraries are being moved to them. The [decisions](#decisions) that are taken are given
as such, the others are still questions. The order of the work is in [migration.md](migration.md), its open entries in
[design.safety.md](../../../backlog/design.safety.md), and what the design rests on was [measured](measures.md).

Today Swag finds mistakes: what the compiler cannot prove, it says nothing about. Strict safety gives a guarantee:
what the compiler cannot prove, it refuses. The program states what the compiler cannot see from one function alone,
and the compiler only checks these statements. Most of the code is written by an AI agent, so that a longer signature
costs little, and an answer in a second is worth a lot.

## The guarantee

In a program built in `release-safe`, whose modules are all strict, and whose [trusted](#trusted-code) blocks keep the
promise that they state:

| Fault | What excludes it |
| --- | --- |
| Use after release, double release, a view that outlives its storage | Proven |
| Null, uninitialized storage, a wrong case of a tagged union, a forged type | Proven, or excluded by the language |
| Index out of range, division by zero, integer overflow | Proven, or a test that stays in the program |
| Data race | Proven |
| Deadlock between locks, tasks, channels and executors of the program | Proven |
| Lock that is never released, wakeup that is lost | Excluded by the types, or a time limit |
| Decision on a value read under a lock that was released since | Proven inside a function |
| A stop that the signature does not tell, where the program asks for none | Proven |

Strict safety is static: it decides what is refused, and never what runs. `release` proves the same things and leaves the
tests out, so it has the guarantee only where nothing had to be tested. The audit says which functions these are. Which tests
a program makes is the choice of its configuration and of its `Swag.Safety` attributes, also in a function that never
panics: the checker reads each test, and those that nobody asked for leave the program after the proof.

What it does not say:

- That the program does the right thing. A contract can be wrong, and a race between two correct operations, such as
  two users who edit one file, is a question of design.
- That the program ends. A task can loop for ever, and others then wait for it. A loop that reads an atomic until it
  changes is such a loop, even when two tasks do it for each other.
- That the program always has enough memory or stack. It then stops, and corrupts nothing.
- That it gives back early what it no longer needs. A list that only grows is not an error.
- Anything about foreign code, the system or the hardware, beyond what a trusted block states about them.
- That the compiler and the runtime have no defect. [Validation](#validation) is how this is looked for.

## Principles

1. **One function at a time.** A body is checked with the signatures of what it calls, never with their bodies. No
   summary to settle, no pass on the whole program. The only order is the one of the private functions of a file.
2. **The program proves, the compiler checks.** The compiler never searches. When a rule needs a fact that it cannot
   see at once, it asks for a statement and names it.
3. **What is unknown is refused.** This is the difference with the analyses of today, whose silence means nothing.
4. **A statement is never believed.** A false clause is an error in the function that has it, or a trusted block that
   the audit counts.
5. **The usual case has no clause.** The defaults are the ones that most functions follow.
6. **One mechanism.** Release, growth, unlocking, and lending to a task are the same event for a view: the storage
   stops being there for it.
7. **No option changes what is accepted.** Neither an optimization level nor a configuration.

## Storage and views

### Who owns, who looks

| Written | Meaning |
| --- | --- |
| `T`, `String`, `Array!{T}` | Owns its content, as today |
| `Own!{T}` | Owns one object on the heap, and releases it at its end. Moved with `#move`, and not read once it is moved out |
| `Children!{T}` | Owns the objects of a tree under another one, and keeps their `Up` fields. The only place for an object that has one |
| `*T`, `[..] T`, `string`, `any` as a parameter or a local | A view, which ends with the call or the block |
| A view in a field, with `#[Swag.View]` | Makes the whole struct a view: it cannot outlive what the field shows |
| `#[Swag.Up] parent: maybe *T` | Shows the owner of this object. Written by the compiler only |
| A view of an interface marked `#[Swag.SelfContained]` | Shows nothing that its holder owns, so that the holder changes its lists and calls it after. A strict function never keeps data of a caller in an object that implements it |
| `#[Swag.Owns] root: *T`, as today | Owned, and released by the `opDrop` of the struct. For the inside of a collection: the rest uses `Own` |
| `#[Swag.Owns] items: Array!{*T}`, or another list of pointers | The list owns the objects too. They end with `drops T`, and not when the list grows |
| `#[Swag.Owns] codec: maybe ICodec` | Owns the object of an interface. A method of the interface says `ends me` and `drops ICodec`, and releases it |
| `Handle!{T}` | A number that finds the object, or nothing once the object is gone |

A clause names a field of the objects of such a list after it: `ends .paths.elements` says that a call ends the elements of any path of this
list. The caller loses its views of these elements only, and keeps those of the paths and of the paths of other lists.

An object of a field or of a list with `Swag.Owns` has one owner. Only a call that makes an object, or that takes it out of its owner, gives
one to such a place, and once. Another pointer is refused there, whatever puts it: a write of the field or of an element, an `add`, or a
copy of the list. A function that deletes the object of a field gives the field another value, before the call or after it, and before
anything can read the field. Only the `opDrop` of the struct leaves it as it is.

A pointer field without one of these marks is refused in strict code. It is the only question that today's rules leave
open, since a plain `*T` can own, look or point back. The workspaces have about 2,500 such fields. The other 28,000
pointers in their sources are parameters, results and locals, which need no mark.

`Up` is for trees, such as the windows of `gui`. The compiler writes the field when an owner receives the object, and
clears it when the object leaves. Reading it needs no test at run time, with these conditions:

- Only a field of type `Children!{T}` receives an object that has an `Up` field. `Array` and the other collections
  refuse it, so they know nothing of owners.
- When the owner moves, the `Up` fields of what it owns follow, in `opPostMove` of `Children`. An owner in an `Own` does
  not move, which costs nothing.
- When an owner ends, the `Up` fields of what it owns are cleared before its first field is released.
- An object with an `Up` field is not lent to a task. The whole tree moves, or nothing does.

`Handle` is for everything else that points across a graph: a selection, a target of a callback, a cache. Its cost is
one comparison at each use, and the program must say what it does when nothing is there. The table that a handle looks
in is storage like any other: bound to an executor, or guarded. Moving an object to another task empties its entry.

An object cannot be put inside itself, which would leave a circle that nobody releases. When the types allow it and
the new owner is reached through a pointer, the insertion climbs the `Up` fields to check it. This test stays in
`release`. Without `Up` fields to climb, the insertion is refused.

An allocator is a place too. What is allocated in an arena shows it, and cannot outlive it (language.design.074). The
allocator is in the context, where a signature does not show it. So in a block that installs an arena, each owner that
a call returns or can write shows this arena, unless the call has `never allocates`. An owner that shows an arena is
not moved to another task.

The form, not written yet:

```swag
var arena: Memory.Arena
Memory.withArena(ref arena)
{
    let tree = parse(text)     // 'tree' shows 'arena'
    count += tree.nodes.count
}
arena.release()
```

- `Memory.Arena` owns blocks that grow, and gives all of them back at once: by `release()`, which `ends me`, or at its own end.
- `Memory.withArena` is the only way for strict code to install one. An allocator that a function received can be installed again with
  `withAllocator`, since who made it answers for it. A `Swag.IAllocator` made from any other object needs a trusted block.
- In the block, a call that can allocate gives the arena to: its result, when it owns something; each owner that it can write, which is one
  that a parameter leads to without `const`. An owner that the block itself fills is the same. One that had storage before shows the arena
  too, whatever its first allocator.
- A variable of the program outlives every arena, and the call does not say that it fills one. So the function that fills it answers for it: strict
  code that lets an owner of the program grow does it under `Memory.useProcessAllocator()`, as the shared plans of `core` do already, or
  with an allocator that the owner received before. The callers then need nothing. Strict code that lets such an owner grow without one of
  these two proofs is refused, whether an arena is installed or not: the function cannot know who calls it.
- `never allocates` on the call frees it from this rule, as `never writes` does for the owners that it only reads.
- What shows the arena follows the rules of any view: it does not leave the function by its result, is not read after `release()`, and does
  not go to another task. The end of such an owner after the arena is a use of it, so that it is declared after the arena or in the block.
- In a block inside another one, a call gives the inner arena only. An owner that already shows the outer one then shows both. A test of the
  runtime allocates in both blocks and looks at which arena grew, also after the inner block and after an error that leaves it.
- A task or a thread that starts in the block must not get the arena: `Arena` is for one task. The thread that waits for a task can run it
  itself, in the block. So `runWork` installs the default allocator around each task, and a new thread starts from it. Tests start tasks and a
  thread in such a block, wait for them there, and compare their allocator with the default one (`tests/native/runtime/task_allocator.swg`).
- `Memory.withTemporaryAllocator` is the same thing with an arena that the context has, and that `Memory.releaseTemporaryAllocations` ends for everybody.
  Nothing names this place, so strict code uses `withArena`.

A field can show a part of its own object, as the cursor of a buffer shows its bytes. Only the source file that declares the
struct can give a field such a view, and strict code refuses it elsewhere, whatever the way: a call, a pointer to the field,
a copy over the object. So this is a fact of the type. A field that never receives such a view in this file shows something
else than its object: adding to a list of a reader leaves the text that it reads alone. The view must be of what the object
owns on the heap, which stays in place when the object moves.

### What ends a view

A view has a set of origins: the places that it can show. An event ends a place, and every view of that place with it.
Reading an ended view is an error, taking it again is the fix.

A place is written in one of two ways, because an object on the heap can be reached by several paths:

- **A path** from a local, or from a parameter: `list`, `me.buffer`. The compiler sees that nothing else is meant.
- **A class**, for what is reached through a pointer: `any Wnd.items`, the field `items` of every `Wnd`. An event
  there ends all the views that went through this field, whatever the object. It can end more than needed, never less.

A variable has the same origins for its whole life: the ones of all that is assigned to it. Variables that are copied
to each other share theirs, and so do a variable and a pointer to it. Reading an element of a collection of views
gives the origins of the collection. Two unrelated uses need two variables.

The context of a thread stays as long as the function that runs, and no longer for sure, since `System.pushContext` installs one that
ends. So `Swag.getContext()` shows a variable of the function: its address, or the one of a field, is not returned, stored outside
or kept by a callee, while a value read in it is an ordinary one. After `Swag.setContext(x)` it shows `x`, until the next one.

These are the events:

| Event | Example |
| --- | --- |
| The owner ends or is moved | end of a block, `#move value`, also for a value that owns nothing |
| The content is released, moved out or replaced | `clear`, an `add` that grows, an assignment |
| A tagged union gets another case, which ends the address of a number too | `shape = .Circle{...}` |
| A lock is released | end of `scopedLock`, or a wait that gives it back, for what the lock guards |
| Storage is lent to a task that writes it | `spawn`, until `join` |
| Another task can run on this thread | `join`, `parallel for`, `helpUntil`, for the `tls` storage |
| A call says that it ends the place | `where ends` in its signature |

In one task, two pointers can write to the same object, unlike in Rust. Nothing breaks when a number changes under a
view: only an event of the table does. This is what `gui` needs, and what makes Rust refuse correct programs. Writing
alone becomes a condition only when another task can look, and [lending](#lending) is then in the signature.

### Clauses

The clauses follow `where`, one per line, after the result. The words after `where` have a meaning there only, so no
new keyword is reserved. Each `where` has one clause: a function that ends two places has two.

```swag
public mtd toSlice()->[..] T
    where result from me

public mtd addView(value: *T)
    where me keeps value           // The receiver now shows 'value', and cannot outlive it
    where ends .buffer

func longest(a, b: string)->string
    where result from a or b

mtd const at(index: u64)->*const T
    where index < .count
    where result from .buffer
```

| Clause | Without it |
| --- | --- |
| `result from <place> or <place>`, `result from nothing` | The result of a method shows its receiver, the one of a function its only view parameter. With several, the clause is required |
| `result keeps <place>` | The line above stays as it is. With this clause alone, the result is a new object, tied to these places only |
| `<place> keeps <parameter>`, a field of one, or a variable of the program | The call keeps nothing |
| `ends <place>` | The call ends nothing. A `const` receiver cannot have it |
| `ends any <type>`, `ends any <type>.<field>` | The call ends no object of this type, and no such field, that others can show |
| `ends <group>` | The same, for all that the group lists |
| `<place> apart from <parameter>, ...`, beside a clause that ends the place | The function loses, at this end, its views of each other parameter that can lead there |
| `drops <type>` | The call releases no value of this generic type |
| `lends <place> to <group>` | The call leaves nothing to a task, not even until its end |
| `holds <lock>`, `ends tls` | The call needs no lock. One with a clause `locks` or `never locks` does not run another task here |
| `<condition>` on values | No condition |
| `locks <level>`, `never locks` | The call may take any lock, so nobody can make it with a lock held |
| `waits <level>`, or `waits` for what has no level | The call waits for nothing, except for a lock |
| `on <executor>` | The function runs anywhere |
| `never <effect>` | No promise, see [effects](#effects) |

The places are parameters, their fields and globals. They replace the names of lifetimes: `result from source.text`
says more than `'a`, and there is nothing to declare or to pass along.

A list needs no `apart from` for what it receives. A function that says `ends .items` and `.items keeps value`, where the type of `value` is an
argument of the generic, a pointer to it or a slice of it, keeps the views of this value after the end. Each call proves that they do not lead
to the storage that ends: by the views that the caller knows, or by the types. A `Line` cannot lead to a list of `*Line`, and a structure
with a view of its own type can show an element of the list, so that the call is refused or says `apart from`.

A private function needs no clause. The compiler reads what its body does, the functions that it calls before it, inside
its file only. When private functions call each other in a circle, one of them has its clauses written. What was found
is in the table of the signatures like the rest, for the code of the file that is copied elsewhere. A clause that is
written is checked, and is then what the callers see.

A closure has no clause either, and takes none from its function, which can give one captured value a view of another one. When its body
needs two values that it captured apart, it says so, and the function that makes the closure proves it with all that it does with them.

These rules make a call safe without its body:

- `ends <place>` ends what the place owns. What a field there only shows belongs to somebody else, and its end is
  another place (`ends pair.item`), or `ends any <type>`.
- A function that ends a part of an object of its caller leaves no view that ended in the fields of this object, at each
  way out and before a call that can reach the object. The caller reads the object after the call.
- What a call ends must not be reached by another of its arguments. Two locals are apart. Two pointers that can lead
  to the same type, by what their types hold, are not. The body can then use its parameters without asking whether
  they are the same.
- What an object shows goes with it. A function that makes an object, gives it a view of a parameter and leaves it to its caller needs the
  clause that the view would need in the place of the object. `desk.last keeps leaf` says that the object that `desk.last` shows can have a
  view of `leaf`, and `desk.notes keeps leaf` says it of the objects that a list shows. `desk keeps leaf` says nothing of what is behind the
  addresses of the desk. `result from leaf` says it of the object that the result shows.
- `keeps` names what is kept: the object, and what it owns, with the items of its lists. What a view of the object shows has a name of its own.
  When the object has nothing of the type that is kept, by itself or in what it owns, the clause is about what its views show.

  ```swag
  mtd start(step: *const Step)
      where .current keeps step           // This step
  mtd startAfter(step: *const Step)
      where .current keeps step.next      // The one that its field shows
  ```

  A signature that takes a generic type says when it means more. In `Array.add`, `value` has the type `T` of the list, whose fields the signature
  cannot name: `.buffer keeps value` says that the list then has a copy of the value, with all that the views of the value show. A
  parameter `value: *T` of a generic function means both, the object and what its views show.
- A view that goes from one part of a parameter to another part of the same one is kept there, and the clause names both parts. The caller can end
  what the first one showed, and clear only this one. A field that shows again what it showed needs no clause.

  ```swag
  func pass(ways: *Ways)
      where ways.far keeps ways.near      // The other field shows it now
  func swapFirst(values: [..] Record)
      where values keeps values           // The elements change places
  func takeTimer(win: *Win)
      where win.timer keeps win           // Something that the window leads to, however far
  ```

  The last form names the parameter itself again: the place can show anything that this parameter leads to.
- `result keeps leaf` says that the function made the object that it returns, and that this object, or what it owns, shows `leaf`. The body is
  followed by its values, from the `return` to the call that made the object, then for each address that goes in it: an object that can be an
  old one is refused, even when it is in the same list. What cannot be followed is refused too. The caller then ties the result to `leaf`
  alone. When the function also puts the object in a list of a parameter, a clause `keeps` says it, and the end of this list ends the result.

  ```swag
  func makePage(leaf: *const Leaf)->*Page
      where result keeps leaf             // A new page, that shows this leaf
  func firstPage(window: *Window)->*Page
      where result from window            // The page that the window has,
      where result keeps window           // or a new one that shows the window
      where ends window.pages
  ```

- A clause has one distance: the place that it names, what this place owns, and the objects that its views show. A store further than that, or
  in an object that the function can also reach by another way, needs another clause. The callers look at this distance and no further.
  The two places are an address and a list:

  ```swag
  func post(desk: *Desk, leaf: *const Leaf)
      where desk.last keeps leaf          // The object that this address shows
  {
      let note = Memory.new!{Note}()
      note.leaf = leaf
      desk.last = note
  }

  func postInList(desk: *Desk, leaf: *const Leaf)
      where desk.notes keeps leaf         // The objects that the items of this list show
      where ends desk.notes
  {
      let note = Memory.new!{Note}()
      note.leaf = leaf
      desk.notes.add(note)
  }
  ```

  `desk keeps leaf` is refused for both: it says nothing of what is behind the addresses of the desk.
- A function without clause can put a value that came with `#move` in its result, and in a parameter whose type can have it: the caller sees it go
  there. It needs a clause for a global variable, for a place that can only have what is behind the value, and for an object that it made.
- An address leads to what its type can show. A `string`, a `cstring` and a slice of `u8` only show the bytes of a text: those that
  a value owns, a constant, or an array of `u8`. They never show a field that is one number of 8 bits, since only trusted code
  makes a text from the address of a number, and this code answers for it.
- An address of a struct also leads to a larger struct when a cast can find it: one that has it as a `using` field, when it has
  `#[Swag.DynCast]`. What is in the larger struct is not a part of the address that came, so a clause names it by its type:
  `ends any Whole.names`. A struct that has the other one as any other field tells nothing of its addresses.
- Bytes that are those of numbers leave a function only when its signature names the view of these numbers: a parameter such as
  `numbers: [..] const u64`, or a field that is one, as in `result from frame.samples`. From an object that owns them, the function is
  refused: its caller looks for bytes in the object, finds numbers, and would tie the result to nothing.
- The result is given once all that the function puts off has run: its `defer` blocks and the ends of its variables. What it shows
  must still be there.
- The result shows nothing until the function gives it something: a call that fails before that, and ends the storage that the result shows on
  another way, ends nothing of it.
- An error that a call raises shows nothing. It has its own copy of its fields `string`, and `fail` refuses any other view of a
  parameter or of a local, such as a slice, a pointer or an `any`.
- A value moved with `#move` is not read again, whatever its type, unless the language gives it its default value, or its type is
  empty after a move, as `Array` and `String`.
- A `#relocate` from an element of the block of a parameter to another element of it, to a local variable or back, ends nothing,
  as in an insertion sort: the block still owns the value. The local must only put its value back in this block, and it must
  be empty wherever it is released. A place that is left without a value is refused as after any move.
- A `#relocate` leaves the bytes of the source, which another value owns, unless the language resets it, which it does for a whole
  variable only. Nothing releases such a place: `=`, an end of its variable or a call that ends its content is refused until the place
  has a value again, given with `#relocate` or `#nodrop`. A known place is not read either, and a place of the caller has a value
  again when the function ends. The elements of a block count as one place for what fills them.
- `drops T` ends, at a call, what the values of type `T` own in what the arguments have, and never the places of these values. It ends
  nothing when `T` owns nothing.
- A place whose content was moved out by a call has received another value, or its type is `maybe`.
- `ends any Wnd` ends every view of a `Wnd`, or of what it holds, that the caller has: the code after the call goes back
  to its `Handle`. The caller repeats the clause, unless it gives the objects to the call itself, by a variable that it owns
  and that nobody else reaches: no parameter and no variable of the program leads to them, and no call put in this variable
  an object that comes from elsewhere. `pin` keeps one object alive for a block, and its
  release then waits for the end of the block. If its owner goes first, its `Up` is cleared.
- What a call ends with `ends any` is judged where it is known. The body sees as ended the objects that it received, when one of the ended type can have
  them: `emptied(node, shelf)` with `ends any Shelf.all` reads no `node` after the clear. It takes as apart the texts, the slices and what came with
  `#move`, and the caller answers for these: `rename(node, node.name.toString())` with `ends any Node.name` is refused at the call.
- The caller also answers for the views that are in an object that it gives: the callee can hand this object on without reading them. It knows
  a view that it put there, and the type of an object says which of its fields can show the object itself. A view that came with a parameter is for
  the callers of the function, which have the same clause.
- The same holds for a variable of the module: a call that ends what the variable owns receives no view of it. Nobody answers for the views that such
  a variable has. They can show anything of the module, so a call after an end receives this variable only when the function gave them a value again.
- A module that declares a list cannot know the structs that those that import it put there. When a larger struct of another module has such an object
  as a part, the body takes this part as apart, and each call from another module that gives one is refused, also when the call goes through an interface or
  when the part is behind a view that the argument has.
- Only a whole object is released, or given to an owner: `Memory.delete(ref whole.part)` is refused, also when the part comes first, and so is an interface
  that only the part has. `Own!{T}` keeps the type of the whole object, so that it can take a larger one.
- A typed object that a call makes from the bytes of a buffer, as in `at() -> *Item where result from .bytes`, ends with these bytes. When its type does
  not lead to them, the call that says it must be a function with trusted code.

**Hidden storage.** No clause is owed for storage that no signature shows, such as a list that an object keeps for itself. The
compiler checks it, for the whole module that declares the struct, in its strict sources:

- the field is not `public`, the struct is no instance of a public generic, and no public generic, macro or mixin names a field like it: after a dot,
  before the value of an argument, in a pattern, or alone under `using` or in a mixin;
- no function shows this storage: by its result, by what it leaves in a parameter, a variable of the program or a task, or by an argument of
  a call that can come back to the module. A private function can, since its source reads its body. The first function that shows it makes
  each clause about it owed again, and the message is where the clause is missing. A call that receives a part of what a lock guards does not show it,
  when the callee asks for no lock and receives no code: only a function with the lock can end this storage, and the caller has it.

In exchange, a function that holds a view of such storage loses it at each call that can end it: the module has a function that ends it
without a clause, and the call can reach an object that has it. A call reaches what its parameters and the variables of the program lead to by
their types, and anything when it runs code that it received, such as a callback, an interface or a stored closure. A callee that `never
writes` ends nothing, and what a private function of the same source runs is known. A constant object does not change, but an object that
one of its pointers shows can.

A call of a function of another module counts too when this function can come back: an operator such as `opCompare`, a method of an interface,
or a public method that a generic of an imported module names, since this generic can call it on a value of the module. The answer is the same
whoever imports the module: a generic of another module cannot name what is not public, and one that the module does not use never runs while
a function of the module has a view. Whoever imports it cannot have a view of what it hides: a function that gives one shows the storage, so
that the clause is owed in the module and the importer reads it, for a direct call and for a call by its own generic. The functions of the
module are not judged a second time for this clause in the program of the importer, which does not know what the module hides.

These facts are found once for the module: what the functions show, then what they end without a clause. A function is judged once with the
thought that nothing ends without a clause, and a second time only if one of its own calls can end one of its own views in this way.

A type whose objects are reached from everywhere, such as `Wnd`, does not release them where they are closed. It gives
them to the loop that owns them, which releases them between two events. Closing a window then ends nothing, a handler
of a click needs no clause, and `ends any Wnd` stays on the functions that run this loop: the ones that open a modal
dialog, mostly. `gui` works like this already. In it, 102 functions need the clause, and not
[1,918](measures.md#4-classes-and-correct-functions-that-are-refused).

A group gives one name to what the functions that run this loop end. It is a function without a body to call, with the
attribute `Swag.EndsGroup`, whose clauses `ends any` are the list. The module that owns the objects declares it once:

```swag
// All that the application changes or releases between two events.
#[Swag.EndsGroup]
func released()
    where ends any Wnd
    where ends any Theme
    where ends any Timer
{}
```

`where ends released` says the same as the whole list, for the function that has it and for its callers, and the checkers read the
list and nothing else: no rule changes. An application writes it too. A name that leads to a group is found as any other name, and
a parameter or a variable of the program with this name goes first. A group only has clauses `ends any`, or
`ends` with another group, and nothing can call it.

A call through `func`, a closure or an interface follows the clauses of its type. A type without clauses accepts only
functions that need none. One exception: the function that a new thread of the system runs can wait, when its address goes to
`pthread_create` or `CreateThread` and nowhere else, since the system calls it there with no lock held.

A closure given to a parameter `func||` runs during the call, on the thread of the caller, unless the callee `keeps` it, shows it by its
result or gives it to a task. This is one rule for all the checkers. Such a closure has the executor of its caller and the locks that
this one holds there. The clauses of the callee, such as `never locks`, do not count what the closure does: who gives the closure adds
it to its own effects. A strict function that lets such a parameter run later says it with `keeps`. A plain `func` shows nothing, so that no
clause says who keeps it: it can run anywhere.

The closure can go to a field of a variable of the stack, and the address of this variable to functions. Their code is then read,
whatever their signatures say: they run the closure, and the field and the address stay in them, in the functions that they call,
and in variables of the stack. Anything else counts as running it later, and so does a function whose code is not read.

A closure has no clause, and its type says nothing of what its body does with an argument. So a closure with captures that keeps what a
parameter shows in what it captured, or in a variable of the program, is refused where it is made, even when only its function calls it.
The body tells it: no clause and no notation do. A function without captures that keeps an argument is refused too.
The same holds for every `never`, as in `sort` that `never writes` with a comparison that counts its calls. The function that calls its
parameter still forgets what it had proven there, since it does not know what the closure writes. Under `never`, a call through any
other function value is refused, and so is giving one to a parameter `func||`.

An interface shows the object that it was made from, so what its methods give shows this object too, and `ends me` ends it.
An override cannot do more than what its interface states. A closure can change what it
captured: the type of the parameter says it, and the call that receives the closure is then the event.

A closure shows what it captured by `ref` or `const`, and what the views that it captured show, whatever holds it: a variable, a field,
a list or another closure. Each call through this holder does what its body does to these captures. When the code is not known, as for a
closure that a function returned, the call ends all that the captures show. In the body, the parameters and the captures are apart, as
the parameters of a function are. The call shows it: nothing that it gives, and no other capture, shows what the closure ends. A captured
owner is read again at each call, so that what it owns can change between two calls; what a captured view shows cannot. A function that
calls a closure that it received says nothing of what this one ends, since who gave the closure answers for it.

A callee that only stores a closure does not run it: a signal that adds a handler, or a list that grows. No clause says it. The checker
reads it in the body of the callee and in the bodies of what this one calls, as far as an address that can lead to a closure goes. The
closure stays quiet when none of them has a call that could run it:

- A closure runs only by a call through an address, so each such call counts as one that runs it. The only exception is a method of
  `Swag.IAllocator`: an allocator belongs to the runtime, whoever writes it.
- A function of the system counts too, since it can run what the program gave to it before.
- The end of a value counts as a call to the code that runs then. The release of a closure does not run it.
- What a callee does before it stops the program is nothing for its caller, whose code does not go on.

This leaves out no closure that runs. To give a function to somebody, or to store it, runs nothing. What runs it is a call through an
address: it is in one of these bodies, which are all read, or in a function of the system, and both count. For the callees that are
not quiet, each closure that they can reach runs during the call.

A closure that stayed quiet can run later, so the checker must find it where the code calls it. It looks for the closures of a place in
all that can be the same storage: the place itself, the whole that it is a part of, the parts that have it, and what the calls put there.
A choice between two variables, or a part that a function gave, is such a part of each. The search starts when all the code of the
function is read, since a loop can store a closure after the call that runs it. A closure that no instruction has made yet, outside of a
loop, does not run. Where the code of a closure can be one that a function gave, nothing tells what it does: the closure ends what it shows.

A closure returned by an opaque call can end the owned content of the places the result may borrow.
The checker follows it through a field, a closure parameter and a nested capture
(`tests/strict/memory/memory.closure_returned_owner.swg`). It still misses an unknown handler that may
have captured the object that stores it (`tests/strict/open/memory.closure_stored.swg`) and some calls of
a closure through an allocator (`tests/strict/open/memory.allocator_runs.swg`).

The checker follows no closure through a field without `#[Swag.View]`. It loses nothing, since such a field only ever has closures that
capture values, constants and what they own. A closure gets there by a store, a copy of closures or of an object that has one, a call or a
result. Each of them is judged where it is: the closure that the function wrote, by its captures; one that comes from another field
without a mark, by the same rule there; one that the function received, by a clause that names it, so that its callers judge the one that
they give. Any other is refused (`memory.closure_in_field.swg`).

A closure can be called again. It can move what it owns when the value is then empty, as a `String` or an `Array`, and the next call
finds it empty. It cannot move an `Own`: the next call would find no object there.

### What a drop does

The end of a value runs code that no line of the source shows. `Array!{Own!{Wnd}}.clear` releases windows, and the end
of a `Task` waits for it. The compiler computes for each type, once, what its end does: the types that it releases,
the locks that it takes, what it waits for, its other effects. This is the union of its fields and of its `opDrop`.

A type with an `opDrop` reads at its end what its fields show, as a method that receives it can: a `Report` that shows a text ends
before the owner of this text. An `opDrop` cannot use, by a view, an object of a type that can own its own object: this owner can be
ending too. Each end of a value counts as a call with this signature: the end of a block, an assignment over the old value, an
element that is removed. Generic code says `drops T`, which each instance replaces by what its type does. An interface
or an `any` that owns its value states the most that the end can do, and the conversion checks it.

## Threads

A task is what runs on its own: a child of a `TaskGroup`, a `Task`, a partition of `parallel for`, the work of an
`Executor`, a callback of the system on its own thread.

A task, a turn of a loop, a thread and the callback of a timer start from the default allocator of the context, whoever runs
them, and also when the loop stays on the calling thread. What they keep cannot show an arena that the block around them
installed, and does not depend on the thread that took the work.

### What a task can reach

| Storage | Who reads | Who writes |
| --- | --- | --- |
| Local | Its task | Its task |
| Moved into the task | The new task | The new task |
| [Lent](#lending) as `const` | Both | Nobody until `join` |
| Lent with `ref` | The new task | The new task, until `join` |
| Guarded by a lock | Who holds it, shared or not | Who holds it alone |
| Atomic | Everyone | Everyone, by its operations |
| Bound to an executor | Its executor | Its executor |
| Global constant, or written by `#init` before it starts a task | Everyone | Nobody |

There is no other case, so that a write that another task can see at the same time cannot be written. A mutable global
is atomic, guarded, bound to an executor or `tls`. `tls` belongs to a thread and not to a task: no view of it stays
across a `join`, which can run another task on the same thread. The same holds for a call that starts a task, for one through a value
whose code is not known, and for a function that does not say what it locks, since it could do any of these.

The compiler finds from its fields whether a type can be moved to another task, and whether it can be read by several.
A view of local storage cannot be moved, a counter that is not atomic cannot be shared, a handle of the system that
belongs to a thread is bound to it. A type that hides a raw pointer states it in a trusted block. `const` is deep for
this question: reading through a `const` view reaches no storage that a writer has.

So a function cannot write through a `const` view what the value owns (`Swag.Owns`), unless it is atomic or guarded. What the value only
shows with a pointer that is not `const` can be written, and the signature of the function does not tell it. A call that receives
such a value counts as a write when tasks or turns share it. A callee that only reads says `never writes`. The body of a private function
of the same source, with the private functions that it calls, answers without a clause, also when the function writes its other arguments.

```swag
var total: Swag.AtomicValue!{u64}
var names: Array!{String} = load()
var group: Swag.TaskGroup

group.spawn(func|ref total, const names|() { total.add(countOf(names)); })
Swag.print(names.count)          // Reading is fine
names.clear()                    // Error: 'names' is lent to 'group' until its 'join'
try group.join()
names.clear()                    // Fine
```

`const names` in a capture is new. It lends the variable for reading, where `names` alone copies it.

### Lending

Two pointers to the same object are accepted in one task, so a plain write is in no signature. Storage can thus be
lent only when nobody else can reach it:

- Only a local that owns its storage can be lent, or a parameter whose function says `lends`. What is reached through
  a global, a `Handle`, an `Up`, a lock or an executor is moved out first, or guarded.
- `where lends d to g` is written even when the function joins before its end. At the call, no other argument may
  reach the lent place, and the place then stays lent until the caller joins `g`. Another field of the same variable, a range with other
  constant bounds and the other side of a `Swag.splitAt` are apart from it.
- `where lends d` alone says that the task ends before the call returns, and the body is checked against it: `d` cannot go to a group of the
  caller.
- `where lends work`, for a closure, says that several tasks can run it before the call returns. The closure that the caller gives is checked
  as the body of a `parallel for`, with no number that stands for its turn: two calls can receive the same one. So it reads what it
  captured, or uses atomics, and writes only its own variables. Its own copy of a `var` capture is shared too. The function that says so can
  share the closure between its tasks.
- A trusted block can say why the writes of such a closure are apart, and it cannot for the turns of a `parallel for`. A loop has a form that is proven
  for each case: its index, and the splitters. The closure has none, since only the code of the callee tells which numbers its calls
  receive, as the cells of a wavefront. The reason in the block says what this code promises.
- `where lends work to group` says that one task of `group` runs the closure. This task has a copy of it, since the caller can end its own
  as soon as the call returns.
- What a captured value shows is lent with it, not only the variable.
- The type of a closure says that it captures by `ref`. Such a closure is moved, and starts one task.
- The storage outlives the group, which joins its children before it ends, also after an error. A `Task` that outlives
  the block takes what it needs with `#move`.

### Parallel loops

A partition writes only what no other one can reach:

- the element of its own index: `values[index]`, or `values[index * 4 + k]` with `k < 4`. All the accesses to `values`
  in the body, the reads too, have the same form. The rule compares the forms, and proves nothing else;
- the part that a splitter gives it: `rows[index]`, where `rows` is `Swag.partsOf(pixels, width)`. A splitter is a type of the runtime,
  checked once. No loop goes over the parts themselves: the form with an index says the same. `Swag.tilesOf(pixels, stride, 64, 64)` gives
  tiles, or columns, whose rows are `tile[y]`. A turn can give its part or its tile to a function, alone or in a structure with others.
  `Swag.partsOf(pixels, width * 64, width * 16)` gives a shorter first part, for rows that are split from the other end.
  A fifth argument of `Swag.tilesOf` does the same with the first row of tiles.
  `rows.fromEnd(index)` counts the parts from the last one, for rows that are stored in the other order.
  `tiles.runs(count)` cuts these tiles in `count` ranges, and a turn writes the tiles `run[i]` of its own.
  `Swag.lanesOf(pixels, width, count)` gives `count` ranges of whole rows, for work that is cut by the number of workers.
  `Swag.splitAt(values, position)` cuts a slice in two sides, `before` and `after`, which are apart: the turns write parts of one and read
  the other. A side can be cut again. When the cut is in a loop, both sides come from its last run;
- its own part of a reduction, joined at the end: `reduce sum with +`. The variable is an integer and the operator is `+`, `&`, `|` or
  `^`, so that the order of the parts changes nothing. The body only adds to its part, and never reads it;
- atomic and guarded storage.

The tasks of a group take the lanes of `Swag.lanesOf` and the runs of `tiles.runs(count)` one by one: `lanes.take()` never gives the same
lane twice, so two tasks whose lanes come from two calls, or from the same call that runs again before each start, are apart. The
checker sees it when a task captures the lane or the run itself, and not its address, and when the splitter is
a local that is made once, outside a loop, and that only its own methods change. A copy of the splitter, a second splitter of the
same values, `lanes[index]` or the values themselves can reach what a task has, and are refused until the `join`.

The storages that a loop writes are apart from each other and from what it reads. An element that is a pointer leads
to storage that others can reach, so only what the element owns belongs to the partition. A loop inside another one
can share only this part.

A partition that the form does not show, such as `values[order[index]]`, goes through `Swag.Partition`: with
`let order = try Swag.Partition.from(indices)`, a turn writes `values[order[index]]`. It copies the indices, so that nothing changes them
later, and tests at run time that none comes twice. The test stays in the program.

Rectangles that a file places go through `Swag.rectsOf(values, stride, rects)`, with the same copy and the same test: a turn writes the
rows of `rects[index]`, and `rects.runs(count)` gives ranges of them, as for tiles. Both functions fail when the table is wrong, so that
the reader of a damaged file answers with its own error.

### Guarded storage

```swag
struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex

    #[Swag.GuardedBy("lock")]
    items: HashTable!{String, Image}
}
```

`items` can be reached only where the compiler sees that the `lock` of the same object is held, through variables that
nothing assigns meanwhile: in the scope of `scopedLock`, or in a method with `where holds .lock`. A view of `items`
ends with the scope. A shared lock lets read: a write asks for the lock alone, and so does a call that receives the storage by a
pointer it can write through, unless its function `never writes`. `lock` and `unlock` by hand stay for trusted code. The workspaces call `lock` 413 times, and 283
of these calls have their `unlock` in a `defer` just after: they become a scope.

A value that is made at its first use and never changes after is a `Swag.Once!{T}`. `get(make)` runs the closure under the lock of the
`Once`, once, and returns a `*const T` that stays valid as long as the `Once`. A task can have it, since nothing writes it. The lock can
have a level, as any other one: the closure takes only what is above, and cannot ask for the same `Once`. What it allocates
comes from the default allocator, and not from the one of the first caller.

### Atomic operations

They never race. The orders weaker than the default one stay available, since a wrong order gives an old value and
never a broken one: what is published through them has to be one of the cases of the table. A structure without locks
that publishes plain storage is trusted code, in a type with a small surface.

A lock, an atomic and the other types that every task uses at the same time are made once, and then used by their operations. An assignment over
one, also over a value that holds it, and `Swag.init` on a value that exists need a trusted block: they write around the operations, which another
task can be running. No analysis of who has the storage is made, so the rule is the same for a local variable.

## Deadlocks

### One rule for everything that waits

Who holds a lock owes its release. A child owes its end to its group. Who has the sending end of a channel owes a
value or its closing, and who has the receiving end of a bounded one owes a free place. Who takes part in a barrier
owes its arrival. These are obligations. Every lock, group, channel, promise and barrier has a level, and:

> A task waits only for what is above everything that it still owes.

Around a circle of tasks that wait for each other, the levels would have to grow at each step and come back to the
first one. No such circle can exist. One comparison at each call replaces a search in the whole program.

The two ends of one channel share its level, and each can wait for the other. They cannot both be stuck: a channel
with at least one place is not full and empty at once. This is the only exception, it holds for one channel and not
for its level, and no task has both ends. A circle through a second channel still has to grow.

A stage of a pipeline has the ends of two channels, and waits for each one while it owes something to the other. The
level that `Swag.Level` gives to what holds its ends decides:

- who receives from one channel sends to a higher one, whichever of the two it waits for;
- who has the sending ends of several channels can wait to send to each one;
- who has the receiving ends of several channels cannot wait to receive from one of them.

The last two cannot both be right. One task sends to `first` then to `second`, and another one receives from `second` then from
`first`: when `first` is full, both wait. No level tells them apart, since each task only follows its own order. So a stage spreads
its work over several channels, and a stage with two sources is written in another way: the values of both kinds go through one
channel, or each source has its own task.

Follow a circle of such waits. A wait to send leads to who receives there, which can only wait to send, and higher. A
wait to receive leads to who sends there, which can wait to receive from lower, or to send. So the levels go down, then
turn once and go up, and never come back. Two channels for questions and answers need both orders at once, and are
refused. Everything that holds an end of a channel states the same level, or a function would not know what another one does.

The proof needs that a task that has started owes each thing that is waited for:

- A value that carries an obligation, such as a sending end or a promise, lives in a local, a parameter, a capture, or
  a struct that carries it too. It cannot be in a global, under a lock, in an executor or in a message, where nobody
  would owe it. A type tells it: a closure that captured a promise goes to a task, or stays in the function that made it.
- A function gives the promise that a parameter handed over, or moves it, before it returns: its caller counts on that.
- `never writes` keeps what is known of memory across a call. A call that starts a task, runs a loop in parallel, joins or waits can let
  another one run, on this thread for the `tls` storage, or under the lock that `waitUntil` gives back. So none of these can be made under
  `never writes`, and what was known of the `tls` and of the guarded storage is forgotten. A view of what the lock guards ends there too.
- What an error owns ends wherever a caller drops this error, under any lock. So the end of a value given to `fail` takes no lock and waits
  for nothing: this is judged at the `fail`, for a type that is known there. An error of a `catch` can fail again.
- A task ends what its closure owns, and a `join` waits for this too.
- An executor that runs one task after another has a level, and its running task owes it. Work that is submitted waits
  behind this task with all that it captured. So `submit` needs that the level of the executor is above what the work
  owes.

### Levels

- A module orders its own levels: `#[Swag.LevelOrder("Document", "Cache", "Pool")]`. A name stands for all the locks
  that have it.
- What a module imports is above it. The graph of the modules has no circle, so the orders of the modules fit together
  without knowing each other.
- Two modules of which none imports the other have no order. Who holds a level of one cannot wait for a level of the
  other.
- `where locks Cache` gives the lowest level that a function can take, itself or through its calls. The function is
  refused if a call takes a lower one than it says. A caller that holds a level needs it to be lower than this one.
- `#global #[Swag.NeverLocks]` gives `never locks` to each function of the file that says nothing about locks or waits, public or not.
  It is checked as the clause is, so that a function that takes a lock says so.
- Without `locks` nor `never locks`, a function can take any lock. It is called freely, but never by who holds one. So
  only what runs under a lock says what it locks: at most 13% of the functions, and not all the ones that lead to a
  lock. What is not said is refused, so that a forgotten clause cannot hide a circle.
- `never locks` leaves out the locks of the runtime, such as the one of the memory: the runtime calls nothing of the program
  while it holds them, so that they are above all the others. `never waits` leaves out nothing.
- Beside `drops T`, what a function says of its locks and waits leaves out the end of `T`, which generic code cannot know. Each caller adds the end
  of the real type, unless it `drops T` too. An owner that only knows `T` cannot take an object whose end takes a lock or waits when the end
  of `T` does not (`threads.drops_hidden.swg`).
- A request for memory counts as one of these locks, whichever allocator is there: nothing in a function tells what the program installed,
  and the verdict on a body does not depend on who imports it. So an allocator only takes locks of this level, which
  `#[Swag.Level("Swag")]` gives, and does not wait. It is refused in its own body.
- Under a lock of the level "Swag", nothing is taken: no other lock, no memory, and no wait. This belongs to the lock and not to the
  allocator. A task that has this lock and waits for `cache.lock`, beside one that has `cache.lock` and asks for memory, would
  stop both. An allocator that asks another one gives its own lock back before. Only a lock can have this level, since a channel or an
  executor waits for what a task does.
- The name after `waits` is a level or an executor: the lowest one that the function waits for. `where waits` alone says that it can
  wait for something without a level: a task, a promise, a group. Its caller has no lock, and says it too. A name that is neither a
  level nor an executor says the same.
- A lock in a local that no task ever has needs no clause: nobody else can wait for it. Taking it twice is still an error.
- `where locks Beta`, the name of a module, stands for all the locks of this module.
- Two locks of the same level are taken together by `Swag.lockAll`, which orders them by address, and takes the same
  one once.
- `tryLock` waits for nothing, and can be used at any level. What is taken still counts for the next waits. In a loop,
  it follows the rule of a lock, since trying again is a wait.

### Each way of waiting

| Wait | Rule |
| --- | --- |
| Lock taken twice by the same task | The same level is not above itself |
| `join` | The children wait only for levels above all that the parent owes at the `join`. The parent runs the children that nobody started |
| Callback under a lock | The type of the callback says what it locks. Without a clause, it is refused there |
| Channel | `Swag.channel!{T}(places)` makes the end that sends and the one that receives. Each one moves, and one task has it. Whoever has an end waits for the other end of this channel, and for another channel as the levels of what holds the ends allow. An end that is dropped closes, so that no wait is forgotten |
| Promise | `Swag.promise!{T}()` makes the end that gives and the one that waits. It has no level: whoever still has the end that gives waits for no promise, no task and no executor, and can take any lock. An end that is dropped closes |
| Barrier | `Swag.Barrier` is refused, since a task can leave without arriving. A barrier with parts comes when a program needs it: arriving and waiting are one operation. A task has one part, and a part that is dropped has arrived for all that follows |
| Condition | `lock.waitUntil(condition)` gives back its lock and takes it again, so this lock is the highest one held. The condition only reads what the lock guards, and is read again every few milliseconds. Nobody owes the change, so it needs a time limit. A promise or a channel, whose end is owed, replaces it elsewhere |
| Semaphore, device, process | Nobody owes the wake: needs a time limit, or a trusted block |
| Another executor | `waits <executor>`: refused from this executor, and from the ones above it. An executor has a level, as a lock has. No lock is held then, so that a function `on` an executor can take any lock |

A wait on a channel, a condition or a barrier occupies its thread. In the pool, the work that would end the wait may
be in the queue behind it. Such a function has `where waits`, and the pool refuses it. It runs on an executor that has
one thread for each task, until a task can leave its thread while it waits (language.parallelism.002). `helpUntil`
runs any work of the pool, and this work can wait for the task that helps: it is refused inside a task, and needs a
time limit elsewhere.

### What remains

A child that never ends, a device that never answers, two tasks that watch each other's atomics. A group can have a
time limit, and `cancel` reaches all of its children. The guarantee is about circles, and the reference must say so.

## Races on the meaning

A program without data races can still be wrong: it tests, another task changes the answer, and it acts. The compiler
cannot know what the program means, but the common forms can be seen in one function:

- **Stale value.** What is copied out of guarded storage is marked when the lock is released. A write to the same
  storage in a later scope of this lock, which depends on a marked value, is an error. The program tests again under
  the second lock, or writes `Swag.stale(value)` to say that an old value is right here.
- **Split update.** A `load` of an atomic whose value goes to a `store` of the same one is an error: `add` and
  `compareExchange` exist for this. A constant that says that something was done is right when the same lock covers the `load` and the
  `store`: the flag tested again under the lock.
- **Result that changes from run to run.** `never varies` promises that the result does not depend on the order of the
  tasks. It accepts partitions, reductions that give the same result in any order, and joins in a fixed order. It
  refuses locks, atomic reads, clocks and the address of an object as a value. The golden images and the compiler
  itself can ask for it.
- **Order of closing.** A resource bound to an executor is released there, and the executor ends after it.

## Values

A condition on values is written once, on the function that needs it, and each call shows that it holds. The compiler
knows what its tests, loops and clauses say, as differences between two numbers: `a <= b + 3`. It combines them in one
step, without a solver. What it knows about a value in memory is forgotten at each write that can reach it, and at each
call, unless the function `never writes`. A private function has this promise without a clause when its body keeps it. A
program that needs the value longer copies it in a `let` first. For the rest, the program has three
choices, all visible:

| Choice | Cost |
| --- | --- |
| Test the condition, and handle the other case | A test |
| Leave it: the function stops when it is false | A test that stays in the program, counted by `build --show-checks` |
| Write the steps with `Swag.prove`, each one following from the last | None in the program |

The second choice is for what the function itself does: an index, a division, an integer. The condition of a callee that the
call does not show is an error, since the callee keeps no test.

The index of an `Array` is one of these tests, and not a condition. Of the 11157 calls that index an `Array` in the compiler, 10894
are not proven, and only one of these in seven because a call before it made something forgotten. The others are indexes that come from
memory or from another function, which a clause does not help.

A step is proven where it is written, or refused. It is never a way to say that something is true: `Swag.assert` stays
a test. In a source that is not strict, nothing proves the step, and it is a test that no configuration removes.

The integers follow the same way: an operation that can overflow keeps its test, or the program chooses
`#wrap`, a wider type or a bound. std.compiler.050 removes the tests that a loop repeats. This has to come first: it
decides what the guarantee costs.

## Effects

An effect is one bit of the signature. The compiler requires the ones that the rules need. The others are promises
that a function makes when its callers want them:

| `never` | Refuses | For |
| --- | --- | --- |
| `panics` | Each test that is not proven | `opDrop`, callbacks of the system, audio |
| `allocates` | Each allocation | Audio, handlers of memory shortage |
| `waits` | Locks and waits | The window thread, audio |
| `recurses` | A circle of calls | The largest stack (std.compiler.049) |
| `varies` | What depends on the order of the tasks | Goldens, the compiler |
| `writes` | Each store that the caller can see, each event that ends a place of the caller, locks and waits, and the calls that do not promise it | Callers that know something of memory |
| `touches <disk, network, process>` | These calls | A module that only computes, `#run` (std.compiler.048) |

An `opDrop` can write its receiver and promise `never writes`, since nobody sees this value any more. Beside `drops T`, the promise
means "besides what the end of `T` does". Each caller adds the end of the real type, and takes the function for one that writes
when this end does not promise more, or is not known, as for what a closure captured. An owner such as `Own!{T}` can hold an object
that only starts with `T`. Giving it one whose end writes, when the end of `T` does not, is refused where the object is given.

Ending a value in place, by `Swag.drop` in a function that `drops` its type, follows the same rule. A call of a function that never comes
back writes nothing for its caller, since nobody reads it after: `#[Swag.NoReturn]` says it, or the body of a private function.

`never writes` leaves out the state of an allocator, which a value that ends changes. The fields of an object that implements
`IAllocator` are forgotten at each call, and a condition of a signature or of `Swag.prove` on them is an error.

What the compiler adds around a test that stops the program is no effect, except for `never panics`.

A module can state a promise for everything it exports. Who imports it then knows without reading it.

## Trusted code

```swag
#[Swag.Trusted("The buffer has 'count' elements: 'resize' is the only place that writes both")]
{
    return .buffer[index]
}
```

Only such a block can read or write an element of a `[*] T`, or give the address of one to something that trusts it, make a pointer from a
number or from another type, make a slice from a pointer and a count, as `p[0 until n]` does too, copy, fill or compare a count of bytes that is
not a constant that fits in what each address shows, by `Swag.memcpy` or by a function of `Core.Memory` such as `Memory.copy`, call a foreign
function, remove `const`, make a `Swag.IAllocator` from an object, which can release all that it gave at once, or leave a `lock` to be released elsewhere. The clauses of its function are checked like any other.
When the attribute is on a whole function, somebody read it instead of the compiler, and its clauses are believed, `never writes` and `never locks` included.
What it does under a lock that it holds is still checked. An allocator does no more than its interface tells, trusted or not.
The text says why the block is right, for the next reader. A `[*] T` can be moved and kept without it, and the bytes of a number can be read
one by one.

Only trusted code can turn off a test on which the memory depends, with `Swag.Safety(.BoundCheck, false)` or another value but `.Overflow`, `.Math`,
`.NaN` and `.Assert`. These four only leave a wrong number, and an index that comes from it still has its own test or its own proof. The attribute
decides, and not the tests of the build: each configuration refuses the same sources. The block then answers for the inline functions that
it calls too, since they lose the same tests.

What the compiler does itself follows the same rule: a function of `Swag` that takes an address without a bound is for trusted code, unless the types prove what is
there. So are `Swag.vecGather`, an atomic operation on a `[*] T`, a product of vectors in an object with too few bytes of numbers,
`Swag.init` for more objects than the address shows, and `Swag.setContext`, whose value every later call reads. `Swag.drop`,
`Swag.postCopy` and `Swag.postMove` are too, when the type has a function to run: the compiler ends, copies and moves each object once by itself.
`Swag.prefetch` is free, since it reads nothing. A new function of this kind is refused until the compiler says what proves its address.

A field of type `*void` in a strict source shows nothing, and needs no mark: it can stay after the end of what is there. In exchange,
each way to make something of it again is one of these operations: a cast to another type, a slice, `Swag.makeAny`,
`Swag.makeInterface`, a copy, a clear or a comparison of bytes, the call of a foreign function, and the call of
a function of a source that is not strict. The trusted code answers for what is there. A variable of this type still tells the end
of what it was given.

Trusted code believes the fields of its type: `Array` reads as many elements as its `count` says. In a structure with a field `[*] T`, strict code
therefore writes this field, a field that holds a whole number, and an interface, which can say who releases the block, only in the source of the
type or in trusted code. A whole number in a structure or an array that the field holds counts too, and each field of a union that has the address.
The rule holds for each way to write them: an assignment, a literal, a mutable address, a loop, a capture, a lent field. The type
can say the same of any other field with `readonly`, for all code. A structure that converts to another one with the same fields does not write
what the other one keeps for itself.

This holds for a structure that something in its module can believe: a source of the module that names the field with the address, or a source with
trusted code, or without the rules of strict code, that names the structure and has a function with a body. Any other one, such as `iovec` in the module of the system, is a
request that strict code fills, and the trusted block that gives it to a foreign function answers for it. The answer comes from the sources of
the module of the structure alone, so it is the same for each program that uses it.

Nothing tells which field of a union without a tag was written last. Outside of trusted code, only a field that takes any bytes can be used: whole
numbers and floats, and structures and arrays of them. Any other one could be an address that nobody made, a boolean that is neither true nor false,
or a number that only its type can write. A tagged union has no such limit, since its case is proven. For the same reason, an address without a type
is taken for a function in trusted code only.

A function that is dangerous to call for a reason that no clause says has `#[Swag.NeedsTrust("reason")]`. Strict code calls it, or takes its address, only in
trusted code. A constant, a default value and the first value of a field or of a variable of the program cannot name it, since no code is around
them. An operator cannot have the mark, and a method of an implementation has it only with the one of the interface.

A `Swag.Trusted` function declared in a strict source also needs trust at its call or address when its
signature takes a block pointer. The caller establishes the length the function assumes. The counted
memory operations keep their direct-call checks for a length the compiler can prove.

- The copies of the values of a slice are safe code: `Slice.copy`, `copyOverlapping`, `fill` and `clear` compare the counts, and take only values
  that hold numbers, with no address and no owner.
- A slice of several values made from a `*T` is refused in this block too (`strict_err_one_value`): the callers only know that it shows one value, so
  the parameter has to be a `[*] T`.
- An application refuses these blocks unless its `module.swg` accepts them.
- `swc audit` lists them for a module, or for each module of a workspace, with the functions that have `Swag.NeedsTrust`, and counts the files that are
  strict, the clauses, the pointer fields without a mark, and the calls in strict files of a name that such a function has. It reads the syntax only, so
  `build --show-checks` counts the tests that stay. Two runs can be compared, so that a change that adds one is seen.
- `swc audit` also lists each allocator of a source that is not strict, since nothing checks what this one locks.
- A module that is not strict counts as one trusted block.
- An agent that meets an error must not answer it with this block. The message never proposes it.

## Speed

### Why it can be faster than today

The analysis of the views adds 14 to 18% to the instructions of the semantic pass (std.compiler.029). Without the
summaries of the calls it adds 8 to 9%, but then finds a third of the errors: strict code gets this information from
the signatures. It judges a function after those that it calls, comes back up to four times to the ones that call each
other, and visits some blocks five times. After an edit of `swagscope`, the views and the releases take 0.72 to 0.84 s
(std.compiler.072). Keeping the summaries of the imports could save 0.6 s of it without any of this design, which has
to do better.

With complete signatures:

| Today | Strict |
| --- | --- |
| Order of the calls, groups that settle | None: each function alone, on any thread |
| Summaries computed for every function | Read from the signature: a word of bits, and a short list of places |
| Blocks visited until nothing changes | Two walks, with one step between them |
| Everything judged again after an edit | Only the bodies that changed, and the callers of the signatures that changed |
| Three analyses, each with its facts | One table of places, with one state each |

1. The first walk collects which variables are copied to each other, and what each block ends or assigns.
2. The variables that are copied to each other are joined, in nearly linear time. Each group then has its origins, and
   each event the groups that it ends.
3. The second walk checks each read. An assignment makes a variable good, an event makes it wrong, and nothing else
   does. What a loop does to a variable does not depend on how it was before, so one summary for each block is enough.

Joining costs precision: `a = b` gives both the origins of the two. A variable that shows several things in turn does not
pay it: its writes are first told apart, and only those that a same read can find share their origins. The work has a
limit that follows the number of instructions. Past it, the function is refused with the advice to cut it, and nothing
else is told of it: the checker never goes on without an end, whatever the types lead to.

A call costs what its signature says: one that ends nothing, keeps nothing and shows nothing opens none of its arguments. For
the others, the checker has to know what is behind an argument that can be an object of the type searched. Three rules keep
this work out of the size of the types:

- For each pair of a type and a type searched, the fields that lead from one to the other are listed once for the program.
  A pair is made at the first question, so the table has as many entries as the strict code asks for.
- What a search found behind a place serves the next call of the function that receives the same place. When the search read
  an address without a type, or what the code wrote far behind, it keeps what it read there: its answer serves as long as
  this is the same.
- From the second address on, the regions of one type share the list of their fields until the code names one of them. An
  address without a type of its own, as the state of a closure, stays apart in each region.

**What the result of a call can be.** A call gives an address whose object can be a part of several places. What the fields of this
object show is then what the same fields of these places show, and the checker has to tie them. The regions that can be in a place
follow from three rules: the ones that a call put there, those of each place that is itself inside it, and those whose type is that of
something it owns. The same goes for what the code writes in such an object: it is written at the same address of each place that the
object can be a part of, also when nothing reads the objects in between. Both are found as sets, one bit for each region or for each
thing written, that go from place to place until none grows. Then each address is tied to all that its set names. The variables that are
followed line by line, because they show only a constant at some of them, take part in it: a write through what a call gave is one of
each variable that this can be.

This loses no error:

- An error can only be lost when a tie is missing. A turn finds all the sets again from the ties that exist, and the turns go on as long
  as one of them adds a tie, joins two regions, or finds something more that the code reads. So at the end the three rules hold for all
  the regions as they are, and not only for those that some order visited.
- What is written goes from place to place by kind of address: those that show one type, or the one at the same offset when the region and
  the place are the same object. An address whose kind is not known counts as all of them.
- The sets only grow while a turn finds them, and nothing is tied before they are known. The order does not change them.
- Two things can narrow a rule from one turn to the next: a region of an unknown type receives one, and an address that could own what
  it shows turns out to own it. The ties made before stay. So the checker can tie too much, and refuse a right function, but it
  does not forget a tie.
- What bounds the work never drops a tie: the addresses of a region that has too many become one that shows all that they showed, and a
  function past the limit of the work is refused.
- What a call writes in a value goes to the last level that this value owns. From the fourth address on, its objects of one type are one
  region, so that types that own each other in a circle have an end.

**What goes with an object that the function made.** The callers read the clauses, and never the body. So the body is refused for all that a
caller would not understand, and both sides ask the same question, about the types of the places that the clause names. A view that is in the
object, or in what it owns, is understood in three cases:

- the clause names the address that shows the object;
- the clause names a list, or another place, that shows objects of this type, and nothing in this place can show the parameter or what the
  parameter leads to. Without this condition the callers would tie the place itself, and not the object;
- the object is the result, and none of the places that the signature names can lead to an object of this type.

A view behind a second object that the function made is never understood, nor one in an object whose type the place does not say, as an
interface. When the function has no clause because it is
private, the table says that the view is behind an object that the function made, and each caller ties one region that stands for all the
objects of the call: they show each other and what the function received.

This loses no error:

- An object that the function made is known by the call that gave it, and what a call finds later in this object counts as this object. What is
  perhaps such an object and perhaps the one of a parameter is judged as both.
- The parameters that go with an object are found as sets, one bit for each parameter, that grow until none changes. An object without a bit
  carries nothing, so nothing is lost when its views are not walked. All parameters from the sixtieth on share a bit, and this bit is
  always walked. An object that carries only what is refused already for the same instruction is not walked again.
- A walk stops at the first mistake, since the function is refused then. The same object, seen near and then further, is walked again.
- An object that another function made, and that came by a result, a structure or an address, is known by its place: no parameter and no global
  has it or leads to it, so that no caller has another way to it. It is judged as if this function had made it.

**How far a store goes.** The caller looks in the place of the clause, in what it owns, and in the objects that its views show. The body is judged by the
same words: the walk goes from the parameter through the steps of the clause, and then by one view. At each step, the region must have no
other way from the same parameter or global. Without this condition, a region that joins two objects would pass for the one of the clause.

- The table of a private function says which of the two distances a store has, in the place or in the objects that it shows, and if the
  function made the object. A store further than both is refused in the private function, since no line of the table says it.
- A store in a place that is one of several, by a choice or by what a call gave, is judged for each parameter and each global that has the place,
  and not for the nearest one alone. The parameters are read from the same sets as above, so none is missed.
- A loop can tell only at its end where an address leads, and the start of the next turn reads it. The code is then read again, until no
  instruction reads an address before the one that says where it leads.
- The bytes of numbers that leave the function in an object are refused as when they leave alone: the types of all that the function stored in
  a field are looked at, and not only the type of the field.

**Moves inside one parameter.** Two places of one parameter can be two objects, so that a view that goes from one to the other needs its clause
(`far.item keeps near`). The check of the clauses and the one of the bodies ask it by the same rule, `isMoveKnown` of `memory/self.swg`. Two moves need none,
because the callers assume them:

- Both places are elements of the block that one field `[*] T` has, as in `Array.swap` and `HashTable.remove`. A call that can write a list can give
  its elements another order. A clause `.buffer keeps .buffer` would say nothing more. The elements of a slice still need theirs, as `values keeps values`.
- Both places are in hidden fields, and no strict code of the module calls the function. For another module, a hidden field is the whole object.

A generic function is checked for each of its instances, as today. The calls of a function with an erased parameter
(`T is Bound`) share one body, which reads the parameter as its bound: this body is checked once, with the clauses and the
fields of the bound, and each call is judged with its own arguments. A `#run` block whose value is known leaves no code in
the program, so it is not checked; the functions that it calls are.

### Limits that the design accepts

| Measure | Limit |
| --- | --- |
| All the safety analyses of a strict module | Half of the instructions of today's analyses on the same module |
| `sema` on `core`, `gui`, `pixel`, `swagscope` | Not slower than today |
| After an edit in one body | Nothing for the functions that did not change |
| Tests of values in `release-safe` | 3% on the median of `bench`, and 10% on the worst one |
| Functions with a clause to write | One in four over the workspaces. A module over two in five says why |
| Any rule | A cost nearly proportional to the size of the function |

These are goals. A [prototype](measures.md) of the memory checker takes 11 to 25% of the instructions of today's
analyses, which leaves room for the others. The tests of indices and integers cost 17% on the median and 75% on the worst
program, far over the limit, until the compiler proves most of them (std.compiler.050). A rule that cannot be checked in
this budget becomes a statement that the program writes.

## For the agent that writes the code

- An error names the clause that is missing, where it goes and its exact text, as an edit that `swc fix` can apply.
  When two answers are right, such as `Up` or `Handle`, the message gives both and what each one means.
- `swc fix --clauses` writes the clauses of existing code. The analyses of today already find them: they become the
  tool that proposes, and the new checker the one that decides. A wrong proposal can only be refused. It leaves out what
  these analyses do not know: locks, waits, effects, `lends` and `drops`. It writes `never writes` only where a caller needs it to prove
  one of its tests, and on what this function calls.
- A clause that says too much is accepted, and its callers pay for it: `ends any Wnd` on a function that ends nothing
  makes them take their views again. `swc audit` lists the clauses that the body does not need.
- A changed clause of an exported function is a change of its interface, and is reported as one.

## Compared with Rust

This compares safe Rust, without `unsafe`, with what strict Swag aims at. Rust gives its side today, but for the known
defects of its compiler. The other side is a design.

| | Rust | Strict Swag |
| --- | --- | --- |
| Release, views, null, initialization | Proven | Proven |
| Data race | Proven | Proven |
| Two writers in one task | Refused, outside of `Cell` types | Accepted, when nothing ends |
| Tree with links to the parent | `Rc` and `Weak`, indices or `unsafe` | `Up`, without a test |
| What a signature says of its views | Lifetimes, often inferred | Places, often the default. More clauses, for locks and tasks |
| Deadlock between locks, joins and channels | Not checked | Proven |
| Lock held during a wait | Not an error of the language | Refused, unless the levels allow it |
| Stale value, split update | Not checked | Refused inside a function |
| Integer overflow in release | Wraps, unless the build asks for the test | Proven or tested |
| Index | Tested | Proven or tested, and the audit counts the tests |
| Function that never stops with a panic | No check in the language | `never panics` |
| What unchecked code a program holds | `unsafe` can be searched, tools list it | Part of the compiler, with the imports |
| Confidence in the rules | Years of use, formal models of a part, an interpreter that looks for faults | To be built: see below |

The last line matters most. Rust earned its guarantee. A new set of rules has holes until many programs tried to find
them: one review on paper found [twelve](counterexamples.md) in the first version of this design. They are closed above, and the next ones
are not known.

## Validation

- **Attack.** The compiler has a generator of programs and an interpreter of its IR. A third part makes the
  interpreter remember who owns each byte, which task touched it last and after which event. A program that the
  checker accepts and that breaks one of the rules there is a hole. The schedules of the tasks are chosen by the test,
  not by the machine.
- **Corpus.** `tests/safety/corpus` gets the classes that it leaves out today: races, deadlocks, lost wakeups, stale
  values. Each has programs that must be refused and programs that must be accepted.
- **Both ways.** Each rule that is removed from the checker must make a test fail.
- **A model on paper.** The places, their states and the levels are written as a small set of rules in the reference,
  with why each fault of the first table cannot happen. An agent that did not write the checker looks for a
  counterexample.
- **Real code.** The defects of this repository that were races or uses after release are written again as tests: the
  design must refuse them.

## Not chosen

| Idea | Why not |
| --- | --- |
| Exclusive mutable references everywhere, as in Rust | Refuses correct programs in one task. Interfaces with trees fight it all the time |
| Inferring everything, as today | Needs the whole program, takes longer, and cannot give a guarantee |
| A solver for the conditions | Its time cannot be foreseen, and a small edit can change its answer |
| Counting references everywhere, or a garbage collector | Costs at run time, and does nothing against races and deadlocks |
| Only messages between tasks, without shared storage | Copies images and geometry that several tasks can read in place |
| Finding deadlocks at run time | Finds the ones that happen, on the machine where they happen |
| A closure or an interface that an object keeps shows an object, and never an element of a collection, so that `ends any T.f` leaves it | It accepts storage that ended, in two ways. The field can own the objects that it releases. And the place that keeps the closure cannot refuse an element: it does not know what its caller gave, and the caller does not see the closure. The case is `memory.kept_unknown.swg` |

## Decisions

### Taken

On 2026-12-24, by the owner, with the [measures](measures.md):

1. **Clauses after `where`**, and not attributes. The rest uses attributes that exist or follow their form.
2. **The guarantee is in `release-safe`.** The tests cost 17% on the median, too much for `release`. On 2026-12-31 the
   owner settled that strict safety never adds a test to a program: `release` against `release-safe` alone does.
3. **Windows end between two events.** The classes, such as `ends any Wnd.items`, stay in the design, but a handler does
   not need one.
4. **Private functions have no clause.** This costs an order inside a file, and the clause of one function in five.
5. **`locks` is said only by what runs under a lock.** The first idea was that a lock of an imported module needs no
   clause. It had a hole: a callback of an application can take a lock of `gui` that `gui` holds while it calls it, and
   its signature would not have said so.
6. **One function in four can need a clause**, where the first limit was one in five. A tool writes them.
7. **`Children!{T}` holds the objects that have an `Up` field**, and the collections of `core` stay as they are. The other
   choice was that each collection calls the compiler to tell its elements who owns them.
8. **`never writes` keeps what is known of memory across a call.** Without it, a loop on `list.count` that calls
   `elementAt(list, i)`, which needs `index < list.count`, would test again at each turn.
9. **`lends <place>` alone** says that the loan ends with the call: a `parallel for` has no group to name.
10. **`func|#move name|`** gives a value to a closure, which releases it. The closure is then a `Swag.MovedFunc!{F}`, that
    cannot be copied, and a task that receives it owns it. The bytes that a closure can hold stay 64: a larger value goes
    into an `Own`.
11. **A text that does not fit in an error is cut.** An error owns a copy of its fields `string`, in 760 bytes for all of them. A
    longer text loses its end, at the last whole character that fits, and never stays a view of the place where it was made.

On 2026-12-25, by the owner:

12. **No clause for storage that no signature shows.** In `gui`, most of the clauses `ends any` named a private list, that the reader of the
    signature cannot see. The functions that hold a view of such a list pay for it: each call ends this view, unless the callee says `never
    writes` or cannot reach the list.
13. **A theme ends between two events**, as a window does. The last style that leaves a `Theme` gives it to its `Application`, which
    releases it once the event is over, so that a function that measures a control ends no theme. A style without an application, or
    that outlives it, keeps the themes that it left until it ends itself.
    A timer ends in the same way: `Application.removeTimer` stops it at once, and it is released when the event is over.
    A dialog, a menu and an option sheet run their loop inside an event. The frames of this loop reach no release by their calls: only the
    outer frame releases, so that a function can open a dialog, and read its window and the answer after it, without a clause.
14. **`ends released` names all that the application changes or releases between two events**: windows, themes, timers, images,
    items of lists, menus and tabs, with the application, the painter and the fonts. `gui` declares it once as a
    [group](#clauses). The public functions that reach a release are `Application.run`, `runFrame`, `runHostedFrame`, `runSurface` and
    `renderViewImage`. A function that opens a dialog is not one of them.
    By the lead of the work: the group is a declaration that any module can make, and not a word of the language.
15. **`x keeps y` names `y` and what `y` owns**, and no longer what a view of `y` leads to. To keep what a view shows, the clause names this
    view: `path keeps step.next`. When `y` has nothing of the type that is kept, by itself or in what it owns, the clause is about what
    its views show, and the body can keep nothing else. In a generic function, `keeps value` for a `value: *T` means the object and what its views
    show, since the signature cannot name the fields of `T`. A clause that names the wrong object no longer passes.
16. **`where result keeps y` says that the result is a new object that shows `y`**, as a page that its function makes for a window.
    `result from y` still says that the result is `y` or something that `y` leads to: a wider meaning of it would refuse 259 functions.
    A clause has one distance here: the new object, or what it owns, shows `y` itself. What `y` owns has its own name
    (`result keeps y.items`), as has what a view of `y` shows (`result keeps y.style`). What the new object only shows must show nothing
    that a clause would have to name. A function that returns a new object or an old one writes both `result keeps y` and `result from y`.
17. **The current culture is one shared value, read only and replaced whole.** `currentCulture()` gives a `*const CultureInfo` that never
    changes nor ends, and `setCurrentCulture(culture)` puts a copy of another one in its place, with one atomic store. The other choice was one
    culture for each thread: a program that sets its culture in `main` would have found `en-US` again in its tasks, without an error. An
    operation reads the culture once, so that a number never mixes two of them. A culture that is replaced stays in memory until the end of the
    program, since a thread can still read it: they are few, and a program that needs many of them gives a `CultureInfo` to what formats.
18. **`where <what ends> apart from <parameter>, ...` says that a call ends nothing that these parameters show.** A public function writes
    it, as `where html.buffer apart from target`, and each call proves it. The checker reads the body of a private function instead. Without
    the clause, a function that ends a part of one argument loses its views of every other argument of a type that can lead there.
19. **An `impl Interface for Type` is written in the module of the interface or in the module of the type**, and nowhere else. A module then
    knows each implementation that can stand behind a value of its own interface and type. The workspaces already respect it.
20. **A closure stored in a field captures only values, or objects that only the group of `ends released` ends.** This is for strict code. A
    captured object that anything else can end would be reached after its end, since the type of the field says nothing of what is captured.
    The half on the group comes with the sweep, and until then such a capture is refused: the group says when a window ends, and an object
    that outlives the window and has the closure would still call it after the release (`memory.closure_stays.swg`).
21. **`#[Swag.NeedsTrust("reason")]` marks a function that is dangerous to call.** Strict code calls it only in a trusted block, and the error gives
    the reason, as the size of a buffer that the caller answers for. The mark says nothing of the body, which is judged as any other. It is for
    what no clause can say: a call of the system, or an array that is given with numbers that nothing wrote. The other choice was to trust
    these functions as a whole, and then a strict caller could give a false size without an error.
22. **`where lends work`, for a closure, says that several tasks can run it before the call returns.** The closure that a strict caller gives is
    then checked as the body of a `parallel for`. `where lends work to group` says that one task of this group runs it. One closure that adds to
    a variable is right with one task and a race with two, so the clause that says nothing has the careful meaning. A function that gives a
    closure to one task and waits for it, without a group, cannot say so; no function of the libraries or of the applications does it.

On the same day, by the lead of the work, from the questions of the agents:

- **A strict function has the errors of the strict checkers only.** Today's analyses do not report in it, once the checker of
  the memory judges each event that they judge.
- **A field `string`, slice, `any` or interface without a mark** makes its struct a view. Only `*T` and `[*] T` need a mark.
- **`never writes` is one bit.** A function that fills a variable of its caller does not have it, even when it is private.
- **`Swag.BoundTo("g_Ui")`** binds storage to an executor, as `Swag.GuardedBy` binds it to a lock. The body of a task runs on the
  executor that its `submit` names, when the closure is written there. A private function runs where what it uses is bound.
- **A lock without a level** is taken alone, or under a lock of a module that imports this one.
- **A `*void` shows nothing.** A field of this type is kept without a mark, and what makes something of it again is for trusted code
  only.
- **A private function that another source calls has clauses.** This happens for a private method of a type whose methods are in
  several sources, and through inline code. The sources are checked apart, on any thread, and must say the same each time.
- **The bytes of numbers leave a function only through a view of these numbers that it received**, else in a trusted block. The
  other choice was that each `string` and each slice of `u8` can show every block of numbers of an argument: 316 more lines were refused in
  the compiler, 607 in `pixel`, 225 in `gui` and 5 in `swagvault`, all in code that is right. The rule that was taken refuses the callee, asks
  nothing of its callers, and refuses no more function in `core`, the compiler, `pixel`, `swagvault` and `gui`, with every source strict.
  No type other than bytes needs it: a strict function cannot read a view of numbers as another number.

### To take

1. **End of the old rules.** Whether code that is not strict stays in the language once the workspaces are migrated.
