#global namespace Vp9
#global internal

using Core, Core.Errors

struct RangeReader
{
    bytes:     [..] const u8
    code:      u64
    range:     u32 = 255
    extraBits: s32 = -8     // Available input beyond the high decision byte.
    offset:    u64
}

impl RangeReader
{
    mtd refill() fail
    {
        let remaining = .bytes.count - .offset
        if not remaining
        {
            fail InvalidFormatError{"VP9 boolean partition is truncated"}
        }

        if remaining >= 8
        {
            var word: u64
            Memory.copy(ref word, .bytes.buffer + .offset, 8)

            // Fewer than eight buffered bits can remain at refill. Fit seven whole bytes below them.
            let next = Math.bigEndianToNative(word) & 0xFFFFFFFFFFFFFF00_u64
            .code      |= next >> (8 + .extraBits)
            .offset    += 7
            .extraBits += 56
            return
        }

        if remaining >= 4
        {
            var word: u32
            Memory.copy(ref word, .bytes.buffer + .offset, 4)
            .code      |= cast(u64, Math.bigEndianToNative(word)) << (24 - .extraBits)
            .offset    += 4
            .extraBits += 32
            return
        }

        for _ in remaining
        {
            .code      |= cast(u64, .bytes[.offset]) << (48 - .extraBits)
            .offset    += 1
            .extraBits += 8
        }
    }

    #[Swag.Inline]
    mtd read(probability: u8)->bool fail
    {
        if .extraBits < 0
        {
            try .refill()
        }

        let split = 1 + (((.range - 1) * probability) >> 8)
        let pivot = cast(u64, split) << 56
        let bit   = .code >= pivot
        let range = bit ? .range - split : split
        let shift = Swag.leadingZeros(range) - 24
        if bit
        {
            .code -= pivot
        }

        .range     = range << shift
        .code      <<= shift
        .extraBits -= cast(s32, shift)
        return bit
    }

    #[Swag.Inline]
    mtd readHalf()->bool fail
    {
        if .extraBits < 0
        {
            try .refill()
        }

        let half  = (.range + 1) >> 1
        let pivot = cast(u64, half) << 56
        let bit   = .code >= pivot
        let range = half - (.range & cast(u32, bit))

        // The two halves of a normalized range fit in [64, 128].
        let shift = 1 - (range >> 7)
        let mask  = 0_u64 - #wrap cast(u64, bit)
        .range     = range << shift
        .code      = (.code - (pivot & mask)) << shift
        .extraBits -= cast(s32, shift)
        return bit
    }

    // Decodes one decision against `probability` on the caller's `code`, `range` and
    // `extraBits` locals, into its `bit`.
    //
    // A coefficient loop decodes thousands of decisions in a row. Through the reader, each one
    // loads and stores the three fields, and the next range and code wait for those stores. A
    // loop copies the fields into locals once, decodes on them, and writes them back when it
    // leaves; only a refill goes through the reader.
    #[Swag.Mixin]
    mtd decide(probability: u32) fail
    {
        if extraBits < 0
        {
            .code      = code
            .extraBits = extraBits
            try .refill()
            code      = .code
            extraBits = .extraBits
        }

        // Both outcomes are computed and one comparison selects them: the decision is what
        // the caller branches on, so the range and the code need no branch of their own.
        let #uniq0 = 1 + (((range - 1) * probability) >> 8)
        let #uniq1 = cast(u64, #uniq0) << 56
        let #uniq2 = range - #uniq0
        let #uniq3 = code - #wrap #uniq1
        bit   = code >= #uniq1
        range = bit ? #uniq2 : #uniq0
        code  = bit ? #uniq3 : code

        let #uniq4 = Swag.leadingZeros(range) - 24
        range     <<= #uniq4
        code      <<= #uniq4
        extraBits -= cast(s32, #uniq4)
    }

    // Decodes one equiprobable decision on the caller's locals, as [[decide]] does.
    #[Swag.Mixin]
    mtd decideHalf() fail
    {
        if extraBits < 0
        {
            .code      = code
            .extraBits = extraBits
            try .refill()
            code      = .code
            extraBits = .extraBits
        }

        let #uniq0 = (range + 1) >> 1
        let #uniq1 = cast(u64, #uniq0) << 56
        let #uniq2 = code - #wrap #uniq1
        bit  = code >= #uniq1
        code = bit ? #uniq2 : code

        // The two halves of a normalized range fit in [64, 128].
        let #uniq3 = #uniq0 - (range & cast(u32, bit))
        let #uniq4 = 1 - (#uniq3 >> 7)
        range     = #uniq3 << #uniq4
        code      <<= #uniq4
        extraBits -= cast(s32, #uniq4)
    }

    mtd literal(width: u32)->u32 fail
    {
        var result: u32
        for _ in width
        {
            result = (result << 1) | cast(u32, try .read(128))
        }

        return result
    }
}

func startRangeReader(bytes: [..] const u8)->RangeReader fail
{
    var reader = RangeReader{bytes: bytes}
    if try reader.read(128)
    {
        fail InvalidFormatError{"VP9 boolean partition starts with a nonzero marker"}
    }

    return reader
}
