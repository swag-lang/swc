#global namespace Avif
#global internal

using Core, Core.Errors

struct BitReader
{
    bytes:    const [..] u8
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
    bits:       BitReader
    value:      u32
    width:      u32 = 32768
    bitsLeft:   s64
}

func startSymbols(tile: const [..]u8)->SymbolReader fail
{
    if not tile.count
    {
        fail InvalidFormatError{"empty AV1 tile"}
    }
    let count = cast(u32, Math.min(tile.count * 8, 15_u64))
    var result = SymbolReader{bits: BitReader{bytes: tile}, bitsLeft: cast(s64, tile.count * 8) - 15}
    let buffer = try result.bits.read(count)
    result.value = 32767 ^ (buffer << (15 - count))
    return result
}

impl SymbolReader
{
    mtd readSymbol(cdf: const [..] u16)->u32 fail
    {
        let unit = .width >> 8
        let last = cast(u32, cdf.count - 1)
        var upper = .width
        var lower, symbol: u32
        for index in cdf.count
        {
            symbol = cast(u32, index)
            lower  = ((unit * ((32768 - cast(u32, cdf[index])) >> 6)) >> 1) + 4 * (last - symbol)
            if .value >= lower
            {
                break
            }
            upper = lower
        }

        let width  = upper - lower
        let shift  = Math.leadingZeros(width) - 16
        .bitsLeft -= shift
        if .bitsLeft < -14
        {
            fail InvalidFormatError{"truncated AV1 entropy data"}
        }
        let available = cast(u32, Math.min(cast(u64, shift), .bits.bytes.count * 8 - .bits.position))
        let input     = try .bits.read(available)
        .value = (input << (shift - available)) ^ (((.value - lower + 1) << shift) - 1)
        .width = width << shift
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
        let used = cast(u64, Math.min(15_s64, .bitsLeft + 15))
        if .bits.position < used
        {
            fail InvalidFormatError{"invalid AV1 tile termination"}
        }
        .bits.position -= used
        try .bits.readTrailingBits()
    }
}
