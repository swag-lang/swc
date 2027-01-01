#global #[Swag.StrictSafety]
#global private

using Swag

struct RejectHashSetGrowthAllocator {}

struct HashSetCopyFailureAllocator
{
    backing:         Swag.IAllocator
    allocationCount: u32
    failAt:          u32
}

impl Swag.IAllocator for HashSetCopyFailureAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest)
    {
        .allocationCount += 1
        if .failAt and .allocationCount == .failAt
        {
            request.address = null
            return
        }

        .backing.alloc(request)
    }

    mtd impl realloc(request: *Swag.AllocatorRequest)
    {
        .backing.realloc(request)
    }

    mtd impl free(request: *Swag.AllocatorRequest)
        where ends request.address
    {
        .backing.free(request)
    }
}

impl Swag.IAllocator for RejectHashSetGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// A rejected copy allocation leaves the source table owned by the source set.
#test
{
    var backing: Swag.Allocator
    backing.setup()
    backing.configure(false, false, false, false, false)
    var allocator: HashSetCopyFailureAllocator
    #[Swag.Trusted("the backing allocator outlives the wrapper and values that use it")]
    {
        allocator = HashSetCopyFailureAllocator{backing: ref backing}
    }

    scope
    {
        var values: HashSet!{s32}
        #[Swag.Trusted("The wrapper allocator is kept alive through the set's scope")]
        {
            values.allocator = ref allocator
        }

        values.add(42)

        allocator.allocationCount = 0
        allocator.failAt = 1
        let failed = Swag.catchPanic(func|ref values|()
        {
            let copied = values
            discard copied.count
        })
        Swag.require(failed.raised and values.contains(42))
        Swag.require(backing.stats().countAlloc == 1)

        allocator.failAt = 0
        var copied = values
        Swag.require(copied.contains(42))
        copied.remove(42)
        Swag.require(not copied.contains(42) and values.contains(42))
    }

    Swag.require(backing.stats().countAlloc == 0)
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
    #[Swag.Trusted("The local allocator is installed only for this set operation and restored before it can end")]
    {
        values.allocator = ref reject
    }

    let failed = Swag.catchPanic(func|ref values, ref replacement|()
    {
        values.opSet(replacement.toSlice())
    })
    #[Swag.Trusted("The local allocator is still alive and this restores the set's previous allocator")]
    {
        values.allocator = oldAllocator
    }

    Swag.require(failed.raised)
    Swag.require(values.count == 1 and values.contains(-1))
}

#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    let oldAllocator = values.allocator
    #[Swag.Trusted("The local allocator is installed only for this set operation and restored before it can end")]
    {
        values.allocator = ref reject
    }

    let result = Swag.catchPanic(func|ref values|() { values.reserve(0) })
    #[Swag.Trusted("The local allocator is still alive and this restores the set's previous allocator")]
    {
        values.allocator = oldAllocator
    }

    Swag.require(not result.raised and values.capacity == 0)
}

#test
{
    var reject: RejectHashSetGrowthAllocator
    var values: HashSet!{s32}
    values.add(42)

    let oldCapacity  = values.capacity
    let oldAllocator = values.allocator
    #[Swag.Trusted("The local allocator is installed only for this set operation and restored before it can end")]
    {
        values.allocator = ref reject
    }

    let failed = Swag.catchPanic(func|ref values, oldCapacity|() { values.reserve(oldCapacity + 1) })
    #[Swag.Trusted("The local allocator is still alive and this restores the set's previous allocator")]
    {
        values.allocator = oldAllocator
    }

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
    #[Swag.Trusted("The local allocator is installed only for these set operations and restored before it can end")]
    {
        values.allocator = ref reject
    }

    let duplicateFailed = Swag.catchPanic(func|ref values|() { discard values.add(7) })
    var toggleResult    = true
    let toggleFailed    = Swag.catchPanic(func|ref values, ref toggleResult|() { toggleResult = values.toggle(7) })
    #[Swag.Trusted("The local allocator is still alive and this restores the set's previous allocator")]
    {
        values.allocator = oldAllocator
    }

    Swag.require(not duplicateFailed.raised and not toggleFailed.raised and not toggleResult)
    Swag.require(values.capacity == oldCapacity and values.count == 15 and not values.contains(7))
}
