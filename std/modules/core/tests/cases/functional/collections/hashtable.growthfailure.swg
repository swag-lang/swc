#global #[Swag.StrictSafety]
#global private

using Swag

struct StrictRejectHashTableGrowthAllocator {}

impl Swag.IAllocator for StrictRejectHashTableGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// A rejected growth while replacing entries leaves the original table intact.
#test
{
    var reject: StrictRejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    table.add(-1, -10)

    let oldAllocator = table.allocator
    #[Swag.Trusted("The local allocator is installed only for this table operation and restored before it can end")]
    {
        table.allocator = ref reject
    }
    let failed = Swag.catchPanic(func|ref table|()
    {
        table.opSet([
            struct { k: s32, v: s32 }{k: 0, v: 100},
            {k: 1, v: 101},
            {k: 2, v: 102},
            {k: 3, v: 103},
            {k: 4, v: 104},
            {k: 5, v: 105},
            {k: 6, v: 106},
            {k: 7, v: 107},
            {k: 8, v: 108},
            {k: 9, v: 109},
            {k: 10, v: 110},
            {k: 11, v: 111},
            {k: 12, v: 112},
            {k: 13, v: 113},
            {k: 14, v: 114},
            {k: 15, v: 115},
            {k: 16, v: 116}])
    })
    #[Swag.Trusted("The local allocator is still alive and this restores the table's previous allocator")]
    {
        table.allocator = oldAllocator
    }

    Swag.require(failed.raised)
    Swag.require(table.count == 1 and table.contains(-1) and table[-1] == -10)
}

#test
{
    var reject: StrictRejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    table.add(42, 420)

    let oldCapacity  = table.capacity
    let oldAllocator = table.allocator
    #[Swag.Trusted("The local allocator is installed only for this table operation and restored before it can end")]
    {
        table.allocator = ref reject
    }

    let failed = Swag.catchPanic(func|ref table, oldCapacity|() { table.reserve(oldCapacity + 1) })
    #[Swag.Trusted("The local allocator is still alive and this restores the table's previous allocator")]
    {
        table.allocator = oldAllocator
    }

    Swag.require(failed.raised)
    Swag.require(table.capacity == oldCapacity and table.count == 1 and table[42] == 420)
}

#test
{
    var reject: StrictRejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    for key in 16
    {
        table.add(cast(s32, key), cast(s32, key + 100))
    }

    let oldCapacity  = table.capacity
    let oldAllocator = table.allocator
    #[Swag.Trusted("The local allocator is installed only for these table operations and restored before it can end")]
    {
        table.allocator = ref reject
    }

    let updateFailed       = Swag.catchPanic(func|ref table|() { table.add(7, 700) })
    let preserveFailed     = Swag.catchPanic(func|ref table|() { table.add(7, 777, updateValue: false) })
    let findFailed         = Swag.catchPanic(func|ref table|() { discard table.findOrAdd(7) })
    #[Swag.Trusted("The local allocator is still alive and this restores the table's previous allocator")]
    {
        table.allocator = oldAllocator
    }

    Swag.require(not updateFailed.raised and
                 not preserveFailed.raised and
                 not findFailed.raised)
    Swag.require(table.capacity == oldCapacity and table.count == 16 and table[7] == 700)
}

#test
{
    var reject: StrictRejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    let oldAllocator = table.allocator
    #[Swag.Trusted("The local allocator is installed only for this table operation and restored before it can end")]
    {
        table.allocator = ref reject
    }

    let result = Swag.catchPanic(func|ref table|() { table.reserve(0) })
    #[Swag.Trusted("The local allocator is still alive and this restores the table's previous allocator")]
    {
        table.allocator = oldAllocator
    }
    Swag.require(not result.raised and table.capacity == 0)
}
