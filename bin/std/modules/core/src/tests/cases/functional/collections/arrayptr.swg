#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#[Swag.NoCopy]
struct ArrayPtrNonCopyProbe
{
    value: s32
}

struct ArrayPtrGrowthProbeAllocator
{
    allocationCount: u32
    #[Swag.Align(16)]
    storage: [16] u8
}

impl Swag.IAllocator for ArrayPtrGrowthProbeAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        request.address  = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

func assertIntArrayPtr(values: *ArrayPtr!{s32}, expected: [..] const s32)->bool
{
    if values.count != expected.count
    {
        return false
    }

    for value, index in deref values
    {
        if value == null
        {
            return false
        }

        if deref value != expected[index]
        {
            return false
        }
    }

    return true
}

#test
{
    #assert(not Reflection.canCopy(ArrayPtr!{ArrayPtrNonCopyProbe}))
}

#test
{
    var values: ArrayPtr!{s32}
    deref values.addNew() = 1
    deref values.addNew() = 2
    deref values.addNew() = 3

    var copy = values
    Swag.require(assertIntArrayPtr(ref copy, [1, 2, 3]))

    for value, index in values
    {
        let src = unwrap value
        let dup = unwrap copy[index]
        Swag.require(dup != src)
        Swag.require(deref dup == deref src)
    }

    let slot1 = unwrap copy[1]
    deref slot1 = 42
    Swag.require(deref unwrap values[1] == 2)
    Swag.require(deref unwrap copy[1] == 42)
}

#test
{
    var values: ArrayPtr!{s32}
    deref values.addNew() = 7
    values.add(cast(maybe *s32, null))
    deref values.addNew() = 9

    var copy = values

    Swag.require(copy.count == 3)
    Swag.require(copy[1] == null)
    Swag.require(copy[0] != null)
    Swag.require(copy[2] != null)
    Swag.require(copy[0] != values[0])
    Swag.require(copy[2] != values[2])
    Swag.require(deref unwrap copy[0] == 7)
    Swag.require(deref unwrap copy[2] == 9)
}

#test
{
    var allocator:    ArrayPtrGrowthProbeAllocator
    let allocatorItf: IAllocator = ref allocator
    let context = Swag.getContext()
    let originalAllocator        = context.allocator
    context.allocator = allocatorItf
    defer context.allocator = originalAllocator

    var values: ArrayPtr!{s32}
    let failed = Swag.catchPanic(func|ref values|() { discard values.addNew() })
    Swag.require(failed.raised)
    Swag.require(allocator.allocationCount == 0 and values.isEmpty())

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let invalidIndex = Swag.catchPanic(func|ref values|() { discard values.insertNew(1) })
        Swag.require(invalidIndex.raised and allocator.allocationCount == 0 and values.isEmpty())
    }
}

var g_ApDropCount: s32

struct ApTracked
{
    id: s32 = 0
}

impl ApTracked
{
    mtd opDrop()
    {
        g_ApDropCount += 1
    }

    // The drop counts releases rather than owning one, so the type keeps its copy: an
    // element that states no copy takes the copy away from the array that holds it.
    mtd opPostCopy() {}
}

// first/last, indexOf/contains, insertNew, and the delete* helpers, which must delete the
// pointed-to object, as opDrop verifies.
#test
{
    g_ApDropCount = 0

    var arr: ArrayPtr!{ApTracked}
    for i in 5
    {
        let p = arr.addNew()
        p.id = cast(s32, i)
    }

    Swag.require(arr.count == 5)
    Swag.require(arr.first()!.id == 0)
    Swag.require(arr.last()!.id == 4)

    let third = arr[2]
    Swag.require(arr.indexOf(third) == 2)
    Swag.require(arr.contains(third))
    Swag.require(arr.indexOf(cast(maybe *ApTracked, null)) == Swag.U64.Max)
    Swag.require(not arr.contains(cast(maybe *ApTracked, null)))

    // deleteAt keeps order and drops the object: [0,1,2,3,4] -> remove id 1 -> [0,2,3,4].
    arr.deleteAt(1)
    Swag.require(arr.count == 4 and g_ApDropCount == 1)
    let a0 = unwrap arr[0]
    let a1 = unwrap arr[1]
    let a2 = unwrap arr[2]
    let a3 = unwrap arr[3]
    Swag.require(a0.id == 0 and a1.id == 2 and a2.id == 3 and a3.id == 4)

    // deleteBack drops the last: -> [0,2,3].
    arr.deleteBack()
    Swag.require(arr.count == 3 and g_ApDropCount == 2)
    Swag.require(arr.last()!.id == 3)

    // deleteAtUnordered swaps the last into the hole: remove index 0 (id 0) -> [3,2].
    arr.deleteAtUnordered(0)
    Swag.require(arr.count == 2 and g_ApDropCount == 3)
    let b0 = unwrap arr[0]
    let b1 = unwrap arr[1]
    Swag.require(b0.id == 3 and b1.id == 2)

    // insertNew allocates and inserts at the index.
    let ins = arr.insertNew(1)
    ins.id = 99
    Swag.require(arr.count == 3)
    let c1 = unwrap arr[1]
    Swag.require(c1.id == 99)

    // The 3 remaining elements are deallocated when 'arr' drops at scope end.
}

#test
{
    g_ApDropCount = 0

    scope
    {
        var values: ArrayPtr!{ApTracked}
        values.addNew().id = 1
        values.addNew().id = 2
        let capacity = values.capacity

        values.clear()
        Swag.require(values.isEmpty())
        Swag.require(values.capacity == capacity)
        Swag.require(g_ApDropCount == 2)
    }

    Swag.require(g_ApDropCount == 2)

    scope
    {
        var values: ArrayPtr!{ApTracked}
        let destroyed = values.addNew()
        destroyed.id = 3
        let transferred = values.addNew()
        transferred.id = 4

        values.destroy(destroyed)
        Swag.require(values.count == 2 and g_ApDropCount == 3)

        values.detachAll()
        Swag.require(values.isEmpty() and g_ApDropCount == 3)
        Swag.require(transferred.id == 4)

        values.destroy(transferred)
        Swag.require(g_ApDropCount == 4)
    }

    Swag.require(g_ApDropCount == 4)
}

// A detached allocation is not owned by the array until explicitly inserted.
#test
{
    g_ApDropCount = 0
    var values: ArrayPtr!{ApTracked}
    let detached = values.allocate()
    detached.id = 5

    Swag.require(values.isEmpty() and g_ApDropCount == 0)
    values.destroy(detached)
    Swag.require(values.isEmpty() and g_ApDropCount == 1)
}

// Bulk deletion releases only the requested range and preserves the order around it.
#test
{
    g_ApDropCount = 0
    var values: ArrayPtr!{ApTracked}
    for id in 5
    {
        values.addNew().id = cast(s32, id)
    }

    values.deleteAt(1, 2)
    Swag.require(values.count == 3 and g_ApDropCount == 2)
    Swag.require(values[0]!.id == 0 and values[1]!.id == 3 and values[2]!.id == 4)

    values.deleteAt(values.count, 0)
    Swag.require(values.count == 3 and g_ApDropCount == 2)

    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        let failed = Swag.catchPanic(func|ref values|() { values.deleteAt(2, 2) })
        Swag.require(failed.raised)
        Swag.require(values.count == 3 and g_ApDropCount == 2)
        Swag.require(values[0]!.id == 0 and values[1]!.id == 3 and values[2]!.id == 4)
    }
}

var g_ApTotal: u64

struct ApFlagged
{
    hidden: u8
    tag:    u64
}

impl ApFlagged
{
    #[Swag.Inline]
    mtd isShown() => .hidden == 0
}

// An indexed element with a bang as the receiver of a SHORT, non-const inline method:
// the direct-substitution clone of the receiver must carry the index's spec-op
// selection, or codegen lowers the resolved clone through the raw-index fallback.
#test
{
    var arr: ArrayPtr!{ApFlagged}
    let a = arr.addNew()
    a.tag = 7

    var shown = 0
    var i     = 0_u64
    while i < arr.count
    {
        if arr[i]!.isShown()
        {
            shown += 1
        }

        i += 1
    }

    Swag.require(shown == 1)
}

func apCountByValue(values: Array!{rune})->u64
{
    var total = 0_u64
    for i in values.count
    {
        total += cast(u64, values[i])
    }

    return total
}

// '.count' on a by-value Array parameter goes through the receiver-only spec-op
// fallback: the pointer-world receiver must pass the operand's ADDRESS, not load its
// first field bytes as the receiver pointer.
#test
{
    var runes: Array!{rune}
    runes.add('X')
    Swag.require(apCountByValue(runes) == cast(u64, 'X'))

    var holder: ArrayPtr!{ApFlagged}
    discard holder.addNew()
    let first = unwrap holder[0]
    first.tag = 2
    g_ApTotal = apCountByValue(runes) + first.tag
    Swag.require(g_ApTotal == cast(u64, 'X') + 2)
}
