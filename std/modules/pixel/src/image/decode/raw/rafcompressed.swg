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
    if bytes.count < RafStripHeaderBytes or Tiff.rd16(bytes, 0, false) != 0x4953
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

    let rounded = cast(u32, Tiff.rd16(bytes, 7, false))
    let count   = cast(u32, bytes[13])
    if bytes[4] != bits or
       Tiff.rd16(bytes, 5, false) != height or
       Tiff.rd16(bytes, 9, false) != width or
       Tiff.rd16(bytes, 11, false) != RafStripWidth or
       height % RafGroupRows or
       cast(u32, Tiff.rd16(bytes, 14, false)) != height / RafGroupRows or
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
        let length = cast(u64, Tiff.rd32(bytes, RafStripHeaderBytes + index * 4, false))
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
    bytes:    [..] const u8
    next:     u64     // Input position. It passes the end when the reader supplies zero bytes.
    buffer:   u64     // Available bits occupy the high end. Lower bits can already hold the input that follows them.
    count:    u32
    bits:     u32
    maximum:  s32
    levels:   [..] const s8     // Quantized gradient of each difference from `-maximum` to `maximum`.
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
            let word = Math.bigEndianToNative(Slice.loadAt!{u64}(.bytes, .next))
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

    #[Swag.Inline]
    mtd readSample(contexts: [..] RafContext, prediction, first, second: s32)->u16 fail
    {
        let gradient = 9 * cast(s32, .levels[.maximum + first]) + cast(s32, .levels[.maximum + second])
        let residual = try .readResidual(ref contexts[Math.abs(gradient)])
        let sample   = gradient < 0 ? prediction - residual : prediction + residual

        // Differences wrap around the sample range.
        return cast(u16, sample & .maximum)
    }

    // Reconstructs the entry `position` of a line from the lines above, before its two neighbors are known.
    #[Swag.Inline]
    mtd readEven(line, position: u32, contexts: [..] RafContext, coded: bool) fail
    {
        let cell      = line * RafLineStride + 1 + position
        let above     = .lines[cell - RafLineStride - 1 until cell - RafLineStride + 2]
        let north     = cast(s32, above[1])
        let northWest = cast(s32, above[0])
        let northEast = cast(s32, above[2])
        let far       = cast(s32, .lines[cell - 2 * RafLineStride])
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

        .lines[cell] = coded ? try .readSample(contexts, sum >> 2, north - far, northWest - north) : cast(u16, sum >> 2)
    }

    // Reconstructs the entry `position` of a line between two known neighbors.
    #[Swag.Inline]
    mtd readOdd(line, position: u32, contexts: [..] RafContext) fail
    {
        let cell      = line * RafLineStride + 1 + position
        let above     = .lines[cell - RafLineStride - 1 until cell - RafLineStride + 2]
        let current   = .lines[cell - 1 until cell + 2]
        let north     = cast(s32, above[1])
        let northWest = cast(s32, above[0])
        let northEast = cast(s32, above[2])
        let left      = cast(s32, current[0])
        let sides     = left + cast(s32, current[2])
        let extremum  = north > Math.max(northWest, northEast) or north < Math.min(northWest, northEast)
        current[1] = try .readSample(contexts, extremum ? (sides + 2 * north) >> 2 : sides >> 1, north - northWest, northWest - left)
    }

    // Gives a line its border entries, which continue the line above.
    #[Swag.Inline]
    mtd openLine(line: u32)
    {
        let above = (line - 1) * RafLineStride
        let first = line * RafLineStride
        .lines[first] = .lines[above + 1]
        .lines[first + RafLineSamples + 1] = .lines[above + RafLineSamples]
    }

    mtd readGroup() fail
    {
        // The in-between entries trail by four pairs, so both of their neighbors are available.
        const Lag   = 4_u32
        const Pairs = RafLineSamples / 2
        for row in 6
        {
            let first  = RafSchedule[row, 0]
            let second = RafSchedule[row, 1]
            let kind   = row % 3 * RafGradientLevels
            let even   = .contexts[kind until kind + RafGradientLevels]
            let odd    = .contexts[kind + 3 * RafGradientLevels until kind + 4 * RafGradientLevels]
            .openLine(first.line)
            .openLine(second.line)
            for pair in Pairs + Lag
            {
                if pair < Pairs
                {
                    let position = pair * 2
                    try .readEven(first.line, position, even, first.coded[pair & 1])
                    try .readEven(second.line, position, even, second.coded[pair & 1])
                }

                if pair >= Lag
                {
                    let position = (pair - Lag) * 2 + 1
                    try .readOdd(first.line, position, odd)
                    try .readOdd(second.line, position, odd)
                }
            }
        }

        if .next * 8 > .bytes.count * 8 + .count
        {
            fail InvalidFormatError{"Fujifilm RAF compressed strip is truncated"}
        }
    }

    // Scatters the dense lines to the mosaic, then keeps the last two lines of each color.
    mtd storeGroup(output: Swag.Tile!{u16}, top: u64)
    {
        let columns = cast(u32, output.width())
        for row in RafGroupRows
        {
            let target = output[top + row]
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
            let first = RafFirstLine[color] * RafLineStride
            let last  = first + RafNewLines[color] * RafLineStride
            Slice.copy(.lines[first until first + 2 * RafLineStride], .lines[last until last + 2 * RafLineStride])
        }
    }
}

private struct RafDecodeWork
{
    bytes:  [..] const u8
    bits:   u32
    levels: Array!{s8}
}

private impl RafDecodeWork
{
    mtd const decodeStrip(range: ByteRange, output: Swag.Tile!{u16}) fail
    {
        let maximum = cast(s32, (1_u32 << .bits) - 1)
        var strip   = RafStrip{bytes: .bytes[range.offset until range.offset + range.length], bits: .bits, maximum: maximum,
                               levels: .levels.toSlice()}
        let total = Math.max(cast(s32, ((1_u32 << .bits) + 32) >> 6), 2)
        for ref context in strip.contexts
        {
            deref context = {total, 1}
        }

        for group in output.count() / RafGroupRows
        {
            if Swag.isCancelled()
            {
                fail RafDecodeCancelledError{"Fujifilm sensor decoding was cancelled"}
            }

            try strip.readGroup()
            strip.storeGroup(output, group * RafGroupRows)
        }
    }
}

// Reconstructs every strip into `samples`, which holds `width` × `height` values.
internal func decodeRafCompression(samples: [..] u16, bytes: [..] const u8, compression: *const RafCompression, width, height, bits: u32) fail
    where lends samples
{
    var work    = RafDecodeWork{bytes: bytes, bits: bits}
    let maximum = cast(s32, (1_u32 << bits) - 1)
    work.levels.reserve(cast(u64, maximum) * 2 + 1)
    for difference in -maximum to maximum
    {
        let magnitude = Math.abs(difference)
        let level     = magnitude >= 0x114 ? 4_s8 : magnitude >= 0x43 ? 3_s8 : magnitude >= 0x12 ? 2_s8 : magnitude ? 1_s8 : 0_s8
        work.levels.add(difference < 0 ? -level : level)
    }

    let strips = Swag.tilesOf(samples, width, RafStripWidth, height)
    if compression.count > 1 and cast(u64, width) * height >= 1_000_000 and Swag.workerCount() > 1
    {
        // Every strip has the columns of a tile.
        var errors: [RafMaxStrips] Swag.Error
        parallel for |const work, strips, compression, ref errors| index in compression.count
        {
            catch work.decodeStrip(compression.strips[index], strips[index]) as e { errors[index].capture(e) }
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
            try work.decodeStrip(compression.strips[index], strips[index])
        }
    }
}
