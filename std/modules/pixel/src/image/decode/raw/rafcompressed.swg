//! Format: Fujifilm lossless compressed X-Trans sensor data.
//! Supported: Lossless vertical strips of 12- to 16-bit samples in the standard 6×6 filter arrangement.
//! Role: Reconstructs the stored samples from adaptive codes of their spatial prediction differences.

#global #[Swag.StrictSafety]

#global namespace Raw

using Swag, Core, Core.Errors

private const RafStripHeaderBytes = 16
private const RafStripWidth       = 768_u32
private const RafMaxStrips        = 16_u32

// Six mosaic rows form one coded group. Each color keeps its reconstructed samples in dense lines
// that merge the photosites of three columns into two entries, with a border entry on both sides.
// The first two lines of a color repeat the end of the previous group.
private const RafGroupRows   = 6_u32
private const RafLineSamples = 512_u32
private const RafLineStride  = RafLineSamples + 2
private const RafLines       = 18_u32

// First line of red, green and blue, and the number of lines each group adds to them.
private const RafFirstLine: [3] u32 = [0, 5, 13]
private const RafNewLines:  [3] u32 = [3, 6, 3]

private const RafGradientLevels = 41
private const RafContextLimit   = 64_u32

// Describes one of the two interleaved lines of a coded row.
private struct RafCodedLine
{
    line:  u32
    coded: [2] bool     // Whether entries 0 and 2 of each group of four have a code. The others are predicted.
}

private const RafSchedule: [6, 2] RafCodedLine = [[{2, [false, false]}, {7, [true, true]}],
                                                  [{8, [true, true]}, {15, [false, false]}],
                                                  [{3, [false, true]}, {9, [false, false]}],
                                                  [{10, [true, true]}, {16, [true, false]}],
                                                  [{4, [true, false]}, {11, [true, true]}],
                                                  [{12, [false, false]}, {17, [false, true]}]]

internal struct RafCompression
{
    strips: [RafMaxStrips] ByteRange
    count:  u32
}

// Validates the header and locates the vertical strips of the compressed sensor in `bytes`.
internal func readRafCompression(bytes: [..] const u8, width, height, bits: u32)->RafCompression fail
{
    if bytes.count < RafStripHeaderBytes or Tiff.rd16(bytes.buffer, false) != 0x4953
    {
        fail InvalidFormatError{"Fujifilm RAF compressed sensor has no header"}
    }

    if bytes[2] != 1
    {
        fail UnsupportedFormatError{"Fujifilm RAF sensor uses lossy compression"}
    }

    if bytes[3] != 16
    {
        fail UnsupportedFormatError{"Fujifilm RAF compressed sensor has no X-Trans samples"}
    }

    let source  = bytes.buffer
    let rounded = cast(u32, Tiff.rd16(source + 7, false))
    let count   = cast(u32, bytes[13])
    if bytes[4] != bits or
       Tiff.rd16(source + 5, false) != height or
       Tiff.rd16(source + 9, false) != width or
       Tiff.rd16(source + 11, false) != RafStripWidth or
       height % RafGroupRows or
       cast(u32, Tiff.rd16(source + 14, false)) != height / RafGroupRows or
       not count or
       count > RafMaxStrips or
       rounded != count * RafStripWidth or
       width > rounded or
       rounded - width >= RafStripWidth
    {
        fail InvalidFormatError{"Fujifilm RAF compressed header does not match the sensor"}
    }

    var result = RafCompression{count: count}
    var offset = cast(u64, RafStripHeaderBytes) + ((cast(u64, count) * 4 + 15) & ~15_u64)
    if offset > bytes.count
    {
        fail InvalidFormatError{"Fujifilm RAF compressed strip table is truncated"}
    }

    for index in count
    {
        let length = cast(u64, Tiff.rd32(source + RafStripHeaderBytes + index * 4, false))
        if not length or length > bytes.count - offset
        {
            fail InvalidFormatError{"Fujifilm RAF compressed strip exceeds the sensor data"}
        }

        result.strips[index] = {offset, length}
        offset += length
    }

    return result
}

private struct RafDecodeCancelledError
{
    using base: Swag.BaseError
}

private struct RafContext
{
    total: s32     // Running sum of the residual magnitudes.
    count: s32     // Number of residuals in the sum.
}

private struct RafStrip
{
    bytes:   [..] const u8
    next:    u64     // Input position. It passes the end when the reader supplies zero bytes.
    buffer:  u64     // Available bits occupy the high end. Lower bits can already hold the input that follows them.
    count:   u32
    bits:    u32
    maximum: s32
    #[Swag.View]
    levels:   [*] const s8     // Quantized gradient, indexed from the zero difference.
    contexts: [6 * RafGradientLevels] RafContext     // Three row kinds of early entries, then of in-between entries.
    lines:    [RafLines * RafLineStride] u16
}

private impl RafStrip
{
    #[Swag.Inline]
    mtd refill()
    {
        if .next + 8 <= .bytes.count
        {
            let word = Math.readBigEndian!{u64}(.bytes.buffer + .next)
            .buffer |= word >> .count
            .next   += (63 - .count) >> 3
            .count  |= 56
            return
        }

        while .count <= 56
        {
            if .next < .bytes.count
            {
                .buffer |= cast(u64, .bytes[.next]) << (56 - .count)
            }

            .next  += 1
            .count += 8
        }
    }

    #[Swag.Inline]
    mtd skip(amount: u32)
    {
        .buffer = .buffer << #wrap amount
        .count  -= amount
    }

    #[Swag.Inline]
    mtd readResidual(context: *RafContext)->s32 fail
    {
        // Codes start with a run of zeros. The longest run announces a residual stored in full.
        let escape = 3 * .bits - 1
        .refill()
        let run = .buffer ? cast(u32, Math.leadingZeros(.buffer)) : 64
        if run > escape
        {
            fail InvalidFormatError{"Fujifilm RAF compressed strip has an invalid code"}
        }

        .skip(run + 1)
        .refill()
        var code: u32
        if run < escape
        {
            var suffix: u32
            while suffix < 15 and (context.count << suffix) < context.total
            {
                suffix += 1
            }

            code = run << suffix
            if suffix
            {
                code |= cast(u32, .buffer >> (64 - suffix))
                .skip(suffix)
            }
        }
        else
        {
            code = cast(u32, .buffer >> (64 - .bits)) + 1
            .skip(.bits)
        }

        if code > cast(u32, .maximum)
        {
            fail InvalidFormatError{"Fujifilm RAF compressed difference is out of range"}
        }

        let half   = cast(s32, code >> 1)
        let result = code & 1 ? -1 - half : half
        context.total += Math.abs(result)
        if context.count == RafContextLimit
        {
            context.total >>= 1
            context.count >>= 1
        }

        context.count += 1
        return result
    }

    #[Swag.Trusted("'levels' shows the middle of '2 * maximum + 1' entries, and two samples differ by 'maximum' at most. The gradient is 40 at most, below 'RafGradientLevels'")]
    #[Swag.Inline]
    mtd readSample(contexts: [*] RafContext, prediction, first, second: s32)->u16 fail
    {
        let gradient = 9 * cast(s32, .levels[first]) + cast(s32, .levels[second])
        let residual = try .readResidual(ref contexts[Math.abs(gradient)])
        let sample   = gradient < 0 ? prediction - residual : prediction + residual

        // Differences wrap around the sample range.
        return cast(u16, sample & .maximum)
    }

    // Reconstructs an entry from the lines above, before its two neighbors are known.
    #[Swag.Trusted("'readGroup' gives a cell of a line of 'RafSchedule', which are all 2 or more: two lines are above, and each line has a border on both sides")]
    #[Swag.Inline]
    mtd readEven(cell: [*] u16, contexts: [*] RafContext, coded: bool) fail
    {
        let above     = cell - RafLineStride
        let north     = cast(s32, above[0])
        let northWest = cast(s32, (above - 1)[0])
        let northEast = cast(s32, above[1])
        let far       = cast(s32, (above - RafLineStride)[0])
        let west      = Math.abs(northWest - north)
        let east      = Math.abs(northEast - north)
        let vertical  = Math.abs(far - north)
        var sum       = 2 * north
        if west > vertical and west > east
        {
            sum += far + northEast
        }
        else if east > west and east > vertical
        {
            sum += far + northWest
        }
        else
        {
            sum += northEast + northWest
        }

        cell[0] = coded ? try .readSample(contexts, sum >> 2, north - far, northWest - north) : cast(u16, sum >> 2)
    }

    // Reconstructs an entry between two known neighbors.
    #[Swag.Trusted("'readGroup' gives a cell of a line of 'RafSchedule', which are all 2 or more: a line is above, and each line has a border on both sides")]
    #[Swag.Inline]
    mtd readOdd(cell: [*] u16, contexts: [*] RafContext) fail
    {
        let above     = cell - RafLineStride
        let north     = cast(s32, above[0])
        let northWest = cast(s32, (above - 1)[0])
        let northEast = cast(s32, above[1])
        let left      = cast(s32, (cell - 1)[0])
        let sides     = left + cast(s32, cell[1])
        let extremum  = north > Math.max(northWest, northEast) or north < Math.min(northWest, northEast)
        cell[0] = try .readSample(contexts, extremum ? (sides + 2 * north) >> 2 : sides >> 1, north - northWest, northWest - left)
    }

    #[Swag.Inline]
    mtd openLine(line: u32)->[*] u16
    {
        // The border entries continue the line above.
        let above = (line - 1) * RafLineStride
        let first = line * RafLineStride
        .lines[first] = .lines[above + 1]
        .lines[first + RafLineSamples + 1] = .lines[above + RafLineSamples]
        return .lines.buffer + first + 1
    }

    mtd readGroup() fail
    {
        // The in-between entries trail by four pairs, so both of their neighbors are available.
        const Lag   = 4_u32
        const Pairs = RafLineSamples / 2
        for row in 6
        {
            let first     = RafSchedule[row, 0]
            let second    = RafSchedule[row, 1]
            let firstRow  = .openLine(first.line)
            let secondRow = .openLine(second.line)
            let even      = .contexts.buffer + row % 3 * RafGradientLevels
            let odd       = even + 3 * RafGradientLevels
            for pair in Pairs + Lag
            {
                if pair < Pairs
                {
                    let position = pair * 2
                    try .readEven(firstRow + position, even, first.coded[pair & 1])
                    try .readEven(secondRow + position, even, second.coded[pair & 1])
                }

                if pair >= Lag
                {
                    let position = (pair - Lag) * 2 + 1
                    try .readOdd(firstRow + position, odd)
                    try .readOdd(secondRow + position, odd)
                }
            }
        }

        if .next * 8 > .bytes.count * 8 + .count
        {
            fail InvalidFormatError{"Fujifilm RAF compressed strip is truncated"}
        }
    }

    // Scatters the dense lines to the mosaic, then keeps the last two lines of each color.
    #[Swag.Trusted("'decodeStrip' gives a group of rows of the sensor, whose height is a multiple of 'RafGroupRows', and the 'columns' that are left in it")]
    mtd storeGroup(output: [*] u16, columns, stride: u32)
    {
        for row in RafGroupRows
        {
            let target = output + cast(u64, row) * stride
            var offsets: [6] u32
            for column in 6
            {
                let color = RafXTransPattern[row * 6 + column]
                let line  = RafFirstLine[color] + 2 + (color == 1 ? row : row / 2)

                // Columns 0, 1 and 2 of a triple read entries 0, 1 and 1.
                const Entry: [6] u32 = [0, 1, 1, 2, 3, 3]
                offsets[column] = line * RafLineStride + 1 + Entry[column]
            }

            for column in columns
            {
                target[column] = .lines[offsets[column % 6] + column / 6 * 4]
            }
        }

        for color in 3
        {
            let first = .lines.buffer + RafFirstLine[color] * RafLineStride
            Memory.copy(first, first + RafNewLines[color] * RafLineStride, 2 * RafLineStride * #sizeof(u16))
        }
    }
}

private struct RafDecodeWork
{
    #[Swag.View]
    samples:       [*] u16
    bytes:         [..] const u8
    width, height: u32
    bits:          u32
    levels:        Array!{s8}
}

private impl RafDecodeWork
{
    mtd const decodeStrip(range: ByteRange, index: u32) fail
    {
        let maximum = cast(s32, (1_u32 << .bits) - 1)
        var strip   = RafStrip{bytes: .bytes[range.offset until range.offset + range.length], bits: .bits, maximum: maximum,
                               levels: .levels.storage() + maximum}
        let total = Math.max(cast(s32, ((1_u32 << .bits) + 32) >> 6), 2)
        for ref context in strip.contexts
        {
            deref context = {total, 1}
        }

        let left    = index * RafStripWidth
        let columns = Math.min(RafStripWidth, .width - left)
        for group in .height / RafGroupRows
        {
            if Swag.isCancelled()
            {
                fail RafDecodeCancelledError{"Fujifilm sensor decoding was cancelled"}
            }

            try strip.readGroup()
            strip.storeGroup(.samples + cast(u64, group) * RafGroupRows * .width + left, columns, .width)
        }
    }
}

// Reconstructs every strip into `samples`, which holds `width` × `height` values.
internal func decodeRafCompression(samples: [*] u16, bytes: [..] const u8, compression: *const RafCompression, width, height, bits: u32) fail
{
    var work    = RafDecodeWork{samples: samples, bytes: bytes, width: width, height: height, bits: bits}
    let maximum = cast(s32, (1_u32 << bits) - 1)
    work.levels.reserve(cast(u64, maximum) * 2 + 1)
    for difference in -maximum to maximum
    {
        let magnitude = Math.abs(difference)
        let level     = magnitude >= 0x114 ? 4_s8 : magnitude >= 0x43 ? 3_s8 : magnitude >= 0x12 ? 2_s8 : magnitude ? 1_s8 : 0_s8
        work.levels.add(difference < 0 ? -level : level)
    }

    if compression.count > 1 and cast(u64, width) * height >= 1_000_000 and Swag.workerCount() > 1
    {
        // Every strip owns separate columns of the mosaic.
        var errors: [RafMaxStrips] Swag.Error
        parallel for |ref work, compression, ref errors| index in compression.count
        {
            catch work.decodeStrip(compression.strips[index], cast(u32, index)) as e { errors[index].capture(e) }
        }

        for index in compression.count
        {
            try errors[index].raise()
        }
    }
    else
    {
        for index in compression.count
        {
            try work.decodeStrip(compression.strips[index], index)
        }
    }
}
