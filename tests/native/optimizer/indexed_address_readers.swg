#global private

// An indexed address read by several loads and stores, or merged at a loop exit from the
// copies of a rotated loop test, is folded into each access. The partition scans and swaps
// through the cursor addresses after its scan loops; the sort is checked against sorted
// output, duplicates, and the extreme values of the element type.

#[Swag.NoInline]
func partitionSort(values: [*] s32, lo0, hi0: s64)
{
    var lo = lo0
    var hi = hi0
    while lo < hi
    {
        let p = values[(lo + hi) >> 1]
        var i = lo
        var j = hi
        while i <= j
        {
            while values[i] < p
            {
                i += 1
            }

            while values[j] > p
            {
                j -= 1
            }

            if i <= j
            {
                let t = values[i]
                values[i] = values[j]
                values[j] = t
                i         += 1
                j         -= 1
            }
        }

        if j - lo < hi - i
        {
            partitionSort(values, lo, j)
            lo = i
        }
        else
        {
            partitionSort(values, i, hi)
            hi = j
        }
    }
}

#[Swag.NoInline]
func swapFirstAbove(values: [*] u64, count: u64, limit: u64)->u64
{
    var i = 0_u64
    while i < count and values[i] <= limit
    {
        i += 1
    }

    if i == count
    {
        return 0
    }

    let found = values[i]
    values[i] = values[0]
    values[0] = found
    return found
}

#test
{
    var values = [5_s32, -3, 9, 0, 9, -2147483648, 7, 2147483647, -3, 1, 4]
    partitionSort(ref values[0], 0, 10)
    let sorted = [-2147483648_s32, -3, -3, 0, 1, 4, 5, 7, 9, 9, 2147483647]
    for k in values.count
    {
        Swag.require(values[k] == sorted[k])
    }

    var cells = [1_u64, 4, 2, 30, 8, 40]
    Swag.require(swapFirstAbove(ref cells[0], 6, 5) == 30)
    Swag.require(cells[0] == 30 and cells[3] == 1)
    Swag.require(swapFirstAbove(ref cells[0], 6, 100) == 0)
    Swag.require(cells[0] == 30 and cells[5] == 40)
}
