#global namespace Compress.Lzx

using Core.Errors

private const MaxCodeBits = 16_u32
private const PretreeSize = 20_u32
private const AlignedSize = 8_u32
private const LengthSize  = 249_u32
private const MinMatch    = 2_u64
private const FrameLimit  = 1_u64 << 20

// The kinds of blocks, as three bits of the block header store them.
private const Verbatim     = 1_u32
private const Aligned      = 2_u32
private const Uncompressed = 3_u32

// Number of position slots of each window size, from 2^15 to 2^21 bytes.
private const MinWindowBits       = 15_u32
private const WindowSlots: [7] u8 = [30, 32, 36, 42, 50, 66, 98]
private const MaxSlots            = 98_u32

// A match distance is the base of its slot plus as many extra bits as the slot has.
private struct SlotTable
{
    bases: [MaxSlots] u32
    extra: [MaxSlots] u8
}

private func makeSlotTable()->SlotTable
{
    var result: SlotTable
    var base = 0_u32
    for slot in MaxSlots
    {
        // Pairs of slots share their extra bit count, which grows after each pair but the first.
        let extra = slot < 2 ? 0_u32 : Math.min(cast(u32, slot) / 2 - 1, 17)
        result.extra[slot] = cast(u8, extra)
        result.bases[slot] = base
        base += 1_u32 << extra
    }

    return result
}

private const Slots = #run makeSlotTable()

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
        let entry  = .table[bits.peek(MaxCodeBits)]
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
        mainLengths:    Array!{u8}
        lengthLengths:  Array!{u8}
        alignedLengths: Array!{u8}
        mainCode:       Code
        lengthCode:     Code
        alignedCode:    Code
        r0:             u32
        r1:             u32
        r2:             u32
        blockType:      u32
        blockRemaining: u64
        padded:         bool     // An odd-sized uncompressed block still has a byte of padding to skip.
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
        where ends .lengthLengths
        where ends .mainLengths
        where ends .alignedLengths
    {
        if windowBits < MinWindowBits or windowBits - MinWindowBits >= WindowSlots.count
        {
            fail UnsupportedFormatError{"LZX window size is not supported"}
        }

        .windowBits = windowBits
        .mainSize   = 256 + WindowSlots[windowBits - MinWindowBits] * 8_u32

        // The first block states its code lengths as differences from zero.
        .mainLengths.clear()
        .mainLengths.resize(.mainSize)
        .lengthLengths.clear()
        .lengthLengths.resize(LengthSize)
        .alignedLengths.resize(AlignedSize)

        .r0             = 1
        .r1             = 1
        .r2             = 1
        .blockType      = 0
        .blockRemaining = 0
        .padded         = false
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

    // Reads the header of a block, with the codes or the repeated offsets that it starts with.
    private mtd readBlockHeader(bits: *Bits) fail
    {
        .blockType      = try bits.read(3)
        .blockRemaining = cast(u64, try bits.read(16)) << 8 | try bits.read(8)
        switch .blockType
        {
        case Verbatim, Aligned:
            if .blockType == Aligned
            {
                for index in AlignedSize
                {
                    .alignedLengths[index] = cast(u8, try bits.read(3))
                }

                try .alignedCode.build(.alignedLengths.toSlice())
            }

            try .readLengths(bits, ref .mainLengths, 0, 256)
            try .readLengths(bits, ref .mainLengths, 256, .mainSize)
            try .mainCode.build(.mainLengths.toSlice())
            try .readLengths(bits, ref .lengthLengths, 0, LengthSize)
            try .lengthCode.build(.lengthLengths.toSlice())
            .intelStarted = .intelStarted or .mainLengths[0xE8] != 0

        case Uncompressed:
            bits.align()
            let at = bits.at / 8
            if at + 12 > bits.data.count
            {
                fail InvalidFormatError{"LZX data ends early"}
            }

            let offsets = bits.data.buffer + at
            .r0           = Math.readLittleEndian!{u32}(offsets)
            .r1           = Math.readLittleEndian!{u32}(offsets + 4)
            .r2           = Math.readLittleEndian!{u32}(offsets + 8)
            .padded       = .blockRemaining & 1 != 0
            .intelStarted = true
            bits.at       += 12 * 8

        default:
            fail InvalidFormatError{"LZX block type is invalid"}
        }
    }

    // Skips the byte that pads an odd-sized uncompressed block to a whole word. It ends the frame
    // of its block, or starts the next one when the frame does not hold it.
    private mtd skipPadding(bits: *Bits)
    {
        if .padded and not .blockRemaining and bits.at < bits.data.count * 8
        {
            bits.at += 8
            .padded = false
        }
    }

    // Copies `count` bytes of an uncompressed block.
    private mtd const copyStored(bits: *Bits, result: *Array!{u8}, count: u64) fail
    {
        let at = bits.at / 8
        if at + count > bits.data.count
        {
            fail InvalidFormatError{"LZX data ends early"}
        }

        result.add(bits.data[at until at + count])
        bits.at += count * 8
    }

    // Reads the distance of a match in `slot`, and moves it to the front of the repeated offsets.
    #[Swag.Inline]
    private mtd readDistance(bits: *Bits, slot: u32)->u32 fail
    {
        var distance = .r0
        switch slot
        {
        case 0:
            return distance

        case 1:
            distance = .r1

        case 2:
            distance = .r2
            .r2      = .r0
            .r0      = distance
            return distance

        default:
            let extra = cast(u32, Slots.extra[slot])
            distance = Slots.bases[slot] - 2
            if .blockType == Aligned and extra >= 3
            {
                distance += (try bits.read(extra - 3)) << 3
                distance += try .alignedCode.decode(bits)
            }
            else
            {
                distance += try bits.read(extra)
            }

            .r2 = .r1
        }

        .r1 = .r0
        .r0 = distance
        return distance
    }

    // Decodes `count` bytes of a compressed block.
    private mtd decodeSymbols(bits: *Bits, result: *Array!{u8}, count: u64) fail
    {
        let end = result.count + count
        while result.count < end
        {
            let element = try .mainCode.decode(bits)
            if element < 256
            {
                result.add(cast(u8, element))
                continue
            }

            let symbol = element - 256
            var length = MinMatch + (symbol & 7)
            if (symbol & 7) == 7
            {
                length += try .lengthCode.decode(bits)
            }

            let distance = try .readDistance(bits, symbol >> 3)
            if length > end - result.count
            {
                fail InvalidFormatError{"LZX match runs past its frame"}
            }

            if not distance or distance > result.count or distance > (1_u32 << .windowBits)
            {
                fail InvalidFormatError{"LZX match offset is outside the window"}
            }

            // The caller has reserved the whole frame.
            copyLzMatch(result.storage() + result.count, distance, length)
            result.count += length
        }
    }

    // Undoes the conversion of relative x86 call targets to absolute ones in one frame.
    private mtd const translateCalls(frame: [..] u8)
    {
        var at = 0_u64
        while at < frame.count - 10
        {
            if frame[at] != 0xE8
            {
                at += 1
                continue
            }

            let operand  = frame.buffer + at + 1
            let position = cast(s32, .intelPosition) + cast(s32, at)
            let absolute = cast #bit (s32, Math.readLittleEndian!{u32}(operand))
            if absolute >= -position and absolute < cast(s32, .intelSize)
            {
                let relative = absolute >= 0 ? absolute - position : absolute + cast(s32, .intelSize)
                Math.writeLittleEndian!{u32}(operand, cast #bit (u32, relative))
            }

            at += 5
        }
    }

    // Decodes one frame of `frameSize` bytes from `packed`, appending it to `result`.
    //
    // `result` holds the earlier frames of the stream, which later matches may refer to.
    mtd decodeFrame(result: *Array!{u8}, packed: [..] const u8, frameSize: u64) fail
        where ends .alignedCode.table
        where ends .lengthCode.table
        where ends .mainCode.table
        where ends result
    {
        if not .mainSize or frameSize > FrameLimit
        {
            fail BadParameterError{"LZX decoder is not started"}
        }

        var bits = Bits{data: packed}
        if not .headerRead
        {
            .headerRead = true
            if try bits.read(1)
            {
                .intelSize = (try bits.read(16)) << 16 | try bits.read(16)
            }
        }

        let start = result.count
        let end   = start + frameSize
        result.reserve(end)
        while result.count < end
        {
            .skipPadding(ref bits)
            if not .blockRemaining
            {
                try .readBlockHeader(ref bits)
                continue
            }

            let run = Math.min(.blockRemaining, end - result.count)
            if .blockType == Uncompressed
            {
                try .copyStored(ref bits, result, run)
            }
            else
            {
                try .decodeSymbols(ref bits, result, run)
            }

            .blockRemaining -= run
        }

        .skipPadding(ref bits)

        // Only the first 32768 frames store absolute targets.
        if .intelStarted and .intelSize and .frames < 32768 and frameSize > 10
        {
            .translateCalls(result.toSlice()[start until end])
        }

        .intelPosition += cast(u32, frameSize)
        .frames        += 1
    }
}
