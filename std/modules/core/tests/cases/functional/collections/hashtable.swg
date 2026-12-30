using Swag

struct HashTableCollisionKey
{
    value: s32
}

impl Hash.IHash32 for HashTableCollisionKey
{
    mtd const impl compute()->u32 => 7
}

#[Swag.NoCopy]
struct HashTableNonCopyValue
{
    value: u32
}

#[Swag.NoCopy]
struct HashTableNonCopyKey
{
    value: u32
}

#test
{
    #assert(not Reflection.canCopy(HashTable!{s32, HashTableNonCopyValue}))
    #assert(not Reflection.canCopy(HashTable!{HashTableNonCopyKey, s32}))

    var table: HashTable!{s32, HashTableNonCopyValue}
    var value = HashTableNonCopyValue{value: 42}
    table.add(1, #move value)

    Swag.require(table.find(1).value.value == 42)
}

func assertHashTableBorrowTypes(table: *HashTable!{s32, s32})
{
    for ref key, value in deref table
    {
        #assert(#typeof(key) == *const s32)
        #assert(#typeof(value) == *s32)
    }

    for ref key, value in table.reversed()
    {
        #assert(#typeof(key) == *const s32)
        #assert(#typeof(value) == *s32)
    }
}

func assertConstHashTableBorrowTypes(table: *const HashTable!{s32, s32})
{
    Swag.require(table.tryFind(1) != null)
    Swag.require(table.tryFind(99) == null)

    for ref key, value in deref table
    {
        #assert(#typeof(key) == *const s32)
        #assert(#typeof(value) == *const s32)
        Swag.require(table.find(deref key).value == deref value)
    }

    for ref key, value in table.reversed()
    {
        #assert(#typeof(key) == *const s32)
        #assert(#typeof(value) == *const s32)
        Swag.require(table.find(deref key).value == deref value)
    }
}

struct RejectHashTableGrowthAllocator {}

impl Swag.IAllocator for RejectHashTableGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

func assertReverseIntTableIteration(table: HashTable!{s32, s32})->bool
{
    var forwardKeys:   Array!{s32}
    var forwardValues: Array!{s32}
    for key, value in table
    {
        forwardKeys.add(key)
        forwardValues.add(value)
    }

    var reverseKeys:   Array!{s32}
    var reverseValues: Array!{s32}
    for key, value in table.reversed()
    {
        reverseKeys.add(key)
        reverseValues.add(value)
    }

    if forwardKeys.count != reverseKeys.count
    {
        return false
    }

    for i in forwardKeys.count
    {
        let reverseIndex = reverseKeys.count - i - 1
        if forwardKeys[i] != reverseKeys[reverseIndex]
        {
            return false
        }

        if forwardValues[i] != reverseValues[reverseIndex]
        {
            return false
        }
    }

    return true
}

#test
{
    var table: HashTable!{s32, s32}
    Swag.require(table.isEmpty())
    Swag.require(not table.contains(1))
    Swag.require(table.tryFind(1) == null)

    var emptyVisits = 0
    for _, _ in table
    {
        emptyVisits += 1
    }

    Swag.require(emptyVisits == 0)

    table.add(1, 10)
    table[1] = 11
    table[3] = 30

    assertHashTableBorrowTypes(ref table)
    assertConstHashTableBorrowTypes(ref table)

    Swag.require(table.count == 2)
    Swag.require(table.contains(1))
    Swag.require(table.contains(3))
    Swag.require(table.getOrDefault(9, 99) == 99)
    Swag.require(table[1] == 11)
    Swag.require(table[3] == 30)
}

// Colliding keys preserve their values across tombstones and rehashing.
#test
{
    var table: HashTable!{HashTableCollisionKey, s32}
    table.add({value: 1}, 10)
    table.add({value: 2}, 20)
    table.add({value: 3}, 30)

    Swag.require(table.count == 3)
    Swag.require(table.find({value: 1}).value == 10)
    Swag.require(table.find({value: 2}).value == 20)
    Swag.require(table.find({value: 3}).value == 30)

    table.remove({value: 2})
    Swag.require(not table.contains({value: 2}))
    Swag.require(table.contains({value: 1}) and table.contains({value: 3}))

    table.add({value: 3}, 31)
    Swag.require(table.count == 2 and table.find({value: 3}).value == 31)

    table.add({value: 2}, 22)
    table.add({value: 4}, 40)
    Swag.require(table.count == 4)

    table.reserve(128)
    Swag.require(table.find({value: 1}).value == 10)
    Swag.require(table.find({value: 2}).value == 22)
    Swag.require(table.find({value: 3}).value == 31)
    Swag.require(table.find({value: 4}).value == 40)
}

#test
{
    var table: HashTable!{s32, s32}

    var movedValue: s32 = 20
    table.add(2, #move movedValue)

    let slot4 = table.findOrAdd(4)
    slot4.value = 40

    let entryTwo = table.find(2)
    entryTwo.value += 2

    Swag.require(table.count == 2)
    Swag.require(table[2] == 22)
    Swag.require(table[4] == 40)
}

#test
{
    var table: HashTable!{s32, s32}
    table.add(1, 11)
    table.add(2, 22)
    table.add(3, 30)
    table.add(4, 40)

    var sumKeys   = 0
    var sumValues = 0
    for key, value in table
    {
        #assert(#typeof(key) == s32)
        #assert(#typeof(value) == s32)
        sumKeys   += key
        sumValues += value
    }

    Swag.require(sumKeys == 10)
    Swag.require(sumValues == 103)
}

#test
{
    var table: HashTable!{s32, s32}
    table.add(1, 11)
    table.add(2, 22)
    table.add(3, 30)
    table.add(4, 40)

    Swag.require(assertReverseIntTableIteration(table))
}

#test
{
    var table: HashTable!{s32, s32}
    table.add(1, 11)
    table.add(2, 22)
    table.add(3, 30)

    table.remove(2)
    Swag.require(not table.contains(2))
    Swag.require(table.count == 2)

    table.add(2, 200)
    table.add(2, 999, false)
    Swag.require(table.count == 3)
    Swag.require(table[2] == 200)

    let capacity = table.capacity
    table.clear()
    Swag.require(table.isEmpty())
    Swag.require(not table.contains(1))
    Swag.require(not table.contains(2))
    Swag.require(table.capacity == capacity)

    table.add(1, 100)
    table.add(2, 200)
    table.add(3, 300)
    Swag.require(table.count == 3)
    Swag.require(table[1] == 100 and table[2] == 200 and table[3] == 300)
}

// Clearing after a removal resets tombstones and leaves the table reusable.
#test
{
    var table: HashTable!{s32, s32}
    table.add(1, 10)
    table.add(2, 20)
    table.add(3, 30)
    table.remove(2)
    let capacity = table.capacity

    table.clear()
    Swag.require(table.isEmpty() and table.capacity == capacity)
    Swag.require(not table.contains(1) and not table.contains(2) and not table.contains(3))

    table.add(2, 200)
    Swag.require(table.count == 1 and table[2] == 200)
}

// Free drops active and deleted owned entries, releases capacity, and permits reuse.
#test
{
    var table: HashTable!{String, String}
    table.add("keep", "active value")
    table.add("deleted", "deleted value")
    table.remove("deleted")

    table.free()
    Swag.require(table.isEmpty() and table.capacity == 0)

    table.add("reused", "new value")
    Swag.require(table.count == 1 and table["reused"] == "new value")
    table.free()
    Swag.require(table.isEmpty() and table.capacity == 0)
}

func assertTableStringValue(table: HashTable!{string, String}, key: string, expected: string)->bool
{
    let entry = table.tryFind(key)
    return entry != null and entry.value == expected and entry.value.count == expected.count
}

#test
{
    var original: HashTable!{string, s32}
    original.add("alpha", 1)

    let entry = unwrap original.tryFind("alpha")
    Swag.require(entry.value == 1)
}

#test
{
    var original: HashTable!{s32, String}
    original.add(1, "one")
}

#test
{
    var original: HashTable!{string, String}
    original.add("alpha", "one")

    Swag.require(assertTableStringValue(original, "alpha", "one"))
}

#test
{
    var original: HashTable!{string, String}
    original.add("alpha", "one")
    original.add("beta", "two")

    Swag.require(assertTableStringValue(original, "alpha", "one"))
    Swag.require(assertTableStringValue(original, "beta", "two"))
    Swag.require(original.tryFind("gamma") == null)
}

#test
{
    var original: HashTable!{string, String}
    original.add("alpha", "one")
    original.add("beta", "two")

    var copy = original
    copy["alpha"] = "uno"
    copy.findOrAdd("gamma").value = "three"

    Swag.require(assertTableStringValue(original, "alpha", "one"))
    Swag.require(assertTableStringValue(original, "beta", "two"))
    Swag.require(original.tryFind("gamma") == null)

    Swag.require(assertTableStringValue(copy, "alpha", "uno"))
    Swag.require(assertTableStringValue(copy, "beta", "two"))
    Swag.require(assertTableStringValue(copy, "gamma", "three"))
}

#test
{
    var original: HashTable!{string, String}
    original.add("alpha", "one")
    original.add("beta", "two")
    original.remove("alpha")

    var copy = original
    copy.add("alpha", "uno")

    Swag.require(original.tryFind("alpha") == null)
    Swag.require(assertTableStringValue(original, "beta", "two"))

    Swag.require(assertTableStringValue(copy, "alpha", "uno"))
    Swag.require(assertTableStringValue(copy, "beta", "two"))
}

#test
{
    var table: HashTable!{s32, s32}
    table.add(1, 10)
    table.add(2, 20)

    table.opSet([struct { k: s32, v: s32 }{k: 3, v: 30}])

    Swag.require(table.count == 1)
    Swag.require(not table.contains(1))
    Swag.require(not table.contains(2))
    Swag.require(table.contains(3))
    Swag.require(table[3] == 30)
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
    var table: HashTable!{s32, s32}
    table.reserve(33)

    table.add(10, 100)
    table.add(42, 420)
    table.add(74, 740)

    Swag.require(table.capacity >= 33)
    Swag.require(table.contains(10))
    Swag.require(table.contains(42))
    Swag.require(table.contains(74))
    Swag.require(table[10] == 100)
    Swag.require(table[42] == 420)
    Swag.require(table[74] == 740)
}

#test
{
    var table: HashTable!{s32, s32}
    let result = Swag.catchPanic(func|ref table|() { table.reserve(Swag.U64.Max) })
    Swag.require(result.raised)
    Swag.require(result.message() == "HashTable capacity exceeds addressable memory")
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

// A value that cannot be copied is default-initialized in place, in a new slot and in a reused one.
#test
{
    var table: HashTable!{u32, HashTableNonCopyValue}
    table.findOrAdd(1).value.value = 10
    table.remove(1)
    Swag.require(table.findOrAdd(1).value.value == 0)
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
