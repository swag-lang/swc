using Swag

#[Swag.NoCopy]
struct HashSetNonCopyKey
{
    value: u32
}

struct HashSetCollisionKey
{
    value: s32
}

impl Hash.IHash32 for HashSetCollisionKey
{
    mtd const impl compute()->u32 => 7
}

#test
{
    #assert(not Reflection.canCopy(HashSet!{HashSetNonCopyKey}))

    var values: HashSet!{HashSetNonCopyKey}
    for i in 40
    {
        var key = HashSetNonCopyKey{value: cast(u32, i)}
        values.add(#move key)
    }

    Swag.require(values.count == 40)
    Swag.require(values.contains(HashSetNonCopyKey{value: 0}))
    Swag.require(values.contains(HashSetNonCopyKey{value: 39}))
}

func assertHashSetKeysAreReadOnly(values: *HashSet!{s32})
{
    for ref key in deref values
    {
        #assert(#typeof(key) == *const s32)
    }

    for ref key in values.reversed()
    {
        #assert(#typeof(key) == *const s32)
    }
}

struct RejectHashSetGrowthAllocator {}

impl Swag.IAllocator for RejectHashSetGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

func assertStringSetHas(values: HashSet!{String}, expected: string)->bool
{
    for value in values
    {
        if value.toString() == expected
        {
            return true
        }
    }

    return false
}

func assertReverseIntSetIteration(values: HashSet!{s32})->bool
{
    var forward: Array!{s32}
    for value in values
    {
        forward.add(value)
    }

    var reverse: Array!{s32}
    for value in values.reversed()
    {
        reverse.add(value)
    }

    if forward.count != reverse.count
    {
        return false
    }

    for i in forward.count
    {
        if forward[i] != reverse[reverse.count - i - 1]
        {
            return false
        }
    }

    return true
}

#test
{
    var values: HashSet!{s32}
    Swag.require(values.isEmpty())
    Swag.require(not values.contains(1))

    var emptyVisits = 0
    for _ in values
    {
        emptyVisits += 1
    }

    Swag.require(emptyVisits == 0)

    values.add(1)
    values.add(3)
    values.add(1)

    assertHashSetKeysAreReadOnly(ref values)

    Swag.require(values.count == 2)
    Swag.require(values.contains(1))
    Swag.require(values.contains(3))

    var sum = 0
    for value in values
    {
        sum += value
    }

    Swag.require(sum == 4)
}

// Colliding keys remain findable across removal, tombstone reuse, and rehashing.
#test
{
    var values: HashSet!{HashSetCollisionKey}
    values.add({value: 1})
    values.add({value: 2})
    values.add({value: 3})

    Swag.require(values.count == 3)
    Swag.require(values.contains({value: 1}))
    Swag.require(values.contains({value: 2}))
    Swag.require(values.contains({value: 3}))

    values.add({value: 3})
    Swag.require(values.count == 3)

    values.remove({value: 2})
    Swag.require(not values.contains({value: 2}))
    Swag.require(values.contains({value: 1}) and values.contains({value: 3}))

    values.add({value: 3})
    Swag.require(values.count == 2)

    Swag.require(not values.toggle({value: 3}))
    Swag.require(not values.contains({value: 3}))
    Swag.require(values.count == 1)

    Swag.require(values.toggle({value: 3}))
    Swag.require(values.contains({value: 3}) and values.count == 2)

    values.add({value: 4})
    Swag.require(values.count == 3 and values.contains({value: 4}))

    values.reserve(128)
    Swag.require(values.contains({value: 1}))
    Swag.require(values.contains({value: 3}))
    Swag.require(values.contains({value: 4}))
}

#test
{
    var values: HashSet!{s32}
    values.add(1)
    values.add(2)
    values.add(3)
    values.add(4)

    Swag.require(assertReverseIntSetIteration(values))
}

#test
{
    var values: HashSet!{s32}
    values.add(1)
    values.add(2)
    values.add(3)

    values.remove(2)
    Swag.require(not values.contains(2))
    Swag.require(values.count == 2)

    values.add(2)
    Swag.require(values.contains(2))
    Swag.require(values.count == 3)

    let capacity = values.capacity
    values.clear()
    Swag.require(values.isEmpty())
    Swag.require(not values.contains(1))
    Swag.require(not values.contains(2))
    Swag.require(not values.contains(3))
    Swag.require(values.capacity == capacity)

    values.add(1)
    values.add(2)
    values.add(3)
    Swag.require(values.count == 3)
    Swag.require(values.contains(1) and values.contains(2) and values.contains(3))
}

// Clearing after a removal drops tombstones and leaves the allocated table reusable.
#test
{
    var values: HashSet!{s32}
    values.add(1)
    values.add(2)
    values.add(3)
    values.remove(2)
    let capacity = values.capacity

    values.clear()
    Swag.require(values.isEmpty() and values.capacity == capacity)
    Swag.require(not values.contains(1) and not values.contains(2) and not values.contains(3))

    values.add(2)
    Swag.require(values.count == 1 and values.contains(2))
}

// Free drops active and deleted string slots, releases capacity, and permits reuse.
#test
{
    var values: HashSet!{String}
    values.add("keep")
    values.add("deleted")
    values.remove("deleted")

    values.free()
    Swag.require(values.isEmpty() and values.capacity == 0)

    values.add("reused")
    Swag.require(values.count == 1 and values.contains("reused"))
    values.free()
    Swag.require(values.isEmpty() and values.capacity == 0)
}

#test
{
    var moved: String = "beta"

    var values: HashSet!{String}
    values.add("alpha")
    values.add(#move moved)

    Swag.require(values.count == 2)
    Swag.require(values.contains("alpha"))
    Swag.require(values.contains("beta"))
    Swag.require(assertStringSetHas(values, "alpha"))
    Swag.require(assertStringSetHas(values, "beta"))
}

#test
{
    var original: HashSet!{String}
    original.add("alpha")
    original.add("beta")
    original.remove("alpha")

    var copy = original
    copy.add("gamma")
    copy.add("alpha")

    Swag.require(not assertStringSetHas(original, "alpha"))
    Swag.require(assertStringSetHas(original, "beta"))

    Swag.require(assertStringSetHas(copy, "alpha"))
    Swag.require(assertStringSetHas(copy, "beta"))
    Swag.require(assertStringSetHas(copy, "gamma"))
}

#test
{
    var values: HashSet!{s32}
    values.add(1)
    values.add(2)

    let seed: [1] s32 = [3]
    values = seed

    Swag.require(values.count == 1)
    Swag.require(not values.contains(1))
    Swag.require(not values.contains(2))
    Swag.require(values.contains(3))
}

#test
{
    var values: HashSet!{s32}
    values.reserve(33)

    values.add(10)
    values.add(42)
    values.add(74)

    Swag.require(values.capacity >= 33)
    Swag.require(values.contains(10))
    Swag.require(values.contains(42))
    Swag.require(values.contains(74))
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
    var values: HashSet!{s32}
    let result = Swag.catchPanic(func|ref values|() { values.reserve(Swag.U64.Max) })
    Swag.require(result.raised)
    Swag.require(result.message() == "HashSet capacity exceeds addressable memory")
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

#test
{
    var values: HashSet!{s32}

    Swag.require(values.toggle(10))
    Swag.require(values.contains(10))
    Swag.require(values.count == 1)

    Swag.require(not values.toggle(10))
    Swag.require(not values.contains(10))
    Swag.require(values.isEmpty())

    values.add(42)
    Swag.require(not values.toggle(42))
    Swag.require(not values.contains(42))
    Swag.require(values.isEmpty())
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

// An address is a key like another one, which stands for its place and not for what is there.
#test
{
    let numbers: [3] s32 = [7, 7, 7]
    var places:  HashSet!{*const s32}
    discard places.add(ref numbers[0])
    discard places.add(ref numbers[2])
    discard places.add(ref numbers[0])
    Swag.require(places.count == 2)
    Swag.require(places.contains(ref numbers[2]))
    Swag.require(not places.contains(ref numbers[1]))
}

// Churn with one retained key reclaims deleted slots without growing the set.
#test
{
    var values: HashSet!{u32}
    values.add(0)
    let capacity = values.capacity
    for key in 1_u32 to 1000
    {
        values.add(key)
        Swag.require(values.capacity == capacity and values.count == 2 and values.contains(0))
        values.remove(key)
    }

    for key in 1_u32 to 1000
    {
        Swag.require(values.toggle(key))
        Swag.require(values.capacity == capacity and values.count == 2 and values.contains(0))
        Swag.require(not values.toggle(key))
    }
}
