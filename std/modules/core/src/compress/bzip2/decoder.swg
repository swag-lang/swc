#global namespace Compress.Bzip2
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Core.Errors

private const BlockMagicHigh = 0x314159_u32
private const BlockMagicLow  = 0x265359_u32
private const EndMagicHigh   = 0x177245_u32
private const EndMagicLow    = 0x385090_u32
private const MaxCodeLength  = 20_u32
private const GroupSize      = 50_u32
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
    count:  u32
    minLen: u32
    maxLen: u32
}

private impl Table
{
    mtd build(lengths: [..] const u8, alphaSize: u32)
    {
        .count  = alphaSize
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
        if index < 0 or cast(u32, index) >= .count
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
        for _ in 8
        {
            value = (value & 0x8000_0000) != 0 ? (value << 1) ^ 0x04C1_1DB7 : value << 1
        }

        table[index] = value
    }

    return table
}

private const CrcTable = #run makeCrcTable()

// Moves the entry at `position` to the front of `list` and returns it.
#[Swag.Inline]
private func moveToFront(list: [..] u8, position: u32)->u8
{
    let value = list[position]
    for index in position
    {
        list[position - index] = list[position - index - 1]
    }

    list[0] = value
    return value
}

// The state of one block. The arrays keep their storage from one block to the next.
private struct Block
{
    capacity:  u32
    symbols:   [256] u8       // The bytes that occur, in increasing order.
    used:      u32            // Number of bytes that occur.
    selectors: Array!{u8}     // Table that codes each group of symbols.
    tables:    [6] Table
    counts:    [256] u32       // Occurrences of each byte.
    entries:   Array!{u32}     // Transformed bytes, then the successor of each one in the high bits.
    length:    u32
}

private impl Block
{
    // Decodes one block into `result` and verifies its checksum.
    mtd decode(reader: *BitReader, result: *Array!{u8}, limit: u64)->u32 fail
    {
        let storedCrc = try reader.read(16) << 16 | try reader.read(16)
        if try reader.read(1)
        {
            fail UnsupportedFormatError{"bzip2 randomised blocks are not supported"}
        }

        let start = try reader.read(24)
        try .readSymbols(reader)
        let groups = try reader.read(3)
        if groups < 2 or groups > 6
        {
            fail InvalidFormatError{"bzip2 block has an invalid number of Huffman tables"}
        }

        try .readSelectors(reader, groups)
        for group in groups
        {
            try .readTable(reader, ref .tables[group])
        }

        try .readEntries(reader)
        if start >= .length and .length
        {
            fail InvalidFormatError{"bzip2 block has an invalid starting position"}
        }

        .linkEntries()
        if try .expandRuns(start, result, limit) != storedCrc
        {
            fail InvalidFormatError{"bzip2 block checksum does not match"}
        }

        return storedCrc
    }

    // Reads the bytes that occur in the block, as a two-level bitmap.
    mtd readSymbols(reader: *BitReader) fail
    {
        .used = 0
        let rows = try reader.read(16)
        for high in 16 where rows & (0x8000_u32 >> high)
        {
            let bits = try reader.read(16)
            for low in 16 where bits & (0x8000_u32 >> low)
            {
                .symbols[.used] = cast(u8, high * 16 + low)
                .used += 1
            }
        }

        if not .used
        {
            fail InvalidFormatError{"bzip2 block uses no symbol"}
        }
    }

    // Reads the table of each group, as unary move-to-front indexes.
    mtd readSelectors(reader: *BitReader, groups: u32) fail
    {
        let count = try reader.read(15)
        if not count
        {
            fail InvalidFormatError{"bzip2 block has no selector"}
        }

        .selectors.resize(count)
        var order: [6] u8 = [0, 1, 2, 3, 4, 5]
        for index in count
        {
            var position = 0_u32
            while try reader.read(1)
            {
                position += 1
                if position >= groups
                {
                    fail InvalidFormatError{"bzip2 block has an invalid selector"}
                }
            }

            .selectors[index] = moveToFront(order, position)
        }
    }

    // Reads code lengths, each as steps of one from the length before it.
    mtd readTable(reader: *BitReader, table: *Table) fail
    {
        let count   = .used + 2
        var lengths: [258] u8
        var current = try reader.read(5)
        for symbol in count
        {
            for
            {
                if not current or current > MaxCodeLength
                {
                    fail InvalidFormatError{"bzip2 block has an invalid code length"}
                }

                if not try reader.read(1)
                {
                    break
                }

                current = try reader.read(1) ? current - 1 : current + 1
            }

            lengths[symbol] = cast(u8, current)
        }

        table.build(lengths, count)
    }

    // Turns symbols into bytes: run lengths in bijective base two, and move-to-front indexes.
    mtd readEntries(reader: *BitReader) fail
    {
        var recent: [256] u8 = .symbols
        Slice.clear(.counts)
        .entries.resize(.capacity)
        let endOfBlock = .used + 1
        var length     = 0_u32
        var run        = 0_u32
        var runWeight  = 1_u32
        for selector in .selectors
        {
            let table = ref .tables[selector]
            for _ in GroupSize
            {
                let symbol = try table.decode(reader)
                if symbol <= RunB
                {
                    if runWeight > .capacity
                    {
                        fail InvalidFormatError{"bzip2 block has a run that is too long"}
                    }

                    run       += (symbol == RunA ? 1 : 2) * runWeight
                    runWeight <<= 1
                    continue
                }

                if run
                {
                    if run > .capacity - length
                    {
                        fail InvalidFormatError{"bzip2 block is longer than its declared size"}
                    }

                    let byte = recent[0]
                    .counts[byte] += run
                    for _ in run
                    {
                        .entries[length] = byte
                        length += 1
                    }

                    run       = 0
                    runWeight = 1
                }

                if symbol == endOfBlock
                {
                    .length = length
                    return
                }

                if length >= .capacity
                {
                    fail InvalidFormatError{"bzip2 block is longer than its declared size"}
                }

                let byte = moveToFront(recent, symbol - 1)
                .counts[byte]    += 1
                .entries[length] = byte
                length           += 1
            }
        }

        fail InvalidFormatError{"bzip2 block runs out of selectors"}
    }

    // Prepares to undo the Burrows-Wheeler transform: chains each entry to the one that follows it.
    mtd linkEntries()
    {
        var starts: [256] u32
        var total = 0_u32
        for index in 256
        {
            starts[index] = total
            total         += .counts[index]
        }

        for index in .length
        {
            let byte = .entries[index] & 0xFF
            .entries[starts[byte]] |= index << 8
            starts[byte] += 1
        }
    }

    // Follows the chain from `start` and appends the bytes to `result`. Four equal bytes are
    // followed by a count of repeats. Returns the checksum of the appended bytes.
    mtd const expandRuns(start: u32, result: *Array!{u8}, limit: u64)->u32 fail
    {
        var crc      = 0xFFFF_FFFF_u32
        var previous = 0x100_u32
        var repeat   = 0_u32
        var position = .length ? .entries[start] >> 8 : 0
        for _ in .length
        {
            let entry = .entries[position]
            let byte  = entry & 0xFF
            position = entry >> 8
            if repeat == 4
            {
                if result.count + byte > limit
                {
                    fail OverflowError{}
                }

                for _ in byte
                {
                    result.add(cast(u8, previous))
                    crc = (crc << 8) ^ CrcTable[(crc >> 24) ^ previous]
                }

                repeat   = 0
                previous = 0x100
                continue
            }

            repeat   = byte == previous ? repeat + 1 : 1
            previous = byte
            if result.count >= limit
            {
                fail OverflowError{}
            }

            result.add(cast(u8, byte))
            crc = (crc << 8) ^ CrcTable[(crc >> 24) ^ byte]
        }

        return ~crc
    }
}

// Decompresses the bzip2 streams in `buffer` into an owned array.
//
// Concatenated streams, as parallel compressors write them, decode as one. Bytes after the last
// stream are ignored. Block and stream checksums are verified; a mismatch or malformed block fails with
// [[Core.Errors.InvalidFormatError]]. Output beyond `maxOutputSize` fails with
// [[Core.Errors.OverflowError]], and randomised blocks, which no current compressor writes, with
// [[Core.Errors.UnsupportedFormatError]].
public func decompress(buffer: [..] const u8, maxOutputSize: u64)->Array!{u8} fail
{
    var result: #returntype
    var reader  = BitReader{data: buffer}
    var streams = 0_u32
    var block:  Block
    while not reader.atEnd()
    {
        if buffer.count - reader.at < 4 or not Slice.equals(buffer[reader.at until reader.at + 3], cast([..] const u8, "BZh"))
        {
            break
        }

        let level = buffer[reader.at + 3]
        if level < '1' or level > '9'
        {
            fail InvalidFormatError{"bzip2 stream has an invalid block size"}
        }

        reader.at      += 4
        streams        += 1
        block.capacity = cast(u32, level - '0') * 100000

        // The end of the stream holds the checksums of its blocks, folded in one value.
        var streamCrc = 0_u32
        for
        {
            let high = try reader.read(24)
            let low  = try reader.read(24)
            if high == BlockMagicHigh and low == BlockMagicLow
            {
                let blockCrc = try block.decode(ref reader, ref result, maxOutputSize)
                streamCrc = Math.rol(streamCrc, 1) ^ blockCrc
            }
            else if high == EndMagicHigh and low == EndMagicLow
            {
                if try reader.read(16) << 16 | try reader.read(16) != streamCrc
                {
                    fail InvalidFormatError{"bzip2 stream checksum does not match"}
                }

                reader.align()
                break
            }
            else
            {
                fail InvalidFormatError{"bzip2 stream has an invalid block marker"}
            }
        }
    }

    if not streams
    {
        fail InvalidFormatError{"data is not a bzip2 stream"}
    }

    return result
}
