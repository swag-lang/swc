using Swag

struct RejectHashTableGrowthAllocator {}

impl Swag.IAllocator for RejectHashTableGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

// A rejected growth while replacing entries leaves the original table intact.
#test
{
    var reject: RejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    table.add(-1, -10)

    let oldAllocator = table.allocator
    table.allocator = ref reject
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
    table.allocator = oldAllocator

    Swag.require(failed.raised)
    Swag.require(table.count == 1 and table.contains(-1) and table[-1] == -10)
}

#test
{
    var reject: RejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    table.add(42, 420)

    let oldCapacity  = table.capacity
    let oldAllocator = table.allocator
    table.allocator = ref reject

    let failed = Swag.catchPanic(func|ref table, oldCapacity|() { table.reserve(oldCapacity + 1) })
    table.allocator = oldAllocator

    Swag.require(failed.raised)
    Swag.require(table.capacity == oldCapacity and table.count == 1 and table[42] == 420)
}

#test
{
    var reject: RejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    for key in 16
    {
        table.add(cast(s32, key), cast(s32, key + 100))
    }

    let oldCapacity  = table.capacity
    let oldAllocator = table.allocator
    table.allocator = ref reject

    let updateFailed       = Swag.catchPanic(func|ref table|() { table.add(7, 700) })
    let preserveFailed     = Swag.catchPanic(func|ref table|() { table.add(7, 777, updateValue: false) })
    let findFailed         = Swag.catchPanic(func|ref table|() { discard table.findOrAdd(7) })
    let borrowedFindFailed = Swag.catchPanic(func|ref table|()
    {
        discard table.findOrAddBorrowed(ref table.find(7).key)
    })
    let borrowedUpdateFailed = Swag.catchPanic(func|ref table|()
    {
        discard table.addBorrowed(ref table.find(7).key, ref table.find(8).value)
    })
    table.allocator = oldAllocator

    Swag.require(not updateFailed.raised and
                 not preserveFailed.raised and
                 not findFailed.raised and
                 not borrowedFindFailed.raised and
                 not borrowedUpdateFailed.raised)
    Swag.require(table.capacity == oldCapacity and table.count == 16 and table[7] == 108)
}

// Churn with one retained key reclaims deleted slots without growing the table.
#test
{
    var table: HashTable!{u64, String}
    const Text = "a borrowed value large enough to have owned storage"
    discard table.add(0, Text)
    let capacity = table.capacity
    for key in 1_u64 to 4096
    {
        discard table.addBorrowed(ref key, ref table.find(0).value)
        Swag.require(table.capacity == capacity and table.count == 2 and table[key] == Text)
        table.remove(key)
    }

    Swag.require(table.count == 1 and table[0] == Text)
}

// A key or a value read from the table itself can be inserted back: growing rehashes the entries
// they live in, so they are taken out first.
#test
{
    var h: HashTable!{String, String}
    discard h.add("seed", "a value long enough to live outside the inline storage")
    for i in 200
    {
        let key = Format.toString("k%", i)
        discard h.addBorrowed(ref key, ref h.find("seed").value)
    }

    Swag.require(h.count == 201)
    for _, v in h
    {
        Swag.require(deref v == "a value long enough to live outside the inline storage")
    }

    var keys: HashTable!{String, s32}
    discard keys.add("first key that is long enough to allocate", 1)
    for i in 100
    {
        discard keys.findOrAdd(Format.toString("%", i))
        discard keys.findOrAddBorrowed(ref keys.find("first key that is long enough to allocate").key)
    }

    Swag.require(keys.count == 101 and keys.getOrDefault("first key that is long enough to allocate", 0) == 1)
}

// Reserving no more than the current capacity does not allocate.
#test
{
    var reject: RejectHashTableGrowthAllocator
    var table:  HashTable!{s32, s32}
    table.allocator = ref reject

    let result = Swag.catchPanic(func|ref table|() { table.reserve(0) })
    Swag.require(not result.raised and table.capacity == 0)
}
