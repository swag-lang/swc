const W = 1024
const H = 1024

const Cosines: [9] s32 = [2048, 2009, 1892, 1703, 1448, 1138, 784, 400, 0]

var g_Image:  [W * H] u8
var g_Result: [W * H] u8
var g_Table:  [8] [8] s32
var g_Steps:  [64] s32
var g_Zigzag: [64] u8
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

// Half the cosine of a / 16 of a half turn, times 4096.
func cosine(angle: s64)->s32
{
    let a = angle & 31
    return a <= 8 ? Cosines[a] : a <= 16 ? -Cosines[16 - a] : a <= 24 ? -Cosines[a - 16] : Cosines[32 - a]
}

func forward(from: [*] const u8, into: [*] s32)
{
    var half: [64] s32
    for y in 8
    {
        for k in 8
        {
            var s = 0_s32
            for x in 8
            {
                s += (cast(s32, from[y * W + x]) - 128) * g_Table[k][x]
            }

            half[y * 8 + k] = (s + 128) >> 8
        }
    }

    for x in 8
    {
        for k in 8
        {
            var s = 0_s32
            for y in 8
            {
                s += half[y * 8 + x] * g_Table[k][y]
            }

            into[k * 8 + x] = (s + 32768) >> 16
        }
    }
}

func backward(from: [*] const s32, into: [*] u8)
{
    var half: [64] s32
    for x in 8
    {
        for y in 8
        {
            var s = 0_s32
            for k in 8
            {
                s += from[k * 8 + x] * g_Table[k][y]
            }

            half[y * 8 + x] = (s + 128) >> 8
        }
    }

    for y in 8
    {
        for x in 8
        {
            var s = 0_s32
            for k in 8
            {
                s += half[y * 8 + k] * g_Table[k][x]
            }

            s = ((s + 32768) >> 16) + 128
            into[y * W + x] = cast(u8, s < 0 ? 0 : s > 255 ? 255 : s)
        }
    }
}

#main
{
    for k in 8
    {
        for x in 8
        {
            g_Table[k][x] = k == 0 ? 1448 : cosine(cast(s64, (2 * x + 1) * k))
        }
    }

    var at = 0
    for d in 15
    {
        for i in d + 1
        {
            let y = (d & 1) != 0 ? i : d - i
            let x = d - y
            if x < 8 and y < 8
            {
                g_Zigzag[at] = cast(u8, y * 8 + x)
                at += 1
            }
        }
    }

    for i in 64
    {
        g_Steps[i] = cast(s32, 6 + (i / 8 + i % 8) * 4)
    }

    var level = 0_s32
    for y in H
    {
        for x in W
        {
            level += cast(s32, next() % 17) - 8
            level = level < -40 ? -40 : level > 40 ? 40 : level
            g_Image[y * W + x] = cast(u8, cast(s32, (x ^ y) & 127) + 64 + level)
        }
    }

    var sum   = 0_u64
    var error = 0_u64
    var runs  = 0_s64
    var coded = 0_s64
    for round in 8_s32
    {
        var y = 0
        while y < H
        {
            var x = 0
            while x < W
            {
                var block, back: [64] s32
                forward(ref g_Image[y * W + x], ref block[0])
                var run = 0_s32
                for i in 64
                {
                    let k    = g_Zigzag[i]
                    let step = g_Steps[k] + round * 2
                    let v    = block[k]
                    let q    = (v < 0 ? v - step / 2 : v + step / 2) / step
                    back[k] = q * step
                    if q == 0
                    {
                        run += 1
                        continue
                    }

                    sum   = sum * #wrap 31 + #wrap cast #bit(u64, cast(s64, q * 64 + run))
                    runs  += run
                    run   = 0
                    coded += 1
                }

                backward(ref back[0], ref g_Result[y * W + x])
                x += 8
            }

            y += 8
        }

        for i in W * H
        {
            let d = cast(s32, g_Image[i]) - g_Result[i]
            error += cast(u64, d * d)
        }
    }

    Swag.print(runs, " ", coded, " ", error, " ", sum, "\n")
}
