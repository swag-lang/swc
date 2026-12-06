#global namespace Avif
#global internal

using Core, Core.Errors

struct BitReader
{
    bytes:    [..] const u8
    position: u64
}

impl BitReader
{
    mtd read(count: u32)->u32 fail
    {
        if count > .bytes.count * 8 - .position
        {
            fail InvalidFormatError{"truncated AV1 bitstream"}
        }

        var result: u32
        for count
        {
            let byte = cast(u32, .bytes[.position / 8])
            result    = (result << 1) | ((byte >> (7 - (.position & 7))) & 1)
            .position += 1
        }

        return result
    }

    mtd readZeros(count: u64) fail
    {
        var remaining = count
        while remaining
        {
            let bits = cast(u32, Math.min(32_u64, remaining))
            if try .read(bits)
            {
                fail InvalidFormatError{"invalid AV1 padding bits"}
            }

            remaining -= bits
        }
    }

    mtd readTrailingBits() fail
    {
        if try .read(1) != 1
        {
            fail InvalidFormatError{"missing AV1 trailing bit"}
        }

        try .readZeros(.bytes.count * 8 - .position)
    }
}

struct SymbolReader
{
    bytes:    [..] const u8
    code:     u64
    width:    u32 = 32768
    stored:   u32 = 1     // The initial code starts with one leading zero.
    offset:   u64
    bitsLeft: s64
}

func startSymbols(tile: [..] const u8)->SymbolReader fail
{
    if not tile.count
    {
        fail InvalidFormatError{"empty AV1 tile"}
    }

    var result = SymbolReader{bytes: tile, bitsLeft: cast(s64, tile.count * 8) - 15}
    result.refill()
    return result
}

impl SymbolReader
{
    // The top 16 bits hold the inverted arithmetic code. The remaining
    // bits are inverted input, including the zero padding past the tile.
    mtd refill()
    {
        if .bytes.count - .offset >= 4
        {
            var value: u32
            Memory.copy(ref value, .bytes.buffer + .offset, 4)
            .code   |= cast(u64, ~Math.bigEndianToNative(value)) << (32 - .stored)
            .offset += 4
            .stored += 32
            return
        }

        while .offset < .bytes.count
        {
            .stored += 8
            .code   |= cast(u64, ~.bytes[.offset]) << (64 - .stored)
            .offset += 1
        }

        // The refill starts with fewer than 16 bits and adds at most three bytes here.
        .code   |= 0xFFFFFFFFFFFFFFFF_u64 >> .stored
        .stored = 64
    }

    #[Swag.Inline]
    mtd readSymbol!{Scaled: bool = false}(cdf: [..] const u16)->u32 fail
    {
        let unit  = .width >> 8
        let last  = cast(u32, cdf.count - 1)
        let value = cast(u32, .code >> 48)
        var upper = .width
        var lower, symbol: u32
        for index in cdf.count
        {
            symbol = cast(u32, index)
            let scaled = Scaled ? cast(u32, cdf[index]) : (32768 - cast(u32, cdf[index])) >> 6
            lower = ((unit * scaled) >> 1) + 4 * (last - symbol)
            if value >= lower
            {
                break
            }

            upper = lower
        }

        try .normalize(lower, upper - lower)
        return symbol
    }

    #[Swag.Inline]
    mtd normalize(lower, width: u32) fail
    {
        let shift = Math.leadingZeros(width) - 16
        .bitsLeft -= shift
        if .bitsLeft < -14
        {
            fail InvalidFormatError{"truncated AV1 entropy data"}
        }

        .code   = (.code - (cast(u64, lower) << 48)) << shift
        .width  = width << shift
        .stored -= shift
        if .stored < 16
        {
            .refill()
        }
    }

    #[Swag.Inline]
    mtd readPaletteSymbol(factors: *const ([8] u16), adjustments: *const ([8] u16))->u32 fail
    {
        // The inputs have shifts of eight and seven bits, so the high half gives
        // the scaled frequency divided by two. The last active threshold is zero.
        let unit   = Math.Simd.splat(cast(u16, .width & 0xFF00))
        let packed = Math.Simd.load(deref factors)
        let limits = Math.Simd.mulHigh(unit, packed) + Math.Simd.load(deref adjustments)
        let value  = Math.Simd.splat(cast(u16, .code >> 48))
        let symbol = Math.trailingZeros(Math.Simd.bitmask(value >= limits))
        let bounds = cast #bit([8] u16, limits)
        let lower  = cast(u32, bounds[symbol])
        let upper  = symbol ? cast(u32, bounds[symbol - 1]) : .width
        try .normalize(lower, upper - lower)
        return symbol
    }

    mtd readLiteral(count: u32)->u32 fail
    {
        const Half = [16384_u16, 32768]
        var result: u32
        for count
        {
            result = (result << 1) | (try .readSymbol(Half))
        }

        return result
    }

    mtd readUniform(count: u32)->u32 fail
    {
        let bits   = bitWidth(count - 1)
        let cutoff = (1_u32 << bits) - count
        let prefix = try .readLiteral(bits - 1)
        if prefix < cutoff
        {
            return prefix
        }

        return (prefix << 1) - cutoff + (try .readLiteral(1))
    }

    mtd finish() fail
    {
        // Remove the arithmetic code's 15 look-ahead bits before the trailing marker.
        let position = cast(s64, .bytes.count * 8) - .bitsLeft - 15
        if position < 0 or position >= cast(s64, .bytes.count * 8)
        {
            fail InvalidFormatError{"invalid AV1 tile termination"}
        }

        var trailing = BitReader{bytes: .bytes, position: cast(u64, position)}
        try trailing.readTrailingBits()
    }
}
