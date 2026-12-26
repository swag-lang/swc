//! Format: Limited Error Raster Compression (LERC) decoder component.
//! Role: This file reads packed integers and Huffman codes.
//
#global #[Swag.StrictSafety]
#global namespace Lerc

using Core, Core.Errors

// Values of one tile, or lengths of one code table.
const MaxPackedValues = 1024

private const MaxSymbols  = 256
private const LookupBits  = 12
private const MaxCodeBits = 32

// Sequential access to the bytes of a blob.
struct Reader
{
    bytes: [..] const u8
    at:    u64
}

impl Reader
{
    mtd const remaining()->u64 => .bytes.count - .at

    mtd take(count: u64)->[..] const u8 fail
        where result from .bytes
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"LERC data ends too early"}
        }

        let result = .bytes[.at until .at + count]
        .at += count
        return result
    }

    #[Swag.Inline]
    mtd read!{T}()->T fail
    {
        let source = try .take(#sizeof(T))
        return Slice.loadAt!{T}(source, 0)
    }

    // Reads an array of packed integers, stored directly or as indexes into a sorted table.
    // Returns the number of values written to `output`.
    mtd readPacked(output: [..] u32, version: u32)->u64 fail
    {
        let header = try .read!{u8}()
        let bits   = cast(u32, header & 31)
        var count: u64
        switch header >> 6
        {
        case 0:  count = try .read!{u32}()
        case 1:  count = try .read!{u16}()
        case 2:  count = try .read!{u8}()
        default: fail InvalidFormatError{"LERC packed array has an invalid size"}
        }

        if count > output.count
        {
            fail InvalidFormatError{"LERC packed array is too long"}
        }

        const Indexed = 32
        if not (header & Indexed)
        {
            try .unpack(output[until count], bits, version)
            return count
        }

        // The table omits its first value, which is always zero.
        var table: [256] u32
        let entries = cast(u64, try .read!{u8}())
        if not bits or entries < 2
        {
            fail InvalidFormatError{"LERC value table is invalid"}
        }

        try .unpack(table[1 until entries], bits, version)
        let indexBits = 32 - Math.leadingZeros(cast(u32, entries - 1))
        try .unpack(output[until count], indexBits, version)
        for i in count
        {
            if output[i] >= entries
            {
                fail InvalidFormatError{"LERC value index is out of range"}
            }

            output[i] = table[output[i]]
        }

        return count
    }

    private mtd unpack(output: [..] u32, bits, version: u32) fail
    {
        if not bits
        {
            Slice.clear(output)
            return
        }

        let source = try .take((output.count * bits + 7) / 8)
        const FirstLowBitVersion = 3
        if version >= FirstLowBitVersion
        {
            unpackLowBits(source, output, bits)
        }
        else
        {
            unpackHighBits(source, output, bits)
        }
    }
}

// Values follow each other from the least significant bit of the first byte.
private func unpackLowBits(source: [..] const u8, output: [..] u32, bits: u32)
{
    let byteCount = source.count
    let count     = output.count
    let mask      = (1_u64 << bits) - 1
    var i         = 0_u64
    while i < count
    {
        let position = i * bits
        let offset   = position / 8
        if offset + 8 > byteCount
        {
            break
        }

        output[i] = cast(u32, (Math.readLittleEndian!{u64}(source, offset) >> (position & 7)) & mask)
        i         += 1
    }

    // The last values are too close to the end for a full word.
    while i < count
    {
        let position = i * bits
        var word     = 0_u64
        var shift    = 0_u32
        for offset in position / 8 until Math.min(byteCount, position / 8 + 5)
        {
            word  |= cast(u64, source[offset]) << shift
            shift += 8
        }

        output[i] = cast(u32, (word >> (position & 7)) & mask)
        i         += 1
    }
}

// Early versions fill little-endian words from their most significant bit. The last word keeps
// only the bytes that hold data.
private func unpackHighBits(source: [..] const u8, output: [..] u32, bits: u32)
{
    let byteCount = source.count
    var window    = 0_u64
    var filled    = 0_u32
    var offset    = 0_u64
    for ref value in output
    {
        while filled < bits
        {
            var word = 0_u32
            for index in Math.min(byteCount - offset, 4_u64)
            {
                word |= cast(u32, source[offset + index]) << cast(u32, index * 8)
            }

            if byteCount - offset < 4
            {
                word <<= cast(u32, 4 - (byteCount - offset)) * 8
            }

            offset = Math.min(offset + 4, byteCount)
            window |= cast(u64, word) << (32 - filled)
            filled += 32
        }

        deref value = cast(u32, window >> (64 - bits))
        window      <<= bits
        filled      -= bits
    }
}

// Codes stored in little-endian words, from their most significant bit.
private struct CodeStream
{
    #[Swag.View]
    source: [..] const u8
    words:  u64
    next:   u64     // Words already loaded. It passes `words` when the stream is too short.
    window: u64
    filled: u32
}

private impl CodeStream
{
    func create(reader: Reader)->CodeStream
        where result from reader.bytes
    {
        return {source: reader.bytes[reader.at to], words: reader.remaining() / 4}
    }

    // Keeps at least one whole code in the window. Missing words read as zero.
    #[Swag.Inline]
    mtd refill()
    {
        if .filled < MaxCodeBits
        {
            if .next < .words
            {
                .window |= cast(u64, Math.readLittleEndian!{u32}(.source, .next * 4)) << (32 - .filled)
            }

            .next   += 1
            .filled += 32
        }
    }

    #[Swag.Inline]
    mtd drop(count: u32)
    {
        .window <<= count
        .filled -= count
    }

    // Moves the reader past the words that hold at least one used bit.
    mtd const finish(reader: *Reader) fail
    {
        let used = .next - .filled / 32
        if used > .words
        {
            fail InvalidFormatError{"LERC codes end too early"}
        }

        reader.at += used * 4
    }
}

// Huffman code of at most 256 symbols.
struct Codebook
{
    lookup:      [1 << LookupBits] u16     // Length in the high byte and symbol in the low byte.
    longCodes:   [MaxSymbols] u32          // Codes longer than the lookup index.
    longLengths: [MaxSymbols] u8
    longSymbols: [MaxSymbols] u8
    longCount:   u64
}

impl Codebook
{
    mtd read(reader: *Reader, version: u32) fail
    {
        const FirstTableVersion = 2
        let tableVersion = try reader.read!{s32}()
        let size         = try reader.read!{s32}()
        let first        = try reader.read!{s32}()
        let end          = try reader.read!{s32}()
        if tableVersion < FirstTableVersion or
           size <= 0 or
           size > MaxSymbols or
           first < 0 or
           first >= size or
           end <= first or
           end - first > size
        {
            fail InvalidFormatError{"LERC code table is invalid"}
        }

        let count = cast(u64, end - first)
        var lengths: [MaxSymbols] u32
        if try reader.readPacked(lengths[until count], version) != count
        {
            fail InvalidFormatError{"LERC code table is incomplete"}
        }

        .longCount = 0
        for ref slot in .lookup
        {
            deref slot = 0
        }

        var stream = CodeStream.create(deref reader)
        for i in count where lengths[i]
        {
            // The range of used symbols can wrap around.
            let length = lengths[i]
            let symbol = cast(u32, (cast(u64, first) + i) % cast(u64, size))
            if length > MaxCodeBits
            {
                fail InvalidFormatError{"LERC code is too long"}
            }

            stream.refill()
            let code = cast(u32, stream.window >> (64 - length))
            stream.drop(length)
            if length > LookupBits
            {
                .longCodes[.longCount]   = code
                .longLengths[.longCount] = cast(u8, length)
                .longSymbols[.longCount] = cast(u8, symbol)
                .longCount += 1
                continue
            }

            let shift = LookupBits - length
            let entry = cast(u16, (length << 8) | symbol)
            for index in 1_u32 << shift
            {
                .lookup[(code << shift) | index] = entry
            }
        }

        try stream.finish(reader)
    }

    // Returns the length in the high byte and the symbol in the low byte.
    private mtd const findLong(window: u64)->u32 fail
    {
        for i in .longCount
        {
            let length = cast(u32, .longLengths[i])
            if window >> (64 - length) == .longCodes[i]
            {
                return (length << 8) | .longSymbols[i]
            }
        }

        fail InvalidFormatError{"LERC code is not in its table"}
    }

    // Fills `output` with symbols and moves the reader to the word that follows them.
    mtd const decode(reader: *Reader, output: [..] u8) fail
    {
        var stream = CodeStream.create(deref reader)
        for ref symbol in output
        {
            stream.refill()
            var entry = cast(u32, .lookup[stream.window >> (64 - LookupBits)])
            if not entry
            {
                entry = try .findLong(stream.window)
            }

            stream.drop(entry >> 8)
            deref symbol = cast(u8, entry & 0xFF)
        }

        try stream.finish(reader)
    }
}
