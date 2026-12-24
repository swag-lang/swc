#global private
using Swag

// Elementwise float loops over unit-stride arrays may run in vector groups whatever their
// expression shape: global or pointer bases, several inputs, invariant scalars and constants,
// and a row offset added to the counter. Short rows, remainders, a store that overlaps a load of
// the same loop, and an index that cannot be proved linear must still produce the results of the
// scalar order. Values stay small integers (or exact halves), so every operation is exact whether
// or not products and sums are fused.

const N = 1003

var g_X: [N] f32
var g_Y: [N] f32
var g_A: [N] f64
var g_B: [N] f64
var g_M: [64 * 40] f32
var g_R: [64 * 40] f32

#[Swag.NoInline]
func globalAxpy()
{
    for i in N
    {
        g_Y[i] = g_Y[i] + 0.5 * g_X[i]
    }
}

#[Swag.NoInline]
func globalChain()
{
    for i in N
    {
        g_B[i] = (g_A[i] - 1.0) * 2.0 / 4.0 + g_B[i]
    }
}

#[Swag.NoInline]
func globalFill(value: f32)
{
    for i in N
    {
        g_X[i] = value
    }
}

#[Swag.NoInline]
func fusedThree(a: [*] const f64, b: [*] const f64, c: [*] const f64, d: [*] f64, n: u64)
{
    for i in n
    {
        d[i] = a[i] * b[i] + c[i]
    }
}

#[Swag.NoInline]
func shiftUp(a: [*] f32, n: u64)
{
    for i in n
    {
        a[i + 1] = a[i] * 2.0
    }
}

#[Swag.NoInline]
func shiftDown(a: [*] f32, n: u64)
{
    for i in n
    {
        a[i] = a[i + 1] * 2.0
    }
}

// A flat row index: `row * 64 + j` is a 32-bit sum that cannot wrap for these bounds.
#[Swag.NoInline]
func rowUpdate(k, i: s32, s: f32, n: s32)
{
    for j in n
    {
        g_R[i * 64 + j] += s * g_M[k * 64 + j]
    }
}

// A scalar read inside the loop from an address the loop never moves, which the loop's own
// store may or may not reach.
#[Swag.NoInline]
func scaleByCell(a: [*] f32, cell: [*] const f32, n: u64)
{
    for i in n
    {
        a[i] = a[i] * cell[0]
    }
}

#[Swag.NoInline]
func addElement(a: [*] f64, k: u64, n: u64)
{
    for j in n
    {
        a[j] += a[k]
    }
}

func rowAxpy(out: [..] f32, row: [..] const f32, s: f32)
{
    for j in out.count
    {
        out[j] += s * row[j]
    }
}

#[Swag.NoInline]
func rowAxpyAt(buffer: [..] f32, outStart, rowStart, count: u64, scale: u64)
{
    rowAxpy(buffer[outStart until outStart + count], buffer[rowStart until rowStart + count], buffer[scale])
}

#[Swag.NoInline]
func rowAxpyReread(buffer: [..] f32, outStart, rowStart, count: u64, scale: u64)
{
    let out = buffer[outStart until outStart + count]
    let row = buffer[rowStart until rowStart + count]
    for j in out.count
    {
        out[j] += buffer[scale] * row[j]
    }
}

func fill(values: [*] f64, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(f64, (cast(s64, i) * 7 + seed) % 11 - 5)
    }
}

func fill(values: [*] f32, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(f32, (cast(s64, i) * 7 + seed) % 11 - 5)
    }
}

// Globals with a constant trip count that leaves a remainder.
#test
{
    fill(g_X.buffer, N, 1)
    fill(g_Y.buffer, N, 3)
    var expected: [N] s64
    for i in N
    {
        expected[i] = cast(s64, g_Y[i]) * 2 + cast(s64, g_X[i]) * 2
    }

    for i in N
    {
        g_Y[i] *= 2
    }

    globalAxpy()
    globalAxpy()
    globalAxpy()
    globalAxpy()
    // 0.5 * x four times adds 2 * x.
    for i in N
    {
        Swag.require(g_Y[i] == cast(f32, expected[i]))
    }
}

#test
{
    fill(g_A.buffer, N, 2)
    fill(g_B.buffer, N, 5)
    var expected: [N] f64
    for i in N
    {
        expected[i] = (g_A[i] - 1.0) * 0.5 + g_B[i]
    }

    globalChain()
    for i in N
    {
        Swag.require(g_B[i] == expected[i])
    }
}

#test
{
    globalFill(3)
    for i in N
    {
        Swag.require(g_X[i] == 3)
    }
}

// Three inputs, every short length, every offset of the output against the inputs.
#test
{
    var buffer: [200] f64
    for n in 70_u64
    {
        for outOffset in 9_u64
        {
            for inOffset in 4_u64
            {
                fill(buffer.buffer, 200, cast(s64, n))
                var expected: [200] f64
                for i in 200
                {
                    expected[i] = buffer[i]
                }

                for i in n
                {
                    expected[100 + outOffset + i] = expected[inOffset + i] * expected[40 + i] + expected[70 + i]
                }

                fusedThree(buffer.buffer + inOffset, buffer.buffer + 40, buffer.buffer + 70, buffer.buffer + 100 + outOffset, n)
                for i in 200
                {
                    Swag.require(buffer[i] == expected[i])
                }
            }
        }
    }
}

// A store one element above or below a load of the same array.
#test
{
    var up:   [80] f32
    var down: [80] f32
    for n in 66_u64
    {
        fill(up.buffer, 80, 1)
        fill(down.buffer, 80, 1)
        var expectedUp:   [80] f32
        var expectedDown: [80] f32
        for i in 80
        {
            expectedUp[i]   = up[i]
            expectedDown[i] = down[i]
        }

        for i in n
        {
            expectedUp[i + 1] = expectedUp[i] * 2
        }

        for i in n
        {
            expectedDown[i] = expectedDown[i + 1] * 2
        }

        shiftUp(up.buffer, n)
        shiftDown(down.buffer, n)
        for i in 80
        {
            Swag.require(up[i] == expectedUp[i])
            Swag.require(down[i] == expectedDown[i])
        }
    }
}

// Rows addressed through `row * 64 + j`.
#test
{
    for n in 65_u64
    {
        fill(g_M.buffer, 64 * 40, 4)
        fill(g_R.buffer, 64 * 40, 9)
        var expected: [64 * 40] f32
        for i in 64 * 40
        {
            expected[i] = g_R[i]
        }

        for j in n
        {
            expected[5 * 64 + j] += 3 * g_M[7 * 64 + j]
        }

        rowUpdate(7, 5, 3, cast(s32, n))
        for i in 64 * 40
        {
            Swag.require(g_R[i] == expected[i])
        }
    }
}

#test
{
    // A cell outside the written range, one the range starts at, and one inside it.
    for n in 40_u64
    {
        for cellIndex in 8_u64
        {
            var values: [48] f32
            fill(values.buffer, 48, 2)
            var expected: [48] f32
            for i in 48
            {
                expected[i] = values[i]
            }

            let cellAt = cast(u64, cellIndex) * 6
            for i in n
            {
                expected[i] = expected[i] * expected[cellAt]
            }

            scaleByCell(values.buffer, ref values[cellAt], n)
            for i in 48
            {
                Swag.require(values[i] == expected[i])
            }
        }
    }
}

#test
{
    for n in 40_u64
    {
        for k in 12_u64
        {
            var values: [48] f64
            fill(values.buffer, 48, 6)
            var expected: [48] f64
            for i in 48
            {
                expected[i] = values[i]
            }

            let at = cast(u64, k) * 3
            for j in n
            {
                expected[j] += expected[at]
            }

            addElement(values.buffer, at, n)
            for i in 48
            {
                Swag.require(values[i] == expected[i])
            }
        }
    }
}

#test
{
    // Slices of one buffer that overlap, touch or are apart; the factor sits inside or outside.
    // A factor passed by value is read once, before the loop writes over it.
    for count in 40_u64
    {
        for rowStart in 4_u64
        {
            for scaleAt in 6_u64
            {
                var values: [160] f32
                fill(values.buffer, 160, cast(s64, count))
                var expected: [160] f32
                for i in 160
                {
                    expected[i] = values[i]
                }

                let outStart       = cast(u64, 70) + rowStart * 3
                let at             = scaleAt * 25
                var reread         = values
                var expectedReread = expected
                let factor         = expected[at]
                for j in count
                {
                    expected[outStart + j]       += factor * expected[rowStart * 2 + j]
                    expectedReread[outStart + j] += expectedReread[at] * expectedReread[rowStart * 2 + j]
                }

                rowAxpyAt(values[0 until 160], outStart, rowStart * 2, count, at)
                rowAxpyReread(reread[0 until 160], outStart, rowStart * 2, count, at)
                for i in 160
                {
                    Swag.require(values[i] == expected[i])
                    Swag.require(reread[i] == expectedReread[i])
                }
            }
        }
    }
}
