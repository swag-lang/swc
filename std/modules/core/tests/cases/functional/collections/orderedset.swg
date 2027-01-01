#global #[Swag.StrictSafety]
#global private

using Swag

func assertOrderedSetKeysAreReadOnly(values: *OrderedSet!{s32})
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

#test
{
    var set: OrderedSet!{s32}
    let failed = Swag.catchPanic(func|ref set|() { discard set.add(1) })
    Swag.require(failed.raised and failed.message() == "ordered set has not been initialized with a comparator")
    Swag.require(set.isEmpty())
}

#test
{
    var set: OrderedSet!{s32}
    set.initialize(func(left, right: *const s32)->s32 => deref left <=> deref right)
    Swag.require(set.add(4))
    Swag.require(set.add(1))
    Swag.require(set.add(3))
    Swag.require(not set.add(3))
    Swag.require(set.add(2))

    assertOrderedSetKeysAreReadOnly(ref set)

    var code = 0
    for key in set
    {
        code = code * 10 + key
    }

    Swag.require(code == 1234)

    var reverse = 0
    for key in set.reversed()
    {
        reverse = reverse * 10 + key
    }

    Swag.require(reverse == 4321)

    Swag.require(set.lowerBound(2) == 1)
    Swag.require(set.upperBound(2) == 2)
    let middle = set.range(2, 4)
    Swag.require(middle.count == 2 and middle[0] == 2 and middle[1] == 3)
    Swag.require(set.remove(2) and not set.remove(2))
    Swag.require(not set.contains(2) and set.count == 3)
}

#test
{
    var set: OrderedSet!{String}
    set.initialize(func(left, right: *const String)->s32 => Utf8.compare(deref right, deref left))
    set.add("alpha")
    set.add("gamma")
    set.add("beta")

    var result: String
    for key in set
    {
        result += deref key
    }

    Swag.require(result == "gammabetaalpha")

    var copy = set
    discard copy.remove("beta")
    Swag.require(set.count == 3 and copy.count == 2)
}

// Reserving less storage preserves the elements and their existing capacity.
#test
{
    var set = OrderedSet!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    set.add(42)
    let capacity = set.capacity()
    set.reserve(0)
    Swag.require(set.count == 1 and set.capacity() == capacity)
    Swag.require(set.contains(42))
}

#test
{
    var set = OrderedSet!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    set.reserve(8)
    set.add(4)
    set.add(1)
    set.add(3)
    let capacity = set.capacity()

    set.clear()
    Swag.require(set.isEmpty())
    Swag.require(set.capacity() == capacity)

    set.add(4)
    set.add(1)
    set.add(3)
    Swag.require(set.count == 3)
    Swag.require(set.lowerBound(3) == 1)

    var ordered = 0
    for key in set
    {
        ordered = ordered * 10 + key
    }

    Swag.require(ordered == 134)
}

#test
{
    var set = OrderedSet!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    Swag.require(set.lowerBound(3) == 0 and set.upperBound(3) == 0)
    Swag.require(set.range(3, 3).count == 0)

    set.add(2)
    set.add(4)
    Swag.require(set.lowerBound(3) == 1 and set.upperBound(3) == 1)
    Swag.require(set.lowerBound(5) == 2 and set.upperBound(5) == 2)
    Swag.require(set.range(3, 3).count == 0)

    set.free()
    Swag.require(set.isEmpty() and set.capacity() == 0)
    set.add(7)
    Swag.require(set.count == 1 and set.contains(7))
}

// Empty forward and reversed views visit no keys.
#test
{
    var set    = OrderedSet!{s32}.create(func(left, right: *const s32)->s32 => deref left <=> deref right)
    var visits = 0
    for _ in set
    {
        visits += 1
    }

    for _ in set.reversed()
    {
        visits += 1
    }

    Swag.require(visits == 0)
}
