#global #[Swag.StrictSafety]
#global private

/**
Swag supports both copy and move semantics for structures. In this example, we demonstrate these concepts using a 'Vector3' struct. Although a 'Vector3' typically wouldn't require move semantics (no heap allocation), this illustrates how these features can be implemented and used in Swag.
*/

struct Vector3
{
    x, y, z: s32 = 666
}

impl Vector3
{
    // Called after a copy; customize post-copy behavior here.
    mtd opPostCopy()
    {
        .x, .y, .z += 1
    }

    // Called after a move; customize post-move behavior here.
    mtd opPostMove()
    {
        .x, .y, .z += 2
    }

    // Called before destruction; place cleanup here if needed.
    mtd opDrop() {}
}

#test
{
    var a = Vector3{}     // Default init.
    var b = Vector3{100, 200, 300}     // Custom init.

    // Copy semantics: drop 'a' (if needed), copy 'b' to 'a', then call 'opPostCopy' on 'a'.
    a = b
    Swag.require(a.x == 101)
    Swag.require(a.y == 201)
    Swag.require(a.z == 301)

    // Move semantics with '#move': drop 'a' (if needed), move 'b' to 'a', then call 'opPostMove' on 'a'.
    // With 'opDrop' present, 'b' is reinitialized to defaults (666).
    a = #move b
    Swag.require(a.x == 102)
    Swag.require(a.y == 202)
    Swag.require(a.z == 302)
    Swag.require(b.x == 666)

    // '#nodrop' skips the initial drop of 'a'.
    a = #nodrop b           // Copy without dropping 'a' first.
    a = #nodrop #move b     // Move without dropping 'a' first.

    // '#relocate' is the raw relocation used by container internals: the target is treated
    // as uninitialized (no drop) and the source is abandoned (no reinitialization). Use with care.
    // A local source is never dropped on its abandoned bits: when its lifetime provably ends at
    // the relocation, its scope drop is skipped; otherwise it is reset to its defaults, like a
    // '#move' source, before its later drop.
    a = #relocate b
}

/**
# Explicit Copy Expressions

Use '#copy value' to construct a distinct value at an expression site. In particular,
'consume(#copy value)' lets an argument use its own storage when another argument or a
callee can modify the original. The operand is evaluated once. The copy runs 'opPostCopy'
and is destroyed when its temporary lifetime ends, unless its ownership is transferred.
The original keeps its value and ownership. Types marked 'Swag.NoCopy', and owning types
without a copy operation, cannot be copied this way.

The copy has the same meaning as an ordinary value copy. Copying a pointer copies the
address; copying a slice copies its header. Neither duplicates the pointed-to data.
Stored pointers and copy hooks can still create aliases. The dynamic value-borrow guard
and the static lifetime checks still apply. '#copy' requests a copy; it does not bypass
aliasing or lifetime checks.
*/

#[Swag.NoInline]
func readSnapshot(value: Vector3, original: *Vector3)->s32
{
    original.x = 0
    return value.x
}

#test
{
    var original = Vector3{10, 20, 30}
    let observed = readSnapshot(#copy original, ref original)
    Swag.require(observed == 11)
    Swag.require(original.x == 0)
}

/**
# Drop Elision

When the source of a '#move' is a plain local that is provably never used again — no
read or write after the move, no taken address, no capture, and a move that always
executes when its scope exits — the compiler elides both the reset of the source and
its scope-exit drop: 'opDrop' is then NOT called on the reset value. A program can
therefore not rely on counting the drops of fully consumed locals. Any use after the
move (or any use the compiler cannot prove harmless) keeps the documented
reset-then-drop behavior.

Returning a named local moves it out the same way: the value is transferred to the
caller, 'opPostMove' restores its invariants in the caller's storage, and the local's
own drop is elided — the resource is released exactly once, by the caller. Only a
local still observed after the return — by a 'defer' body or a closure — cannot move:
the return then deep-copies through 'opPostCopy' and the local drops normally.
*/

/**
# Move Expression Positions

An explicit '#move' can transfer into a variable declaration, assignment, call parameter,
struct-literal field, array-literal element, conditional branch, or return. The result has the
value's type; it does not store a move reference. The '#move T' type itself remains restricted
to function parameters.

Returning '#move place', where the place outlives the return -- a field, a global, a pointee --
hands its value to the caller the same way: the return storage takes it with 'opPostMove' and
the place is reset, so the value keeps one owner.

Literal operands are evaluated in source order, including named fields written out of
declaration order. Evaluating '#move source' constructs an owned value, runs 'opPostMove',
and resets a source with 'opDrop' to its defaults. Without 'opDrop', the source is abandoned
under the ordinary lifecycle-safety rules. A source that cannot be reset to defaults cannot
be moved this way. Later operands therefore observe the reset source. If a later operand
fails, completed owned temporaries are destroyed in reverse order; the literal is not
completed, and the earlier sources remain moved-from.

A conditional evaluates only its selected branch. A '#move' branch transfers its source;
an unmarked lvalue branch copies and must support copying. A newly constructed branch gives
its value to the result. Neither an unselected move nor its cleanup runs. A conditional
containing a transfer produces an owned result, which a surrounding declaration, assignment,
return, or literal can adopt. 'opPostMove' also repairs values relocated from temporary storage
to their final destination; a program must not rely on a fixed number of these repairs.
*/

struct MovedField { value: Vector3 }

impl MovedField
{
    mtd takeValue()->Vector3 => #move .value
}

#test
{
    var source = Vector3{1, 2, 3}
    let field  = MovedField{#move source}
    Swag.require(source.x == 666)
    Swag.require(field.value.x > 1)

    var first  = Vector3{10, 20, 30}
    var second = Vector3{40, 50, 60}
    let values = [#move first, #move second]
    Swag.require(first.x == 666 and second.x == 666)
    Swag.require(values[0].x > 10 and values[1].x > 40)

    var left     = Vector3{100, 200, 300}
    var right    = Vector3{400, 500, 600}
    let selected = left.x < right.x ? #move left : #move right
    Swag.require(left.x == 666)
    Swag.require(right.x == 400)
    Swag.require(selected.x > 100)

    var holder = MovedField{Vector3{7, 8, 9}}
    let taken  = holder.takeValue()
    Swag.require(taken.x > 7 and holder.value.x == 666)
}

/**
# Ownership And The Copy

A struct that declares 'opDrop' owns what that method releases, so it states no copy: a
bitwise duplicate would leave two values releasing the same resource. Nothing has to be
written for that; declaring 'opDrop' is the declaration.

```swag
struct Owner
{
    handle: maybe *u8
}

impl Owner
{
    mtd opDrop() { /* releases 'handle' */ }
}

var a: Owner
var b = a           // error: 'Owner' owns what its 'opDrop' releases
var c = #move a     // the transfer is accepted
```

Declaring 'opPostCopy' beside it opts the copy back in, because it is where the type says
what a duplicate owns. The rule reaches through members: a struct holding a value that owns
a release owns one too, and states no copy either, unless the member!{s} type declares its
own 'opPostCopy'.. '#[Swag.NoCopy]' remains the way to refuse a copy for any other reason.

A generic type decides per instantiation, by declaring the operation inside a '#static if'. That
is how the standard containers hold elements they cannot duplicate: `Array!{T}`, `ArrayPtr!{T}` and
`HashTable!{K, V}` offer a copy only when their elements can be copied, and are otherwise handed
over with '#move'.

```swag
impl Bag
{
    mtd opDrop() { /* releases every element */ }

    #static if Reflection.canCopy(T)
    {
        mtd opPostCopy()
        {
            /* duplicates every element */
        }
    }
}
```
*/

/**
# Lifecycle Safety

Reading a value abandoned by '#relocate' — or by '#move' when the type has no 'opDrop',
which leaves the source unreset — reads stale bits. The '.Lifecycle' sanity check
rejects proven reads from moved-from locals and writes through pointers into them that
predate the move. Reassigning the source or taking a fresh pointer can reinitialize it;
'opPostMove' can repair self-pointers in the destination.

The separate '.Lifecycle' runtime safety guard is enabled by default in 'devmode' and
'release-safe'. It poisons abandoned or dropped storage with '0xDD' bytes to expose stale reads
the proof misses.
Poisoning does not detect writes through stale pointers. A '#move' of a type with 'opDrop',
and a '#relocate' out of such a local whose lifetime goes on, reset the source to its defaults
instead, which is defined behavior.
*/

/**
# Move Semantics in Functions

Move semantics can be expressed in function parameters by prefixing the parameter type with '#move'.
At the call site, prefix the argument with '#move' to hand the value over instead of copying it.

A '#move' parameter also accepts a plain (copyable) value: the compiler then materializes a
temporary copy at the call site and moves from that temporary. A single '#move' function
therefore serves both call styles — including through lambdas, function pointers and interface
methods — at the price of one extra copy on the copy path. This works for structs, for plain
scalar values (integers, floats, bool, rune, enums), and for untyped literals alike.

Conversely, an explicit '#move' argument is always honored. Passed to a '#move' parameter, it
is the zero-cost transfer above. Passed to a BY-VALUE parameter, the source is moved into a
call-site temporary that the callee borrows: the caller drops the temporary right after the
call, and the source is consumed. Passed to a pointer parameter, it is a
compile-time error — the transfer would be silently ignored. On by-value scalars, '#move' is
accepted and equivalent to a plain pass.

A named function can avoid that extra copy by declaring the parameter with '#fwd' instead: the
compiler emits two overloads, a copy variant (the parameter behaves like a plain value) and a
move variant (the parameter behaves like '#move'). Inside the body, '#fwd' forwards the
parameter with the mode of the selected variant. Calls without '#move' then pick the dedicated
copy variant, with no temporary. A temporary nobody else owns, a struct literal or the result of
a call returning by value, picks the move variant instead: it is handed over without a copy.
With several '#fwd' parameters, the first parameter whose argument asks for one of the two variants
chooses it for a mixed call, in the order of the declaration; the '#move'
arguments are honored either way — through the move variant's parameter, or through a
by-value move into the copy variant's parameter.

If the type is not copyable (marked with '#[Swag.NoCopy]'), the copy paths are
automatically discarded at overload resolution: only a '#move' argument, or a temporary nobody
else owns, is accepted.
*/

#test
{
    // One declaration, two variants: 'assign(ref v, x)' copies, 'assign(ref v, #move x)' moves.
    func assign(assignTo: *Vector3, from: #fwd Vector3)
    {
        deref assignTo = #fwd from
    }

    var a = Vector3{1, 2, 3}
    var b: Vector3

    // Copy path.
    assign(ref b, a)
    Swag.require(b.x == 2 and b.y == 3 and b.z == 4)     // +1 via 'opPostCopy'.
    Swag.require(a.x == 1 and a.y == 2 and a.z == 3)     // 'a' unchanged.

    // Move path: '#move' transfers 'a' into the parameter.
    assign(ref b, #move a)
    Swag.require(b.x == 3 and b.y == 4 and b.z == 5)           // +2 via 'opPostMove'.
    Swag.require(a.x == 666 and a.y == 666 and a.z == 666)     // 'a' reset to defaults after move.
}

tls var g_forwardCopies: s32

struct Forwarded
{
    value: s32
}

impl Forwarded
{
    mtd opPostCopy()
    {
        g_forwardCopies += 1
    }
}

#test
{
    // A temporary passed to a '#fwd' parameter is moved, never copied.
    func keep(store: *Forwarded, value: #fwd Forwarded)
    {
        deref store = #fwd value
    }

    func make(value: s32)->Forwarded => {value: value}

    g_forwardCopies = 0
    var stored: Forwarded
    keep(ref stored, Forwarded{1})     // A struct literal: no copy.
    keep(ref stored, {2})              // An untyped literal takes the parameter type: no copy.
    keep(ref stored, make(3))          // A call result: no copy.
    Swag.require(stored.value == 3)
    Swag.require(g_forwardCopies == 0)

    var named = Forwarded{4}
    keep(ref stored, named)     // A named value picks the copy variant.
    Swag.require(g_forwardCopies == 1)
    Swag.require(named.value == 4)
}

#test
{
    // A single '#move' function also accepts both call styles: a plain argument is
    // copied into a call-site temporary, then moved from it.
    func assign(assignTo: *Vector3, from: #move Vector3)
    {
        deref assignTo = #move from
    }

    var a = Vector3{1, 2, 3}
    var b: Vector3

    // Copy call style: 'a' is copied into a temporary (+1), the temporary is moved (+2).
    assign(ref b, a)
    Swag.require(b.x == 4 and b.y == 5 and b.z == 6)
    Swag.require(a.x == 1 and a.y == 2 and a.z == 3)     // 'a' unchanged.

    // Move call style: zero extra cost.
    assign(ref b, #move a)
    Swag.require(b.x == 3 and b.y == 4 and b.z == 5)
    Swag.require(a.x == 666 and a.y == 666 and a.z == 666)
}
