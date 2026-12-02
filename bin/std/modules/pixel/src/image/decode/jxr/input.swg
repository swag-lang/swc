//! Most-significant-bit first reader for JPEG XR code streams.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct BitInput
{
    data:      const [..] u8
    at:        u64
    pending:   u32
    word:      u64
    bulk:      bool
    truncated: bool
}

internal impl BitInput
{
    #[Swag.Inline]
    mtd refill()->bool
    {
        let room = .data.count - .at
        if .bulk and room >= 4
        {
            let bytes = cast(const [*]u32, .data.buffer + .at)
            .word    = (.word << 32) | Math.bigEndianToNative(bytes[0])
            .at      += 4
            .pending += 32
            return true
        }

        if room
        {
            .word    = (.word << 8) | .data[.at]
            .at      += 1
            .pending += 8
            return true
        }

        return false
    }

    #[Swag.Inline]
    mtd entropy(count: u32)->u32
    {
        while .pending < count
        {
            if not .refill()
            {
                .truncated = true
                return 0
            }
        }

        .pending -= count
        return cast(u32, (.word >> .pending) & ((1_u64 << count) - 1))
    }

    #[Swag.Inline]
    mtd entropyFlag()->bool => .entropy(1) != 0

    #[Swag.Inline]
    mtd read(count: u32)->u32 fail
    {
        let value = .entropy(count)
        if .truncated
        {
            fail InvalidFormatError{"JPEG XR stream ends inside a coded element"}
        }

        return value
    }

    #[Swag.Inline]
    mtd lookahead(count: u32)->u32
    {
        // Missing bits are exposed as zero for the lookup, but cannot be consumed.
        if .pending < count and not .refill()
        {
            return (cast(u32, .word) & ((1_u32 << .pending) - 1)) << (count - .pending)
        }

        return cast(u32, (.word >> (.pending - count)) & ((1_u64 << count) - 1))
    }

    #[Swag.Inline]
    mtd flag()->bool fail => (try .read(1)) != 0

    mtd align()
    {
        .pending = 0
    }

    mtd variable(escape = 0_u64)->u64 fail
    {
        let head = try .read(8)
        if head < 251
        {
            return (head << 8) | (try .read(8))
        }

        if head == 251
        {
            return try .read(32)
        }

        if head == 252
        {
            let high = try .read(32)
            return (cast(u64, high) << 32) | (try .read(32))
        }

        return escape
    }
}
