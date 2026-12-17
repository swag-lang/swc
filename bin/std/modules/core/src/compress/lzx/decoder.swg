#global namespace Compress.Lzx

using Core.Errors

private const MaxCodeBits    = 16_u32
private const PretreeSize    = 20_u32
private const AlignedSize    = 8_u32
private const LengthSize     = 249_u32
private const MinMatch       = 2_u64
private const FrameLimit     = 1_u64 << 20
private const Verbatim       = 1_u32
private const Aligned        = 2_u32
private const Uncompressed   = 3_u32

// Reads bits most significant first from a stream of little-endian 16-bit words.
private struct Bits
{
    data: [..] const u8
    at:   u64
}

private impl Bits
{
    mtd const word(index: u64)->u64
    {
        let first = index * 2
        if first + 1 < .data.count
        {
            return cast(u64, .data[first]) | (cast(u64, .data[first + 1]) << 8)
        }

        if first < .data.count
        {
            return cast(u64, .data[first])
        }

        return 0
    }

    // The next `count` bits (1 to 16) without consuming them; bits past the end read as zero.
    mtd const peek(count: u32)->u32
    {
        let index = .at / 16
        let value = (.word(index) << 16) | .word(index + 1)
        return cast(u32, ((value << (.at % 16)) & 0xFFFF_FFFF) >> (32 - count))
    }

    mtd read(count: u32)->u32 fail
    {
        if count == 0
        {
            return 0
        }

        let value = .peek(count)
        .at += count
        if .at > cast(u64, .data.count) * 8 + 16
        {
            fail InvalidFormatError{"LZX data ends early"}
        }

        return value
    }

    // Skips to the next 16-bit boundary, a whole word when already on one, as LZX does.
    mtd align()
    {
        .at += 16 - (.at % 16)
    }
}

// A canonical Huffman code as a table indexed by the next 16 bits: symbol in the high half, length in the low.
private struct Code
{
    table: Array!{u32}
}

private impl Code
{
    mtd build(lengths: [..] const u8) fail
    {
        .table.resize(1 << MaxCodeBits)
        for index in .table.count
        {
            .table[index] = 0
        }

        var next = 0_u32
        for length in 1 to MaxCodeBits
        {
            for symbol in lengths.count where cast(u32, lengths[symbol]) == length
            {
                let span = 1_u32 << (MaxCodeBits - length)
                if next + span > (1_u32 << MaxCodeBits)
                {
                    fail InvalidFormatError{"LZX Huffman code is over-subscribed"}
                }

                for fill in span
                {
                    .table[next + fill] = (cast(u32, symbol) << 8) | length
                }

                next += span
            }
        }
    }

    mtd decode(bits: *Bits)->u32 fail
    {
        let entry = .table[bits.peek(MaxCodeBits)]
        let length = entry & 0xFF
        if length == 0
        {
            fail InvalidFormatError{"LZX data uses an undefined Huffman code"}
        }

        bits.at += length
        return entry >> 8
    }
}

// Decodes the frames of one LZX stream, such as the data blocks of a CAB folder.
//
// The window size is 2^`windowBits` bytes, 15 to 21. Every frame decodes to 32768 bytes except
// the last; the decoder keeps its block, code length and repeated offset state between frames.
public struct Decoder
{
    internal
    {
        windowBits:     u32
        mainSize:       u32
        slots:          u32
        mainLengths:    Array!{u8}
        lengthLengths:  Array!{u8}
        alignedLengths: Array!{u8}
        mainCode:       Code
        lengthCode:     Code
        alignedCode:    Code
        extraBits:      Array!{u8}
        positionBase:   Array!{u32}
        r0:             u32
        r1:             u32
        r2:             u32
        blockType:      u32
        blockRemaining: u64
        blockSize:      u64
        headerRead:     bool
        intelSize:      u32
        intelStarted:   bool
        intelPosition:  u32
        frames:         u32
    }
}

public impl Decoder
{
    // Starts a new stream with a window of 2^`windowBits` bytes.
    mtd reset(windowBits: u32) fail
    {
        if windowBits < 15 or windowBits > 21
        {
            fail UnsupportedFormatError{"LZX window size is not supported"}
        }

        .windowBits = windowBits
        var slots   = 30_u32
        if windowBits == 16
        {
            slots = 32
        }
        else if windowBits == 17
        {
            slots = 36
        }
        else if windowBits == 18
        {
            slots = 42
        }
        else if windowBits == 19
        {
            slots = 50
        }
        else if windowBits == 20
        {
            slots = 66
        }
        else if windowBits == 21
        {
            slots = 98
        }

        .slots    = slots
        .mainSize = 256 + slots * 8
        .mainLengths.resize(.mainSize)
        .lengthLengths.resize(LengthSize)
        .alignedLengths.resize(AlignedSize)
        for index in .mainLengths.count
        {
            .mainLengths[index] = 0
        }

        for index in .lengthLengths.count
        {
            .lengthLengths[index] = 0
        }

        .extraBits.resize(slots)
        .positionBase.resize(slots)
        var extra = 0_u32
        var base  = 0_u32
        for slot in slots
        {
            .extraBits[slot]    = cast(u8, extra)
            .positionBase[slot] = base
            base               += 1_u32 << extra
            if slot % 2 == 1
            {
                // Pairs of slots share their extra bit count; it grows after each pair but the first.
                if slot > 1 and extra < 17
                {
                    extra += 1
                }
            }
        }

        .r0             = 1
        .r1             = 1
        .r2             = 1
        .blockType      = 0
        .blockRemaining = 0
        .headerRead     = false
        .intelSize      = 0
        .intelStarted   = false
        .intelPosition  = 0
        .frames         = 0
    }

    // Reads `last - first` code lengths, stored as differences from the previous block's, through a small code.
    private mtd readLengths(bits: *Bits, lengths: *Array!{u8}, first, last: u64) fail
    {
        var pretree: Array!{u8}
        pretree.resize(PretreeSize)
        for index in PretreeSize
        {
            pretree[index] = cast(u8, try bits.read(4))
        }

        var code: Code
        try code.build(pretree.toSlice())
        var at = first
        while at < last
        {
            var symbol = try code.decode(bits)
            var count  = 1_u64
            var value  = 0_u32
            if symbol == 17
            {
                count = cast(u64, try bits.read(4)) + 4
            }
            else if symbol == 18
            {
                count = cast(u64, try bits.read(5)) + 20
            }
            else
            {
                if symbol == 19
                {
                    count  = cast(u64, try bits.read(1)) + 4
                    symbol = try code.decode(bits)
                }

                var delta = cast(s32, lengths[at]) - cast(s32, symbol)
                if delta < 0
                {
                    delta += 17
                }

                value = cast(u32, delta)
            }

            if count > last - at
            {
                fail InvalidFormatError{"LZX code lengths run past the tree"}
            }

            for count
            {
                lengths[at] = cast(u8, value)
                at += 1
            }
        }
    }

    // Decodes one frame of `frameSize` bytes from `packed`, appending it to `result`.
    //
    // `result` holds the earlier frames of the stream, which later matches may refer to.
    mtd decodeFrame(result: *Array!{u8}, packed: [..] const u8, frameSize: u64) fail
    {
        if .mainSize == 0 or frameSize > FrameLimit
        {
            fail BadParameterError{"LZX decoder is not started"}
        }

        var bits = Bits{data: packed}
        if not .headerRead
        {
            .headerRead = true
            if try bits.read(1)
            {
                let high = try bits.read(16)
                let low  = try bits.read(16)
                .intelSize = (high << 16) | low
            }
        }

        let start = result.count
        let end   = start + frameSize
        result.reserve(end)
        while result.count < end
        {
            if .blockRemaining == 0
            {
                // An odd-sized uncompressed block is padded to a whole word.
                if .blockType == Uncompressed and (.blockSize & 1) != 0
                {
                    bits.at += 8
                }

                .blockType = try bits.read(3)
                let high   = cast(u64, try bits.read(16))
                let low    = cast(u64, try bits.read(8))
                .blockSize      = (high << 8) | low
                .blockRemaining = .blockSize
                if .blockType == Aligned
                {
                    for index in AlignedSize
                    {
                        .alignedLengths[index] = cast(u8, try bits.read(3))
                    }

                    try .alignedCode.build(.alignedLengths.toSlice())
                }

                if .blockType == Verbatim or .blockType == Aligned
                {
                    try .readLengths(ref bits, ref .mainLengths, 0, 256)
                    try .readLengths(ref bits, ref .mainLengths, 256, .mainSize)
                    if .mainLengths[0xE8] != 0
                    {
                        .intelStarted = true
                    }

                    try .mainCode.build(.mainLengths.toSlice())
                    try .readLengths(ref bits, ref .lengthLengths, 0, LengthSize)
                    try .lengthCode.build(.lengthLengths.toSlice())
                }
                else if .blockType == Uncompressed
                {
                    .intelStarted = true
                    bits.align()
                    let at = bits.at / 8
                    if at + 12 > packed.count
                    {
                        fail InvalidFormatError{"LZX data ends early"}
                    }

                    .r0 = Math.make32(packed[at + 3], packed[at + 2], packed[at + 1], packed[at])
                    .r1 = Math.make32(packed[at + 7], packed[at + 6], packed[at + 5], packed[at + 4])
                    .r2 = Math.make32(packed[at + 11], packed[at + 10], packed[at + 9], packed[at + 8])
                    bits.at += 96
                }
                else
                {
                    fail InvalidFormatError{"LZX block type is invalid"}
                }

                continue
            }

            let run = Math.min(.blockRemaining, end - result.count)
            if .blockType == Uncompressed
            {
                let at = bits.at / 8
                if at + run > packed.count
                {
                    fail InvalidFormatError{"LZX data ends early"}
                }

                result.add(packed[at until at + run])
                bits.at += run * 8
                .blockRemaining -= run
                continue
            }

            var produced = 0_u64
            while produced < run
            {
                let element = try .mainCode.decode(ref bits)
                if element < 256
                {
                    result.add(cast(u8, element))
                    produced += 1
                    continue
                }

                let symbol = element - 256
                var length = cast(u64, symbol & 7)
                let slot   = symbol >> 3
                if length == 7
                {
                    length += cast(u64, try .lengthCode.decode(ref bits))
                }

                length += MinMatch
                var offset = 0_u32
                if slot == 0
                {
                    offset = .r0
                }
                else if slot == 1
                {
                    offset = .r1
                    .r1    = .r0
                    .r0    = offset
                }
                else if slot == 2
                {
                    offset = .r2
                    .r2    = .r0
                    .r0    = offset
                }
                else
                {
                    let extra = cast(u32, .extraBits[slot])
                    var more  = 0_u32
                    if .blockType == Aligned and extra >= 3
                    {
                        if extra > 3
                        {
                            more = (try bits.read(extra - 3)) << 3
                        }

                        more += try .alignedCode.decode(ref bits)
                    }
                    else
                    {
                        more = try bits.read(extra)
                    }

                    offset = .positionBase[slot] - 2 + more
                    .r2    = .r1
                    .r1    = .r0
                    .r0    = offset
                }

                if length > run - produced
                {
                    fail InvalidFormatError{"LZX match runs past its frame"}
                }

                let here = result.count
                if cast(u64, offset) > here or offset == 0 or offset > (1_u32 << .windowBits)
                {
                    fail InvalidFormatError{"LZX match offset is outside the window"}
                }

                for copy in length
                {
                    result.add(result[here - cast(u64, offset) + copy])
                }

                produced += length
            }

            .blockRemaining -= produced
        }

        if .intelStarted and .intelSize != 0 and .frames < 32768 and frameSize > 10
        {
            var position = .intelPosition
            var at       = start
            let limit    = end - 10
            while at < limit
            {
                let value = result[at]
                at += 1
                if value != 0xE8
                {
                    position += 1
                    continue
                }

                let absolute = cast(s32, Math.make32(result[at + 3], result[at + 2], result[at + 1], result[at]))
                if absolute >= -cast(s32, position) and absolute < cast(s32, .intelSize)
                {
                    let relative = absolute >= 0 ? absolute - cast(s32, position) : absolute + cast(s32, .intelSize)
                    let word     = cast(u32, relative)
                    result[at]     = cast(u8, word & 0xFF)
                    result[at + 1] = cast(u8, (word >> 8) & 0xFF)
                    result[at + 2] = cast(u8, (word >> 16) & 0xFF)
                    result[at + 3] = cast(u8, word >> 24)
                }

                at       += 4
                position += 5
            }
        }

        .intelPosition += cast(u32, frameSize)
        .frames        += 1
    }
}
