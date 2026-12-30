#global private

using Swag

const MutationStressChunk   = "2333133121414131402"
const MutationFreeSpanId    = -1_s64
const MutationStressRepeats = 512_u32

struct MutationSpan
{
    what: s64
    num:  s64
}

func compactMutationFor(text: string)->u64
{
    var map:    Array!{struct { what, num: s64 }}
    var nextId: s64
    for ch, index in text
    {
        let runLength = ch - '0'
        if index & 1
        {
            map.add({what: MutationFreeSpanId, num: runLength})
        }
        else
        {
            map.add({what: nextId, num: runLength})
            nextId += 1
        }
    }

    var last = map.count - #wrap 1
    for i in map.count
    {
        if map[i].what != MutationFreeSpanId
        {
            continue
        }

        while map[last].what == MutationFreeSpanId
        {
            last -= 1
        }

        if i >= last
        {
            break
        }

        map[i].what = map[last].what
        if map[i].num == map[last].num
        {
            map[last].what = MutationFreeSpanId
            last -= 1
        }
        else if map[i].num > map[last].num
        {
            let rest = map[i].num - map[last].num
            map[i].num     = map[last].num
            map[last].what = MutationFreeSpanId
            map.insertAt(i + 1, {what: MutationFreeSpanId, num: rest})
        }
        else
        {
            map[last].num -= map[i].num
        }
    }

    var blockIndex, total: u64
    for span in map
    {
        if span.what == MutationFreeSpanId
        {
            break
        }

        for _ in span.num
        {
            total      += blockIndex * cast(u64, span.what)
            blockIndex += 1
        }
    }

    return total
}

func compactMutationWhile(text: string)->u64
{
    var map:    Array!{struct { what, num: s64 }}
    var nextId: s64
    for ch, index in text
    {
        let runLength = ch - '0'
        if index & 1
        {
            map.add({what: MutationFreeSpanId, num: runLength})
        }
        else
        {
            map.add({what: nextId, num: runLength})
            nextId += 1
        }
    }

    var last  = map.count - #wrap 1
    let bound = map.count
    var i     = 0_u64
    while i < bound
    {
        if map[i].what != MutationFreeSpanId
        {
            i += 1
            continue
        }

        while map[last].what == MutationFreeSpanId
        {
            last -= 1
        }

        if i >= last
        {
            break
        }

        map[i].what = map[last].what
        if map[i].num == map[last].num
        {
            map[last].what = MutationFreeSpanId
            last -= 1
        }
        else if map[i].num > map[last].num
        {
            let rest = map[i].num - map[last].num
            map[i].num     = map[last].num
            map[last].what = MutationFreeSpanId
            map.insertAt(i + 1, {what: MutationFreeSpanId, num: rest})
        }
        else
        {
            map[last].num -= map[i].num
        }

        i += 1
    }

    var blockIndex, total: u64
    for span in map
    {
        if span.what == MutationFreeSpanId
        {
            break
        }

        for _ in span.num
        {
            total      += blockIndex * cast(u64, span.what)
            blockIndex += 1
        }
    }

    return total
}

func buildMutationStressInput(repeats: u32)->String
{
    var result: String
    for _ in repeats
    {
        result += MutationStressChunk
    }

    return result
}

#test
{
    Swag.require(compactMutationWhile(MutationStressChunk) == 1928_u64)
    Swag.require(compactMutationFor(MutationStressChunk) == 1928_u64)
}

#test
{
    let stress = buildMutationStressInput(MutationStressRepeats)
    Swag.require(compactMutationFor(stress) == compactMutationWhile(stress))
}

// An element of the array can be added or inserted back into it: growing moves the storage the
// argument lives in, and shifting rewrites it, so the value is taken before either happens.
#test
{
    var a: Array!{String}
    a.reserve(2)
    a.add("one")
    a.add("two")
    Swag.require(a.capacity == a.count)
    a.addBorrowed(ref a[0])
    Swag.require(a.count == 3 and a[0] == "one" and a[1] == "two" and a[2] == "one")
    a.insertBorrowedAt(0, ref a[1])
    Swag.require(a.count == 4 and a[0] == "two" and a[1] == "one" and a[2] == "two" and a[3] == "one")
    a.insertBorrowedAt(2, ref a[3])
    Swag.require(a.count == 5 and a[2] == "one" and a[3] == "two" and a[4] == "one")
}

private struct LargeElement
{
    words: [100] u64
}

// The first element brings room for a few others, and a size that is asked for brings only what it needs.
#test
{
    var a: Array!{u32}
    a.add(1)
    Swag.require(a.count == 1 and a.capacity == 4)
    var b: Array!{u32}
    b.resize(1)
    Swag.require(b.count == 1 and b.capacity == 1)
    var c: Array!{LargeElement}
    c.add({})
    Swag.require(c.count == 1 and c.capacity == 1)
}

// Growing without values keeps the first elements and the rule of 'grow', and publishes what was written in the reserve.
#test
{
    var a: Array!{u32}
    a.add([1, 2, 3])
    a.reserve(8)
    a.storage()[3] = 40
    a.resizeUninitialized(4)
    Swag.require(a.count == 4 and a.capacity == 8 and a[0] == 1 and a[2] == 3 and a[3] == 40)
    a.resizeUninitialized(9)
    Swag.require(a.count == 9 and a.capacity == 16 and a[0] == 1 and a[3] == 40)
    a.resizeUninitialized(1)
    Swag.require(a.count == 1 and a.capacity == 16 and a[0] == 1)
    a.resizeUninitialized(0)
    Swag.require(a.isEmpty() and a.capacity == 16)

    var none: Array!{u32}
    none.resizeUninitialized(0)
    Swag.require(none.isEmpty() and none.buffer == null)
}

struct TruncatedDrop
{
    id: u32
}

impl TruncatedDrop
{
    mtd opDrop() { DroppedIds += .id }
}

var DroppedIds: u32

// Cutting drops the elements that leave, once, and keeps the others and the buffer.
#test
{
    var a: Array!{TruncatedDrop}
    a.resize(4)
    for ref item, i in a
    {
        item.id = 1_u32 << cast(u32, i)
    }

    let capacity = a.capacity
    DroppedIds = 0
    a.truncate(4)
    Swag.require(DroppedIds == 0 and a.count == 4)
    a.truncate(2)
    Swag.require(DroppedIds == 12 and a.count == 2 and a.capacity == capacity and a[1].id == 2)
    a.truncate(0)
    Swag.require(DroppedIds == 15 and a.isEmpty())
    a.free()
    Swag.require(DroppedIds == 15)

    var none: Array!{String}
    none.truncate(0)
    Swag.require(none.isEmpty())
}

struct SelectedAllocator
{
    allocationCount: u32
    #[Swag.Align(16)]
    storage: [256] u8
}

impl Swag.IAllocator for SelectedAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        request.address  = ref .storage[0]
    }

    mtd impl realloc(request: *Swag.AllocatorRequest) { .alloc(request) }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// The storage comes from the selected allocator, and null gives back the one of the context.
#test
{
    var probe: SelectedAllocator
    var a:     Array!{u32}
    a.setAllocator(probe)
    a.add(5)
    Swag.require(a[0] == 5 and a.buffer == cast([*] u32, ref probe.storage[0]) and probe.allocationCount == 1)

    var b: Array!{u32}
    b.setAllocator(probe)
    b.setAllocator(null)
    b.add(6)
    Swag.require(b[0] == 6 and probe.allocationCount == 1)
}

// Each new element is made from its own index, with the room made once.
#test
{
    var a: Array!{u32}
    a.add(100)
    a.addEach(3, func(index) => cast(u32, index * index))
    Swag.require(a.count == 4 and a[0] == 100 and a[1] == 1 and a[2] == 4 and a[3] == 9)
    a.addEach(0, func(index) => cast(u32, index))
    Swag.require(a.count == 4)

    var names: Array!{String}
    names.addEach(20, func(index) => Format.toString("name %", index))
    Swag.require(names.count == 20 and names[0] == "name 0" and names[19] == "name 19")
}
