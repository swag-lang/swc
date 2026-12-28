//! Format: Monkey's Audio residuals.
//! Supported: The range coder of version 3.99 and later.
//! Not supported: The Rice codes and the range coder of earlier versions.
//! Role: This file reads the residual of every sample of a frame.
//
#global #[Swag.StrictSafety]
#global namespace Ape
#global internal

using Core

private const SymbolCount = 64_u32

// Where each symbol starts in the 65536 parts of the range. The rare ones have one part each.
private const SymbolStarts: [65] u32 = #run
{
    const First: [20] u32 = [0, 19_578, 36_160, 48_417, 56_323, 60_899, 63_265, 64_435, 64_971, 65_232,
                             65_351, 65_416, 65_447, 65_466, 65_476, 65_482, 65_485, 65_488, 65_490, 65_491]
    var result: [65] u32
    for index in 65_u32
    {
        result[index] = index < First.count ? First[index] : 65_472 + index
    }

    return result
}

// Reads the bytes of a frame, which are stored as little-endian words and read from the highest
// byte of each. Bytes past the end are zeros.
struct RangeDecoder
{
    bytes:    [..] const u8 = []
    position: u64
    buffer:   u32
    low:      u32
    range:    u32
    isBroken: bool     // A code no encoder makes was read.
}

// How large the residuals of one channel have been lately.
struct Magnitude
{
    sum: u32 = 16_384
}

impl RangeDecoder
{
    #[Swag.Inline]
    private mtd nextByte()->u32
    {
        let index = .position ^ 3
        .position += 1
        return index < (.bytes).count ? .bytes[index] : 0
    }

    mtd readWord()->u32
    {
        var result: u32
        for _ in 4
        {
            result = (result << 8) | .nextByte()
        }

        return result
    }

    // Starts on the coded samples, behind the header of the frame.
    mtd start()
    {
        const ExtraBits = 7_u32
        discard .nextByte()
        .buffer = .nextByte()
        .low    = .buffer >> (8 - ExtraBits)
        .range  = 1 << ExtraBits
    }

    #[Swag.Inline]
    private mtd normalize()
    {
        const Bottom = 1_u32 << 23
        while .range <= Bottom
        {
            .buffer = (.buffer << 8) | .nextByte()
            .low    = (.low << 8) | ((.buffer >> 1) & 0xFF)
            .range  <<= 8
        }
    }

    // Reads a number below `total`, all of them as likely.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    private mtd readEven(total: u32)->u32
    {
        .normalize()
        .range /= total
        let result = .low / .range
        .low -= result * .range
        return result
    }

    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    private mtd readSymbol()->u32
    {
        .normalize()
        .range >>= 16
        let part = .low / .range
        if part > 0xFFFF
        {
            .isBroken = true
            .low      = 0
            return 0
        }

        var symbol = 0_u32
        if part >= SymbolStarts[20]
        {
            symbol = part - 65_472
        }
        else
        {
            while SymbolStarts[symbol + 1] <= part
            {
                symbol += 1
            }
        }

        .low   -= .range * SymbolStarts[symbol]
        .range *= SymbolStarts[symbol + 1] - SymbolStarts[symbol]
        return symbol
    }

    #[Swag.Safety(.Overflow, false)]
    mtd next(magnitude: *Magnitude)->s32
    {
        // The number of times the residual goes past the usual one, then what is left.
        let usual = Math.max(magnitude.sum / 32, 1)
        var times = .readSymbol()
        if times == SymbolCount - 1
        {
            times = .readEven(0x10000) << 16
            times |= .readEven(0x10000)
        }

        var rest: u32
        if usual < 0x10000
        {
            rest = .readEven(usual)
        }
        else
        {
            let shift = Math.bitWidth(usual) - 16
            rest = .readEven((usual >> shift) + 1) << shift
            rest += .readEven(1_u32 << shift)
        }

        let value = rest + times * usual
        magnitude.sum += (value + 1) / 2 - ((magnitude.sum + 16) >> 5)
        return cast #bit(s32, (value & 1) != 0 ? (value >> 1) + 1 : 0 - (value >> 1))
    }
}
