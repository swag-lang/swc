#global private
#global #[Swag.StrictSafety]

/**
# Borrowing

A **view** is a value that reads storage it does not own: a pointer, a
slice, a 'string', an 'any', an interface, a closure capturing by address. Swag has one
rule about views, and the compiler enforces it on every program:

> A view must not outlive the storage it views.

Nothing has to be written down for this. There are no lifetime parameters, no borrow
sigils, no ownership annotations: the compiler infers what it needs from the code as
written. What it cannot prove, it says nothing about.

The rule is part of the language, not of the sanity tooling. '#[Swag.Sanity]' and
'buildCfg.sanityGuards' select which *proofs of a runtime fault* the compiler attempts —
use after free, use after move, a read of uninitialized storage — and none of them
reaches the rule below. A guarantee a caller can switch off is not a guarantee, so
whether a program is accepted never depends on an attribute.
*/

/**
# Escaping the Frame

Function-local storage dies with the frame, so a view of it must not leave: not through
a return value, not into a global, not through a caller-visible pointer, not inside a
closure that itself escapes.

This includes views of what a value OWNS. A local 'Core.String' frees its buffer when it
drops, and a local drops at the end of its scope, so a 'string' view of it dies with the
owner even though the buffer lives on the heap.
*/
tls var borrowGlobalBuffer: [4] u8
tls var borrowGlobalValue:  s32

#test
{
    func makeView()->[..] const u8
    {
        // var buf: [4] u8
        // return cast([..] const u8, buf)  // Uncomment: error, the view outlives 'buf'
        return cast([..] const u8, borrowGlobalBuffer)     // A global's storage is fine
    }

    Swag.require(makeView().count == 4)
}

/**
A temporary is the same story with a shorter life: a result returned by value has no name,
so it dies at the end of the statement that built it. So does every field, array element and
owned buffer reached through it, whether by 'ref', by a conversion to a view or by a method.
Using such a view inside the statement is fine; binding or returning it is already too late.
Name the owner first, or copy the field.

Each outcome of a conditional or of 'orelse' is judged on its own, so one branch that lives
long enough does not excuse the other. A box is a view too: an 'any' or an interface built
from a result that has a drop would outlive its value, and is rejected the same way.

A 'for' loop keeps the temporary it iterates until the loop ends, so the body can name views
of its elements. Those views cannot leave the loop.

An error leaves the function like a returned value, so what it names has to outlive that
function: 'fail' rejects a message built from a local or a temporary. 'Core.Errors.mkString'
copies the text into storage that travels with the error.
*/
struct BorrowParcel
{
    label: [4] u8
    size:  s32
}

impl BorrowParcel
{
    mtd opDrop()
    {
        .size = 0
    }

    mtd const view()->[..] const u8
    {
        return cast([..] const u8, .label)
    }
}

#test
{
    func makeParcel()->BorrowParcel
    {
        var result: #returntype
        result.size = 3
        return result
    }

    // let size = ref makeParcel().size        // Uncomment: error, the parcel is already gone
    // let label = makeParcel().view()         // Uncomment: the same error, through a method
    // let boxed: const any = makeParcel()     // Uncomment: the same error, through a box

    Swag.require(makeParcel().view().count == 4)     // The view ends with its statement
    let size = makeParcel().size     // A copied field borrows nothing
    Swag.require(size == 3)

    let parcel = makeParcel()     // Name the owner, and its views live as long as it does
    let label  = parcel.view()
    Swag.require(label.count == 4)
}

/**
Storage the RUNTIME keeps counts too. 'Swag.setContext' installs a pointer to what it is
given, so handing it a frame-local context and leaving without putting the previous one
back is rejected: every later 'Swag.getContext' would read recycled stack. The scoped spelling
is what makes a local context legal — take the current one, install the changed copy,
restore the original before the scope ends — and it is what 'Core.withAllocator' is built
on.
*/

/**
# Across Calls

The rule is not confined to one function body. Each function carries a summary of what
it does with the storage its parameters view: whether the result borrows a parameter,
whether the callee keeps one, whether it frees one, whether it can move what a parameter
owns. Summaries are inferred, never written, they chain through wrappers, and they cross
module boundaries in the generated module API (the 'Swag.BorrowSummary' attribute).

The call site is then judged against what was really passed in. Wrapping a borrowing
function does not hide the borrow.

A foreign function has no body to infer from. Without 'Swag.BorrowSummary' it is taken as one that
keeps nothing and returns nothing of its parameters, so write the attribute on one that does.

On a function with a body, the attribute adds the parameters that it says are returned or kept to what the
compiler infers. It never takes anything back: 'Swag.BorrowSummary(0)' on a function that keeps its parameter
changes nothing for its callers.

A function can also reach the storage of its caller through a global, and keep an address that it finds there.
Storing a view in the caller's memory, calling such a function, then clearing the view is an error, since the
address is already copied. This is inferred from the body. A written 'Swag.BorrowSummary' states that it can
happen, on a foreign function too, unless it says 'observesExternal: false'.
*/
#test
{
    func passthrough(p: *s32)->*s32
    {
        return p
    }

    func wrapper(p: *s32)->*s32
    {
        return passthrough(p)     // Inherits the summary of 'passthrough'
    }

    func caller()->*s32
    {
        // var v: s32
        // return wrapper(ref v)  // Uncomment: error, borrows a local through the chain
        return wrapper(ref borrowGlobalValue)     // Caller-owned data flows through
    }

    Swag.require(caller() == ref borrowGlobalValue)
}

/**
An aggregate can carry several independent borrows. Every parameter origin is kept in
the summaries, and local borrows are tracked by field path, so assigning a sibling field
neither hides nor inherits another field's borrow. Constant array indices are tracked
independently; a dynamic index conservatively overlaps every element.
*/
#test
{
    struct Views
    {
        #[Swag.View]
        local:     *s32
        #[Swag.View]
        globalPtr: *s32
    }

    var local: s32
    var views: Views
    views.local     = ref local
    views.globalPtr = ref borrowGlobalValue
    Swag.require(views.globalPtr == ref borrowGlobalValue)
}

/**
# Arguments a Callee Keeps

A callee that stores its parameter into storage outliving the call makes any borrowed
argument escape, whatever happens to the call result. Storing one parameter into storage
reachable from ANOTHER — 'container.add(ref item)' — is summarized as a pair, and the call
site errors whenever the container provably outlives what was stored in it: a global
container, or a local container declared in a shallower scope than the borrowed source.

Reaching into a container counts even when it goes through the container's own heap
buffer. A '[*] T' held by a value with an owning lifecycle addresses memory that value
frees when it dies, so a store through it — directly, through a local, or through an
accessor method — is a store into the container. That is what makes filling a collection
of views from a per-iteration owner an error:

```swag
var set: HashSet!{string}
for line in lines
{
    var key: String = build(line)
    set.add(key)     // Error: 'set' outlives 'key', and it keeps a view of it
}
```

A plain '*T' field is deliberately not treated this way: a single-object pointer inside
an owner is just as often a back-reference to something it does not own.
*/
tls var borrowGlobalStash: maybe *s32

func borrowStash(p: *s32)
{
    borrowGlobalStash = p     // Legal here: 'p' is caller-owned. Judged at call sites.
}

#test
{
    func caller()
    {
        // var v: s32
        // borrowStash(ref v)  // Uncomment: error, the callee keeps the borrow
        borrowStash(ref borrowGlobalValue)     // A global outlives everything
    }

    caller()
    Swag.require(borrowGlobalStash == ref borrowGlobalValue)
}

/**
# Storage That Moves Under a View

Outliving the storage is not only about scopes. A container that grows, shrinks or is
released moves the very bytes a view was reading, and the view is stale from that moment
even though its owner is still perfectly alive.

The compiler knows which methods can do this: a method that hands what its receiver owns
to the allocator — directly, or through any chain of calls — is summarized as one that
can move the payload. A method that only reads or assigns fields is not, and a 'const'
method cannot be. Taking the view again after the change is the fix.

A method that drops elements of that storage counts too, even when the storage stays in
place. 'removeAt', 'removeBack' and 'clear' end the life of the elements they remove, and the
next element may take their slot. The rule does not tell one element from another, so a view
of any element is stale after such a call. Elements that own nothing are not concerned.

```swag
var text: String
text.append("hello")

let view = text.toString()     // A view into 'text's buffer
text.append(" world")          // Error: 'append' can move that buffer...
Console.print(view)            // ...and this reads the old one
```

The variable of a loop is a view of the element it visits, and so is a variable bound to it.
Copy the element when it must survive the change:

```swag
for choice, index in list where choice.key == "hex"
{
    let kept = #copy deref choice     // 'let kept = choice' would be another view...
    list.removeAtOrdered(index)       // ...and this line an error
    list.insertAt(0, kept)
    break
}
```

Two things are deliberately not affected. A view of the value ITSELF — a pointer to it, or
an interface built from it — keeps addressing the same slot however much the payload is
reallocated: it is the handle the change is made through, not something the change
invalidates. And a value that merely *reaches* the container is not a view into it: a
factory method handing back a fresh object that holds a back-reference to its receiver
survives any reallocation of what that receiver owns. Only a result read OUT of the
payload goes stale, and the summaries record that as a separate fact.

Which paths reach the read is part of the question. A read standing in a sibling arm of the
change — the other half of an 'if', another case of a 'switch' — reads nothing the change
moved, because no path leads from one arm to the other. Inside a loop those same two arms
are not exclusive at all: one turn takes one and the next turn takes the other, so there
the change is judged.

Who owns the storage makes no difference here. A global outlives every frame, so a view of
one can never dangle by outliving its owner — that is why the rules about ESCAPING leave
globals alone — but growing a global container moves the very bytes a view was reading,
exactly like growing a local one, and both are rejected. What is judged is one function
body at a time: a global changed by some other function, while a view taken here is still
live, is beyond what the compiler can see, and it stays silent rather than guess.

## Saying Which Pointer Owns

What a value owns is read from its fields. A '[*] T' buffer inside a type with a lifecycle
of its own — an 'opDrop', say — is owned storage. A plain '*T' field is not: nothing tells
a child node from a back-reference to a parent or a callback target, and treating every
pointer as an owner would report borrows that do not exist.

What the code does can still show it. When the 'opDrop' of a type releases the block that a
plain field leads to, a view of this block ends with the value, and with each method that
releases the same block.

'#[Swag.Owns]' on the field removes the doubt. The pointee then lives and dies with the
struct exactly like a buffer does, and a pointer read out of the field is a view that a
releasing or replacing method invalidates.

```swag
struct Tree
{
    #[Swag.Owns]
    root:   *Node      // Released by the tree
    parent: *Tree      // A back-reference: not owned, never invalidated
}

let node = tree.root
tree.clear()           // Error: 'clear' releases what 'root' owns...
Console.print(node.value)   // ...and this reads it
```

The mark is held to its word at the declaration: it needs a field that is a pointer, a list
of pointers or an interface, and a struct that declares an 'opDrop', the one place where what
the field owns can be released.

A list of pointers with the mark, as an 'Array!{*Node}', owns the objects too. A clause can name
a field of each of them after the list: the call then ends what this field owns in any object
of this list, and in no other object of the same type.

```swag
struct Forest
{
    #[Swag.Owns]
    trees: Array!{*Node}
}

mtd clearNames()
    where ends .trees.name      // The name of each node of the list, and not the nodes
```

An interface with the mark owns its object. The interface must have a method that releases this
object, which says 'drops' of the interface itself.

```swag
interface IDecoder
{
    mtd destroy()
        where ends me
        where drops IDecoder
}

struct Player
{
    #[Swag.Owns]
    decoder: maybe IDecoder     // 'opDrop' calls 'destroy'
}
```

A pointer handed to the field joins what the struct owns. A method that allocates a node,
stores it in the marked field and returns it therefore returns a view of its receiver,
with nothing more to write, and that node is invalidated by the same calls.

```swag
let leaf = tree.plant(7)    // 'plant' stores the new node in 'root' and returns it
tree.clear()                // Error: 'leaf' is part of what the tree owns
Console.print(leaf.value)
```

A chain of nodes is owned as a whole through its head: the links between nodes are left
unmarked. Emptying the owner invalidates every node, while removing one node releases the
pointer handed to the removal and no other, so a pointer to a different node stays valid.

```swag
let first  = list.addBack(1)
let second = list.addBack(2)
list.remove(first)          // Releases 'first' only
Console.print(second.value) // Fine: 'second' is still in the list
Console.print(first.value)  // Error: 'first' was released by 'remove'
```

The mark also makes a release final. A method that frees the pointee and leaves the
pointer in the field has released that field for its callers: freeing it again, or
reading through it, is an error. A method that clears or refills the field after
releasing it leaves nothing behind, and the drop of the owner is never counted as a
second release.

```swag
box.giveUp()                // Frees 'item' and leaves the field as it was
box.giveUp()                // Error: 'item' is already released
```
*/

/**
# Iterating and Mutating

The same rule inside a loop is what other languages call iterator invalidation. A loop
reads a snapshot of the collection, so adding to it, removing from it or clearing it
while it is being iterated is an error.

Iteration is tracked at the storage level, so mutating a sibling field of a shared owner
is fine. Mutating and then leaving the loop right away — the find-then-remove-then-return
shape — is fine too: the snapshot is never read again.
*/
#test
{
    var values: [4] s32
    var total:  s32
    for v in values
    {
        total += v
    }

    Swag.require(total == 0)
}

/**
# What the Rule Does Not Do

It never guesses. Where the compiler cannot see the whole story — a pointer whose
provenance is opaque, a conditional release the flow state cannot follow — it stays
silent rather than reject a correct program. A missed case is a bug in the analysis; a
rejected correct program would be a bug in the language.

There is no opt-out, so there is also nothing to reach for when a program is rejected:
the answer is always to make the storage really outlive the view. Own the data instead
of viewing it, move the storage to where it lives long enough, or take the view again
after the change.
*/
