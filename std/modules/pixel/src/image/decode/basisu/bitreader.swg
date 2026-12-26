#global #[Swag.StrictSafety]

//! Format: Basis Universal bit streams.
//! Supported: The least-significant-bit-first reader and the canonical Huffman tables of BasisLZ.
//! Role: This file reads the variable-length codes shared by the ETC1S codebooks and slices.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder bit stream, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Rewrote the reader with a 64-bit window and a canonical slow path for long codes.
// @NOTICE: /THIRDPARTY.md#basis-universal

#global namespace Basisu

using Core, Core.Errors

// Longest code a table carries, and the code-length code count of a table header.
const MaxCodeLength       = 16_u32
const CodeLengthCodeCount = 21_u32
const FastLookupBits      = 14_u32
const MaxSymbolsLog2      = 14_u32

// Code-length codes are stored by decreasing expected frequency.
const CodeLengthOrder: [21] u8 = [17, 18, 19, 20, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15, 16]

// Bits are consumed from the least significant end of each byte. Reads past the end see zeros,
// as the reference transcoder does; `overran` tells a caller whether a code needed them.
struct BitReader
{
    source: [..] const u8
    offset: u64
    window: u64
    bits:   u32
}

impl BitReader
{
    #[Swag.Inline]
    mtd refill()
    {
        // Away from the end, one word fills the window with every whole byte it can take. The
        // bits it brings past `.bits` are the next stream bits, which the next refill ORs again.
        if .offset + 8 <= .source.count
        {
            let word  = Slice.loadAt!{u64}(.source, .offset)
            let bytes = (63 - .bits) / 8
            .window |= (Core.BIG_ENDIAN ? Swag.byteSwap(word) : word) << .bits
            .offset += bytes
            .bits   += bytes * 8
            return
        }

        while .bits <= 56
        {
            let value = .offset < .source.count ? cast(u64, .source[.offset]) : 0
            .window |= value << .bits
            .offset += 1
            .bits   += 8
        }
    }

    #[Swag.Inline]
    mtd peek(count: u32)->u32
    {
        if .bits < count
        {
            .refill()
        }

        return cast(u32, .window & ((1_u64 << count) - 1))
    }

    #[Swag.Inline]
    mtd skip(count: u32)
    {
        .window >>= count
        .bits   -= count
    }

    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        let result = .peek(count)
        .skip(count)
        return result
    }

    // Reads the chunked variable-length integer of the slice streams.
    mtd readVlc(chunkBits: u32)->u32 fail
    {
        let chunkSize = 1_u32 << chunkBits
        var result, shift: u32
        while true
        {
            let chunk = .read(chunkBits + 1)
            result |= (chunk & (chunkSize - 1)) << shift
            shift  += chunkBits
            if not (chunk & chunkSize)
            {
                break
            }

            if shift >= 32
            {
                fail InvalidFormatError{"BasisLZ variable-length integer is too long"}
            }
        }

        return result
    }

    // True when the codes read so far needed bits past the end of the stream.
    mtd overran()->bool => .offset * 8 - .bits > .source.count * 8

    #[Swag.Inline]
    mtd decode(table: HuffmanTable)->u32 fail
    {
        let fast = table.lookup[.peek(MaxCodeLength) & (table.lookupSize - 1)]
        if fast
        {
            .skip(fast >> 16)
            return fast & 0xFFFF
        }

        return try .decodeLong(table)
    }

    // Codes longer than the fast table are canonical: the first stream bit is the most significant.
    mtd decodeLong(table: HuffmanTable)->u32 fail
    {
        let pending = .peek(MaxCodeLength)
        var code, first, index: u32
        for length in 1 to MaxCodeLength
        {
            code |= (pending >> (length - 1)) & 1
            let count = cast(u32, table.counts[length])
            if code - first < count
            {
                .skip(length)
                return cast(u32, table.sorted[index + code - first])
            }

            index += count
            first = (first + count) << 1
            code  <<= 1
        }

        fail InvalidFormatError{"BasisLZ Huffman code is invalid"}
    }

    // Reads a table header: code lengths, themselves Huffman coded with run-length codes.
    mtd readTable()->HuffmanTable fail
    {
        let symbolCount = .read(MaxSymbolsLog2)
        if not symbolCount
        {
            return {}
        }

        let lengthCodeCount = .read(5)
        if lengthCodeCount < 1 or lengthCodeCount > CodeLengthCodeCount
        {
            fail InvalidFormatError{"BasisLZ Huffman table header is invalid"}
        }

        var lengthCodeSizes: [21] u8
        for i in lengthCodeCount
        {
            lengthCodeSizes[CodeLengthOrder[i]] = cast(u8, .read(3))
        }

        let lengthTable = try HuffmanTable.build(lengthCodeSizes[0 until CodeLengthCodeCount])
        if lengthTable.isEmpty()
        {
            fail InvalidFormatError{"BasisLZ Huffman table header is empty"}
        }

        var sizes: Array!{u8}
        sizes.resize(symbolCount)
        var cursor: u32
        while cursor < symbolCount
        {
            let code = try .decode(lengthTable)
            switch code
            {
            case 17:
                cursor += .read(3) + 3

            case 18:
                cursor += .read(7) + 11

            case 19, 20:
                let repeat = code == 19 ? .read(2) + 3 : .read(7) + 7
                if not cursor or not sizes[cursor - 1] or repeat > symbolCount - cursor
                {
                    fail InvalidFormatError{"BasisLZ Huffman code length repeat is invalid"}
                }

                let previous = sizes[cursor - 1]
                for repeat
                {
                    sizes[cursor] = previous
                    cursor        += 1
                }

            default:
                sizes[cursor] = cast(u8, code)
                cursor        += 1
            }
        }

        if cursor != symbolCount or .overran()
        {
            fail InvalidFormatError{"BasisLZ Huffman code lengths are invalid"}
        }

        return try HuffmanTable.build(sizes.toSlice())
    }
}

// A canonical prefix code. Codes up to `FastLookupBits` resolve in one lookup of the
// bit-reversed code; longer codes walk the canonical counts.
struct HuffmanTable
{
    symbolCount: u32
    lookup:      Array!{u32}
    lookupSize:  u32     // Covers the longest code, up to `FastLookupBits`.
    counts:      [17] u16
    sorted:      Array!{u16}
}

impl HuffmanTable
{
    mtd isEmpty()->bool => .symbolCount == 0

    func build(sizes: [..] const u8)->HuffmanTable fail
    {
        var result: #returntype
        result.symbolCount = cast(u32, sizes.count)

        var used, longest: u32
        for size in sizes where size
        {
            if size > MaxCodeLength
            {
                fail InvalidFormatError{"BasisLZ Huffman code is too long"}
            }

            result.counts[size] += 1
            used    += 1
            longest = Math.max(longest, cast(u32, size))
        }

        // A complete code fills the code space exactly; a lone symbol is the one exception.
        var space: u32
        for length in 1 to MaxCodeLength
        {
            space += cast(u32, result.counts[length]) << (MaxCodeLength - length)
        }

        if used == 0 or (space != 1 << MaxCodeLength and used != 1)
        {
            fail InvalidFormatError{"BasisLZ Huffman code lengths do not form a prefix code"}
        }

        var nextCode, offsets: [17] u32
        var code, offset:      u32
        for length in 1 to MaxCodeLength
        {
            nextCode[length] = code
            offsets[length]  = offset
            code             = (code + result.counts[length]) << 1
            offset           += result.counts[length]
        }

        result.sorted.resize(used)
        result.lookupSize = 1 << Math.min(longest, FastLookupBits)
        result.lookup.resize(result.lookupSize)
        for symbol in sizes.count
        {
            let length = cast(u32, sizes[symbol])
            if not length
            {
                continue
            }

            result.sorted[offsets[length]] = cast(u16, symbol)
            offsets[length] += 1

            let canonical = nextCode[length]
            nextCode[length] += 1
            if length > FastLookupBits
            {
                continue
            }

            var reversed: u32
            for bit in length
            {
                reversed |= ((canonical >> bit) & 1) << (length - 1 - bit)
            }

            let entry = (length << 16) | cast(u32, symbol)
            while reversed < result.lookupSize
            {
                result.lookup[reversed] = entry
                reversed += 1 << length
            }
        }

        return result
    }
}
