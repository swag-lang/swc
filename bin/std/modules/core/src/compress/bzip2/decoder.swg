#global namespace Compress.Bzip2

using Core.Errors

private const BlockMagicHigh = 0x314159_u32
private const BlockMagicLow  = 0x265359_u32
private const EndMagicHigh   = 0x177245_u32
private const EndMagicLow    = 0x385090_u32
private const MaxCodeLength  = 20_u32
private const GroupSize      = 50_u32
private const MaxSelectors   = 32768_u32
private const RunA           = 0_u32
private const RunB           = 1_u32

// Reads bits most significant first, as bzip2 stores them.
private struct BitReader
{
    data:  [..] const u8
    at:    u64
    cache: u64
    count: u32
}

private impl BitReader
{
    mtd read(bits: u32)->u32 fail
    {
        while .count < bits
        {
            if .at >= .data.count
            {
                fail InvalidFormatError{"bzip2 stream ends inside a block"}
            }

            .cache = ((.cache << 8) | cast(u64, .data[.at])) & 0xFFFF_FFFF_FFFF
            .at    += 1
            .count += 8
        }

        let value = cast(u32, (.cache >> (.count - bits)) & ((1_u64 << bits) - 1))
        .count -= bits
        return value
    }

    // Drops the bits left in the current byte.
    mtd align()
    {
        .count -= .count % 8
    }

    // Returns whether every byte has been consumed.
    mtd const atEnd()->bool => .at >= .data.count and .count < 8
}

// One canonical Huffman table, in the form the reference decoder builds.
private struct Table
{
    limit:  [23] s32
    base:   [23] s32
    perm:   [258] u16
    minLen: u32
    maxLen: u32
}

private impl Table
{
    mtd build(lengths: [..] const u8, alphaSize: u32) fail
    {
        .minLen = 32
        .maxLen = 0
        for symbol in alphaSize
        {
            .minLen = Math.min(.minLen, cast(u32, lengths[symbol]))
            .maxLen = Math.max(.maxLen, cast(u32, lengths[symbol]))
        }

        var used = 0_u32
        for length in .minLen to .maxLen
        {
            for symbol in alphaSize where cast(u32, lengths[symbol]) == length
            {
                .perm[used] = cast(u16, symbol)
                used        += 1
            }
        }

        for index in 23
        {
            .base[index]  = 0
            .limit[index] = 0
        }

        for symbol in alphaSize
        {
            .base[cast(u32, lengths[symbol]) + 1] += 1
        }

        for index in 1 until 23
        {
            .base[index] += .base[index - 1]
        }

        var vector = 0_s32
        for length in .minLen to .maxLen
        {
            vector         += .base[length + 1] - .base[length]
            .limit[length] = vector - 1
            vector         <<= 1
        }

        for length in .minLen + 1 to .maxLen
        {
            .base[length] = ((.limit[length - 1] + 1) << 1) - .base[length]
        }
    }

    mtd decode(reader: *BitReader)->u32 fail
    {
        var length = .minLen
        var vector = cast(s32, try reader.read(length))
        while vector > .limit[length]
        {
            length += 1
            if length > MaxCodeLength
            {
                fail InvalidFormatError{"bzip2 block has an invalid Huffman code"}
            }

            vector = (vector << 1) | cast(s32, try reader.read(1))
        }

        let index = vector - .base[length]
        if index < 0 or index >= 258
        {
            fail InvalidFormatError{"bzip2 block has an invalid Huffman code"}
        }

        return cast(u32, .perm[index])
    }
}

private func makeCrcTable()->[256] u32
{
    var table: [256] u32
    for index in 256
    {
        var value = cast(u32, index) << 24
        for 8
        {
            value = (value & 0x8000_0000) != 0 ? (value << 1) ^ 0x04C1_1DB7 : value << 1
        }

        table[index] = value
    }

    return table
}

private const CrcTable = #run makeCrcTable()

// Decodes one block into `result` and returns its checksum, checking it against the stored one.
private func decodeBlock(reader: *BitReader, blockMax: u32, result: *Array!{u8}, limit: u64) fail
{
    let storedCrc = try reader.read(16) << 16 | try reader.read(16)
    if try reader.read(1) != 0
    {
        fail UnsupportedFormatError{"bzip2 randomised blocks are not supported"}
    }

    let origPtr = try reader.read(24)

    // The symbols that occur in the block, as a two-level bitmap.
    var seqToUnseq: [256] u8
    var inUse  = 0_u32
    let used16 = try reader.read(16)
    for high in 16
    {
        if (used16 & (0x8000_u32 >> high)) == 0
        {
            continue
        }

        let bits = try reader.read(16)
        for low in 16 where (bits & (0x8000_u32 >> low)) != 0
        {
            seqToUnseq[inUse] = cast(u8, high * 16 + low)
            inUse += 1
        }
    }

    if inUse == 0
    {
        fail InvalidFormatError{"bzip2 block uses no symbol"}
    }

    let alphaSize = inUse + 2
    let groups    = try reader.read(3)
    if groups < 2 or groups > 6
    {
        fail InvalidFormatError{"bzip2 block has an invalid number of Huffman tables"}
    }

    let selectorCount = try reader.read(15)
    if selectorCount < 1
    {
        fail InvalidFormatError{"bzip2 block has no selector"}
    }

    var selectors: Array!{u8}
    selectors.resize(selectorCount)
    var order: [6] u8 = [0, 1, 2, 3, 4, 5]
    for index in selectorCount
    {
        var position = 0_u32
        while try reader.read(1) != 0
        {
            position += 1
            if position >= groups
            {
                fail InvalidFormatError{"bzip2 block has an invalid selector"}
            }
        }

        let value = order[position]
        while position > 0
        {
            order[position] = order[position - 1]
            position        -= 1
        }

        order[0]         = value
        selectors[index] = value
    }

    var tables: [6] Table
    for group in groups
    {
        var lengths: [258] u8
        var current = try reader.read(5)
        for symbol in alphaSize
        {
            while true
            {
                if current < 1 or current > MaxCodeLength
                {
                    fail InvalidFormatError{"bzip2 block has an invalid code length"}
                }

                if try reader.read(1) == 0
                {
                    break
                }

                if try reader.read(1) == 0
                {
                    current += 1
                }
                else
                {
                    current -= 1
                }
            }

            lengths[symbol] = cast(u8, current)
        }

        try tables[group].build(lengths, alphaSize)
    }

    // Symbols to bytes: run lengths in bijective base two, and move-to-front indexes.
    var tt: Array!{u32}
    tt.resize(blockMax)
    var counts: [256] u32
    var mtf:    [256] u8
    for index in inUse
    {
        mtf[index] = cast(u8, index)
    }

    let endOfBlock   = inUse + 1
    var length       = 0_u32
    var nextSelector = 0_u32
    var remaining    = 0_u32
    var chosen       = 0_u32
    var run          = 0_u32
    var runWeight    = 1_u32
    while true
    {
        if remaining == 0
        {
            if nextSelector >= selectorCount
            {
                fail InvalidFormatError{"bzip2 block runs out of selectors"}
            }

            chosen       = cast(u32, selectors[nextSelector])
            nextSelector += 1
            remaining    = GroupSize
        }

        remaining -= 1
        let symbol = try tables[chosen].decode(reader)
        if symbol == RunA or symbol == RunB
        {
            if runWeight > blockMax
            {
                fail InvalidFormatError{"bzip2 block has a run that is too long"}
            }

            run       += (symbol == RunA ? 1 : 2) * runWeight
            runWeight <<= 1
            continue
        }

        if runWeight > 1
        {
            if run > blockMax - length
            {
                fail InvalidFormatError{"bzip2 block is longer than its declared size"}
            }

            let byte = seqToUnseq[mtf[0]]
            counts[byte] += run
            for run
            {
                tt[length] = cast(u32, byte)
                length     += 1
            }

            run       = 0
            runWeight = 1
        }

        if symbol == endOfBlock
        {
            break
        }

        if length >= blockMax
        {
            fail InvalidFormatError{"bzip2 block is longer than its declared size"}
        }

        let position = symbol - 1
        let value    = mtf[position]
        var shift    = position
        while shift > 0
        {
            mtf[shift] = mtf[shift - 1]
            shift      -= 1
        }

        mtf[0] = value
        let byte = seqToUnseq[value]
        counts[byte] += 1
        tt[length]   = cast(u32, byte)
        length       += 1
    }

    if origPtr >= length and length > 0
    {
        fail InvalidFormatError{"bzip2 block has an invalid starting position"}
    }

    // The Burrows-Wheeler transform is undone through a chain of successors kept in the high bits.
    var starts: [256] u32
    var total = 0_u32
    for index in 256
    {
        starts[index] = total
        total         += counts[index]
    }

    for index in length
    {
        let byte = tt[index] & 0xFF
        tt[starts[byte]] |= cast(u32, index) << 8
        starts[byte]     += 1
    }

    // Runs of four equal bytes are followed by a count of repeats.
    var crc      = 0xFFFF_FFFF_u32
    var previous = 0x100_u32
    var repeat   = 0_u32
    var position = length > 0 ? tt[origPtr] >> 8 : 0
    for length
    {
        let entry = tt[position]
        position = entry >> 8
        let byte = entry & 0xFF
        if repeat == 4
        {
            if result.count + byte > limit
            {
                fail OverflowError{}
            }

            for byte
            {
                result.add(cast(u8, previous))
                crc = (crc << 8) ^ CrcTable[(crc >> 24) ^ previous]
            }

            repeat   = 0
            previous = 0x100
            continue
        }

        if byte == previous
        {
            repeat += 1
        }
        else
        {
            repeat   = 1
            previous = byte
        }

        if result.count >= limit
        {
            fail OverflowError{}
        }

        result.add(cast(u8, byte))
        crc = (crc << 8) ^ CrcTable[(crc >> 24) ^ byte]
    }

    if ~crc != storedCrc
    {
        fail InvalidFormatError{"bzip2 block checksum does not match"}
    }
}

// Decompresses the bzip2 streams in `buffer` into an owned array.
//
// Concatenated streams, as parallel compressors write them, decode as one. Bytes after the last
// stream are ignored. Block checksums are verified; a mismatch or malformed block fails with
// [[Core.Errors.InvalidFormatError]]. Output beyond `maxOutputSize` fails with
// [[Core.Errors.OverflowError]], and randomised blocks, which no current compressor writes, with
// [[Core.Errors.UnsupportedFormatError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    var reader  = BitReader{data: buffer}
    var streams = 0_u32
    while not reader.atEnd()
    {
        if buffer.count - reader.at < 4 or
           buffer[reader.at] != 'B' or
           buffer[reader.at + 1] != 'Z' or
           buffer[reader.at + 2] != 'h'
        {
            if streams == 0
            {
                fail InvalidFormatError{"data is not a bzip2 stream"}
            }

            break
        }

        let level = cast(u32, buffer[reader.at + 3]) - '0'
        if level < 1 or level > 9
        {
            fail InvalidFormatError{"bzip2 stream has an invalid block size"}
        }

        reader.at += 4
        streams   += 1
        while true
        {
            let high = try reader.read(24)
            let low  = try reader.read(24)
            if high == BlockMagicHigh and low == BlockMagicLow
            {
                try decodeBlock(ref reader, level * 100000, ref result, maxOutputSize)
            }
            else if high == EndMagicHigh and low == EndMagicLow
            {
                discard try reader.read(16)
                discard try reader.read(16)
                reader.align()
                break
            }
            else
            {
                fail InvalidFormatError{"bzip2 stream has an invalid block marker"}
            }
        }
    }

    return result
}
