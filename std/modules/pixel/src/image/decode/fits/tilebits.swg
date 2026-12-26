#global #[Swag.StrictSafety]

//! Format: FITS compressed tile bitstreams.
//! Role: Reads bounded most-significant-bit first fields in Rice and HCOMPRESS packets.

#global namespace Fits

using Swag, Core, Core.Errors

internal struct TileBits
{
    #[Swag.View]
    source:    [..] const u8     // The bytes not read yet.
    window:    u64
    available: u32
}

internal impl TileBits
{
    #[Swag.Inline]
    mtd fill(count: u32) fail
    {
        if .available >= count
        {
            return
        }

        // Unread bits occupy the high end of the window, with zeros below.
        if .source.count >= 4
        {
            let word = Math.readBigEndian!{u32}(.source, 0)
            .window    |= cast(u64, word) << (32 - .available)
            .available += 32
            .source    = .source[4 to]
            return
        }

        while .available < count
        {
            if not .source.count
            {
                fail InvalidFormatError{"FITS tile bitstream is truncated"}
            }

            .window    |= cast(u64, .source[0]) << (56 - .available)
            .available += 8
            .source    = .source[1 to]
        }
    }

    #[Swag.Inline]
    mtd drop(count: u32)
    {
        .window    <<= count
        .available -= count
    }

    #[Swag.Inline]
    mtd read(count: u32)->u32 fail
    {
        if not count
        {
            return 0
        }

        try .fill(count)
        let result = cast(u32, .window >> (64 - count))
        .drop(count)
        return result
    }
}
