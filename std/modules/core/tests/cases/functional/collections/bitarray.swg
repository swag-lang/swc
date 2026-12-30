#global #[Swag.StrictSafety]
#global private

using Swag

struct RejectBitArrayGrowthAllocator {}

impl Swag.IAllocator for RejectBitArrayGrowthAllocator
{
    mtd impl alloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl realloc(request: *Swag.AllocatorRequest) { request.address = null }
    mtd impl free(_: *Swag.AllocatorRequest) {}
}

func assertBitArray(values: BitArray, expected: [..] const bool)->bool
{
    if values.count != expected.count
    {
        return false
    }

    for i in values.count
    {
        if values.get(i) != expected[i]
        {
            return false
        }
    }

    return true
}

#test
{
    var seed: [32] bool
    for i in 32
    {
        seed[i] = (i & 1) == 0
    }

    var values: BitArray
    values = seed

    Swag.require(values.count == 32)
    Swag.require(assertBitArray(values, seed))
}

#test
{
    let lengths: [7] u64 = [0, 1, 31, 32, 33, 65, 129]
    for length in lengths
    {
        var values: BitArray
        values.resize(length)
        for index in length
        {
            values[index] = index % 3 == 0
        }

        var nextOrdinal = 0_u64
        for value, ordinal in values
        {
            Swag.require(ordinal == nextOrdinal)
            Swag.require(value == (ordinal % 3 == 0))
            nextOrdinal += 1
        }

        Swag.require(nextOrdinal == length)
    }
}

// Bit iteration keeps its logical index across continue and exits across word boundaries on break.
#test
{
    var values: BitArray
    values.resize(40)
    for index in values.count
    {
        values[index] = index % 2 != 0
    }

    var visited  = 0_u64
    var indexSum = 0_u64
    for value, index in values
    {
        if index % 2 == 0
        {
            continue
        }

        Swag.require(value)
        visited  += 1
        indexSum += index
        if index == 35
        {
            break
        }
    }

    Swag.require(visited == 18 and indexSum == 324)
}

#test
{
    var values: BitArray
    values.resize(33)
    values.invert()

    var expected: [33] bool
    for i in 33
    {
        expected[i] = true
    }

    var compare: BitArray
    compare = expected

    Swag.require(values == compare)
}

#test
{
    var lhs: BitArray
    lhs.resize(33)
    lhs[0] = true

    var rhs: BitArray
    rhs.resize(33)
    rhs[32] = true

    var orResult = lhs
    orResult.orWith(rhs)

    var expectedOr: [33] bool
    expectedOr[0]  = true
    expectedOr[32] = true

    var compareOr: BitArray
    compareOr = expectedOr
    Swag.require(orResult == compareOr)

    var xorResult = orResult
    xorResult.xorWith(rhs)
    Swag.require(xorResult == lhs)

    var andResult = orResult
    andResult.andWith(rhs)
    Swag.require(andResult == rhs)
}

#test
{
    var values: BitArray
    values.resize(65, true)
    var copy = values
    copy.invert(64)
    Swag.require(values[64] and copy.countSetBits() == 64)

    values.resize(0)
    Swag.require(values.count == 0)
    Swag.require(copy[63] and not copy[64])

    values.resize(3, true)
    Swag.require(values[0] and values[1] and values[2])
}

#test
{
    var values: BitArray
    values.setAll(true)
    Swag.require(values.count == 0)

    values.resize(33)
    values.setAll(true)
    for index in values.count
    {
        Swag.require(values[index])
    }

    values.setAll(false)
    for index in values.count
    {
        Swag.require(not values[index])
    }
}

// A failed growth preserves the old bit count and the bits it owned.
#test
{
    var reject: RejectBitArrayGrowthAllocator
    var values: BitArray
    values.resize(1, true)
    let oldAllocator = values.allocator
    #[Swag.Trusted("The reject allocator is declared before the array, and the old allocator is back before the array is dropped")]
    {
        values.allocator = ref reject
    }

    let failed = Swag.catchPanic(func|ref values|() { values.resize(65) })
    #[Swag.Trusted("The reject allocator is declared before the array, and the old allocator is back before the array is dropped")]
    {
        values.allocator = oldAllocator
    }

    Swag.require(failed.raised)
    Swag.require(values.count == 1 and values[0])

    values.resize(65)
    Swag.require(values.count == 65 and not values[0])
}

#test
{
    let lengths: [7] u64 = [0, 1, 31, 32, 33, 65, 129]
    for length in lengths
    {
        var values: BitArray
        values.resize(length)
        Swag.require(values.countSetBits() == 0)

        values.setAll(true)
        Swag.require(values.countSetBits() == length)

        values.setAll(false)
        var expected = 0_u64
        for index in length
        {
            let isSet = index % 3 == 0
            values[index] = isSet
            if isSet
            {
                expected += 1
            }
        }

        Swag.require(values.countSetBits() == expected)
    }
}

// Logic operations cross four-word SIMD batches and preserve the unused bits
// in the last word for arbitrary logical lengths.
#test
{
    let lengths: [8] u64 = [1, 31, 32, 33, 127, 128, 129, 511]
    for length in lengths
    {
        var left:  BitArray
        var right: BitArray
        left.resize(length)
        right.resize(length)
        for i in length
        {
            left[i]  = i % 3 == 0
            right[i] = i % 5 == 0
        }

        let original = left
        left.invert()
        for i in length
        {
            Swag.require(left[i] == (i % 3 != 0))
        }

        left.invert()
        Swag.require(left == original)

        var value = original
        value.orWith(right)
        for i in length
        {
            Swag.require(value[i] == (i % 3 == 0 or i % 5 == 0))
        }

        value = original
        value.andWith(right)
        for i in length
        {
            Swag.require(value[i] == (i % 3 == 0 and i % 5 == 0))
        }

        value = original
        value.xorWith(right)
        for i in length
        {
            Swag.require(value[i] == ((i % 3 == 0) != (i % 5 == 0)))
        }
    }
}

// Equality crosses four-vector batches and checks every scalar tail word.
#test
{
    let lengths: [11] u64 = [0, 1, 31, 32, 33, 127, 128, 129, 511, 512, 513]
    for length in lengths
    {
        var left, right: BitArray
        left.resize(length)
        right.resize(length)
        for index in length
        {
            let value = index % 7 == 0
            left[index]  = value
            right[index] = value
        }

        Swag.require(left == right)

        if length
        {
            let positions: [3] u64 = [0, length / 2, length - 1]
            for position in positions
            {
                right.invert(position)
                Swag.require(left != right)
                right.invert(position)
                Swag.require(left == right)
            }
        }
    }
}
