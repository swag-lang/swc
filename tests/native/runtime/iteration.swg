#global private

using Swag

// Integer interval views keep their half-open and closed boundaries in both directions.
#test
{
    var count: u32
    var first: s32
    var last:  s32
    for value in range(-2, 2)
    {
        if count == 0
        {
            first = value
        }

        last  = value
        count += 1
    }

    Swag.require(count == 4 and first == -2 and last == 1)

    count = 0
    for value in range(-2, 2).reversed()
    {
        if count == 0
        {
            first = value
        }

        last  = value
        count += 1
    }

    Swag.require(count == 4 and first == 1 and last == -2)

    count = 0
    for value in rangeTo(2, 2)
    {
        last  = value
        count += 1
    }

    Swag.require(count == 1 and last == 2)

    count = 0
    for _ in rangeTo(4, 2).reversed()
    {
        count += 1
    }

    Swag.require(count == 0)

    count = 0
    for _ in reversed(0_u64)
    {
        count += 1
    }

    Swag.require(count == 0)

    count = 0
    var firstIndex: u64
    var lastIndex:  u64
    for index in reversed(4_u64)
    {
        if count == 0
        {
            firstIndex = index
        }

        lastIndex = index
        count     += 1
    }

    Swag.require(count == 4 and firstIndex == 3 and lastIndex == 0)
}
