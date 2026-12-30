#global #[Swag.StrictSafety]
#global private

using Swag

tls var StaticArrayDropCount: s32 = 0

struct StaticArrayVisitProbe
{
    value: s32
}

struct StaticArrayDropTracked
{
    value: s32
}

impl StaticArrayDropTracked
{
    mtd opDrop()
    {
        if .value == 0
        {
            return
        }

        Swag.require(.value > 0)
        StaticArrayDropCount += 1
        .value = -1
    }
}

func resetStaticArrayDropTrace()
{
    StaticArrayDropCount = 0
}

func visitStructStaticArray(values: *StaticArray!{StaticArrayVisitProbe, 4_u64})->s32
{
    for value, index in deref values where value.value != 12
    {
        if index == 0
        {
            continue
        }

        return value.value + cast(s32, index)
    }

    return 0
}

func visitStructStaticArrayReverse(values: *StaticArray!{StaticArrayVisitProbe, 4_u64})->s32
{
    var score = 0
    for value, index in values.reversed()
    {
        score += value.value + cast(s32, index)
        if value.value == 12
        {
            return score
        }
    }

    return score
}

func assertConstStaticArrayEnds(values: *const StaticArray!{s32, 4_u64})->s32
{
    let front = values.frontPtr()
    let back  = values.backPtr()
    #assert(#typeof(front) == *const s32)
    #assert(#typeof(back) == *const s32)
    return deref front + deref back
}

#test
{
    let seed: [4] s32 = [1, 2, 3, 4]

    var values: StaticArray!{s32, 4_u64}
    values = seed

    Swag.require(values.count == 4)
    Swag.require(Slice.equals(values.toSlice(), seed))
    Swag.require(assertConstStaticArrayEnds(ref values) == 5)

    let readOnly: *const StaticArray!{s32, 4_u64} = ref values
    let middle = readOnly[1 until 3]
    #assert(#typeof(middle) == #type [..] const s32)
    Swag.require(Slice.equals(middle, [2, 3]))

    let tail = values[2 to]
    #assert(#typeof(tail) == #type [..] s32)
    tail[0] = 9
    Swag.require(values[2] == 9 and middle[1] == 9)
}

// A rejected replacement leaves the existing array intact.
#test
{
    var values:    StaticArray!{s32, 2_u64}
    let oversized: [3] s32 = [1, 2, 3]
    values.add(10)
    values.add(20)

    let failed = Swag.catchPanic(func|ref values, oversized|()
    {
        values.opSet(oversized)
    })

    Swag.require(failed.raised)
    Swag.require(values.count == 2 and values[0] == 10 and values[1] == 20)
}

#test
{
    var values: StaticArray!{s32, 4_u64}
    values.resize(4)

    Swag.require(values.count == 4)
    values[0] = 7
    values[3] = 9
    Swag.require(values[0] == 7)
    Swag.require(values[3] == 9)
}

#test
{
    var values: StaticArray!{s32, 4_u64}
    values.add(3)
    values.add(1)
    values.add(4)
    values.add(2)

    values.sort()
    Swag.require(Slice.equals(values.toSlice(), [1, 2, 3, 4]))

    values.sortReverse()
    Swag.require(Slice.equals(values.toSlice(), [4, 3, 2, 1]))
}

#test
{
    var values: StaticArray!{s32, 3_u64}
    values.addOnce(1)
    values.addOnce(2)
    values.addOnce(2)

    Swag.require(values.count == 2)
    Swag.require(values[0] == 1 and values[1] == 2)

    values.addOnce(3)
    values.addOnce(1)
    Swag.require(values.count == 3)
    Swag.require(values[0] == 1 and values[1] == 2 and values[2] == 3)

    let fullArray = Swag.catchPanic(func|ref values|() { values.addOnce(4) })
    Swag.require(fullArray.raised)
    Swag.require(values.count == 3)
    Swag.require(values[0] == 1 and values[1] == 2 and values[2] == 3)
}

#test
{
    var values: StaticArray!{s32, 4_u64}
    values.add(1)
    values.add(2)

    var moved: s32 = 3
    values.insertAt(values.count, #move moved)

    let expected: [3] s32 = [1, 2, 3]
    Swag.require(Slice.equals(values.toSlice(), expected))
}

#test
{
    var values: StaticArray!{s32, 5_u64}
    let initialized = values.emplaceInitAddress(2)
    #[Swag.Trusted("emplaceInitAddress made room for two values, and set them")]
    {
        Swag.require(initialized[0] == 0 and initialized[1] == 0)
    }

    #[Swag.Trusted("emplaceInitAddress made room for two values, and set them")]
    {
        initialized[0] = 1
    }

    #[Swag.Trusted("emplaceInitAddress made room for two values, and set them")]
    {
        initialized[1] = 2
    }

    values.add(3)
    values.add(4)
    values.add(5)

    Swag.require(values.popBack() == 5)
    values.removeBack()
    values.add(4)
    values.add(5)

    values.removeAt(1)
    Swag.require(Slice.equals(values.toSlice(), [1, 5, 3, 4]))
    values.remove(3)
    values.remove(99)
    Swag.require(Slice.equals(values.toSlice(), [1, 5, 4]))
    values.removeOrdered(5)
    values.removeOrdered(99)
    Swag.require(Slice.equals(values.toSlice(), [1, 4]))
}

#test
{
    var values: StaticArray!{StaticArrayVisitProbe, 4_u64}
    values.add({value: 1})
    values.add({value: 2})
    values.add({value: 3})

    for ref value in values
    {
        value.value += 10
    }

    Swag.require(values[0].value == 11)
    Swag.require(values[1].value == 12)
    Swag.require(values[2].value == 13)
    Swag.require(visitStructStaticArray(ref values) == 15)
    Swag.require(visitStructStaticArrayReverse(ref values) == 28)
}

#test
{
    var values: StaticArray!{s32, 4_u64}
    values.add(3)
    values.add(5)
    values.add(7)

    var pairCount = 0_u64
    var pairCode  = 0
    for left, right, index in values.pairs()
    {
        Swag.require(index == pairCount)
        pairCount += 1
        pairCode  = pairCode * 100 + left * 10 + right
    }

    Swag.require(pairCount == 2 and pairCode == 3557)

    var empty: StaticArray!{s32, 2_u64}
    for _, _, _ in empty.pairs()
    {
        pairCount += 1
    }

    Swag.require(pairCount == 2)
}

#test
{
    let seed: [4] s32 = [10, 20, 30, 40]

    var values: StaticArray!{s32, 4_u64}
    values = seed

    var reverseIndex = Swag.U64.Max
    for value, index in values.reversed()
    {
        if value == 30
        {
            reverseIndex = index
        }
    }

    Swag.require(reverseIndex == 2)
}

#test
{
    resetStaticArrayDropTrace()

    scope
    {
        var values: StaticArray!{StaticArrayDropTracked, 4_u64}
        let seed = values.emplaceAddress(4)
        #[Swag.Trusted("emplaceAddress made room for four values, which are written here")]
        {
            seed[0].value = 1
            seed[1].value = 2
            seed[2].value = 3
            seed[3].value = 4
        }

        values.removeAtOrdered(2, 2)

        Swag.require(values.count == 2)
        Swag.require(values[0].value == 1)
        Swag.require(values[1].value == 2)
    }

    Swag.require(StaticArrayDropCount == 4)
}

#test
{
    resetStaticArrayDropTrace()
    var values: StaticArray!{StaticArrayDropTracked, 3_u64}
    let initial = values.emplaceAddress(2)
    #[Swag.Trusted("emplaceAddress made room for two values, which are written here")]
    {
        initial[0].value = 1
        initial[1].value = 2
    }

    values.clear()
    Swag.require(values.isEmpty() and StaticArrayDropCount == 2)

    let appended = values.emplaceInitAddress()
    #[Swag.Trusted("emplaceInitAddress made room for one value")]
    {
        appended[0].value = 3
    }

    values.free()
    Swag.require(values.isEmpty() and StaticArrayDropCount == 3)
}

// An element can be inserted back into its own array: the shift would otherwise overwrite it
// before it is copied.
#test
{
    var s: StaticArray!{String, 8}
    s.add("one")
    s.add("two")
    s.add("three")
    s.insertBorrowedAt(0, ref s[2])
    Swag.require(s.count == 4 and s[0] == "three" and s[1] == "one" and s[2] == "two" and s[3] == "three")
    s.insertBorrowedAt(1, ref s[3])
    Swag.require(s.count == 5 and s[1] == "three" and s[2] == "one" and s[4] == "three")
}

#test
{
    var values: StaticArray!{s32, 4}
    Swag.require(values[until 0].count == 0)
    Swag.require(values[to].count == 0)
    values.add([10, 20, 30, 40])
    Swag.require(values[values.count to].count == 0)
    Swag.require(values[2 until 2].count == 0)
}
