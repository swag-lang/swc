//! Format: JPEG files that were converted to JPEG XL without loss.
//! Role: Collects the stored coefficients and writes the original JPEG bytes again.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const CoefficientLimit = 4095_s32
const LowLimit         = 2047_s32
const RatioBits        = 11_u32     // Fixed-point precision of the color correlation.

// Coefficients of the three channels, in the frequency order of the frame: columns first.
internal struct JpegCoefficients
{
    values:  [3] Array!{s16}
    columns: [3] u32             // Blocks in a row of each channel.
    scales:  [3] Array!{s32}     // Steps of the green or luma channel over those of each channel.
}

impl JpegCoefficients
{
    mtd allocate(frame: *const FrameHeader)
    {
        for c in 3
        {
            .columns[c] = frame.blockWidth >> frame.chroma[c][0]
            .values[c].resize(cast(u64, .columns[c]) * (frame.blockHeight >> frame.chroma[c][1]) * 64)
        }
    }

    // Stores the block averages of a part of a row.
    internal mtd storeLow(channel, x, y: u32, averages: [..] const s32)
    {
        let target = .values[channel].toSlice()[(cast(u64, y) * .columns[channel] + x) * 64 to]
        for value, i in averages
        {
            target[i * 64] = cast(s16, Math.clamp(value, -CoefficientLimit, CoefficientLimit))
        }
    }

    // Removes the offset that centers the samples of pictures without color conversion.
    mtd offsetLow(steps: [..] const s32)
    {
        const Center = 1024_s32
        for ref plane, c in .values
        {
            let offset = Center / steps[c * 64]
            for block in plane.count / 64
            {
                plane[block * 64] = cast(s16, Math.clamp(plane[block * 64] - offset, -LowLimit, LowLimit))
            }
        }
    }

    // Prepares the restoration of the channels that are stored as a difference with the second one.
    internal mtd prepareScales(steps: [..] const s32)
        where ends .scales
    {
        var scales: [3] Array!{s32}
        for ref scale, c in scales
        {
            for i in 64_u32
            {
                scale.add((steps[64 + i] << RatioBits) / steps[c * 64 + i])
            }
        }

        .scales = #move scales
    }
}

// Stores the high frequencies of a block. `targets` holds the blocks of its group, and `x` and `y` are its position there in full-resolution blocks.
internal func storeJpegBlock(frame: *const FrameHeader, scales: *const ([3] Array!{s32}), targets: [3] Swag.Tile!{s16}, x, y: u32, ratios: [2] s32, source: [..] const s32) fail
{
    const DefaultFactor = 84_s32
    const Half = 1_s32 << (RatioBits - 1)
    for c in 3_u32
    {
        let shift = frame.chroma[c]
        if (x & ((1_u32 << shift[0]) - 1)) or (y & ((1_u32 << shift[1]) - 1))
        {
            continue
        }

        // Subsampled pictures have no correlation.
        let ratio  = c == 1 or not frame.usesFullChroma() ? 0_s32 : ratios[c / 2] * (1_s32 << RatioBits) / DefaultFactor
        let first  = (x >> shift[0]) * 64
        let target = targets[c][y >> shift[1]][first until first + 64]
        for i in 1 until 64
        {
            var value = cast(s64, source[c * 64 + i])
            if ratio
            {
                let scale = (cast(s64, (deref scales)[c][i]) * ratio + Half) >> RatioBits
                value += (cast(s64, source[64 + i]) * scale + Half) >> RatioBits
            }

            if value < -CoefficientLimit or value > CoefficientLimit
            {
                fail InvalidFormatError{"JPEG XL coefficient exceeds the range of a JPEG"}
            }

            target[i] = cast(s16, value)
        }
    }
}

struct JpegCodeTable
{
    isDefined: bool
    sizes:     [256] u8
    codes:     [256] u16
}

enum JpegCodeKind: u32
{
    Low
    High
}

struct JpegWriter
{
    #[Swag.View]
    data: *const JpegData

    #[Swag.View]
    frame: *const FrameHeader

    #[Swag.View]
    source: *const JpegCoefficients

    // Quantization divisors of the three channels.
    #[Swag.View]
    steps: [..] const s32

    padded:      u64     // Position of the next padding bit.
    output:      Array!{u8}
    pending:     u64     // Low bits not yet written.
    count:       u32     // Number of pending bits.
    codes:       [2][4] JpegCodeTable     // By [[JpegCodeKind]], then slot.
    progressive: bool
    interval:    u32
    app, comment, gap, table, code, scan: u64     // Next element of each list.

    // State of the current scan.
    runTable: u32     // Table of the pending run of empty blocks.
    run:      u32
    runBits:  Array!{u8}     // Refinement bits that follow the run, one in each byte.
    averages: [3] s32
}

impl JpegWriter
{
    // Returns the frame channel that holds a component. Grayscale pictures only use the second one.
    mtd const channelOf(component: u32)->u32
    {
        if .data.components.count == 1
        {
            return 1
        }

        const LumaFirst: [3] u32 = [1, 0, 2]
        return .frame.color == .Ycbcr ? LumaFirst[component] : component
    }

    mtd const samplingOf(component, axis: u32)->u32
    {
        return 1_u32 << (.frame.chromaMost[axis] - .frame.chroma[.channelOf(component)][axis])
    }

    mtd addWord(value: u32) => .output.addBigEndian(cast(u16, value))

    #[Swag.Inline]
    mtd putBits(value, count: u32)
    {
        .pending = (.pending << count) | value
        .count   += count
        while .count >= 8
        {
            .count -= 8
            let byte = cast(u8, (.pending >> .count) & 0xFF)
            .output.add(byte)
            if byte == 0xFF
            {
                .output.add(0)
            }
        }

        .pending &= (1_u64 << .count) - 1
    }

    #[Swag.Inline]
    mtd putSymbol(kind: JpegCodeKind, slot, symbol: u32) fail
    {
        let table = ref .codes[cast(u32, kind)][slot]
        let size  = table.sizes[symbol]
        if not size
        {
            fail InvalidFormatError{"JPEG reconstruction data lacks a Huffman symbol"}
        }

        let code = table.codes[symbol]
        .putBits(code, size)
    }

    // Writes a symbol, then the sign and the magnitude that its low bits announce.
    #[Swag.Inline]
    mtd putValue(kind: JpegCodeKind, slot, zeros: u32, value: s32) fail
    {
        let width = 32 - Math.leadingZeros(cast(u32, Math.abs(value)))
        try .putSymbol(kind, slot, (zeros << 4) | width)
        .putBits(cast #bit(u32, value - cast(s32, value < 0)) & ((1_u32 << width) - 1), width)
    }

    // Fills the last byte of a scan segment.
    mtd padByte() fail
    {
        let count = (8 - .count) & 7
        if not count
        {
            return
        }

        if not .data.hasPadding
        {
            .putBits((1_u32 << count) - 1, count)
            return
        }

        if count > .data.lastPad - .padded
        {
            fail InvalidFormatError{"JPEG reconstruction data lacks padding bits"}
        }

        for _ in count
        {
            .putBits((.data.padding[.padded >> 3] >> (.padded & 7)) & 1, 1)
            .padded += 1
        }
    }

    // Writes the pending run of empty blocks and the refinement bits that it delays.
    mtd endRun() fail
    {
        if .run
        {
            let width = 31 - Math.leadingZeros(.run)
            try .putSymbol(.High, .runTable, width << 4)
            .putBits(.run & ((1_u32 << width) - 1), width)
            .run = 0
        }

        for bit in .runBits
        {
            .putBits(bit, 1)
        }

        .runBits.clear()
    }

    mtd extendRun(table: u32, bits: [..] const u8) fail
    {
        const LongestRun = 0x7FFF_u32
        if not .run
        {
            .runTable = table
        }

        .run += 1
        .runBits.add(bits)
        if .run == LongestRun
        {
            try .endRun()
        }
    }

    mtd putZeroRuns(table, count: u32) fail
    {
        for _ in count
        {
            try .putSymbol(.High, table, 0xF0)
        }
    }

    mtd putAverage(table, component: u32, value: s32) fail
    {
        let difference = value - .averages[component]
        .averages[component] = value
        try .putValue(.Low, table, 0, difference)
    }

    // Writes the first pass of the frequencies `scan` selects. A baseline scan has them all.
    mtd putBlock(scan: *const JpegScan, slot: u32, block: [..] const s16, zeroRuns: u32) fail
    {
        let table = scan.highTables[slot]
        if not scan.first
        {
            try .putAverage(scan.lowTables[slot], scan.components[slot], cast(s32, block[0]) >> scan.low)
            if not scan.last
            {
                return
            }
        }

        var zeros = 0_u32
        for k in Math.max(scan.first, 1) to scan.last
        {
            let stored = cast(s32, block[Jpg.ZigzagToTransposed[k]])
            let level  = Math.abs(stored) >> scan.low
            if not level
            {
                zeros += 1
                continue
            }

            try .endRun()
            try .putZeroRuns(table, zeros >> 4)
            try .putValue(.High, table, zeros & 15, stored < 0 ? -level : level)
            zeros = 0
        }

        if zeroRuns
        {
            try .endRun()
            try .putZeroRuns(table, zeroRuns)
        }

        if zeros > 16 * zeroRuns
        {
            try .endBlock(scan, table, [])
        }
    }

    mtd endBlock(scan: *const JpegScan, table: u32, bits: [..] const u8) fail
    {
        try .extendRun(table, bits)
        if not scan.first
        {
            try .endRun()
        }
    }

    // Writes one more bit of the known coefficients, and the coefficients that appear with it.
    mtd refineBlock(scan: *const JpegScan, slot: u32, block: [..] const s16) fail
    {
        if not scan.first
        {
            .putBits(cast #bit(u32, cast(s32, block[0]) >> scan.low) & 1, 1)
            if not scan.last
            {
                return
            }
        }

        let table  = scan.highTables[slot]
        let start  = Math.max(scan.first, 1)
        var levels: [64] u32
        var newest = 0_u32
        for k in start to scan.last
        {
            levels[k] = cast(u32, Math.abs(cast(s32, block[Jpg.ZigzagToTransposed[k]]))) >> scan.low
            if levels[k] == 1
            {
                newest = k
            }
        }

        var bits: [64] u8
        var count = 0_u32
        var zeros = 0_u32
        for k in start to scan.last
        {
            let level = levels[k]
            if not level
            {
                zeros += 1
                continue
            }

            while zeros > 15 and k <= newest
            {
                try .endRun()
                try .putZeroRuns(table, 1)
                zeros -= 16
                .putFlags(bits[until count])
                count = 0
            }

            if level > 1
            {
                bits[count] = cast(u8, level & 1)
                count       += 1
                continue
            }

            try .endRun()
            try .putSymbol(.High, table, (zeros << 4) | 1)
            .putBits(cast(u32, block[Jpg.ZigzagToTransposed[k]] > 0), 1)
            .putFlags(bits[until count])
            count = 0
            zeros = 0
        }

        if zeros or count
        {
            try .endBlock(scan, table, bits[until count])
        }
    }

    mtd putFlags(bits: [..] const u8)
    {
        for bit in bits
        {
            .putBits(bit, 1)
        }
    }

    // Checks a scan against the kind of the frame and the tables defined so far.
    mtd const checkScan(scan: *const JpegScan) fail
    {
        if scan.first > scan.last or (scan.first and scan.count > 1)
        {
            fail InvalidFormatError{"JPEG reconstruction scan has an invalid frequency range"}
        }

        for slot in scan.count
        {
            if not scan.first and not scan.high and not .codes[0][scan.lowTables[slot]].isDefined or scan.last and not .codes[1][scan.highTables[slot]].isDefined
            {
                fail InvalidFormatError{"JPEG reconstruction scan names an undefined Huffman table"}
            }
        }
    }

    mtd writeScan() fail
    {
        let stored = ref .data.scans[.scan]
        .scan += 1
        .addWord(6 + 2 * stored.count)
        .output.add(cast(u8, stored.count))
        for slot in stored.count
        {
            .output.add(cast(u8, .data.components[stored.components[slot]].id))
            .output.add(cast(u8, (stored.lowTables[slot] << 4) | stored.highTables[slot]))
        }

        .output.add(cast(u8, stored.first))
        .output.add(cast(u8, stored.last))
        .output.add(cast(u8, (stored.high << 4) | stored.low))

        // The selection of a baseline scan has no effect.
        var scan = deref stored
        if not .progressive
        {
            scan.first = 0
            scan.last  = 63
            scan.high  = 0
            scan.low   = 0
        }

        try .checkScan(ref scan)

        // A scan of several components groups their blocks; one of a single component has its own grid.
        let single  = scan.count == 1
        let frame   = .frame
        let across  = 8_u32 << frame.chromaMost[0]
        let down    = 8_u32 << frame.chromaMost[1]
        let columns = divideUp(frame.codedWidth * (single ? .samplingOf(scan.components[0], 0) : 1), across)
        let rows    = divideUp(frame.codedHeight * (single ? .samplingOf(scan.components[0], 1) : 1), down)
        var channels: [3] u32
        var wide:     [3] u32
        var tall:     [3] u32
        for slot in scan.count
        {
            let component = scan.components[slot]
            channels[slot] = .channelOf(component)
            wide[slot]     = single ? 1 : .samplingOf(component, 0)
            tall[slot]     = single ? 1 : .samplingOf(component, 1)
        }

        .averages = [0, 0, 0]
        var index = 0_u32     // Number of the block in the scan.
        var reset = 0_u64
        var extra = 0_u64
        var left  = .interval
        var next  = 0_u32
        for y in rows
        {
            for x in columns
            {
                if .interval and not left
                {
                    try .endRun()
                    try .padByte()
                    .output.add(0xFF)
                    .output.add(cast(u8, MarkerRestart + next))
                    next      = (next + 1) & 7
                    left      = .interval
                    .averages = [0, 0, 0]
                }

                for slot in scan.count
                {
                    let channel = channels[slot]
                    let values  = .source.values[channel].toSlice()
                    let stride  = cast(u64, .source.columns[channel])
                    for cell in wide[slot] * tall[slot]
                    {
                        let row    = cast(u64, y) * tall[slot] + cell / wide[slot]
                        let column = cast(u64, x) * wide[slot] + cell % wide[slot]
                        let first  = (row * stride + column) * 64
                        let block  = values[first until first + 64]
                        if reset < scan.resets.count and scan.resets[reset] == index
                        {
                            try .endRun()
                            reset += 1
                        }

                        var zeroRuns = 0_u32
                        if extra < scan.zeroRuns.count and scan.zeroRuns[extra].block == index
                        {
                            zeroRuns = scan.zeroRuns[extra].count
                            extra    += 1
                        }

                        if scan.high
                        {
                            try .refineBlock(ref scan, slot, block)
                        }
                        else
                        {
                            try .putBlock(ref scan, slot, block, zeroRuns)
                        }

                        index += 1
                    }
                }

                left -= #wrap 1
            }
        }

        try .endRun()
        try .padByte()
    }

    mtd writeFrame() fail
    {
        let count = cast(u32, .data.components.count)
        .addWord(8 + 3 * count)
        .output.add(8)
        .addWord(.frame.codedHeight)
        .addWord(.frame.codedWidth)
        .output.add(cast(u8, count))
        for component, i in .data.components
        {
            let index = cast(u32, i)
            .output.add(cast(u8, component.id))
            .output.add(cast(u8, (.samplingOf(index, 0) << 4) | .samplingOf(index, 1)))
            .output.add(cast(u8, .data.tables[component.table].index))
        }
    }

    // Returns the channel whose divisors a table holds. An unused table repeats the previous one.
    mtd const channelOfTable(index: u64)->u32 fail
    {
        for i in reversed(index + 1)
        {
            // Components that share a table have equal divisors.
            for component in reversed(cast(u32, .data.components.count)) where .data.components[component].table == i
            {
                return .channelOf(component)
            }
        }

        fail InvalidFormatError{"JPEG reconstruction data does not use its first quantization table"}
    }

    mtd writeTables() fail
    {
        let first = .output.count
        .addWord(0)
        for
        {
            if .table >= .data.tables.count
            {
                fail InvalidFormatError{"JPEG reconstruction data lacks a quantization table"}
            }

            let table = .data.tables[.table]
            let steps = .steps[64 * cast(u64, try .channelOfTable(.table)) to]
            .table += 1
            .output.add(cast(u8, (cast(u32, table.isWide) << 4) | table.index))
            for position in Jpg.ZigzagToTransposed
            {
                let step = cast(u32, steps[position])
                if step > (table.isWide ? 0xFFFF_u32 : 0xFF_u32)
                {
                    fail InvalidFormatError{"JPEG XL quantization step exceeds the range of a JPEG"}
                }

                if table.isWide
                {
                    .addWord(step)
                }
                else
                {
                    .output.add(cast(u8, step))
                }
            }

            if table.isLast
            {
                break
            }
        }

        .closeSegment(first)
    }

    mtd closeSegment(first: u64)
    {
        let size = .output.count - first
        .output[first]     = cast(u8, size >> 8 & 0xFF)
        .output[first + 1] = cast(u8, size & 0xFF)
    }

    // Defines the Huffman tables of the next segment and returns its bytes.
    mtd defineSegmentCodes()->Array!{u8} fail
    {
        var segment: #returntype
        for
        {
            if .code >= .data.codes.count
            {
                fail InvalidFormatError{"JPEG reconstruction data lacks a Huffman table"}
            }

            let code = ref .data.codes[.code]
            .code += 1
            if not code.symbols.count
            {
                break     // A segment without tables.
            }

            segment.add(cast(u8, code.slot))
            var longest = 1_u32
            for size in 1_u32 to 16 where code.counts[size]
            {
                longest = size
            }

            // The reserved code of all ones is not listed.
            for size in 1_u32 to 16
            {
                segment.add(cast(u8, code.counts[size] - cast(u32, size == longest)))
            }

            let last = code.symbols.count - 1
            for symbol in code.symbols.toSlice()[until last]
            {
                segment.add(cast(u8, symbol))
            }

            .codes[(code.slot >> 4) & 1][code.slot & 15] = try defineCodes(code)
            if code.isLast
            {
                break
            }
        }

        return segment
    }

    mtd writeCodes() fail
    {
        let segment = try .defineSegmentCodes()
        .addWord(cast(u32, segment.count) + 2)
        .output.add(segment.toSlice())
    }

    mtd writeAll() fail
    {
        .output.add(0xFF)
        .output.add(0xD8)
        for marker in .data.markers
        {
            let kind = cast(u32, marker)
            if kind == MarkerGap
            {
                .output.add(.data.gaps[.gap].bytes.toSlice())
                .gap += 1
                continue
            }

            .output.add(0xFF)
            if kind & 0xF0 == MarkerApp
            {
                .output.add(.data.apps[.app].bytes.toSlice())
                .app += 1
                continue
            }

            if kind == MarkerComment
            {
                .output.add(.data.comments[.comment].bytes.toSlice())
                .comment += 1
                continue
            }

            .output.add(marker)
            switch kind
            {
            case MarkerFrame, MarkerExtended, MarkerProgressive:
                .progressive = kind == MarkerProgressive
                try .writeFrame()

            case MarkerHuffman:
                try .writeCodes()

            case MarkerQuantization:
                try .writeTables()

            case MarkerScan:
                try .writeScan()

            case MarkerInterval:
                .interval = .data.interval
                .addWord(4)
                .addWord(.interval)

            case MarkerRestart until MarkerEnd, MarkerEnd:
                break

            default:
                fail InvalidFormatError{"JPEG reconstruction data has an unknown marker"}
            }
        }

        .output.add(.data.tail.toSlice())
    }
}

// Assigns the codes of the listed symbols in order, shortest first.
func defineCodes(code: *const JpegHuffmanCode)->JpegCodeTable fail
{
    var table = JpegCodeTable{isDefined: true}
    var next  = 0_u32
    var index = 0_u64
    for size in 1_u32 to 16
    {
        next <<= 1
        for _ in code.counts[size]
        {
            if next >= 1_u32 << size or index >= code.symbols.count
            {
                fail InvalidFormatError{"JPEG reconstruction data has an oversized Huffman code"}
            }

            let symbol = code.symbols[index]
            if symbol < 256
            {
                table.sizes[symbol] = cast(u8, size)
                table.codes[symbol] = cast(u16, next)
            }

            next  += 1
            index += 1
        }
    }

    return table
}

// Gives the segments that share their content with the JPEG XL file their bytes.
func completeSegments(data: *JpegData, view: *const Container, profile: [..] const u8) fail
{
    var left = profile
    for ref app in data.apps where app.kind != .Stored
    {
        let needed  = app.size - app.bytes.count
        var content = left
        switch #complete app.kind
        {
        case .Stored:
            break

        case .Icc:
            content = left[until Math.min(needed, left.count)]
            left    = left[content.count to]

        case .Exif:
            content = view.exif.toSlice()

        case .Xmp:
            content = view.xmp.toSlice()
        }

        if content.count != needed
        {
            fail InvalidFormatError{"JPEG XL metadata does not fit the original JPEG"}
        }

        app.bytes.add(content)
    }
}

// Returns whether a JPEG XL file holds the data that restores its original JPEG file.
//
// Only the container is read, so [[Pixel.Jxl.reconstructJpeg]] can still find damaged data.
public func hasOriginalJpeg(buffer: [..] const u8)->bool fail
{
    var joined: Array!{u8}
    let view = try openContainer(buffer, ref joined, {})
    return view.jpeg.count != 0
}

// Restores the JPEG file that a JPEG XL file was made from, byte for byte.
//
// This does not decode the picture: lossless conversion keeps the coefficients of the JPEG and, beside
// them, its markers, tables and metadata. A file without this data fails with
// [[Core.Errors.UnsupportedFormatError]]; test it first with [[Pixel.Jxl.hasOriginalJpeg]].
//
// ```swag
// using Core, Pixel
//
// let packed = try File.readAllBytes("photo.jxl")
// if try Jxl.hasOriginalJpeg(packed.toSlice())
// {
//     let original = try Jxl.reconstructJpeg(packed.toSlice())
//     try File.writeAllBytes("photo.jpg", original.toSlice())
// }
// ```
public func reconstructJpeg(buffer: [..] const u8, options: DecodeOptions = {})->Array!{u8} fail
{
    var joined: Array!{u8}
    let view = try openContainer(buffer, ref joined, options)
    if not view.jpeg.count
    {
        fail UnsupportedFormatError{"JPEG XL file does not hold an original JPEG"}
    }

    var data: JpegData
    try data.read(view.jpeg.of(buffer))
    let bytes = view.bytes(buffer, ref joined)
    var stream: Codestream
    try stream.open(bytes, "", "", options)
    var profile: [..] const u8 = ""
    for ref entry in stream.metadata where entry.isTag("ICC")
    {
        profile = entry.value.toSlice()
    }

    try completeSegments(ref data, ref view, profile)
    let header = ref stream.header
    var input  = BitInput{bytes, stream.offset}
    let entry  = try readFrameEntry(ref input, header, false)
    let frame  = ref entry.header
    if header.xyb or
       frame.kind != .Regular or
       frame.modular or
       frame.color == .Xyb or
       frame.upsampling != 1 or
       frame.flags & FrameSharedLow or
       frame.codedWidth > 0xFFFF or
       frame.codedHeight > 0xFFFF
    {
        fail InvalidFormatError{"JPEG XL frame does not hold the coefficients of a JPEG"}
    }

    // The coefficients take 16 bits for each of the three channels.
    try options.checkImage(cast(s32, frame.blockWidth * 8), cast(s32, frame.blockHeight * 8), .RGB16)
    var coefficients: JpegCoefficients
    coefficients.allocate(frame)
    var work: FrameWork
    try work.read(header, frame, bytes, entry.sections.toSlice(), ref stream.playback, ref coefficients)
    let steps = work.blocks.matrices.steps.toSlice()
    if frame.color == .Direct
    {
        coefficients.offsetLow(steps)
    }

    var writer = JpegWriter{ref data, frame, ref coefficients, steps, data.firstPad}
    try writer.writeAll()
    return #move writer.output
}
