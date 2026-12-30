const N = 12000000

const Steps: [89] s32 = [
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80,
    88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
    598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749,
    3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635,
    13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
const Moves: [8] s32 = [-1, -1, -1, -1, 2, 4, 6, 8]

struct State
{
    value, index: s32
}

var g_Sound: [N] s16
var g_Back:  [N] s16
var g_Code:  [N / 2] u8
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func clamp(x, low, high: s32)->s32 => x < low ? low : x > high ? high : x

impl State
{
    mtd move(code: s32)
    {
        let step = Steps[.index]
        var diff = step >> 3
        if code & 4
        {
            diff += step
        }

        if code & 2
        {
            diff += step >> 1
        }

        if code & 1
        {
            diff += step >> 2
        }

        .value = clamp(code & 8 ? .value - diff : .value + diff, -32768, 32767)
        .index = clamp(.index + Moves[code & 7], 0, 88)
    }

    mtd encode(x: s32)->s32
    {
        let step = Steps[.index]
        var diff = x - .value
        var code = 0_s32
        if diff < 0
        {
            code = 8
            diff = -diff
        }

        if diff >= step
        {
            code |= 4
            diff -= step
        }

        if diff >= step >> 1
        {
            code |= 2
            diff -= step >> 1
        }

        if diff >= step >> 2
        {
            code |= 1
        }

        .move(code)
        return code
    }
}

#main
{
    var level, speed: s32
    for i in N
    {
        speed      += cast(s32, next() % 401) - 200 - level / 64
        speed      -= speed / 16
        level      = clamp(level + speed, -32768, 32767)
        g_Sound[i] = cast(s16, level)
    }

    var source, target: State
    for i in N / 2
    {
        let low = source.encode(g_Sound[i * 2])
        g_Code[i] = cast(u8, low | (source.encode(g_Sound[i * 2 + 1]) << 4))
    }

    for i in N / 2
    {
        target.move(g_Code[i] & 15)
        g_Back[i * 2] = cast(s16, target.value)
        target.move(g_Code[i] >> 4)
        g_Back[i * 2 + 1] = cast(s16, target.value)
    }

    var error: s64
    var sum:   u64
    for i in N
    {
        let d = cast(s32, g_Sound[i]) - g_Back[i]
        error += d < 0 ? -d : d
    }

    for code in g_Code
    {
        sum = sum * #wrap 31 + #wrap code
    }

    Swag.print(error, " ", sum, "\n")
}
