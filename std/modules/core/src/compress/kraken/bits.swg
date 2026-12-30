#global internal
#global namespace Compress.Kraken
#global #[Swag.StrictSafety]

using Core.Errors

// Headers and match extensions are MSB-first. Extensions alternate between
// the two ends of the same span, meeting on a byte boundary.
struct Bits
{
    bytes:   [..] const u8
    used:    u64
    reverse: bool
}

impl Bits
{
    mtd const consumed()->u64 => (.used + 7) / 8

    mtd read(count: u64)->u64 fail
    {
        if count > .bytes.count * 8 - .used
        {
            fail InvalidFormatError{"truncated Kraken bit stream"}
        }

        var value = 0_u64
        var left  = count
        while left
        {
            let index     = .used >> 3
            let byte      = cast(u64, .bytes[.reverse ? .bytes.count - 1 - index : index])
            let available = 8 - (.used & 7)
            let n         = Math.min(left, available)
            value = (value << n) | ((byte >> (available - n)) & ((1_u64 << n) - 1))
            left  -= n
            .used += n
        }

        return value
    }

    mtd zeros(limit: u64)->u64 fail
    {
        var count = 0_u64
        while not (try .read(1))
        {
            count += 1
            if count > limit
            {
                fail InvalidFormatError{"invalid Kraken unary code"}
            }
        }

        return count
    }

    mtd leadingOne(width: u64)->u64 fail => (1_u64 << width) | (try .read(width))

    mtd bounded(limit: u64)->u64 fail
    {
        if limit <= 1
        {
            return 0
        }

        var width = 1_u64
        while (1_u64 << width) < limit
        {
            width += 1
        }

        let short  = (1_u64 << width) - limit
        let prefix = try .read(width - 1)
        if prefix < short
        {
            return prefix
        }

        return (prefix << 1) + (try .read(1)) - short
    }
}
