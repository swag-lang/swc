#global private
using Swag

// Loops that update an element where it stands: one instruction reads it, computes and stores it back.
// Each loop is compared with its unoptimized twin on every length up to a few packs past the widest one,
// and must leave the elements around its range alone.

const Longest = 80

#[Swag.Optimize(true), Swag.NoInline]
func addValue(row: [..] u32, value: u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] + #wrap value
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func addValuePlain(row: [..] u32, value: u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] + #wrap value
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func clearBits(row: [..] u64)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] & 0x7FFF_0000_FFFF
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func clearBitsPlain(row: [..] u64)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] & 0x7FFF_0000_FFFF
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func flipBytes(row: [..] u8, value: u8)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] ^= value
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func flipBytesPlain(row: [..] u8, value: u8)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] ^= value
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func raiseWords(row: [..] u16)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] + #wrap 7
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func raiseWordsPlain(row: [..] u16)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] + #wrap 7
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func complement(row: [..] u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = ~row[i]
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func complementPlain(row: [..] u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = ~row[i]
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func opposite(row: [..] s16)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = -row[i]
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func oppositePlain(row: [..] s16)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = -row[i]
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func halve(row: [..] u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] >>= 3
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func halvePlain(row: [..] u32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] >>= 3
        i      += 1
    }
}

#[Swag.Optimize(true), Swag.NoInline]
func scale(row: [..] s32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] * 3
        i      += 1
    }
}

#[Swag.Optimize(false), Swag.NoInline]
func scalePlain(row: [..] s32)
{
    var i = 0_u64
    while i < row.count
    {
        row[i] = row[i] * 3
        i      += 1
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u32
        for i in Longest
        {
            a[i] = cast(u32, (cast(u64, i) * 0x3F1A_55C1) & 0xFFFF_FFFF)
            b[i] = a[i]
        }

        addValue(a[1 until n + 1], 0x5B)
        addValuePlain(b[1 until n + 1], 0x5B)
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u64
        for i in Longest
        {
            a[i] = cast(u64, i) * 0x0101_0305_0709
            b[i] = a[i]
        }

        clearBits(a[1 until n + 1])
        clearBitsPlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u8
        for i in Longest
        {
            a[i] = cast(u8, (i * 37) & 0xFF)
            b[i] = a[i]
        }

        flipBytes(a[1 until n + 1], 0x5B)
        flipBytesPlain(b[1 until n + 1], 0x5B)
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u16
        for i in Longest
        {
            a[i] = cast(u16, (i * 2003) & 0xFFFF)
            b[i] = a[i]
        }

        raiseWords(a[1 until n + 1])
        raiseWordsPlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u32
        for i in Longest
        {
            a[i] = cast(u32, (cast(u64, i) * 0x3F1A_55C1) & 0xFFFF_FFFF)
            b[i] = a[i]
        }

        complement(a[1 until n + 1])
        complementPlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] s16
        for i in Longest
        {
            a[i] = cast(s16, cast(s32, i) * 401 - 16000)
            b[i] = a[i]
        }

        opposite(a[1 until n + 1])
        oppositePlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] u32
        for i in Longest
        {
            a[i] = cast(u32, (cast(u64, i) * 0x3F1A_55C1) & 0xFFFF_FFFF)
            b[i] = a[i]
        }

        halve(a[1 until n + 1])
        halvePlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}

#test
{
    for n in Longest - 1
    {
        var a, b: [Longest] s32
        for i in Longest
        {
            a[i] = cast(s32, i) * 1001 - 40000
            b[i] = a[i]
        }

        scale(a[1 until n + 1])
        scalePlain(b[1 until n + 1])
        Swag.require(a == b)
    }
}
