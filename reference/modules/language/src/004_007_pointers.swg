#global private
#global #[Swag.StrictSafety]

/**
# Single-Value Pointers

A pointer to a **single element** is declared using the `*` symbol.
It represents the memory address of one instance of a given type.

Pointers can address any type of data and are fundamental for efficient memory access and manipulation.
*/
#test
{
    var ptr1: maybe *u8            // Pointer to a single 'u8' value
    var ptr2: maybe *maybe *u8     // Pointer to another pointer to 'u8'
    Swag.require(ptr1 == null and ptr2 == null)
}

/**
# Null Pointers

Use `maybe *T` when a pointer may be `null`, meaning that it refers to no object.
A bare `*T` is non-null. The compiler requires a proof of presence before a
nullable pointer can be dereferenced, as described below.
*/
#test
{
    var ptr1: maybe *u8
    Swag.require(ptr1 == null)     // Uninitialized pointers are null by default
}

/**
# Non-Null by Default

Nullable-capable types — single-value and block pointers, slices, `string`, `cstring`,
`any`, and `typeinfo` — are non-null by default: a bare `*u8` or `string` cannot be
initialized with `null` and has no implicit default. A struct field of such a type must
therefore be supplied by an aggregate initializer unless it declares an explicit non-null
default. Put `maybe` before the type — `maybe *u8`, `maybe string`, `maybe [..] u8` — when null is part of
the intended contract.

Because these types answer a condition by testing their first pointer-sized word against
null, only a nullable value (for example `maybe *u8`) asks a real question there. A bare `*u8`, `[*] u8`, slice,
`string`, `cstring`, `func` value, `interface` or `typeinfo` in a condition is a constant
that can only be true, and every boolean context rejects it. A slice and a string test
their data pointer, never their count, so an empty one is still present: emptiness is
`x.count == 0`.

A `maybe T` value cannot flow into a bare (non-null) slot directly, and it cannot be
dereferenced, indexed, member-accessed or called while it is still nullable: every use
site needs a proof. Flow narrowing provides it implicitly (a dominating null test such
as `if p == null { return }`, `if p { ... }`, `Swag.assert(p != null)`, or the left side of
`and`/`or`), `unwrap` and asserted accesses with `!` assert it explicitly (a safety check
panics at runtime if the value is still null), and `?.` skips the access when it is null.
Comparisons between `maybe T` and bare values of the same type are always allowed.
Every declared value begins with its type's safe default; the compiler may elide
that initialization only after proving that it cannot be observed.

A value with `opDrop` can be consumed with `#move` only when resetting its moved-from
source does not require explicit initialization. Give required fields a default;
otherwise the value cannot be moved from safely.
*/
#test
{
    struct NonNullPointerHolder
    {
        #[Swag.View]
        ptr: *u8
    }

    var value           = 42_u8
    var values          = [1, 2, 3]
    let ptr:   *u8      = ref value
    let text:  string   = "value"
    let slice: [..] s32 = values
    let holder          = NonNullPointerHolder{ptr: ref value}

    #assert(#typeof(ptr) == *u8)
    #assert(#typeof(text) == string)
    #assert(#typeof(slice) == #type [..] s32)
    #assert(#typeof(holder.ptr) == *u8)
}

/**
# Use-Site Nullability, `unwrap`, `?.` and `!`

Dereferencing a value whose type is still `maybe T` is a compile-time error: the flow
must prove the value non-null first. The sanctioned routes are a dominating null test
(flow narrowing), the `?.` guarded access, and the explicit `unwrap` or `!` assertion.

`Swag.assert(p != null)` is a dominating null test like any other: the statements after it
are only reachable when the condition held, so the proof covers the remainder of the
enclosing block. It reads as a precondition rather than as a per-use assertion, which
suits a value that is guaranteed non-null for a whole function body. Like every other
narrowing proof, it is dropped as soon as the path is reassigned.

`unwrap p` extracts a present value: its type changes from `maybe T` to `T`, and a null
value panics under `Swag.SafetyWhat.Expect`. Use it to initialize, return, or pass a
non-null value: `let value = unwrap p`, `return unwrap p`, `consume(unwrap p)`.
Like other prefix expressions, it binds tighter than binary operators and less tightly
than accesses: `unwrap nodes[index]` extracts the indexed value, while `(unwrap p).count`
accesses the extracted pointer. The operand is evaluated once.

For a direct access, `!` asserts presence and `?.` skips the rest of the chain on null.
The postfix `!` needs a following member access, index, or call:
`p!.count`, `buffer![i]`, `deref unwrap p`, `handler!()`. A terminal `p!`, including inside an
argument list, is rejected; write `unwrap p` there, as in `deref unwrap p`. Both assertion forms use the same
safety policy. What follows an asserted access keeps its plain type: `node!.count`
is an `s64` and needs no fallback.

`unwrap` does not handle errors. Write `unwrap expect load(path)` to check the successful
nullable result of a fallible call. `expect load(path)` alone handles failure and preserves
the result's nullability. An asserted access can compose directly: `expect load(path)!.count`.

A `?.` chain whose result is itself nullable-capable (a pointer, string, slice,
interface...) simply produces the null outcome in its own type. A chain producing a
plain value (an integer, a bool...) cannot carry the null outcome and must hand it to
an immediate `orelse` fallback. A void call through `?.` is a statement that does
nothing when the value is null.

A proof made inside a branch belongs to that branch, and what holds after an `if` is what
both paths prove: when every path assigns a present value, the value is proven for the
code that follows without a `!`. A path that leaves the block — a `return`, a `break`, a
`fail` — reaches none of that code, so the other path's proof holds alone.

Write `!` where an invariant makes the value always present and a null would be a bug
worth stopping on; write `?.` where absence is an ordinary outcome the code handles.

Both `unwrap` and `!` are assertions, so the code after them is reachable only when the value was there: it
proves its own path for the remainder of the enclosing block, exactly like the
`Swag.assert(p != null)` it stands for. A second `!` on that path therefore asserts what the
first already established, and is rejected rather than charged for a guard that cannot fire.
A redundant `unwrap` is rejected by the same rule.
Written twice, `!` is saying the path has an invariant — and an invariant is stated once: give
the value a non-null type, declare the field `late`, bind it to a local, or open the block with
`Swag.assert`. Every proof dies where the path is reassigned, and the assertion is needed again.

A `!` the flow reaches only after a decision taken to its left — the right operand of
`and`/`or`, a branch of `?:`, the fallback of `orelse`, the tail of a `?.` chain — may not have
run at all, so it proves nothing past its own region. A generic body is analyzed once per
instantiation and an inlined body is judged at a call site it did not choose, so neither is
reported: this is the same line `orelse` draws, on what the type can be rather than on what the
flow proves at one site.

`Swag.assert` states a precondition, and a `!` written inside its argument is part of it:
`Swag.assert(p!.count == 2)` proves `p` for the rest of the block exactly as
`Swag.assert(p != null)` does. `#[Swag.Safety(.Assert, false)]` and the `release` configuration
drop the whole assertion, the embedded `!` included, while the proof it recorded survives: the
code after it runs unguarded on that path, which is what switching assertions off declares.
Write a `!` whose guard has to fire outside of an assertion argument, or keep `.Assert` on where
the precondition is not an invariant.
*/
struct AssertProofDoc
{
    count: s64
}

// The proof a '!' records inside an assertion argument does not depend on the assertion
// running: with '.Assert' off the guard is gone, the proof is not, and 'p.count' still compiles.
#[Swag.Safety(.Assert, false)]
func readProvenCount(p: maybe *AssertProofDoc)->s64
{
    Swag.assert(p!.count >= 0)
    return p.count
}

#test
{
    var proven: AssertProofDoc
    proven.count = 2
    Swag.require(readProvenCount(ref proven) == 2)

    struct OptChainRefDoc
    {
        count: s64
        #[Swag.View]
        next:  maybe *OptChainRefDoc
    }

    var first:  OptChainRefDoc
    var second: OptChainRefDoc
    first.count  = 2
    first.next   = ref second
    second.count = 7

    var p: maybe *OptChainRefDoc = ref first

    // Narrowing: the null test dominates the dereference.
    if p != null
    {
        Swag.require(p.count == 2)
    }

    // 'unwrap' asserts the proof explicitly (panics at runtime if wrong), and that
    // assertion covers the rest of the block: 'p' needs no second '!' below.
    let q = unwrap p
    #assert(#typeof(q) == *OptChainRefDoc)
    Swag.require(q.count == 2)
    Swag.require(p.count == 2)

    // 'p' is already proven; '!' asserts the nullable next member instead of skipping it.
    Swag.require(p.next!.count == 7)

    // '?.' skips the access when null; 'orelse' provides the scalar fallback.
    // 'orelse' binds loosely, so the comparison needs the parentheses.
    Swag.require((p?.count orelse -1) == 2)
    Swag.require((p?.next?.count orelse -1) == 7)

    // A nullable-capable chain result carries the null outcome itself.
    let tail = p?.next
    Swag.require(tail != null)

    p = null
    Swag.require((p?.count orelse -1) == -1)
    Swag.require(p?.next == null)

    // Every path assigns a present value, so the value is proven after the 'if'.
    if second.count > 0
    {
        p = ref first
    }
    else
    {
        p = ref second
    }

    Swag.require(p.count == 2)
}

/**
# Reaching Through a Pointer

A non-null `*T` needs no ceremony at the use site. A member access written on the
pointer reads the pointed-to object directly, and a method call binds the pointed-to
object as its receiver. `deref` opens the **whole value**: reading it out in
one expression, or replacing it in one assignment. Field for field, the code looks the
same whether a binding holds the object or its address, which is what makes `*T` the
everyday indirection.
*/
struct ReachDoc
{
    x, y: s32
}

impl ReachDoc
{
    mtd shift(dx: s32)
    {
        .x += dx
    }
}

#test
{
    var value = ReachDoc{1, 2}
    let ptr   = ref value

    // Members are reached directly through the pointer.
    Swag.require(ptr.x == 1)
    ptr.y = 20
    Swag.require(value.y == 20)

    // A method call binds the pointed-to object as its receiver.
    ptr.shift(10)
    Swag.require(value.x == 11)

    // 'deref' reads or replaces the whole pointed value.
    let copy = deref ptr
    Swag.require(copy.y == 20)
    deref ptr = ReachDoc{7, 8}
    Swag.require(value.x == 7)
}

/**
# Element Addresses from Containers

Indexing reaches through a pointer the same way: when a `*T` points to a value with
index operators, indexing the pointer indexes the pointed-to container. And a
container hands out the address of one of its elements through the `opIndexPtr`
hook: `ref c[i]` is a plain non-null pointer into the container's storage, and
`c[i].field = x` or `c[i] += 1` writes the element in place. The operator
overloading chapter describes when each index hook is selected.
*/
struct ElemBoxDoc
{
    values: [4] s32
}

impl ElemBoxDoc
{
    mtd opIndexPtr(index: u64)->*s32
    {
        return ref .values[index]
    }
}

#test
{
    var box: ElemBoxDoc

    // Without a dedicated write operator, assignments go through the element address.
    box[0] = 41
    box[0] += 1
    Swag.require(box.values[0] == 42)

    // The element address escapes as a plain pointer and stays writable.
    let p = ref box[1]
    #assert(#typeof(p) == *s32)
    deref p = 7
    Swag.require(box.values[1] == 7)

    // Indexing through a pointer to the container reaches the same hooks.
    let boxPtr = ref box
    boxPtr[2] = 5
    Swag.require(box.values[2] == 5)
}

/**
# Pointers to Nullable Slots

Taking an address never invents a proof. The address of a `maybe T` slot is a non-null
pointer TO that slot, and the slot's own nullability waits inside: reading the slot
with `deref` hands back the nullable value, and every use of that value needs the same
proof it would need on the slot itself.
*/
struct SlotTargetDoc
{
    count: s64
}

alias DocSlot = maybe *SlotTargetDoc

struct SlotBoxDoc
{
    #[Swag.View]
    slot: DocSlot
}

impl SlotBoxDoc
{
    // What a container's 'opIndexPtr' hands back: the address of a slot that can be null.
    mtd slotPtr()->*DocSlot => ref .slot
}

#test
{
    var target: SlotTargetDoc
    target.count = 3
    var box = SlotBoxDoc{slot: ref target}

    // The address itself is non-null; the slot's nullability waits behind one 'deref'.
    let bound = box.slotPtr()
    #assert(#typeof(bound) == #type *DocSlot)

    // The slot's value is still nullable: prove it, or assert it with '!'.
    let slot = deref bound
    Swag.require(slot!.count == 3)

    // Writing through the address updates the slot itself.
    deref bound = null
    Swag.require(box.slot == null)
}

/**
# Deferred Initialization with `late`

The `late` keyword declares a **non-null** field whose storage starts unset (zero/null)
and receives its value during setup — an initialization function, a constructor, the first
stage of `main`. It replaces a nullable `maybe T = null` +
`!`-at-every-use pattern for values that are guaranteed to be set before first use but
cannot be initialized at their declaration.

The exposed type is non-null, so uses need no `!`; every read is guarded (a runtime
null panic when still unset). `late` needs a nullable-capable type (pointer, slice, `string`,
`cstring`, interface, function): it uses the null bit pattern as the 'unset' sentinel. A normal
`slot != null` comparison inspects that sentinel without reading the value. If absence is an
ordinary state that code carries beyond construction, declare the field as `maybe T` instead. A local or
parameter uses definite assignment instead.

A `late` field does not exempt the fields beside it. When one of them is non-null and has no
default, a local of that type still needs every field that is not `late` before it is used.
*/
struct LateDocResource
{
    weight: s32
}

struct LateDocResources
{
    #[Swag.View]
    late resource: *LateDocResource
}

tls var g_lateDocStorage: LateDocResource
tls var g_lateDocResources: LateDocResources

func setupLateDocResource()
{
    g_lateDocStorage.weight = 5
    g_lateDocResources.resource = ref g_lateDocStorage
}

#test
{
    // The type is non-null: no '!', no null test needed at the use site.
    #assert(#typeof(g_lateDocResources.resource) == *LateDocResource)

    setupLateDocResource()

    // Guarded read yields the value directly.
    Swag.require(g_lateDocResources.resource.weight == 5)
}

/**
# Taking the Address of a Variable

The `ref` operator returns the **address** of a variable, producing a pointer to it.
This allows you to access or modify a variable indirectly via its memory address.
*/
#test
{
    var value = 1
    let ptr   = ref value
    Swag.require(#nameof(#typeof(ptr)) == "*s32")     // The pointer type matches the variable's type
}

/**
# Dereferencing a Pointer

To access the value stored at a pointer's address, write `deref` before the pointer:
it opens the pointed storage as a read/write place. `deref` is a prefix operator like
`-` or `not`, so it applies to the whole member and index chain that follows it:
`deref a.b` is `deref (a.b)`. To reach a member or an index of the pointed value,
parenthesize the dereference.
*/
#test
{
    var value = 42
    let ptr   = ref value
    Swag.require(deref ptr == 42)     // Reads the value stored at the pointer
    deref ptr = 7     // Replaces the whole pointed value
    Swag.require(value == 7)

    // To index the pointed value, parenthesize the dereference.
    var grid: [2, 3] s32
    let gp = ref grid
    #[Swag.Trusted("The pointer names the fixed two-by-three grid")]
    {
        (deref gp)[1, 2] = 5
    }
    Swag.require(grid[1, 2] == 5)
}

/**
# Reinterpreting the Pointed Storage

Cast the pointer, then dereference it: `deref (cast(*T, expr))` reads or writes the
same storage through a pointer to `T`. This changes the view of the bytes;
it does not perform a numeric conversion. Use `*const T` for a read-only view.
The caller is responsible for providing storage large enough for the requested type.
*/
#test
{
    var f = 1.0_f32
    let p = ref f
    #[Swag.Trusted("The u32 view reads the four bytes of the live f32")]
    {
        Swag.require(deref cast(*const u32, p) == 0x3F80_0000)     // The float's bit pattern, not a conversion
    }

    var value = 0_s32
    let vp    = ref value
    #[Swag.Trusted("The u32 view writes the four bytes of the live s32")]
    {
        deref cast(*u32, vp) = 0xFFFF_FFFF     // Writes through the reinterpreted place
    }
    Swag.require(value == -1)
}

/**
`*T` points to **one** value. To walk a buffer with another element type, cast to
a block pointer: `(cast([*] T, p))[i]`. When the element count is known, a pointer to
an array provides a fixed shape: `(deref (cast(*[4] u32, p)))[1]` names its second word.
*/
#test
{
    var bytes: [16] u8
    for i in 16
    {
        bytes[i] = cast(u8, i)
    }

    // Walk the same storage as four words.
    #[Swag.Trusted("The sixteen-byte array contains four aligned u32 values")]
    {
        let words = cast([*] u32, bytes.buffer)
        Swag.require(words[0] == 0x0302_0100)
        Swag.require(words[1] == 0x0706_0504)

        // Or name a fixed array shape.
        let p = bytes.buffer
        Swag.require((deref cast(*const ([4] u32), p))[1] == 0x0706_0504)
    }
}

/**
# Pointers to Const Data

`const` qualifies the **pointed-to data**, never the pointer itself, and it is written directly
before the type it makes read-only: `*const u8` is a pointer to a read-only `u8`, and assigning
through `deref` is rejected. The pointer variable stays free to point somewhere else; `let` is what
makes a pointer itself immutable. `const` in front of the `*` itself, as in `const *u8`, is
rejected: it would read as a read-only pointer, which the language does not offer.
*/
#test
{
    let str = "string"
    #[Swag.Trusted("The string literal has six bytes and ptr reads its first byte")]
    {
        let ptr: *const u8 = str.buffer
        Swag.require(deref ptr == 's')     // Reading through the pointer is fine,
    }
    // but assigning to 'deref ptr' would be rejected
}

/**
# Combining `const` with Pointers

Every `*` in a type carries its own `const`, so read-only access is chosen level by level.
Read the type from left to right: each `const` applies to the pointee of the `*` it follows,
exactly one level down. When that pointee is itself a `*` or a `[`, write it in parentheses,
as in `*const (*u8)`, so that `const` never sits directly before a sigil.
*/
#test
{
    var ptr:  maybe *maybe *const u8           // The 'u8' is read-only, the inner pointer is writable
    var ptr1: maybe *const maybe *const u8     // Both the inner pointer and the 'u8' are read-only
    var ptr2: maybe *const maybe *u8           // The inner pointer is read-only, the 'u8' is writable
    Swag.require(ptr == null and ptr1 == null and ptr2 == null)
}

/**
# Multi-Value Pointers

To enable **pointer arithmetic** or address **contiguous memory blocks**,
use `[*]` instead of `*`.

This type of pointer behaves like a view over multiple elements,
allowing indexed access and pointer movement through memory.
*/
#[Swag.Sanity(Swag.SafetyWhat.All, false)]
#test
{
    var ptr: maybe [*] u8     // Pointer to a block of 'u8' values
    ptr = ptr - 1             // Move the pointer back by one element
}

/**
# Pointer Arithmetic and Array Elements

When taking the address of an array element, the resulting pointer refers to that
single element. Cast it to a multi-value pointer when pointer arithmetic is intended.
*/
#test
{
    var arr: [4] s32
    var ptr = cast([*] s32, ref arr[1])

    // The pointer is treated as a multi-value pointer
    ptr = ptr - 1
    #assert(#typeof(ptr) == #type [*] s32)
}

/**
# Dereferencing with Indexing

When pointer arithmetic is available, you can dereference a pointer using indexes,
just like accessing elements in an array.

This is particularly useful when traversing arrays or buffers via pointers.
*/

#test
{
    var arr = [1, 2, 3, 4]
    let ptr = cast([*] s32, ref arr[0])
    Swag.require(#typeof(ptr) == #type [*] s32)
    #[Swag.Trusted("The four-element array backs ptr at element zero")]
    {
        let value1 = ptr[0]
        Swag.require(value1 == 1)
        #assert(#typeof(value1) == s32)
        let value2 = ptr[1]
        Swag.require(value2 == 2)
        #assert(#typeof(value2) == s32)
        let value = deref ptr
        Swag.require(value == 1)
        #assert(#typeof(value) == s32)
    }
}
