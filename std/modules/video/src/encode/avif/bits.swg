#global #[Swag.StrictSafety]
#global namespace Avif
#global internal

using Core, Swag

struct HeaderBits
{
    bytes: Array!{u8}
    byte:  u8
    used:  u32
}

impl HeaderBits
{
    mtd write(value, count: u32)
        where ends .bytes
    {
        for index in count
        {
            let bit = cast(u8, (value >> (count - 1 - index)) & 1)
            .byte = (.byte << 1) | bit
            .used += 1
            if .used == 8
            {
                .bytes.add(.byte)
                .used = 0
            }
        }
    }

    mtd align()
        where ends .bytes
    {
        if .used
        {
            .write(0, 8 - .used)
        }
    }
}

// AV1's entropy decoder uses truncated inverse cumulative frequencies. Keep a
// carry bit beside each completed byte until the final interval is selected.
struct SymbolWriter
{
    pending:     Array!{u16}
    low:         u64
    width:       u32 = 32768
    pendingBits: s32 = -9
}

impl SymbolWriter
{
    #[Swag.Inline]
    mtd normalize(low: u64, width: u32)
        where ends .pending
    {
        let shift = cast(s32, Math.leadingZeros(width)) - 16
        var bits  = .pendingBits + shift
        var value = low

        // The 64-bit accumulator can hold several completed bytes.
        // A symbol consumes at most 13 bits since the minimum interval is
        // four. At this threshold, the five bytes and their carry fit.
        if bits >= 32
        {
            let keep  = .pendingBits - 16
            let chunk = value >> keep
            let words: [5] u16 = [
                cast(u16, chunk >> 32),
                cast(u16, (chunk >> 24) & 255),
                cast(u16, (chunk >> 16) & 255),
                cast(u16, (chunk >> 8) & 255),
                cast(u16, chunk & 255)]
            .pending.add(words[0 until 5])
            value &= (1_u64 << keep) - 1
            bits  -= 40
        }

        .low         = value << shift
        .width       = width << shift
        .pendingBits = bits
    }

    #[Swag.Inline]
    mtd writeSymbol(value: u32, cdf: [..] const u16)
        where ends .pending
    {
        let last  = cast(u32, cdf.count - 1)
        let unit  = .width >> 8
        let lower = ((unit * ((32768 - cast(u32, cdf[value])) >> 6)) >> 1) + 4 * (last - value)
        let upper = value == 0 ? .width : ((unit * ((32768 - cast(u32, cdf[Math.max(value, 1_u32) - 1])) >> 6)) >> 1) + 4 * (last + 1 - value)
        .normalize(.low + .width - upper, upper - lower)
    }

    mtd writeLiteral(value, count: u32)
        where ends .pending
    {
        for index in count
        {
            let bit      = (value >> (count - 1 - index)) & 1
            let split    = ((.width >> 8) << 7) + 4
            let lowWidth = .width - split
            let lower    = .low + (bit ? lowWidth : 0)
            .normalize(lower, bit ? split : lowWidth)
        }
    }

    mtd finish()->Array!{u8}
        where ends .pending
    {
        // The odd multiple of 2^14 at or above the lower bound is inside
        // the normalized interval and terminates with the required one bit.
        const Unit = 1_u64 << 14
        var finalValue = ((((.low + Unit - 1) >> 14) | 1) << 14)
        var remaining  = .pendingBits + 10
        var shift      = .pendingBits + 16
        while remaining > 0
        {
            .pending.add(cast(u16, (finalValue >> shift)))
            finalValue &= (1_u64 << shift) - 1
            shift      -= 8
            remaining  -= 8
        }

        var bytes: Array!{u8}
        bytes.resize(.pending.count)
        var carry: u32
        for index in .pending.count.reversed()
        {
            let word = cast(u32, .pending[index]) + carry
            bytes[index] = cast(u8, (word & 255))
            carry        = word >> 8
        }

        Swag.assert(carry == 0)
        return #move bytes
    }
}
