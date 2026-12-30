const N       = 24000000
const Letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

var g_Data:   [N] u8
var g_Back:   [N] u8
var g_Text:   [N / 3 * 4] u8
var g_Values: [256] u8
var g_Seed:   u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func encode(from: [..] const u8, into: [..] u8)->s64
{
    var at = 0_s64
    var i  = 0_s64
    while i + 2 < cast(s64, from.count)
    {
        let v = (cast(u32, from[i]) << 16) | (cast(u32, from[i + 1]) << 8) | from[i + 2]
        into[at]     = Letters[v >> 18]
        into[at + 1] = Letters[(v >> 12) & 63]
        into[at + 2] = Letters[(v >> 6) & 63]
        into[at + 3] = Letters[v & 63]
        at           += 4
        i            += 3
    }

    return at
}

func decode(from: [..] const u8, into: [..] u8)->s64
{
    var at = 0_s64
    var i  = 0_s64
    while i + 3 < cast(s64, from.count)
    {
        let a = g_Values[from[i]]
        let b = g_Values[from[i + 1]]
        let c = g_Values[from[i + 2]]
        let d = g_Values[from[i + 3]]
        if ((a | b | c | d) & 0x80) != 0
        {
            return -1
        }

        let v = (cast(u32, a) << 18) | (cast(u32, b) << 12) | (cast(u32, c) << 6) | d
        into[at]     = cast(u8, (v >> 16) & 0xFF)
        into[at + 1] = cast(u8, (v >> 8) & 0xFF)
        into[at + 2] = cast(u8, v & 0xFF)
        at           += 3
        i            += 4
    }

    return at
}

#main
{
    for i in 256
    {
        g_Values[i] = 255
    }

    for i in 64
    {
        g_Values[Letters[i]] = cast(u8, i)
    }

    for i in N
    {
        g_Data[i] = cast(u8, next() & 0xFF)
    }

    var size, done: s64
    var sum = 0_u64
    for round in 8
    {
        size = encode(g_Data, g_Text)
        done = decode(g_Text, g_Back)
        for i in done
        {
            sum += g_Back[i] == g_Data[i] ? 1 : 0
        }

        sum = sum * 3 + g_Text[round * 1000]
        g_Data[round] ^= 1
    }

    Swag.print(size, " ", done, " ", sum, "\n")
}
