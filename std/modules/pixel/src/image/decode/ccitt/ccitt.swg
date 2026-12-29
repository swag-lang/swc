#global #[Swag.StrictSafety]

//! Format: CCITT Group 3 (T.4) and Group 4 (T.6) facsimile codes.
//! Supported: One-dimensional, two-dimensional and mixed lines, optional byte alignment, and JBIG2 MMR regions.
//! Not supported: The uncompressed extension mode.
//! Role: This file decodes the bilevel rows shared by TIFF pages, PDF streams and JBIG2 regions.
//
// The encoding is a run-length code over a bilevel scan: each line is written either on its own
// or as a set of differences from the line above it, and both forms share the run tables.
//
#global namespace Ccitt

using Core, Core.Errors, Core.Math

// Describes how the lines of a facsimile stream are coded.
public struct Parameters
{
    public
    {
        k:         s64            // Negative for Group 4, zero for one-dimensional Group 3, positive for mixed Group 3.
        columns:   s64 = 1728     // Pixels in every line.
        rows:      s64            // Lines to return; zero reads until the end of the data.
        blackIs1:  bool           // Write black pixels as set bits; by default they are clear.
        byteAlign: bool           // Every coded line starts on a byte boundary.
    }
}

// One entry of a run-length code table: `bits` wide, spelling `run` pixels of its own colour.
private struct Code
{
    bits: u8
    code: u16
    run:  u16
}

// Widest code of either table. Every lookup peeks exactly this many bits.
private const LookupBits = 13_u32
private const LookupSize = 1_u64 << LookupBits

// The widest scan line the filter accepts. Anything larger is a damaged dictionary, not a page.
private const MaxColumns = 1_000_000_s64

// End of line: eleven zeroes and a one. No run code shares its prefix, so a line boundary is
// recognized before a run is read rather than discovered by failing to decode one.
private const EndOfLine     = 1_u32
private const EndOfLineBits = 12_u32

private const WhiteCodes: [104] Code = [Code{8, 0b00110101, 0}, Code{6, 0b000111, 1}, Code{4, 0b0111, 2}, Code{4, 0b1000, 3}, Code{4, 0b1011, 4}, Code{4, 0b1100, 5}, Code{4, 0b1110, 6}, Code{4, 0b1111, 7}, Code{5, 0b10011, 8}, Code{5, 0b10100, 9}, Code{5, 0b00111, 10}, Code{5, 0b01000, 11}, Code{6, 0b001000, 12}, Code{6, 0b000011, 13}, Code{6, 0b110100, 14}, Code{6, 0b110101, 15}, Code{6, 0b101010, 16}, Code{6, 0b101011, 17}, Code{7, 0b0100111, 18}, Code{7, 0b0001100, 19}, Code{7, 0b0001000, 20}, Code{7, 0b0010111, 21}, Code{7, 0b0000011, 22}, Code{7, 0b0000100, 23}, Code{7, 0b0101000, 24}, Code{7, 0b0101011, 25}, Code{7, 0b0010011, 26}, Code{7, 0b0100100, 27}, Code{7, 0b0011000, 28}, Code{8, 0b00000010, 29}, Code{8, 0b00000011, 30}, Code{8, 0b00011010, 31}, Code{8, 0b00011011, 32}, Code{8, 0b00010010, 33}, Code{8, 0b00010011, 34}, Code{8, 0b00010100, 35}, Code{8, 0b00010101, 36}, Code{8, 0b00010110, 37}, Code{8, 0b00010111, 38}, Code{8, 0b00101000, 39}, Code{8, 0b00101001, 40}, Code{8, 0b00101010, 41}, Code{8, 0b00101011, 42}, Code{8, 0b00101100, 43}, Code{8, 0b00101101, 44}, Code{8, 0b00000100, 45}, Code{8, 0b00000101, 46}, Code{8, 0b00001010, 47}, Code{8, 0b00001011, 48}, Code{8, 0b01010010, 49}, Code{8, 0b01010011, 50}, Code{8, 0b01010100, 51}, Code{8, 0b01010101, 52}, Code{8, 0b00100100, 53}, Code{8, 0b00100101, 54}, Code{8, 0b01011000, 55}, Code{8, 0b01011001, 56}, Code{8, 0b01011010, 57}, Code{8, 0b01011011, 58}, Code{8, 0b01001010, 59}, Code{8, 0b01001011, 60}, Code{8, 0b00110010, 61}, Code{8, 0b00110011, 62}, Code{8, 0b00110100, 63}, Code{5, 0b11011, 64}, Code{5, 0b10010, 128}, Code{6, 0b010111, 192}, Code{7, 0b0110111, 256}, Code{8, 0b00110110, 320}, Code{8, 0b00110111, 384}, Code{8, 0b01100100, 448}, Code{8, 0b01100101, 512}, Code{8, 0b01101000, 576}, Code{8, 0b01100111, 640}, Code{9, 0b011001100, 704}, Code{9, 0b011001101, 768}, Code{9, 0b011010010, 832}, Code{9, 0b011010011, 896}, Code{9, 0b011010100, 960}, Code{9, 0b011010101, 1024}, Code{9, 0b011010110, 1088}, Code{9, 0b011010111, 1152}, Code{9, 0b011011000, 1216}, Code{9, 0b011011001, 1280}, Code{9, 0b011011010, 1344}, Code{9, 0b011011011, 1408}, Code{9, 0b010011000, 1472}, Code{9, 0b010011001, 1536}, Code{9, 0b010011010, 1600}, Code{6, 0b011000, 1664}, Code{9, 0b010011011, 1728}, Code{11, 0b00000001000, 1792}, Code{11, 0b00000001100, 1856}, Code{11, 0b00000001101, 1920}, Code{12, 0b000000010010, 1984}, Code{12, 0b000000010011, 2048}, Code{12, 0b000000010100, 2112}, Code{12, 0b000000010101, 2176}, Code{12, 0b000000010110, 2240}, Code{12, 0b000000010111, 2304}, Code{12, 0b000000011100, 2368}, Code{12, 0b000000011101, 2432}, Code{12, 0b000000011110, 2496}, Code{12, 0b000000011111, 2560}]

private const BlackCodes: [104] Code = [Code{10, 0b0000110111, 0}, Code{3, 0b010, 1}, Code{2, 0b11, 2}, Code{2, 0b10, 3}, Code{3, 0b011, 4}, Code{4, 0b0011, 5}, Code{4, 0b0010, 6}, Code{5, 0b00011, 7}, Code{6, 0b000101, 8}, Code{6, 0b000100, 9}, Code{7, 0b0000100, 10}, Code{7, 0b0000101, 11}, Code{7, 0b0000111, 12}, Code{8, 0b00000100, 13}, Code{8, 0b00000111, 14}, Code{9, 0b000011000, 15}, Code{10, 0b0000010111, 16}, Code{10, 0b0000011000, 17}, Code{10, 0b0000001000, 18}, Code{11, 0b00001100111, 19}, Code{11, 0b00001101000, 20}, Code{11, 0b00001101100, 21}, Code{11, 0b00000110111, 22}, Code{11, 0b00000101000, 23}, Code{11, 0b00000010111, 24}, Code{11, 0b00000011000, 25}, Code{12, 0b000011001010, 26}, Code{12, 0b000011001011, 27}, Code{12, 0b000011001100, 28}, Code{12, 0b000011001101, 29}, Code{12, 0b000001101000, 30}, Code{12, 0b000001101001, 31}, Code{12, 0b000001101010, 32}, Code{12, 0b000001101011, 33}, Code{12, 0b000011010010, 34}, Code{12, 0b000011010011, 35}, Code{12, 0b000011010100, 36}, Code{12, 0b000011010101, 37}, Code{12, 0b000011010110, 38}, Code{12, 0b000011010111, 39}, Code{12, 0b000001101100, 40}, Code{12, 0b000001101101, 41}, Code{12, 0b000011011010, 42}, Code{12, 0b000011011011, 43}, Code{12, 0b000001010100, 44}, Code{12, 0b000001010101, 45}, Code{12, 0b000001010110, 46}, Code{12, 0b000001010111, 47}, Code{12, 0b000001100100, 48}, Code{12, 0b000001100101, 49}, Code{12, 0b000001010010, 50}, Code{12, 0b000001010011, 51}, Code{12, 0b000000100100, 52}, Code{12, 0b000000110111, 53}, Code{12, 0b000000111000, 54}, Code{12, 0b000000100111, 55}, Code{12, 0b000000101000, 56}, Code{12, 0b000001011000, 57}, Code{12, 0b000001011001, 58}, Code{12, 0b000000101011, 59}, Code{12, 0b000000101100, 60}, Code{12, 0b000001011010, 61}, Code{12, 0b000001100110, 62}, Code{12, 0b000001100111, 63}, Code{10, 0b0000001111, 64}, Code{12, 0b000011001000, 128}, Code{12, 0b000011001001, 192}, Code{12, 0b000001011011, 256}, Code{12, 0b000000110011, 320}, Code{12, 0b000000110100, 384}, Code{12, 0b000000110101, 448}, Code{13, 0b0000001101100, 512}, Code{13, 0b0000001101101, 576}, Code{13, 0b0000001001010, 640}, Code{13, 0b0000001001011, 704}, Code{13, 0b0000001001100, 768}, Code{13, 0b0000001001101, 832}, Code{13, 0b0000001110010, 896}, Code{13, 0b0000001110011, 960}, Code{13, 0b0000001110100, 1024}, Code{13, 0b0000001110101, 1088}, Code{13, 0b0000001110110, 1152}, Code{13, 0b0000001110111, 1216}, Code{13, 0b0000001010010, 1280}, Code{13, 0b0000001010011, 1344}, Code{13, 0b0000001010100, 1408}, Code{13, 0b0000001010101, 1472}, Code{13, 0b0000001011010, 1536}, Code{13, 0b0000001011011, 1600}, Code{13, 0b0000001100100, 1664}, Code{13, 0b0000001100101, 1728}, Code{11, 0b00000001000, 1792}, Code{11, 0b00000001100, 1856}, Code{11, 0b00000001101, 1920}, Code{12, 0b000000010010, 1984}, Code{12, 0b000000010011, 2048}, Code{12, 0b000000010100, 2112}, Code{12, 0b000000010101, 2176}, Code{12, 0b000000010110, 2240}, Code{12, 0b000000010111, 2304}, Code{12, 0b000000011100, 2368}, Code{12, 0b000000011101, 2432}, Code{12, 0b000000011110, 2496}, Code{12, 0b000000011111, 2560}]

// A run table expanded into a direct lookup: every bit pattern opening with one code maps to that
// code's width and run, so a run is read with one peek instead of a walk down the tree.
private func buildRunTable(codes: [..] const Code)->[LookupSize] u16
{
    var result: #returntype
    for one in codes
    {
        let shift = LookupBits - cast(u32, one.bits)
        let base  = cast(u64, one.code) << shift
        let entry = (one.run << 4) | cast(u16, one.bits)
        for i in 1_u64 << shift
        {
            result[base + i] = entry
        }
    }

    return result
}

// Both tables depend only on the fax codebook.
private const WhiteRuns = #run buildRunTable(WhiteCodes)
private const BlackRuns = #run buildRunTable(BlackCodes)

// Reads the encoded stream one code at a time, most significant bit first.
private struct Bits
{
    data: [..] const u8
    pos:  u64
}

private impl Bits
{
    mtd const isAtEnd()->bool => .pos >= .data.count * 8

    // Returns the next `count` bits without consuming them, zero-filled past the end.
    //
    // A stream stopping in the middle of a code is padding rather than a failure, and reading
    // that padding as zeroes is what lets the caller notice the end at a code boundary.
    #[Swag.Inline]
    mtd const peek(count: u32)->u32
    {
        let index = .pos >> 3
        let shift = cast(u32, (.pos & 7))
        var window: u32
        if index + 3 < .data.count
        {
            let word = Slice.loadAt!{u32}(.data, index)
            window = Math.bigEndianToNative(word) >> 8
        }
        else
        {
            for i in 3_u64
            {
                let at = index + i
                window = (window << 8) | (at < .data.count ? cast(u32, .data[at]) : 0)
            }
        }

        return (window >> (24 - shift - count)) & ((1_u32 << count) - 1)
    }

    mtd skip(count: u32)
    {
        .pos += count
    }

    mtd alignToByte()
    {
        .pos = ((.pos + 7) / 8) * 8
    }

    // Consumes the zero fill a line may be padded with before its end-of-line code. Twelve
    // zeroes cannot open any run code, so such a window is fill and nothing else.
    mtd skipFill()
    {
        while not .isAtEnd() and .peek(EndOfLineBits) == 0
        {
            .skip(1)
        }
    }
}

// Reads one complete run: a chain of make-up codes closed by a terminating code below 64.
private func readRun(bits: *Bits, table: [..] const u16)->s32 fail
{
    var result = 0_s32
    for _ in 64
    {
        let index  = bits.peek(LookupBits)
        let entry  = table[index]
        let length = entry & 15
        if not length
        {
            fail InvalidFormatError{"CCITT fax stream contains an undefined run code"}
        }

        bits.skip(length)
        let run = cast(s32, entry >> 4)
        result += run
        if run < 64
        {
            return result
        }
    }

    fail InvalidFormatError{"CCITT fax run is made of too many make-up codes"}
}

// What one two-dimensional code says about the next changing element.
private enum Mode
{
    Pass
    Horizontal
    Vertical
    EndOfData
}

private struct ModeCode
{
    mode:  Mode
    delta: s32
}

// Reads one two-dimensional mode code.
//
// The seven codes form a prefix tree short enough to test directly, which keeps the vertical
// mode - by far the most frequent - at one peek and one branch.
private func readMode(bits: *Bits)->ModeCode
{
    let window = bits.peek(7)
    if window & 0x40
    {
        bits.skip(1)
        return {.Vertical, 0}
    }

    switch window >> 4
    {
    case 0b011:
        bits.skip(3)
        return {.Vertical, 1}

    case 0b010:
        bits.skip(3)
        return {.Vertical, -1}

    case 0b001:
        bits.skip(3)
        return {.Horizontal, 0}
    }

    if window >> 3 == 0b0001
    {
        bits.skip(4)
        return {.Pass, 0}
    }

    switch window >> 1
    {
    case 0b000011:
        bits.skip(6)
        return {.Vertical, 2}

    case 0b000010:
        bits.skip(6)
        return {.Vertical, -2}
    }

    switch window
    {
    case 0b0000011:
        bits.skip(7)
        return {.Vertical, 3}

    case 0b0000010:
        bits.skip(7)
        return {.Vertical, -3}
    }

    return {.EndOfData, 0}
}

// Decodes one line written on its own, as alternating white and black runs.
private func decodeLine1D(bits: *Bits, current: *Array!{s32}, columns: s32, white, black: [..] const u16) fail
{
    var at    = 0_s32
    var color = 0_u32

    // A zero-length run is legal and says the line opens with the other colour, so the loop needs
    // a bound of its own rather than trusting the position to advance.
    for _ in 2 * cast(u64, columns) + 64
    {
        if at >= columns
        {
            return
        }

        let run = try readRun(bits, color ? black : white)
        at = Math.min(at + run, columns)
        current.add(at)
        color = 1 - color
    }

    fail InvalidFormatError{"CCITT fax one-dimensional line does not advance"}
}

// Decodes one line written as differences from the line above it.
private func decodeLine2D(bits: *Bits, reference: [..] const s32, current: *Array!{s32}, columns: s32, white, black: [..] const u16)->bool fail
{
    var a0          = -1_s32
    var previousA0  = -1_s32
    var firstChange = 0_u64
    var color       = 0_u32

    for _ in 2 * cast(u64, columns) + 64
    {
        if a0 >= columns
        {
            return true
        }

        // b1 is the first changing element of the reference line right of a0 that opens a run of
        // the colour opposite to the one being coded, which is what its index parity says; b2 is
        // the one after it. Both fall off the end of a line as the line's own width.
        // A normal line advances on both rows. Restart if a damaged code
        // moves backwards so it still sees the same reference changes.
        if a0 < previousA0
        {
            firstChange = 0
        }

        while firstChange < reference.count and reference[firstChange] <= a0
        {
            firstChange += 1
        }

        previousA0 = a0
        let index = firstChange + ((firstChange & 1) == color ? 0 : 1)
        let b1    = index < reference.count ? reference[index] : columns
        let b2    = index + 1 < reference.count ? reference[index + 1] : columns

        let code = readMode(bits)
        switch code.mode
        {
        case .Pass:
            a0 = b2

        case .Horizontal:
            let start = Math.max(a0, 0)
            let first = try readRun(bits, color ? black : white)
            let next  = try readRun(bits, color ? white : black)
            let a1    = Math.min(start + first, columns)
            let a2    = Math.min(a1 + next, columns)
            current.add(a1)
            current.add(a2)
            a0 = a2

        case .Vertical:
            let a1 = Math.min(Math.max(b1 + code.delta, 0), columns)
            current.add(a1)
            a0    = a1
            color = 1 - color

        case .EndOfData:
            return false
        }
    }

    fail InvalidFormatError{"CCITT fax two-dimensional line does not advance"}
}

private func writeBlackRun!{BlackIs1: bool}(row: [..] u8, first, last: s32)
{
    #[Swag.Inline]
    func setBits(byte: *u8, bits: u8)
    {
        #static if BlackIs1
        {
            deref byte |= bits
        }
        else
        {
            deref byte &= ~bits
        }
    }

    let left      = first >> 3
    let right     = (last - 1) >> 3
    let firstMask = 0xFF_u8 >> cast(u32, first & 7)
    let lastMask  = 0xFF_u8 << cast(u32, 7 - ((last - 1) & 7))
    if left == right
    {
        setBits(ref row[left], firstMask & lastMask)
        return
    }

    setBits(ref row[left], firstMask)
    setBits(ref row[right], lastMask)
    if right - left > 1
    {
        Slice.fill(row[left + 1 until right], BlackIs1 ? 0xFF_u8 : 0_u8)
    }
}

// Writes one decoded line as packed samples: black runs stamped over a white line.
private func writeRow!{BlackIs1: bool}(result: *Array!{u8}, changes: [..] const s32, columns: s32)
{
    let rowBytes = (cast(u64, columns) + 7) / 8
    let row      = result.emplaceInitSlice(rowBytes)
    Slice.fill(row, BlackIs1 ? 0_u8 : 0xFF_u8)

    var color = 0_u32
    var at    = 0_s32
    for i in changes.count
    {
        let next = Math.min(Math.max(changes[i], 0), columns)
        if color and next > at
        {
            writeBlackRun!{BlackIs1}(row, at, next)
        }

        at    = Math.max(at, next)
        color = 1 - color
    }

    if color and at < columns
    {
        writeBlackRun!{BlackIs1}(row, at, columns)
    }
}

// Decodes a facsimile stream into packed one-bit samples.
//
// Each line holds `columns` samples, most significant bit first, and starts on a byte boundary.
// `blackIs1` chooses the sample value black takes. A stream ending before the declared row count
// is completed with white lines. Undefined codes and invalid widths fail with
// [[Core.Errors.InvalidFormatError]].
public func decodeFax(data: [..] const u8, params: Parameters)->Array!{u8} fail
{
    if params.columns <= 0 or params.columns > MaxColumns
    {
        fail InvalidFormatError{"CCITT fax stream declares an invalid column count"}
    }

    let columns  = cast(s32, params.columns)
    let rowBytes = (cast(u64, columns) + 7) / 8
    var bits     = Bits{data, 0}

    var result:    #returntype
    var reference: Array!{s32}
    var current:   Array!{s32}
    var rows = 0_s64

    // The line above the first one is an imaginary all-white line, which has no changing element
    // at all: an empty reference is what makes the first two-dimensional line decodable.
    while params.rows <= 0 or rows < params.rows
    {
        if params.byteAlign
        {
            bits.alignToByte()
        }

        // Lines may be separated by fill and one or more end-of-line codes; two of them in a row
        // end the block.
        var endOfLines = 0_u32
        for
        {
            bits.skipFill()
            if bits.peek(EndOfLineBits) != EndOfLine
            {
                break
            }

            bits.skip(EndOfLineBits)
            endOfLines += 1
            if endOfLines >= 2
            {
                break
            }
        }

        if endOfLines >= 2 or bits.isAtEnd()
        {
            break
        }

        var twoDimensional = params.k < 0
        if params.k > 0
        {
            twoDimensional = bits.peek(1) == 0
            bits.skip(1)
        }

        let before = bits.pos
        current.clear()
        if twoDimensional
        {
            discard try decodeLine2D(ref bits, reference.toSlice(), ref current, columns, WhiteRuns, BlackRuns)
        }
        else
        {
            try decodeLine1D(ref bits, ref current, columns, WhiteRuns, BlackRuns)
        }

        // A line that consumed nothing is the end of the data rather than an empty line; without
        // this an unterminated stream would go on producing white lines.
        if bits.pos == before
        {
            break
        }

        if params.blackIs1
        {
            writeRow!{true}(ref result, current.toSlice(), columns)
        }
        else
        {
            writeRow!{false}(ref result, current.toSlice(), columns)
        }

        rows += 1
        swap(ref reference, ref current)
    }

    // A stream that stopped early still describes an image of the declared height.
    while params.rows > 0 and rows < params.rows
    {
        let row = result.emplaceInitSlice(rowBytes)
        Slice.fill(row, params.blackIs1 ? 0_u8 : 0xFF_u8)
        rows += 1
    }

    return result
}

// Decodes the exact number of MMR rows a JBIG2 region declares. Each set bit is a black sample.
//
// Halftone planes share one stream and end with two EOL codes. Pass `planeBytes` to check that
// marker and receive the encoded size of the plane. Truncated rows fail with
// [[Core.Errors.InvalidFormatError]].
public func decodeMmrRows(data: [..] const u8, width, height: u32, planeBytes: maybe *u64 = null)->Array!{u8} fail
{
    if not width or width > cast(u32, MaxColumns) or not height
    {
        fail InvalidFormatError{"JBIG2 MMR region dimensions are invalid"}
    }

    let columns = cast(s32, width)
    let stride  = (cast(u64, width) + 7) / 8
    var result:    #returntype
    var bits    = Bits{data, 0}
    var reference: Array!{s32}
    var current:   Array!{s32}
    result.reserve(stride * height)
    for _ in height
    {
        current.clear()
        let complete = try decodeLine2D(ref bits, reference.toSlice(), ref current, columns, WhiteRuns, BlackRuns)
        if not complete or bits.pos > data.count * 8
        {
            fail InvalidFormatError{"JBIG2 MMR region ends before its last row"}
        }

        writeRow!{true}(ref result, current.toSlice(), columns)
        swap(ref reference, ref current)
    }

    if planeBytes
    {
        if data.count * 8 - bits.pos < 2 * EndOfLineBits
        {
            fail InvalidFormatError{"JBIG2 MMR plane end marker is truncated"}
        }

        for _ in 2
        {
            if bits.peek(EndOfLineBits) != 1
            {
                fail InvalidFormatError{"JBIG2 MMR plane is missing its end marker"}
            }

            bits.skip(EndOfLineBits)
        }

        bits.alignToByte()
        deref planeBytes = bits.pos / 8
    }

    return #move result
}
