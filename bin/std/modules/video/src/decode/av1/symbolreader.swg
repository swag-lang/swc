//! Format: AV1 symbol decoder.
//! Role: Decodes the range-coded symbols of a tile and adapts their tables.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

struct SymbolReader
{
    bytes:   [..] const u8
    offset:  u64     // The first byte that is not in the window yet.
    window:  u64     // The coded bits, inverted. The decision takes the high 16 ones.
    range:   u32 = 32768
    ready:   s32      // The bits of the window past those of the decision.
    freezes: bool     // The tables do not adapt.
}

impl SymbolReader
{
    private mtd refill()
    {
        // Inverted, the bits that are not read yet are ones, and so are those past the end.
        let shift = cast(u32, 40 - .ready)
        if .offset + 8 <= .bytes.count
        {
            var word: u64
            Memory.copy(ref word, .bytes.buffer + .offset, 8)
            let used = shift / 8 + 1
            .window ^= (Math.bigEndianToNative(word) >> (56 - shift)) & (~0_u64 << (shift & 7))
            .offset += used
            .ready  += cast(s32, used * 8)
            return
        }

        var position = shift
        while .offset < .bytes.count
        {
            .window ^= cast(u64, .bytes[.offset]) << position
            .offset += 1
            .ready  += 8
            if position < 8
            {
                return
            }

            position -= 8
        }

        // Count the padding apart, by bytes that do not exist.
        let padding = position / 8 + 1
        .offset += padding
        .ready  += cast(s32, padding * 8)
    }

    // Takes the low `split` part away from the range, then brings it back to its working size.
    #[Swag.Inline]
    private mtd select(low, high: u32)
    {
        let range = high - low
        let shift = Swag.leadingZeros(range) - 16
        .range  = range << shift
        .window = (((.window - #wrap (cast(u64, low) << 48)) + #wrap 1) << shift) - #wrap 1
        .ready  -= cast(s32, shift)
        if .ready < 0
        {
            .refill()
        }
    }

    // Decodes a symbol of a table of `count` entries, which [[ModeSymbols]] describes.
    #[Swag.Inline]
    mtd read(table: [*] u16, count: u32)->u32
    {
        let value = cast(u32, .window >> 48)
        let scale = .range >> 8
        let last  = count - 1
        var high  = .range
        var low   = ((scale * (cast(u32, table[0]) >> 6)) >> 1) + 4 * last
        var symbol: u32
        while value < low
        {
            symbol += 1
            high   = low
            low    = symbol == last ? 0 : ((scale * (cast(u32, table[symbol]) >> 6)) >> 1) + 4 * (last - symbol)
        }

        .select(low, high)
        if not .freezes
        {
            let counter = cast(u32, table[last])
            let rate    = 3 + cast(u32, counter > 15) + cast(u32, counter > 31) + (count < 4 ? 1_u32 : 2_u32)
            for index in symbol
            {
                table[index] += cast(u16, (32768 - cast(u32, table[index])) >> rate)
            }

            for index in symbol until last
            {
                table[index] -= table[index] >> cast(u8, rate)
            }

            table[last] = cast(u16, counter + cast(u32, counter < 32))
        }

        return symbol
    }

    // Decodes a symbol of two values.
    #[Swag.Inline]
    mtd flag(table: [*] u16)->bool
    {
        let value = cast(u32, .window >> 48)
        let split = (((.range >> 8) * (cast(u32, table[0]) >> 6)) >> 1) + 4
        let bit   = value < split
        .select(bit ? 0 : split, bit ? split : .range)
        if not .freezes
        {
            let counter = cast(u32, table[1])
            let rate    = 4 + cast(u32, counter > 15) + cast(u32, counter > 31)
            let chance  = cast(u32, table[0])
            table[0] = cast(u16, bit ? chance + ((32768 - chance) >> rate) : chance - (chance >> rate))
            table[1] = cast(u16, counter + cast(u32, counter < 32))
        }

        return bit
    }

    // Decodes a symbol of two values whose table does not adapt.
    #[Swag.Inline]
    mtd fixed(chance: u32)->bool
    {
        let value = cast(u32, .window >> 48)
        let split = (((.range >> 8) * (chance >> 6)) >> 1) + 4
        let bit   = value < split
        .select(bit ? 0 : split, bit ? split : .range)
        return bit
    }

    #[Swag.Inline]
    mtd half()->bool => .fixed(16384)

    mtd literal(width: u32)->u32
    {
        var result: u32
        for width
        {
            result = (result << 1) | cast(u32, .half())
        }

        return result
    }

    // Decodes a value below `limit` in as few bits as its distribution allows.
    mtd bounded(limit: u32)->u32
    {
        let width = 32 - Swag.leadingZeros(limit)
        let short = (1_u32 << width) - limit
        let value = .literal(width - 1)
        return value < short ? value : (value << 1) - short + cast(u32, .half())
    }

    // Checks that the symbols took the bytes of the tile and no more, except for its closing bits.
    mtd finish() fail
    {
        // The decision holds 15 bits that no symbol took yet.
        let position = cast(u64, cast(s64, .offset * 8) - .ready - 15)
        if position >= .bytes.count * 8
        {
            fail InvalidFormatError{"AV1 tile is truncated"}
        }

        // A one follows the symbols, then zeros.
        let tail = cast(u32, .bytes[position / 8]) & (0xFF_u32 >> (position & 7))
        if tail != 0x80_u32 >> (position & 7)
        {
            fail InvalidFormatError{"AV1 tile does not end with its symbols"}
        }

        for index in position / 8 + 1 until .bytes.count
        {
            if .bytes[index]
            {
                fail InvalidFormatError{"AV1 tile does not end with its symbols"}
            }
        }
    }
}

func startSymbolReader(bytes: [..] const u8, freezes: bool)->SymbolReader
{
    var reader = SymbolReader{bytes: bytes, window: 0x7FFFFFFFFFFFFFFF, ready: -15, freezes: freezes}
    reader.refill()
    return reader
}
