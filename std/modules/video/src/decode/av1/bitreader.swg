//! Format: AV1 header fields.
//! Role: Reads the fixed and variable-length fields of AV1 headers from bounded bytes.
//
#global #[Swag.StrictSafety]
#global namespace Av1
#global internal

using Core, Core.Errors

struct BitReader
{
    bytes:    [..] const u8
    position: u64     // In bits.
}

impl BitReader
{
    mtd read(count: u32)->u32 fail
    {
        Swag.assert(count <= 32)
        if count > .bytes.count * 8 - .position
        {
            fail InvalidFormatError{"AV1 header is truncated"}
        }

        let start = .position
        let end   = start + count
        .position = end
        if not count
        {
            return 0
        }

        // An unaligned 32-bit field touches at most five bytes.
        let first = start / 8
        let last  = (end - 1) / 8
        var word  = cast(u64, .bytes[first])
        for byte in first + 1 until last + 1
        {
            word = (word << 8) | .bytes[byte]
        }

        let mask = (1_u64 << count) - 1
        return cast(u32, (word >> ((8 - (end & 7)) & 7)) & mask)
    }

    #[Swag.Inline]
    mtd flag()->bool fail => try .read(1) != 0

    // Reads a two's complement field of `count` bits.
    mtd signed(count: u32)->s32 fail
    {
        let value = cast(s32, try .read(count))
        let sign  = 1_s32 << (count - 1)
        return value & sign ? value - 2 * sign : value
    }

    // Reads a value below `limit` in as few bits as its distribution allows.
    mtd bounded(limit: u32)->u32 fail
    {
        let width = Math.bitWidth(limit)
        let short = (1_u64 << width) - limit
        let value = try .read(width - 1)
        if value < short
        {
            return value
        }

        return cast(u32, (cast(u64, value) << 1) - short + try .read(1))
    }

    // Reads an Exp-Golomb value. Prefixes of 32 zeros and more stand for the largest value.
    mtd exponential()->u32 fail
    {
        var zeros: u32
        while not try .flag()
        {
            zeros += 1
        }

        return zeros >= 32 ? 0xFFFFFFFF : cast(u32, (1_u64 << zeros) - 1 + try .read(zeros))
    }

    // Reads a little-endian base-128 size.
    mtd size()->u64 fail
    {
        var result: u64
        for index in 8_u32
        {
            let byte = try .read(8)
            result |= cast(u64, byte & 0x7F) << (index * 7)
            if not (byte & 0x80)
            {
                if result > 0xFFFFFFFF
                {
                    fail InvalidFormatError{"AV1 size exceeds 32 bits"}
                }

                return result
            }
        }

        fail InvalidFormatError{"AV1 size takes more than eight bytes"}
    }

    mtd alignByte()
    {
        .position = (.position + 7) & ~7_u64
    }
}
