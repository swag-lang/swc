//! Format: Draco geometry bitstream, version 2.2.
//! Supported: The little-endian byte reads, variable-length integers and bit fields of the stream.
//! Role: This file is the bounded cursor every other Draco decoding step reads through.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Draco decoder buffer, https://github.com/google/draco
// @NOTICE: /bin/THIRDPARTY.md#draco

#global namespace Draco

using Core, Core.Errors

// The invalid corner, vertex or face index of the corner tables.
const Invalid = 0xFFFFFFFF_u32

// A cursor over the compressed bytes. Every read checks the bytes that remain, and a read that
// would cross the end fails with [[Core.Errors.InvalidFormatError]] without moving the cursor.
struct Reader
{
    source:   [..] const u8 = []
    position: u64
}

impl Reader
{
    #[Swag.Inline]
    mtd const remaining()->u64 => .source.count - .position

    #[Swag.Inline]
    mtd const head()->[*] const u8 => .source.buffer + .position

    mtd require(count: u64) fail
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"Draco stream is truncated"}
        }
    }

    mtd skip(count: u64) fail
    {
        try .require(count)
        .position += count
    }

    #[Swag.Inline]
    mtd readU8()->u8 fail
    {
        try .require(1)
        let result = .source[.position]
        .position += 1
        return result
    }

    mtd readS8()->s8 fail => cast #wrap (s8, try .readU8())

    mtd readU16()->u32 fail
    {
        try .require(2)
        let at = .source.buffer + .position
        .position += 2
        return cast(u32, at[0]) | (cast(u32, at[1]) << 8)
    }

    mtd readU32()->u32 fail
    {
        try .require(4)
        let at = .source.buffer + .position
        .position += 4
        return cast(u32, at[0]) |
               (cast(u32, at[1]) << 8) |
               (cast(u32, at[2]) << 16) |
               (cast(u32, at[3]) << 24)
    }

    mtd readS32()->s32 fail => cast #wrap (s32, try .readU32())

    mtd readF32()->f32 fail => cast #bit (f32, try .readU32())

    // Reads an unsigned little-endian base-128 integer of at most `maxBytes` bytes. Bits beyond
    // 64 are dropped, as the reference decoder does.
    mtd readVarint(maxBytes: u32)->u64 fail
    {
        var result: u64
        for index in maxBytes
        {
            let value = try .readU8()
            result |= cast(u64, value & 0x7F) << (cast(u64, index) * 7)
            if not (value & 0x80)
            {
                return result
            }
        }

        fail InvalidFormatError{"Draco variable-length integer is too long"}
    }

    // A 32-bit varint keeps the low 32 bits of the value it encodes.
    mtd readVarint32()->u32 fail => cast(u32, (try .readVarint(5)) & 0xFFFFFFFF)

    mtd readVarint64()->u64 fail => try .readVarint(10)

    // Starts a bit field at the cursor. It spans every remaining byte; [[Prism.Draco.Reader.endBits]]
    // moves the cursor past the bytes it consumed.
    mtd const startBits()->BitReader => {.source[.position to], 0}

    mtd endBits(bits: BitReader)
    {
        .position += (bits.offset + 7) / 8
    }
}

// Least-significant-bit-first bit fields. Bits past the end read as zero and do not advance, as
// the reference decoder does, so a truncated field is caught by the checks of its consumer.
struct BitReader
{
    source: [..] const u8 = []
    offset: u64
}

impl BitReader
{
    #[Swag.Inline]
    mtd readBit()->u32
    {
        let byte = .offset >> 3
        if byte >= .source.count
        {
            return 0
        }

        let bit = (cast(u32, .source[byte]) >> cast(u32, .offset & 7)) & 1
        .offset += 1
        return bit
    }

    // Reads `count` bits, the first one into the least significant position.
    mtd readBits(count: u32)->u32 fail
    {
        if count > 32
        {
            fail InvalidFormatError{"Draco bit field is wider than 32 bits"}
        }

        // Away from the end, one little-endian word holds the field whatever its first bit.
        let byte = .offset >> 3
        if byte + 8 <= .source.count
        {
            let word = deref cast(*const u64, .source.buffer + byte)
            let bits = (Core.BIG_ENDIAN ? Swag.byteSwap(word) : word) >> (.offset & 7)
            .offset += count
            return cast(u32, bits & ((1_u64 << count) - 1))
        }

        var result: u32
        for index in count
        {
            result |= .readBit() << index
        }

        return result
    }
}
