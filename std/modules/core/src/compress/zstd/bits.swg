#global namespace Compress.Zstd
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global internal

using Core.Errors

// Returns the little-endian number that the first `count` bytes of `source` hold.
func readLittle(source: [..] const u8, count: u32)->u64
{
    var value = 0_u64
    for index in count
    {
        value |= cast(u64, source[index]) << (index * 8)
    }

    return value
}

struct ForwardBits
{
    source:   maybe [..] const u8
    position: u32
}

impl ForwardBits
{
    mtd const peek(width: u32)->u32 fail
    {
        let bytes = unwrap .source
        if width > bytes.count * 8 - .position
        {
            fail InvalidFormatError{"truncated Zstandard entropy table"}
        }

        let shift = .position & 7
        let count = (shift + width + 7) >> 3
        let word  = readLittle(bytes[.position >> 3 until], count)
        return cast(u32, (word >> shift) & ((1_u64 << width) - 1))
    }

    mtd read(width: u32)->u32 fail
    {
        let value = try .peek(width)
        .position += width
        return value
    }
}

struct ReverseBits
{
    source:    maybe [..] const u8
    remaining: u32
    start:     u32
    word:      u64
}

impl ReverseBits
{
    mtd init(bytes: [..] const u8) fail
        where .source keeps bytes
    {
        if not bytes.count or not bytes[bytes.count - 1]
        {
            fail InvalidFormatError{"Zstandard bit stream has no end marker"}
        }

        let end = cast(u32, bytes[bytes.count - 1])
        .source    = bytes
        .remaining = cast(u32, (bytes.count - 1) * 8) + 31 - Math.leadingZeros(end)
        if bytes.count >= 8
        {
            let offset = bytes.count - 8
            .start = cast(u32, offset * 8)
            .word  = Math.readLittleEndian!{u64}(bytes, offset)
        }
        else
        {
            .start = 0
            .word  = readLittle(bytes, cast(u32, bytes.count))
        }
    }

    #[Swag.Inline]
    private mtd window(position: u32)->u64
    {
        if position < .start
        {
            let endByte = (.remaining + 7) >> 3
            let offset  = Math.max(endByte, 8_u32) - 8
            .start = offset << 3
            .word  = Math.readLittleEndian!{u64}(unwrap .source, offset)
        }

        return .word >> (position - .start)
    }

    // The caller has already checked that a full prefix remains.
    #[Swag.Inline]
    mtd peekFull(width, mask: u32)->u32
    {
        return cast #wrap (u32, .window(.remaining - width)) & mask
    }

    // Huffman lookup may pad the low end of its final index with zeros.
    #[Swag.Inline]
    mtd peekPadded(width, mask: u32)->u32
    {
        let remaining = .remaining
        if remaining >= width
        {
            return .peekFull(width, mask)
        }

        let value = cast #wrap (u32, .window(0)) & ((1_u32 << remaining) - 1)
        return value << (width - remaining)
    }

    #[Swag.Inline]
    mtd read(width: u32)->u32 fail
    {
        return cast(u32, try .readGroup(width))
    }

    // A group of at most 56 bits fits in one word at any bit alignment.
    #[Swag.Inline]
    mtd readGroup(width: u32)->u64 fail
    {
        if width > .remaining
        {
            fail InvalidFormatError{"truncated Zstandard bit stream"}
        }

        let position = .remaining - width

        // Earlier positions have eight source bytes available. The final word is cached.
        let word = position < .start ? Math.readLittleEndian!{u64}(unwrap .source, position >> 3) >> (position & 7) :
                   .word >> (position - .start)
        .remaining = position
        return word & ((1_u64 << width) - 1)
    }
}
