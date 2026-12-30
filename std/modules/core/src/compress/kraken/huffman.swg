#global internal
#global namespace Compress.Kraken
#global #[Swag.StrictSafety]

using Core.Errors

private struct Code
{
    value: u8
    width: u8
}

private struct Alphabet
{
    codes: [256] Code
    count: u64
}

private impl Alphabet
{
    mtd add(value, width: u64) fail
    {
        if value >= 256 or .count >= 256 or not width or width > 11
        {
            fail InvalidFormatError{"invalid Kraken Huffman symbol"}
        }

        .codes[.count] = {cast(u8, value), cast(u8, width)}
        .count         += 1
    }

    mtd sparse(bits: *Bits) fail
    {
        let count = try bits.read(8)
        let width = count == 1 ? 0_u64 : try bits.read(3)
        if not count or width > 4
        {
            fail InvalidFormatError{"invalid sparse Kraken alphabet"}
        }

        var seen: [256] bool
        for _ in count
        {
            let value = try bits.read(8)
            if seen[value]
            {
                fail InvalidFormatError{"duplicate Kraken Huffman symbol"}
            }

            seen[value] = true
            try .add(value, (try bits.read(width)) + 1)
        }
    }

    // Lengths use a two-pass Rice code. All unary prefixes, including
    // those for the holes in the alphabet, precede the fixed-width tails.
    mtd rice(bits: *Bits) fail
    {
        let width = try bits.read(2)
        let count = (try bits.read(8)) + 1
        let gaps  = count == 256 ? 0_u64 : try bits.bounded(2 * Math.min(count, 257 - count))
        var lengths: [512] u64
        for i in count + gaps
        {
            lengths[i] = try bits.zeros(31)
        }

        var average = 30_s64
        for i in count
        {
            let folded = cast(s64, (lengths[i] << width) | (try bits.read(width)))
            let delta  = folded & 1 ? -(folded / 2) - 1 : folded / 2
            let length = 1 + (average >> 2) + delta
            if length < 1 or length > 11
            {
                fail InvalidFormatError{"invalid Kraken Huffman code length"}
            }

            lengths[i] = cast(u64, length)
            average    += delta
        }

        var value = 0_u64
        for i in gaps
        {
            let exponent = lengths[count + i]
            if exponent > 8
            {
                fail InvalidFormatError{"invalid Kraken Huffman range"}
            }

            if (gaps - i) & 1
            {
                value += (try bits.leadingOne(exponent + 1)) - 1
            }
            else
            {
                let run = try bits.leadingOne(exponent)
                if run >= count - .count
                {
                    fail InvalidFormatError{"invalid Kraken Huffman range length"}
                }

                for _ in run
                {
                    try .add(value, lengths[.count])
                    value += 1
                }
            }
        }

        while .count < count
        {
            try .add(value, lengths[.count])
            value += 1
        }
    }

    mtd const build(table: [..] Code) fail
    {
        var next = 0_u64
        for i in 11
        {
            let width = i + 1
            let span  = 2048_u64 >> width
            for symbol in .codes[until .count] where symbol.width == width
            {
                if next + span > 2048
                {
                    fail InvalidFormatError{"oversubscribed Kraken alphabet"}
                }

                // The encoded bits within each byte run from low to high.
                var slot = cast(u64, Math.reverse(cast(u16, next)) >> 5)
                for _ in span
                {
                    table[slot] = symbol
                    slot        += 1_u64 << width
                }

                next += span
            }
        }

        if next != 2048
        {
            fail InvalidFormatError{"incomplete Kraken alphabet"}
        }
    }
}

func decodeHuffman(output: [..] u8, data: [..] const u8, split: bool) fail
{
    var bits = Bits{bytes: data}
    var alphabet: Alphabet
    switch try bits.read(2)
    {
    case 0:  try alphabet.sparse(ref bits)
    case 2:  try alphabet.rice(ref bits)
    default: fail UnsupportedFormatError{"unsupported Kraken Huffman alphabet"}
    }

    if alphabet.count == 1
    {
        for ref value in output
        {
            deref value = alphabet.codes[0].value
        }

        return
    }

    var table: [2048] Code
    try alphabet.build(table)
    let bytes = data[bits.consumed() to]
    if split
    {
        if bytes.count < 3
        {
            fail InvalidFormatError{"truncated Kraken Huffman split"}
        }

        let middle = 3 + cast(u64, Math.readLittleEndian!{u16}(bytes, 0)) + (cast(u64, bytes[2]) << 16)
        if middle > bytes.count
        {
            fail InvalidFormatError{"invalid Kraken Huffman split"}
        }

        let half = (output.count + 1) / 2
        try decodeLanes(table, output[until half], bytes[3 until middle])
        try decodeLanes(table, output[half to], bytes[middle to])
    }
    else
    {
        try decodeLanes(table, output, bytes)
    }
}

// Three intertwined symbol streams. The first is independent and the
// other two meet in the middle, each ending at the next byte boundary.
private func decodeLanes(table: [..] const Code, output: [..] u8, bytes: [..] const u8) fail
{
    if bytes.count < 2
    {
        fail InvalidFormatError{"missing Kraken Huffman lane lengths"}
    }

    let middle = 2 + cast(u64, Math.readLittleEndian!{u16}(bytes, 0))
    if middle > bytes.count
    {
        fail InvalidFormatError{"invalid Kraken Huffman lane length"}
    }

    let spans = [bytes[2 until middle], bytes[middle to], bytes[middle to]]
    var positions: [3] u64
    for ref value, index in output
    {
        let lane   = index % 3
        let data   = spans[lane]
        let bit    = positions[lane]
        let start  = bit >> 3
        var window = 0_u64
        for i in 3_u32 where start + i < data.count
        {
            let offset = start + i
            let byte   = data[lane == 1 ? data.count - 1 - offset : offset]
            window |= cast(u64, byte) << (8 * i)
        }

        let code = table[(window >> (bit & 7)) & 2047]
        positions[lane] += code.width
        deref value     = code.value
    }

    if (positions[0] + 7) / 8 != middle - 2 or
       (positions[1] + 7) / 8 + (positions[2] + 7) / 8 != bytes.count - middle
    {
        fail InvalidFormatError{"incorrect Kraken Huffman lane lengths"}
    }
}
