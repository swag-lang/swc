#global private

// A signed loop counter bounded by its exit test indexes memory without a sign extension when
// it starts non-negative. A counter that starts negative, or one that is not the counter of its
// loop test, keeps the extension: the element read must still be the one below the base.

const Side = 16

#[Swag.NoInline]
func dotRows(a, b: [*] const f32, rows: s32)->f32
{
    var total = 0.0_f32
    for i in rows
    {
        for j in rows
        {
            var s = 0.0_f32
            for k in Side
            {
                s += a[i * Side + k] * b[j * Side + k]
            }

            total += s
        }
    }

    return total
}

// With constant bounds the row `i * Side` and the column `k` cannot wrap a dword, so each
// access reads through a row address computed once per row.
#[Swag.NoInline]
func shiftedRowSums(a: [*] const s32, out: [*] s64)
{
    for i in 4
    {
        var s = 0_s64
        for k in Side - 1
        {
            s += cast(s64, a[i * Side + k + 1]) * cast(s64, a[i * Side + k])
        }

        out[i] = s
    }
}

#[Swag.NoInline]
func sumAround(center: [*] const s64, reach: s32)->s64
{
    var total = 0_s64
    var i     = -reach
    while i < reach
    {
        total += center[i]
        i     += 1
    }

    return total
}

#[Swag.NoInline]
func sumInclusive(values: [*] const u32, last: s32)->u64
{
    var total = 0_u64
    var i     = 0_s32
    while i <= last
    {
        total += cast(u64, values[i])
        i     += 2
    }

    return total
}

// The counter plus a constant also stays below the dword limit, so `a[i - 1]` and `a[i]` both
// index without an extension.
#[Swag.NoInline]
func isSorted(values: [*] const s32, count: s32)->bool
{
    var i = 1_s32
    while i < count
    {
        if values[i - 1] > values[i]
        {
            return false
        }

        i += 1
    }

    return true
}

// Behind `i > 0` the qword `i - 1` reads the element the dword one sign-extended did: the
// address absorbs the -1, as in the check loop of `qsort`.
#[Swag.NoInline]
func sumPrevious(center: [*] const s64)->s64
{
    var total = 0_s64
    for i in Side
    {
        if i > 0
        {
            total += center[i - 1]
        }
    }

    return total
}

#test
{
    var a: [Side * Side] f32
    var b: [Side * Side] f32
    for i in Side * Side
    {
        a[i] = cast(f32, i % 3)
        b[i] = cast(f32, i % 4)
    }

    var expected = 0.0_f32
    for i in 4
    {
        for j in 4
        {
            for k in Side
            {
                expected += a[i * Side + k] * b[j * Side + k]
            }
        }
    }

    Swag.require(dotRows(ref a[0], ref b[0], 4) == expected)
    Swag.require(dotRows(ref a[0], ref b[0], 0) == 0.0)

    var cells: [Side * 4] s32
    for i in Side * 4
    {
        cells[i] = cast(s32, i) - 30
    }

    var sums: [4] s64
    shiftedRowSums(ref cells[0], ref sums[0])
    for i in 4
    {
        var expectedRow = 0_s64
        for k in Side - 1
        {
            expectedRow += cast(s64, cells[i * Side + k + 1]) * cast(s64, cells[i * Side + k])
        }

        Swag.require(sums[i] == expectedRow)
    }

    let around = [1_s64, 10, 100, 1000, 10000, 100000]
    Swag.require(sumAround(ref around[3], 3) == 111111)
    Swag.require(sumAround(ref around[3], 0) == 0)

    var squares: [Side] s64
    for k in Side
    {
        squares[k] = cast(s64, k * k)
    }

    Swag.require(sumPrevious(ref squares[0]) == 1015)

    let values = [1_u32, 2, 4, 8, 16, 32, 64, 0xFFFFFFFF]
    Swag.require(sumInclusive(ref values[0], 6) == 85)
    Swag.require(sumInclusive(ref values[0], 7) == 85)
    Swag.require(sumInclusive(ref values[0], -1) == 0)

    let sorted = [-5_s32, -1, 0, 3, 3, 9]
    Swag.require(isSorted(ref sorted[0], 6))
    Swag.require(isSorted(ref sorted[0], 0))
    let unsorted = [1_s32, 2, 7, 4]
    Swag.require(not isSorted(ref unsorted[0], 4))
    Swag.require(isSorted(ref unsorted[0], 3))
}
