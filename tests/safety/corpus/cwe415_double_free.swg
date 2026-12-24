#global private

using Swag
using Corpus

// -----------------------------------------------------------------------------
// CWE-415 - Double free
//
// The same allocation is released twice. In a real allocator the second release corrupts the
// free list, and the failure surfaces inside an unrelated allocation far from the fault.
//
// Swag: proven at compile time on the direct shape, through the same FREES summary that
// carries CWE-416, on a copy of the pointer into a second local, and closed on the ownership
// shape: a value that declares 'opDrop' owns what it releases and states no copy, so two
// owners of one block cannot be written. It is proven too on a plain struct copy, which retains
// the released field when a callee frees and clears only the original struct.
// -----------------------------------------------------------------------------

// --- Faults ---

#[Swag.Sanity(.Lifecycle, true)]
func freeTwice()
{
    let pointer = cast(*s32, heapAlloc(4))
    heapFree(pointer, 4)     // swc-expected-note {{sanity_note_pointer_released_here}}
    heapFree(pointer, 4)     // swc-expected-error {{sanity_err_double_free}}
}

#test
{
    #run freeTwice()
}

// Through a wrapper, so the summary has to chain. As in cwe416, the body is reached the
// ordinary way rather than through '#run'.
#[Swag.Sanity(.Lifecycle, true)]
func releaseWrapper(pointer: *s32)
{
    heapFree(pointer, 4)
}

#[Swag.Sanity(.Lifecycle, true)]
func freeTwiceThroughWrapper()
{
    let pointer = cast(*s32, heapAlloc(4))
    releaseWrapper(pointer)     // swc-expected-note {{sanity_note_pointer_released_here}}
    releaseWrapper(pointer)     // swc-expected-error {{sanity_err_double_free}}
}

#test
{
    freeTwiceThroughWrapper()
}

// The two releases go through two names of the same pointer. A copy between locals is a
// proven equality, so the second release is judged whichever name it is written through.
#[Swag.Sanity(.Lifecycle, true)]
func freeTwiceThroughAlias()
{
    let pointer = cast(*s32, heapAlloc(4))
    let other   = pointer
    heapFree(pointer, 4)     // swc-expected-note {{sanity_note_pointer_released_here}}
    heapFree(other, 4)       // swc-expected-error {{sanity_err_double_free}}
}

#test
{
    freeTwiceThroughAlias()
}

// A value that owns a release is not copied like an integer: declaring 'opDrop' states the
// ownership, and the copy is rejected without the type having to say anything more. This is
// the rule every ownership language shares, and it closes the whole class rather than one
// shape of it.
struct Owner
{
    pointer: maybe *s32
}

impl Owner
{
    mtd opDrop()
    {
        if .pointer != null
        {
            heapFree(.pointer, 4)
            .pointer = null
        }
    }
}

// A struct owning through a member states no copy either.
struct OwnerHolder
{
    owner: Owner
}

#test
{
    var first: Owner
    first.pointer = cast(*s32, heapAlloc(4))
    var second = first     // swc-expected-error {{sema_err_cannot_copy_owning}}
    discard second
}

#test
{
    var first: OwnerHolder
    var second = first     // swc-expected-error {{sema_err_cannot_copy_owning}}
    discard second
}

// --- Faults ---

// A plain struct copy retains the field after the callee releases and clears the original.
// The retaining heap counts the second release where the analysis is off.
struct Handle { pointer: maybe *s32 }

#[Swag.Sanity(.Lifecycle, true)]
func releaseHandle(handle: *Handle)
{
    if handle.pointer != null
    {
        heapFree(handle.pointer, 4)
        handle.pointer = null
    }
}

#[Swag.Sanity(.Lifecycle, true)]
func releaseCopiedHandle()
{
    var first: Handle
    first.pointer = cast(*s32, heapAlloc(4))
    var second = first
    releaseHandle(ref first)      // swc-expected-note {{sanity_note_pointer_released_here}}
    releaseHandle(ref second)     // swc-expected-error {{sanity_err_double_free}}
}

#[Swag.Sanity(.Lifecycle, false)]
#test
{
    let context = Swag.getContext()
    var heap    = RetainedHeap{base: unwrap context.allocator}
    context.allocator = ref heap
    defer context.allocator = heap.base

    var first: Handle
    first.pointer = cast(*s32, heapAlloc(4))
    var second = first
    releaseHandle(ref first)
    releaseHandle(ref second)
    Swag.require(first.pointer == null)
    Swag.require(second.pointer == null)
    Swag.require(heap.count == 1)
    Swag.require(heap.frees == 2)
    Swag.require(heap.duplicates == 1)
    Swag.require(heap.liveCount() == 0)
}

// --- Sound ---

// Two distinct allocations released once each.
#[Swag.Sanity(.Lifecycle, true)]
func freeTwoBlocks()
{
    let first  = cast(*s32, heapAlloc(4))
    let second = cast(*s32, heapAlloc(4))
    heapFree(first, 4)
    heapFree(second, 4)
}

// Reallocating between the two releases makes the second one legitimate.
#[Swag.Sanity(.Lifecycle, true)]
func freeReallocateFree()
{
    var pointer = cast(*s32, heapAlloc(4))
    heapFree(pointer, 4)
    pointer = cast(*s32, heapAlloc(4))
    heapFree(pointer, 4)
}

#test
{
    let context = Swag.getContext()
    var heap    = RetainedHeap{base: unwrap context.allocator}
    context.allocator = ref heap
    defer context.allocator = heap.base

    freeTwoBlocks()
    freeReallocateFree()
    Swag.require(heap.count == 4)
    Swag.require(heap.frees == 4)
    Swag.require(heap.duplicates == 0)
    Swag.require(heap.liveCount() == 0)
}

// Distinct struct fields own distinct blocks; a field summary must not conflate them.
#[Swag.Sanity(.Lifecycle, true)]
func releaseDistinctHandles()
{
    var first:  Handle
    var second: Handle
    first.pointer  = cast(*s32, heapAlloc(4))
    second.pointer = cast(*s32, heapAlloc(4))
    releaseHandle(ref first)
    releaseHandle(ref second)
}

#test
{
    releaseDistinctHandles()
}

// Resetting one handle makes a repeated call harmless; copying it created the fault above.
#test
{
    let context = Swag.getContext()
    var heap    = RetainedHeap{base: unwrap context.allocator}
    context.allocator = ref heap
    defer context.allocator = heap.base

    var handle: Handle
    handle.pointer = cast(*s32, heapAlloc(4))
    releaseHandle(ref handle)
    releaseHandle(ref handle)
    Swag.require(heap.count == 1)
    Swag.require(heap.frees == 1)
    Swag.require(heap.duplicates == 0)
    Swag.require(heap.liveCount() == 0)
}
