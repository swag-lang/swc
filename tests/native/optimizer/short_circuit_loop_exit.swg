#global private

// A loop condition `a and (b or c)` branches on each comparison. The edge on which `b` holds
// enters the body directly, even though the body only reaches the next compare through the
// back edge.

#[Swag.NoInline]
func firstFreeFit(kinds, sizes: [..] const s64, last: u64)->u64
{
    var i = 0_u64
    while i < last and (kinds[i] != -1 or sizes[i] < sizes[last])
    {
        i += 1
    }

    return i
}

#[Swag.NoInline]
func countSkipped(values: [..] const s64, low, high: s64)->u64
{
    var count = 0_u64
    var i     = 0_u64
    while i < values.count and (values[i] < low or values[i] > high)
    {
        count += cast(u64, values[i] & 1) + 1
        i     += 1
    }

    return count
}

#test
{
    let kinds: [6] s64 = [3, -1, 4, -1, -1, 7]
    let sizes: [6] s64 = [2, 1, 3, 2, 5, 4]
    Swag.require(firstFreeFit(kinds, sizes, 5) == 4)
    Swag.require(firstFreeFit(kinds, sizes, 3) == 3)
    Swag.require(firstFreeFit(kinds, sizes, 0) == 0)

    let free: [3] s64 = [-1, -1, -1]
    let room: [3] s64 = [9, 1, 2]
    Swag.require(firstFreeFit(free, room, 2) == 0)

    let values: [5] s64 = [10, 13, -4, 5, 20]
    Swag.require(countSkipped(values, 0, 9) == 4)
    Swag.require(countSkipped(values, 10, 13) == 0)
    Swag.require(countSkipped(values, 100, 200) == 7)
}
