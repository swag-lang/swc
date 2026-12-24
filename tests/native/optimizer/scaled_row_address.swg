#global private
using Swag

// A row of a matrix is read as `[base + (row + j) * size]`. The loop starts
// its row once, `ref [base + row * size]`, and walks it with the induction alone.
// Rows of every element width and an index that moves before a read keep
// their results.

#[Swag.NoInline]
func multiply(a, b, c: [*] f64, rows, inner, cols: u64)
{
    for i in rows
    {
        for j in cols
        {
            c[i * cols + j] = 0
        }
        for k in inner
        {
            let aik = a[i * inner + k]
            for j in cols
            {
                c[i * cols + j] += aik * b[k * cols + j]
            }
        }
    }
}

#[Swag.NoInline]
func rowSums(values: [*] u32, rows, cols: u64, sums: [*] u64)
{
    for i in rows
    {
        var sum = 0_u64
        for j in cols
        {
            sum += values[i * cols + j]
        }
        sums[i] = sum
    }
}

#[Swag.NoInline]
func shiftedPairs(values: [*] u16, rows, cols: u64)->u64
{
    // The second read uses the index after it moved on.
    var acc = 0_u64
    for i in rows
    {
        var j = 0_u64
        while j + 1 < cols
        {
            let first = values[i * cols + j]
            j   += 1
            acc = acc * 7 + first + values[i * cols + j]
        }
    }
    return acc
}

#test
{
    var a: [3 * 4] f64
    var b: [4 * 5] f64
    var c: [3 * 5] f64
    for i in 12
    {
        a[i] = cast(f64, i + 1)
    }
    for i in 20
    {
        b[i] = cast(f64, i % 7) - 2.0
    }
    multiply(ref a[0], ref b[0], ref c[0], 3, 4, 5)
    for i in 3
    {
        for j in 5
        {
            var expected = 0.0_f64
            for k in 4
            {
                expected += a[i * 4 + k] * b[k * 5 + j]
            }
            Swag.require(c[i * 5 + j] == expected)
        }
    }
    Swag.require(c[0] == 3.0)
    Swag.require(c[14] == 32.0)

    var values: [4 * 6] u32
    for i in 24
    {
        values[i] = cast(u32, i * i)
    }
    var sums: [4] u64
    rowSums(ref values[0], 4, 6, ref sums[0])
    Swag.require(sums[0] == 55)
    Swag.require(sums[1] == 451)
    Swag.require(sums[3] == 2539)

    var pairs: [3 * 5] u16
    for i in 15
    {
        pairs[i] = cast(u16, 3 * i + 1)
    }
    var expected = 0_u64
    for i in 3
    {
        for j in 4
        {
            expected = expected * 7 + pairs[i * 5 + j] + pairs[i * 5 + j + 1]
        }
    }
    Swag.require(shiftedPairs(ref pairs[0], 3, 5) == expected)
}
