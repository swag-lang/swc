#global private

#[Swag.Inline]
func hasAnyAbove(arr: [*] u8, count: u32, limit: u8)->bool
{
    for i in count
    {
        if arr[i] > limit
        {
            return true
        }
    }

    return false
}

#[Swag.Inline]
func firstAboveIndex(arr: [*] u8, count: u32, limit: u8)->s32
{
    for i in count
    {
        if arr[i] > limit
        {
            return cast(s32, i)
        }
    }

    return -1
}

func runInlineScanStress(arr: [*] u8, count: u32)->u32
{
    var limits: [4] u8 = [0, 4, 8, 9]
    var total:  u32

    for i in 4
    {
        if hasAnyAbove(arr, count, limits[i])
        {
            total += 1
        }

        let index = firstAboveIndex(arr, count, limits[i])
        if index >= 0
        {
            total += cast(u32, index)
        }
    }

    return total
}

#[Swag.Inline]
func addOne(value: s32)->s32
{
    return value + 1
}

#[Swag.Inline]
func double(value: s32)->s32
{
    return value * 2
}

#[Swag.Inline]
func bumpThenDouble(value: s32)->s32
{
    return double(addOne(value))
}

#[Swag.Inline]
func nestedChain(value: s32)->s32
{
    return double(addOne(double(addOne(value))))
}

func packPair(a: s32, b: s32)->s32
{
    return a * 100 + b
}

func runNestedInlineStress(count: u32)->s32
{
    var total: s32

    for i in count
    {
        total += bumpThenDouble(cast(s32, i))
    }

    return total
}

#test
{
    var data: [6] u8 = [1, 5, 3, 9, 2, 4]

    Swag.require(hasAnyAbove(ref data[0], 6, 0))
    Swag.require(hasAnyAbove(ref data[0], 6, 4))
    Swag.require(hasAnyAbove(ref data[0], 6, 8))
    Swag.require(not hasAnyAbove(ref data[0], 6, 9))

    Swag.require(firstAboveIndex(ref data[0], 6, 0) == 0)
    Swag.require(firstAboveIndex(ref data[0], 6, 4) == 1)
    Swag.require(firstAboveIndex(ref data[0], 6, 8) == 3)
    Swag.require(firstAboveIndex(ref data[0], 6, 9) == -1)

    Swag.require(runInlineScanStress(ref data[0], 6) == 7)
}

#test
{
    var value = 10

    Swag.require(bumpThenDouble(5) == 12)
    Swag.require(bumpThenDouble(value) == 22)
    Swag.require(nestedChain(5) == 26)
    Swag.require(nestedChain(value) == 46)
    Swag.require(double(addOne(double(addOne(5)))) == 26)
    Swag.require(packPair(bumpThenDouble(1), bumpThenDouble(value)) == 422)
    Swag.require(runNestedInlineStress(4) == 20)
}
