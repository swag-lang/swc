#global private
using Swag

// An elementwise float loop with several stores may run in vector groups. Each statement then
// runs across a whole group before the next one, so every pair of accesses that can meet at
// different iterations of one group (two stores that overlap, or a store and a later or earlier
// load of another row) must send the loop back to the scalar order. Values stay small integers,
// so every operation is exact whether or not products and sums are fused. The expected values
// come from a loop that calls a function per element, which stays scalar.

const N = 203

#[Swag.NoInline]
func rotate(re, im: [*] f32, c, s: f32, n: u64)
{
    for i in n
    {
        let a = re[i]
        let b = im[i]
        re[i] = a * c - b * s
        im[i] = a * s + b * c
    }
}

#[Swag.NoInline]
func rotateOne(re, im: [*] f32, c, s: f32, i: u64)
{
    let a = re[i]
    let b = im[i]
    re[i] = a * c - b * s
    im[i] = a * s + b * c
}

#[Swag.NoInline]
func split(a, b: [*] f64, x, y: const [*] f64, k: f64, n: u64)
{
    for i in n
    {
        a[i] = x[i] * k
        b[i] = y[i] + k
    }
}

#[Swag.NoInline]
func splitOne(a, b: [*] f64, x, y: const [*] f64, k: f64, i: u64)
{
    a[i] = x[i] * k
    b[i] = y[i] + k
}

// The second store may land on the first one's row, one element above or below.
#[Swag.NoInline]
func twoStores(a, b: [*] f32, x: const [*] f32, n: u64)
{
    for i in n
    {
        a[i] = x[i] + 1.0
        b[i] = x[i] * 2.0
    }
}

#[Swag.NoInline]
func twoStoresOne(a, b: [*] f32, x: const [*] f32, i: u64)
{
    a[i] = x[i] + 1.0
    b[i] = x[i] * 2.0
}

// A global destination pair and a constant trip count with a remainder.
var g_Re:  [N] f32
var g_Im:  [N] f32
var g_Mag: [N] f32

#[Swag.NoInline]
func globalPair()
{
    for i in N
    {
        g_Re[i]  = g_Re[i] * 2.0 + g_Im[i]
        g_Mag[i] = g_Re[i] - g_Im[i]
    }
}

func fill(values: [*] f32, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(f32, (cast(s64, i) * 7 + seed) % 11 - 5)
    }
}

func fill(values: [*] f64, count: u64, seed: s64)
{
    for i in count
    {
        values[i] = cast(f64, (cast(s64, i) * 7 + seed) % 11 - 5)
    }
}

// Separate arrays, every length around the group sizes.
#test
{
    for n in 80_u64
    {
        var re, im, ere, eim: [100] f32
        fill(re.buffer, 100, cast(s64, n))
        fill(im.buffer, 100, cast(s64, n) + 3)
        for i in 100
        {
            ere[i] = re[i]
            eim[i] = im[i]
        }

        for i in n
        {
            rotateOne(ere.buffer, eim.buffer, 2, 3, i)
        }

        rotate(re.buffer, im.buffer, 2, 3, n)
        for i in 100
        {
            Swag.require(re[i] == ere[i])
            Swag.require(im[i] == eim[i])
        }
    }
}

// Two outputs and two inputs, every offset between all four rows of one buffer.
#test
{
    for n in 40_u64
    {
        for bOffset in 0_u64 until 7
        {
            for xOffset in 0_u64 until 5
            {
                for yOffset in 0_u64 until 4
                {
                    var buffer, expected: [220] f64
                    fill(buffer.buffer, 220, cast(s64, n) + 1)
                    for i in 220
                    {
                        expected[i] = buffer[i]
                    }

                    let aAt = 70_u64
                    let bAt = 70 + 10 + bOffset * 3
                    let xAt = xOffset * 2
                    let yAt = 150 + yOffset * 5
                    for i in n
                    {
                        splitOne(expected.buffer + aAt, expected.buffer + bAt, expected.buffer + xAt, expected.buffer + yAt, 2, i)
                    }

                    split(buffer.buffer + aAt, buffer.buffer + bAt, buffer.buffer + xAt, buffer.buffer + yAt, 2, n)
                    for i in 220
                    {
                        Swag.require(buffer[i] == expected[i])
                    }
                }
            }
        }
    }
}

// The second store sits within a window below and above the first, and equal to it.
#test
{
    for n in 70_u64
    {
        for shift in 0_u64 until 20
        {
            var buffer, expected: [200] f32
            fill(buffer.buffer, 200, cast(s64, n))
            for i in 200
            {
                expected[i] = buffer[i]
            }

            let aAt = 70_u64
            let bAt = 50 + shift
            for i in n
            {
                twoStoresOne(expected.buffer + aAt, expected.buffer + bAt, expected.buffer, i)
            }

            twoStores(buffer.buffer + aAt, buffer.buffer + bAt, buffer.buffer, n)
            for i in 200
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}

// Two stores to one row, and an input that is one of the outputs.
#test
{
    for n in 40_u64
    {
        for offset in 0_u64 until 12
        {
            var buffer, expected: [120] f32
            fill(buffer.buffer, 120, cast(s64, offset))
            for i in 120
            {
                expected[i] = buffer[i]
            }

            for i in n
            {
                twoStoresOne(expected.buffer + 40, expected.buffer + 40 + offset, expected.buffer + 40, i)
            }

            twoStores(buffer.buffer + 40, buffer.buffer + 40 + offset, buffer.buffer + 40, n)
            for i in 120
            {
                Swag.require(buffer[i] == expected[i])
            }
        }
    }
}

// Global arrays with a constant trip count that leaves a remainder.
#test
{
    fill(g_Re.buffer, N, 1)
    fill(g_Im.buffer, N, 4)
    var expectedRe, expectedMag: [N] f32
    for i in N
    {
        expectedRe[i]  = g_Re[i] * 2 + g_Im[i]
        expectedMag[i] = expectedRe[i] - g_Im[i]
    }

    globalPair()
    for i in N
    {
        Swag.require(g_Re[i] == expectedRe[i])
        Swag.require(g_Mag[i] == expectedMag[i])
    }
}
