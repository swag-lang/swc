using Swag

struct RejectHashSetGrowthAllocator {}

impl Swag.IAllocator for RejectHashSetGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// A rejected growth while replacing keys leaves the original set intact.
#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    values.add(-1)

    var replacement: Array!{s32}
    for i in 17
    {
        replacement.add(cast(s32, i))
    }

    let oldAllocator = values.allocator
    values.allocator = ref reject
    let failed = Swag.catchPanic(func|ref values, ref replacement|()
    {
        values.opSet(replacement.toSlice())
    })
    values.allocator = oldAllocator

    Swag.require(failed.raised)
    Swag.require(values.count == 1 and values.contains(-1))
}

#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    values.allocator = ref reject

    let result = Swag.catchPanic(func|ref values|() { values.reserve(0) })
    Swag.require(not result.raised and values.capacity == 0)
}

#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    values.add(42)

    let oldCapacity  = values.capacity
    let oldAllocator = values.allocator
    values.allocator = ref reject

    let failed = Swag.catchPanic(func|ref values, oldCapacity|() { values.reserve(oldCapacity + 1) })
    values.allocator = oldAllocator

    Swag.require(failed.raised)
    Swag.require(values.capacity == oldCapacity and values.count == 1 and values.contains(42))
}

#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    for value in 16
    {
        values.add(cast(s32, value))
    }

    let oldCapacity  = values.capacity
    let oldAllocator = values.allocator
    values.allocator = ref reject

    let duplicateFailed = Swag.catchPanic(func|ref values|() { discard values.add(7) })
    var toggleResult    = true
    let toggleFailed    = Swag.catchPanic(func|ref values, ref toggleResult|() { toggleResult = values.toggle(7) })
    values.allocator = oldAllocator

    Swag.require(not duplicateFailed.raised and not toggleFailed.raised and not toggleResult)
    Swag.require(values.capacity == oldCapacity and values.count == 15 and not values.contains(7))
}

// A key read from the set itself can be added back while the set grows.
#test
{
    var s: HashSet!{String}
    discard s.add("a key long enough to live outside the inline storage")
    for i in 100
    {
        for k in s
        {
            discard s.add(k)
            break
        }

        discard s.add(Format.toString("key %", i))
    }

    Swag.require(s.count == 101 and s.contains("a key long enough to live outside the inline storage"))
}
