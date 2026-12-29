#global #[Swag.StrictSafety]
#global private

// Every collection can be visited through a constant borrow, in the order it promises.

func sumStaticArray(values: *const StaticArray!{s32, 4})->s32
{
    var sum = 0_s32
    for value, index in deref values
    {
        sum += value * cast(s32, index + 1)
    }

    for ref value in deref values
    {
        #assert(#typeof(value) == *const s32)
        sum += deref value
    }

    return sum
}

func sumList(values: *const List!{s32})->s32
{
    var sum = 0_s32
    for value, node, index in deref values
    {
        #assert(#typeof(node) == *const ListEntry!{s32})
        sum += value * cast(s32, index + 1)
    }

    for ref value in deref values
    {
        #assert(#typeof(value) == *const s32)
        sum += deref value
    }

    return sum
}

func sumOrderedMap(values: *const OrderedMap!{s32, s32})->s32
{
    var sum = 0_s32
    for key, value, index in deref values
    {
        sum += key * value * cast(s32, index + 1)
    }

    for ref key, value in deref values
    {
        #assert(#typeof(key) == *const s32)
        #assert(#typeof(value) == *const s32)
        sum += deref key + deref value
    }

    return sum
}

func firstOrderedKey(keys: *const OrderedSet!{s32})->s32
{
    for key in deref keys
    {
        return key
    }

    return -1
}

func countSetBitsByVisit(bits: *const BitArray)->u64
{
    var count = 0_u64
    for bit in deref bits
    {
        if not bit
        {
            continue
        }

        count += 1
    }

    return count
}

func orderAscending(left, right: *const s32)->s32 => deref left - deref right

#test
{
    var values: StaticArray!{s32, 4}
    Swag.require(sumStaticArray(ref values) == 0)
    values.add(3)
    values.add(5)
    Swag.require(sumStaticArray(ref values) == 3 + 10 + 8)
}

#test
{
    var values: List!{s32}
    Swag.require(sumList(ref values) == 0)
    values.addBack(3)
    values.addBack(5)
    Swag.require(sumList(ref values) == 3 + 10 + 8)
}

#test
{
    var values = OrderedMap!{s32, s32}.create(ref orderAscending)
    values.add(2, 7)
    values.add(1, 4)
    Swag.require(sumOrderedMap(ref values) == 4 + 28 + 14)
}

#test
{
    var keys = OrderedSet!{s32}.create(ref orderAscending)
    Swag.require(firstOrderedKey(ref keys) == -1)
    keys.add(9)
    keys.add(6)
    Swag.require(firstOrderedKey(ref keys) == 6)
}

#test
{
    var bits: BitArray
    Swag.require(countSetBitsByVisit(ref bits) == 0)
    bits.resize(40, true)
    bits.set(33, false)
    Swag.require(countSetBitsByVisit(ref bits) == 39)
}

// Removing a range keeps the elements after it in order, whichever method states it.
#test
{
    var values: StaticArray!{String, 6}
    values.add("a")
    values.add("b")
    values.add("c")
    values.add("d")
    values.remove(1, 2)
    Swag.require(values.count == 2 and values[0] == "a" and values[1] == "d")

    // The vacated slots are usable again.
    values.add("e")
    Swag.require(values.count == 3 and values[2] == "e")
}
