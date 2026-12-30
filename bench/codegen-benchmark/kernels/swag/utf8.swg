const N = 8000000

struct Letter
{
    code: u32
    size: s32
}

var g_Text:  [N * 4] u8
var g_Again: [N * 4] u8
var g_Units: [N * 2] u16
var g_Seed:  u32 = 12345

func next()->u32
{
    g_Seed = g_Seed * #wrap 1664525 + #wrap 1013904223
    return g_Seed >> 8
}

func encode(into: [*] u8, at: s64, c: u32)->s64
{
    if c < 0x80
    {
        into[at] = cast(u8, c)
        return at + 1
    }

    if c < 0x800
    {
        into[at]     = cast(u8, 0xC0 | (c >> 6))
        into[at + 1] = cast(u8, 0x80 | (c & 63))
        return at + 2
    }

    if c < 0x10000
    {
        into[at]     = cast(u8, 0xE0 | (c >> 12))
        into[at + 1] = cast(u8, 0x80 | ((c >> 6) & 63))
        into[at + 2] = cast(u8, 0x80 | (c & 63))
        return at + 3
    }

    into[at]     = cast(u8, 0xF0 | (c >> 18))
    into[at + 1] = cast(u8, 0x80 | ((c >> 12) & 63))
    into[at + 2] = cast(u8, 0x80 | ((c >> 6) & 63))
    into[at + 3] = cast(u8, 0x80 | (c & 63))
    return at + 4
}

func decode(from: [*] const u8, at, end: s64)->Letter
{
    let bad = Letter{0xFFFD, 1}
    let a   = cast(u32, from[at])
    if a < 0x80
    {
        return Letter{a, 1}
    }

    if a < 0xC2 or a > 0xF4
    {
        return bad
    }

    let size = a < 0xE0 ? 2_s32 : a < 0xF0 ? 3 : 4
    if at + size > end
    {
        return bad
    }

    var code = a & (0x7F_u32 >> cast(u32, size))
    for i in 1_s32 until size
    {
        let b = cast(u32, from[at + i])
        if (b & 0xC0) != 0x80
        {
            return bad
        }

        code = (code << 6) | (b & 63)
    }

    if (size == 3 and code < 0x800) or
       (size == 4 and code < 0x10000) or
       (code >= 0xD800 and code < 0xE000) or
       code > 0x10FFFF
    {
        return bad
    }

    return Letter{code, size}
}

#main
{
    var size = 0_s64
    for i in N
    {
        let kind = i % 64 < 40 ? 0_u32 : next() % 16
        let c    = next()
        size = encode(ref g_Text[0], size, kind < 8 ? 32 + c % 95 : kind < 12 ? 0x400 + c % 256 : kind < 15 ? 0x4E00 + c % 20000 : 0x1F600 + c % 80)
    }

    for _ in 1000
    {
        g_Text[next() % cast(u32, size)] = 0xFF
    }

    var count = 0_s64
    var bad   = 0_s64
    var at    = 0_s64
    while at < size
    {
        let letter = decode(ref g_Text[0], at, size)
        at += letter.size
        if letter.code == 0xFFFD
        {
            bad += 1
        }

        if letter.code < 0x10000
        {
            g_Units[count] = cast(u16, letter.code)
            count += 1
        }
        else
        {
            g_Units[count]     = cast(u16, 0xD7C0 + (letter.code >> 10))
            g_Units[count + 1] = cast(u16, 0xDC00 | (letter.code & 0x3FF))
            count += 2
        }
    }

    var length = 0_s64
    var i      = 0_s64
    while i < count
    {
        var c = cast(u32, g_Units[i])
        i += 1
        if c >= 0xD800 and c < 0xDC00
        {
            c = ((c - 0xD7C0) << 10) + (cast(u32, g_Units[i]) - 0xDC00)
            i += 1
        }

        length = encode(ref g_Again[0], length, c)
    }

    var sum = 0_u64
    for k in length
    {
        sum = sum * #wrap 31 + #wrap g_Again[k]
    }

    Swag.print(size, " ", count, " ", bad, " ", length, " ", sum, "\n")
}
