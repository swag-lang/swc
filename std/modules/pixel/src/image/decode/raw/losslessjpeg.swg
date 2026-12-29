//! Format: Lossless JPEG strips in DNG sensor directories.
//! Supported: Huffman-coded SOF3 Bayer scans with one or two samples and optional row-aligned restarts.
//! Tiled LinearRaw RGB uses three samples and predictor seven.
//! Sony lossless ARW tiles store the four photosites of each Bayer cell together.
//! Canon CR2 Bayer strips pack vertical sensor slices into a two- or four-component scan.
//! Canon EOS 40D sRAW uses lossless JPEG with two luma samples per chroma pair.
//! Role: Reconstructs stored integer samples from their spatial prediction differences.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

private const LosslessLookahead = 12_u32

// RGB tiles use three tables, with mostly short residual codes.
private const LinearRgbLookahead = 10_u32
private const CompleteDifference = 0x20_u32

private struct LosslessHuffman
{
    lookup:  [1 << LosslessLookahead] u32
    firstCode, count, firstSymbol: [17] u32
    symbols: [17] u8
    defined: bool
}

private impl LosslessHuffman
{
    mtd read!{Lookahead: u32}(bytes: [..] const u8)->u32 fail
    {
        if bytes.count < 17
        {
            fail InvalidFormatError{"lossless JPEG Huffman table is truncated"}
        }

        Swag.init(me, 1)
        var code, index: u32
        for length in 1 to 16
        {
            let count = cast(u32, bytes[length - 1])
            if count > 17 - index or code + count > (1_u32 << length)
            {
                fail InvalidFormatError{"lossless JPEG Huffman codes exceed the table"}
            }

            .firstCode[length]   = code
            .firstSymbol[length] = index
            .count[length]       = count
            code                 = (code + count) << 1
            index                += count
        }

        if not index or index > bytes.count - 16
        {
            fail InvalidFormatError{"lossless JPEG Huffman symbols are missing"}
        }

        for symbolIndex in index
        {
            let symbol = bytes[16 + symbolIndex]
            if symbol > 16
            {
                fail InvalidFormatError{"lossless JPEG Huffman difference category is invalid"}
            }

            .symbols[symbolIndex] = symbol
        }

        for length in 1 to Lookahead
        {
            let extra = Lookahead - length
            for indexInGroup in .count[length]
            {
                let key      = (.firstCode[length] + indexInGroup) << extra
                let category = cast(u32, .symbols[.firstSymbol[length] + indexInGroup])
                if category == 16 or not category
                {
                    let amplitude = category == 16 ? 0x80000000_u32 : 0_u32
                    for suffix in 1_u32 << extra
                    {
                        .lookup[key + suffix] = amplitude | CompleteDifference | length
                    }
                }
                else if category <= extra
                {
                    let suffixBits = extra - category
                    for amplitude in 1_u32 << category
                    {
                        let value = amplitude < 1_u32 << (category - 1) ?
                                    cast(s32, amplitude) - cast(s32, (1_u32 << category) - 1) : cast(s32, amplitude)
                        let packed = ((cast #bit(u32, value) & 0xFFFF) << 16) |
                                     CompleteDifference |
                                     (length + category)
                        let index = key + (amplitude << suffixBits)
                        for suffix in 1_u32 << suffixBits
                        {
                            .lookup[index + suffix] = packed
                        }
                    }
                }
                else
                {
                    let packed = length | (category << 8)
                    for suffix in 1_u32 << extra
                    {
                        .lookup[key + suffix] = packed
                    }
                }
            }
        }

        .defined = true
        return index + 16
    }
}

private struct LosslessEntropy
{
    bytes: [..] const u8
    next:  u64
    bits:  u64     // Available bits occupy the high end. The unused low bits are zero.
    count: u32
}

private impl LosslessEntropy
{
    #[Swag.Inline]
    mtd fill(need: u32) fail
    {
        if .count >= need
        {
            return
        }

        let remaining = .bytes.count - .next

        // Requests are at most 15 bits, so six more bytes fit the reservoir.
        if remaining >= 8
        {
            let word    = Slice.loadAt!{u64}(.bytes, .next)
            let lowOnes = (word & 0x7F7F7F7F7F7F7F7F_u64) + 0x0101010101010101_u64
            let markers = Math.littleEndianToNative(word & lowOnes & 0x8080808080808080_u64)

            // The final two bytes in the load are outside this refill.
            if (markers & 0x0000808080808080_u64) == 0
            {
                .bits  = .bits | ((Math.bigEndianToNative(word) & 0xFFFFFFFFFFFF0000_u64) >> .count)
                .count += 48
                .next  += 6
                return
            }

            if (markers & 0x80808080_u64) == 0
            {
                .bits  = .bits | ((Math.bigEndianToNative(word) & 0xFFFFFFFF00000000_u64) >> .count)
                .count += 32
                .next  += 4
                return
            }
        }
        else if remaining >= 4
        {
            let word    = Slice.loadAt!{u32}(.bytes, .next)
            let lowOnes = (word & 0x7F7F7F7F) + 0x01010101
            if (word & lowOnes & 0x80808080) == 0
            {
                .bits  = .bits | (cast(u64, Math.bigEndianToNative(word)) << (32 - .count))
                .count += 32
                .next  += 4
                return
            }
        }

        // Grab two ordinary entropy bytes together. Stuffed bytes use the bounded slow path.
        if .bytes.count - .next >= 2
        {
            let first  = cast(u32, .bytes[.next])
            let second = cast(u32, .bytes[.next + 1])
            if first != 0xFF and second != 0xFF
            {
                .bits  = .bits | (cast(u64, (first << 8) | second) << (48 - .count))
                .count += 16
                .next  += 2
                return
            }
        }

        while .count < need and .next < .bytes.count
        {
            let value = .bytes[.next]
            .next += 1
            if value == 0xFF
            {
                if .next == .bytes.count or .bytes[.next] != 0
                {
                    fail InvalidFormatError{"lossless JPEG scan contains an unexpected marker"}
                }

                .next += 1
            }

            .bits  = .bits | (cast(u64, value) << (56 - .count))
            .count += 8
        }
    }

    #[Swag.Inline]
    mtd read(need: u32)->u32 fail
    {
        try .fill(need)
        if .count < need
        {
            fail InvalidFormatError{"lossless JPEG scan ends before all samples"}
        }

        let value = cast(u32, .bits >> (64 - need))
        .bits  = .bits << #wrap need
        .count -= need
        return value
    }

    #[Swag.Inline]
    mtd readDifference!{Lookahead: u32 = LosslessLookahead}(table: *const LosslessHuffman)->s32 fail
    {
        try .fill(Lookahead)
        var category: u32
        if .count >= Lookahead
        {
            let prefix = cast(u32, .bits >> (64 - Lookahead))
            let packed = table.lookup[prefix]
            if packed & CompleteDifference
            {
                .bits  = .bits << #wrap (packed & 31)
                .count -= packed & 31
                return cast #bit(s32, packed) >> 16
            }

            if packed
            {
                .bits  = .bits << #wrap (packed & 31)
                .count -= packed & 31
                return try .readAmplitude(packed >> 8)
            }
        }

        var code: u32
        for length in 1 to 16
        {
            code = (code << 1) | try .read(1)
            let first = table.firstCode[length]
            if code >= first and code - first < table.count[length]
            {
                category = table.symbols[table.firstSymbol[length] + code - first]
                return try .readAmplitude(category)
            }
        }

        fail InvalidFormatError{"lossless JPEG scan contains an undefined Huffman code"}
    }

    #[Swag.Inline]
    mtd reconstructSample!{Lookahead: u32 = LosslessLookahead}(table: *const LosslessHuffman, prediction: s32, limit: u32)->s32 fail
    {
        let sample = cast #bit(u32, prediction + try .readDifference!{Lookahead}(table)) & 65535
        if sample >= limit
        {
            fail InvalidFormatError{"lossless JPEG sample exceeds its precision"}
        }

        return cast(s32, sample)
    }

    #[Swag.Inline]
    mtd readAmplitude(category: u32)->s32 fail
    {
        if not category
        {
            return 0
        }

        if category == 16
        {
            return -32768
        }

        let amplitude = try .read(category)
        if amplitude < (1_u32 << (category - 1))
        {
            return cast(s32, amplitude) - cast(s32, (1_u32 << category) - 1)
        }

        return cast(s32, amplitude)
    }
}

private struct LosslessFrame
{
    width, height, bitDepth, predictor, pointTransform: u32
    components:      u32
    componentIds, dcSelectors: [4] u8
    tables:          [4] LosslessHuffman
    entropy:         LosslessEntropy
    restartInterval: u32
}

private impl LosslessFrame
{
    mtd readFrame!{MaxComponents: u32, CanonSmall: bool}(bytes: [..] const u8) fail
    {
        if bytes.count < 6
        {
            fail InvalidFormatError{"lossless JPEG frame header is truncated"}
        }

        let components = cast(u32, bytes[5])
        if not components or components > MaxComponents
        {
            fail UnsupportedFormatError{"lossless JPEG frame has unsupported sample components"}
        }

        if bytes.count != 6 + 3 * components or .width
        {
            fail InvalidFormatError{"lossless JPEG has an invalid frame header"}
        }

        for component in components
        {
            let at       = 6 + 3 * component
            let sampling = CanonSmall and not component ? 0x21 : 0x11
            if bytes[at + 1] != sampling or bytes[at + 2] != 0
            {
                fail UnsupportedFormatError{"DNG lossless JPEG needs unsampled integer pixels"}
            }

            .componentIds[component] = bytes[at]
            for previous in component
            {
                if .componentIds[component] == .componentIds[previous]
                {
                    fail InvalidFormatError{"lossless JPEG frame repeats a sample component"}
                }
            }
        }

        .components = components
        .bitDepth   = bytes[0]
        .height     = Tiff.rd16(bytes, 1, false)
        .width      = Tiff.rd16(bytes, 3, false)
        if .bitDepth < 2 or .bitDepth > 16 or not .width or not .height
        {
            fail InvalidFormatError{"lossless JPEG frame dimensions or precision are out of range"}
        }
    }

    mtd readTables!{Lookahead: u32}(bytes: [..] const u8) fail
    {
        var offset: u64
        while offset < bytes.count
        {
            let selector = bytes[offset]
            if selector > 3
            {
                fail UnsupportedFormatError{"DNG lossless JPEG accepts only DC Huffman tables"}
            }

            offset += 1 + try .tables[selector].read!{Lookahead}(bytes[offset + 1 until bytes.count])
        }
    }

    mtd readScan(bytes: [..] const u8) fail
    {
        let predictionAt = 1 + .components * 2
        if not .width or
           bytes.count != predictionAt + 3 or
           bytes[0] != .components or
           bytes[predictionAt + 1] != 0 or
           bytes[predictionAt + 2] >> 4
        {
            fail InvalidFormatError{"lossless JPEG scan header disagrees with the frame"}
        }

        for component in .components
        {
            let at = 1 + component * 2
            if bytes[at] != .componentIds[component]
            {
                fail InvalidFormatError{"lossless JPEG scan component order disagrees with the frame"}
            }

            let table    = bytes[at + 1]
            let selector = table >> 4
            if table & 15 or selector >= 4 or not .tables[selector].defined
            {
                fail InvalidFormatError{"lossless JPEG scan references an undefined Huffman table"}
            }

            .dcSelectors[component] = selector
        }

        .predictor      = bytes[predictionAt]
        .pointTransform = bytes[predictionAt + 2] & 15
        if not .predictor or .predictor > 7 or .pointTransform >= .bitDepth
        {
            fail InvalidFormatError{"lossless JPEG predictor or point transform is out of range"}
        }
    }

    func open!{Lookahead: u32 = LosslessLookahead, MaxComponents: u32 = 3, CanonSmall: bool = false}(bytes: [..] const u8)->LosslessFrame fail
    {
        if bytes.count < 4 or
           bytes[0] != 0xFF or
           bytes[1] != 0xD8 or
           bytes[bytes.count - 2] != 0xFF or
           bytes[bytes.count - 1] != 0xD9
        {
            fail InvalidFormatError{"lossless JPEG needs start and end markers"}
        }

        var result: #returntype = {entropy: {bytes: bytes}}
        var offset = 2_u64
        let end    = bytes.count - 2
        for _ in 256
        {
            if end - offset < 4 or bytes[offset] != 0xFF
            {
                fail InvalidFormatError{"lossless JPEG marker header is truncated"}
            }

            while offset < end and bytes[offset] == 0xFF
            {
                offset += 1
            }

            if end - offset < 3
            {
                fail InvalidFormatError{"lossless JPEG marker length is truncated"}
            }

            let marker = bytes[offset]
            let length = Tiff.rd16(bytes, offset + 1, false)
            if length < 2 or length > end - offset - 1
            {
                fail InvalidFormatError{"lossless JPEG marker extends beyond the strip"}
            }

            let segmentEnd = offset + 1 + length
            let segment    = bytes[offset + 3 until segmentEnd]
            switch marker
            {
            case 0xC3:
                try result.readFrame!{MaxComponents, CanonSmall}(segment)

            case 0xC4:
                try result.readTables!{Lookahead}(segment)

            case 0xDA:
                try result.readScan(segment)
                if result.restartInterval % result.width
                {
                    fail UnsupportedFormatError{"DNG lossless JPEG restart intervals must align with rows"}
                }

                var payloadEnd = end
                while payloadEnd > segmentEnd and bytes[payloadEnd - 1] == 0xFF
                {
                    payloadEnd -= 1
                }

                result.entropy.bytes = bytes[segmentEnd until payloadEnd]
                return result

            case 0xDD:
                if segment.count != 2
                {
                    fail InvalidFormatError{"lossless JPEG restart interval has an invalid length"}
                }

                result.restartInterval = Tiff.rd16(segment, 0, false)

            default:
                if (marker < 0xE0 or marker > 0xEF) and marker != 0xFE
                {
                    fail UnsupportedFormatError{"DNG strip is not supported lossless JPEG"}
                }
            }

            offset = segmentEnd
        }

        fail UnsupportedFormatError{"lossless JPEG header has too many markers"}
    }

    mtd reconstruct!{Predictor: u32}(destination: [..] u16) fail
    {
        let table    = ref .tables[.dcSelectors[0]]
        let bitDepth = .bitDepth - .pointTransform
        let start    = 1 << (bitDepth - 1)
        let limit    = 1_u32 << bitDepth
        let shift    = .pointTransform

        for y in .height
        {
            try Jpg.checkDecodeCancellation()

            let current  = destination[cast(u64, y) * .width until cast(u64, y + 1) * .width]
            let previous = y ? destination[cast(u64, y - 1) * .width until cast(u64, y) * .width] : current
            let first    = y ? cast(s32, previous[0] >> shift) : start
            let sample   = cast #bit(u32, first + try .entropy.readDifference(table)) & 65535
            if sample >= limit
            {
                fail InvalidFormatError{"lossless JPEG sample exceeds its precision"}
            }

            current[0] = cast(u16, sample << shift)
            for x in 1 until .width
            {
                let left       = cast(s32, current[x - 1] >> shift)
                var prediction = left
                if y
                {
                    let above  = cast(s32, previous[x] >> shift)
                    let corner = cast(s32, previous[x - 1] >> shift)
                    #static switch Predictor
                    {
                    case 2: prediction = above
                    case 3: prediction = corner
                    case 4: prediction = left + above - corner
                    case 5: prediction = left + ((above - corner) >> 1)
                    case 6: prediction = above + ((left - corner) >> 1)
                    case 7: prediction = (left + above) >> 1
                    }
                }

                let sample = cast #bit(u32, prediction + try .entropy.readDifference(table)) & 65535
                if sample >= limit
                {
                    fail InvalidFormatError{"lossless JPEG sample exceeds its precision"}
                }

                current[x] = cast(u16, sample << shift)
            }
        }
    }

    mtd reconstructPairs!{Predictor: u32}(destination: [..] u16) fail
    {
        let firstTable  = ref .tables[.dcSelectors[0]]
        let secondTable = ref .tables[.dcSelectors[1]]
        let bitDepth    = .bitDepth - .pointTransform
        let start       = 1 << (bitDepth - 1)
        let limit       = 1_u32 << bitDepth
        let shift       = .pointTransform

        // Each component predicts from its own samples. Store the two lanes side by side in the Bayer row.
        let rowSamples = .width * 2

        for y in .height
        {
            try Jpg.checkDecodeCancellation()

            let current  = destination[cast(u64, y) * rowSamples until cast(u64, y + 1) * rowSamples]
            let previous = y ? destination[cast(u64, y - 1) * rowSamples until cast(u64, y) * rowSamples] : current
            var first    = start
            var second   = start
            if y
            {
                first  = cast(s32, previous[0] >> shift)
                second = cast(s32, previous[1] >> shift)
            }

            first      = try .entropy.reconstructSample(firstTable, first, limit)
            second     = try .entropy.reconstructSample(secondTable, second, limit)
            current[0] = cast(u16, first << shift)
            current[1] = cast(u16, second << shift)
            for x in 1 until .width
            {
                let sample = x * 2
                var firstPrediction  = first
                var secondPrediction = second
                #static if Predictor != 1
                {
                    if y
                    {
                        firstPrediction  = predictLosslessPair!{Predictor}(first, previous[sample] >> shift, previous[sample - 2] >> shift)
                        secondPrediction = predictLosslessPair!{Predictor}(second, previous[sample + 1] >> shift, previous[sample - 1] >> shift)
                    }
                }

                first               = try .entropy.reconstructSample(firstTable, firstPrediction, limit)
                second              = try .entropy.reconstructSample(secondTable, secondPrediction, limit)
                current[sample]     = cast(u16, first << shift)
                current[sample + 1] = cast(u16, second << shift)
            }
        }
    }

    mtd reconstructScan!{Predictor: u32}(destination: [..] u16) fail
    {
        if .components == 1
        {
            try .reconstruct!{Predictor}(destination)
        }
        else
        {
            try .reconstructPairs!{Predictor}(destination)
        }
    }
}

#[Swag.Inline]
private func predictLosslessPair!{Predictor: u32}(left: s32, aboveWord, cornerWord: u16)->s32
{
    let above  = cast(s32, aboveWord)
    let corner = cast(s32, cornerWord)
    #static switch Predictor
    {
    case 2:  return above
    case 3:  return corner
    case 4:  return left + above - corner
    case 5:  return left + ((above - corner) >> 1)
    case 6:  return above + ((left - corner) >> 1)
    case 7:  return (left + above) >> 1
    default: return left
    }
}

private impl LosslessFrame
{
    mtd const checkGeometry(sampleCount: u64, bits, rowWidth: u32) fail
    {
        if .components > 2
        {
            fail UnsupportedFormatError{"DNG Bayer lossless JPEG needs one or two sample components"}
        }

        if cast(u64, .width) * .height * .components != sampleCount or
           .bitDepth != bits or
           (.components == 2 and .width * 2 != rowWidth)
        {
            fail InvalidFormatError{"lossless JPEG frame geometry differs from the DNG strip"}
        }
    }

    #[Swag.Inline]
    mtd reconstructInterval(destination: [..] u16) fail
    {
        switch .predictor
        {
        case 1: try .reconstructScan!{1}(destination)
        case 2: try .reconstructScan!{2}(destination)
        case 3: try .reconstructScan!{3}(destination)
        case 4: try .reconstructScan!{4}(destination)
        case 5: try .reconstructScan!{5}(destination)
        case 6: try .reconstructScan!{6}(destination)
        case 7: try .reconstructScan!{7}(destination)
        }

        // Writers commonly use either zero or one padding bits in the last byte.
        if .entropy.count > 7 or .entropy.next != .entropy.bytes.count
        {
            fail InvalidFormatError{"lossless JPEG has surplus coded sample data"}
        }
    }

    mtd const restartRanges(intervals: u32)->Array!{ByteRange} fail
    {
        let bytes = .entropy.bytes
        var result: #returntype
        result.reserve(intervals)
        var position, start: u64
        while position < bytes.count
        {
            let next = Slice.findLinear(bytes[position to], 0xFF_u8)
            if next == U64.Max
            {
                break
            }

            let boundary = position + next
            position = boundary + 1
            while position < bytes.count and bytes[position] == 0xFF
            {
                position += 1
            }

            if position == bytes.count
            {
                fail InvalidFormatError{"lossless JPEG restart marker is truncated"}
            }

            let marker = bytes[position]
            position += 1
            if not marker
            {
                continue
            }

            if marker != 0xD0 + cast(u8, result.count & 7) or result.count + 1 >= intervals
            {
                fail InvalidFormatError{"lossless JPEG has an unexpected restart marker"}
            }

            result.add({start, boundary - start})
            start = position
            try Jpg.checkDecodeCancellation()
        }

        if result.count + 1 != intervals
        {
            fail InvalidFormatError{"lossless JPEG is missing restart markers"}
        }

        result.add({start, bytes.count - start})
        return #move result
    }

    // `destination` starts with the first row of the range `first`.
    mtd const reconstructRestartRanges(destination: [..] u16, ranges: [..] const ByteRange, rows: u32, first, last: u64) fail
    {
        let rowSamples = cast(u64, .width) * .components
        let bytes      = .entropy.bytes

        // Copy the Huffman tables once per lane so the sequential decoder's state stays private.
        var decoder = deref me
        for interval in first until last
        {
            let row   = cast(u32, interval) * rows
            let range = ranges[interval]
            decoder.height  = Math.min(rows, .height - row)
            decoder.entropy = {bytes: bytes[range.offset until range.offset + range.length]}
            try decoder.reconstructInterval(destination[(interval - first) * rows * rowSamples until])
        }
    }

    // A scan without restarts does not need to prepare ranges or worker tasks.
    #[Swag.NoInline]
    mtd const reconstructRestarted(destination: [..] u16, useWorkers: bool) fail
        where lends destination
        where lends me
    {
        try Jpg.checkDecodeCancellation()
        let rows      = .restartInterval / .width
        let intervals = 1 + (.height - 1) / rows
        let ranges    = try .restartRanges(intervals)
        let spans     = ranges.toSlice()
        let samples   = cast(u64, .width) * .height * .components
        const MinParallelSamples = 4 * 1024 * 1024
        const MaxLanes = 4_u32
        let lanes = useWorkers and samples >= MinParallelSamples ?
                    Math.min(ranges.count, cast(u64, Math.min(Swag.workerCount(), MaxLanes))) : 1_u64
        if lanes < 2
        {
            try .reconstructRestartRanges(destination, spans, rows, 0, ranges.count)
            return
        }

        // Each interval resets its predictors and writes a disjoint span of rows.
        let frame = me
        let unit  = cast(u64, rows) * .width * .components
        var parts = Swag.lanesOf(destination, unit, lanes)
        let mine  = parts.take()
        var group: Swag.TaskGroup
        for lane in 1 until parts.count()
        {
            let part  = parts.take()
            let first = parts.firstRow(lane)
            let last  = parts.firstRow(lane + 1)
            group.spawn(func|frame, part, spans, rows, first, last|() fail
            {
                try frame.reconstructRestartRanges(part, spans, rows, first, last)
            })
        }

        try .reconstructRestartRanges(mine, spans, rows, 0, parts.firstRow(1))
        try group.join()
    }

    #[Swag.Inline]
    mtd reconstructImage(destination: [..] u16, useWorkers: bool) fail
        where lends destination
        where lends me
    {
        if .restartInterval and .restartInterval < cast(u64, .width) * .height
        {
            try .reconstructRestarted(destination, useWorkers)
            return
        }

        try .reconstructInterval(destination)
    }
}

private impl LosslessFrame
{
    mtd reconstructRgbRow!{HasPrevious: bool}(current: [..] u16, previous: [..] const u16) fail
    {
        let redTable   = ref .tables[.dcSelectors[0]]
        let greenTable = ref .tables[.dcSelectors[1]]
        let blueTable  = ref .tables[.dcSelectors[2]]
        let midpoint   = 1 << (.bitDepth - 1)
        let limit      = 1_u32 << .bitDepth
        var red        = try .entropy.reconstructSample!{LinearRgbLookahead}(redTable, HasPrevious ? cast(s32, previous[0]) : midpoint, limit)
        var green      = try .entropy.reconstructSample!{LinearRgbLookahead}(greenTable, HasPrevious ? cast(s32, previous[1]) : midpoint, limit)
        var blue       = try .entropy.reconstructSample!{LinearRgbLookahead}(blueTable, HasPrevious ? cast(s32, previous[2]) : midpoint, limit)
        current[0] = cast(u16, red)
        current[1] = cast(u16, green)
        current[2] = cast(u16, blue)

        for column in 1 until .width
        {
            let at = column * 3
            #static if HasPrevious
            {
                red   = (red + previous[at]) >> 1
                green = (green + previous[at + 1]) >> 1
                blue  = (blue + previous[at + 2]) >> 1
            }

            red             = try .entropy.reconstructSample!{LinearRgbLookahead}(redTable, red, limit)
            green           = try .entropy.reconstructSample!{LinearRgbLookahead}(greenTable, green, limit)
            blue            = try .entropy.reconstructSample!{LinearRgbLookahead}(blueTable, blue, limit)
            current[at]     = cast(u16, red)
            current[at + 1] = cast(u16, green)
            current[at + 2] = cast(u16, blue)
        }
    }

    mtd reconstructRgb(destination: [..] u16) fail
    {
        try Jpg.checkDecodeCancellation()
        try .reconstructRgbRow!{false}(destination, [])
        let rowSamples = .width * 3
        for row in 1 until .height
        {
            try Jpg.checkDecodeCancellation()
            let first = cast(u64, row) * rowSamples
            let rows  = Swag.splitAt(destination, first)
            try .reconstructRgbRow!{true}(rows.after, rows.before[first - rowSamples until])
        }
    }
}

internal func decodeDngLosslessJpegRgbInto(destination: [..] u16, bytes: [..] const u8, bits, width, height: u32) fail
{
    var frame = try LosslessFrame.open!{LinearRgbLookahead}(bytes)
    if frame.components != 3 or
       frame.width != width or
       frame.height != height or
       frame.bitDepth != bits or
       destination.count != cast(u64, frame.width) * frame.height * frame.components
    {
        fail InvalidFormatError{"lossless JPEG RGB frame differs from the DNG tile"}
    }

    if frame.predictor != 7 or frame.pointTransform or frame.restartInterval
    {
        fail UnsupportedFormatError{"DNG RGB lossless JPEG preview needs predictor seven with no restart or point transform"}
    }

    try frame.reconstructRgb(destination)
}

internal func decodeDngLosslessJpegInto(destination: [..] u16, bytes: [..] const u8, bits, rowWidth: u32) fail
    where lends destination
{
    var frame = try LosslessFrame.open(bytes)
    try frame.checkGeometry(destination.count, bits, rowWidth)
    try frame.reconstructImage(destination, false)
}

internal func decodeDngLosslessJpeg(bytes: [..] const u8, sampleCount: u64, bits: u32, rowWidth: u32 = 0)->Array!{u16} fail
{
    var frame = try LosslessFrame.open(bytes)
    try frame.checkGeometry(sampleCount, bits, rowWidth)
    var result: #returntype = {}
    #[Swag.Trusted("the frame has as many samples as the result, and it writes them all, or the function fails")]
    {
        result.resizeUninitialized(sampleCount)
    }

    try frame.reconstructImage(result.toSlice(), true)
    return #move result
}

private impl LosslessFrame
{
    #[Swag.NoInline]
    mtd readSonyBayerRowStart(table0, table1, table2, table3: *const LosslessHuffman, first0, first1, first2, first3: s32, limit: u32)->struct {lane0, lane1, lane2, lane3: s32} fail
    {
        let lane0 = try .entropy.reconstructSample(table0, first0, limit)
        let lane1 = try .entropy.reconstructSample(table1, first1, limit)
        let lane2 = try .entropy.reconstructSample(table2, first2, limit)
        let lane3 = try .entropy.reconstructSample(table3, first3, limit)
        return {lane0, lane1, lane2, lane3}
    }

    mtd reconstructSonyBayer!{SharedTable: bool}(output: Swag.Tile!{u16}) fail
    {
        let table0 = ref .tables[.dcSelectors[0]]
        let table1 = SharedTable ? table0 : ref .tables[.dcSelectors[1]]
        let table2 = SharedTable ? table0 : ref .tables[.dcSelectors[2]]
        let table3 = SharedTable ? table0 : ref .tables[.dcSelectors[3]]
        let limit  = 1_u32 << .bitDepth
        let middle = cast(s32, limit >> 1)
        var first0, first1, first2, first3 = middle
        for row in .height
        {
            try Jpg.checkDecodeCancellation()
            let top    = output[row * 2]
            let bottom = output[row * 2 + 1]

            // Predictor one keeps the first spatial sample of each color lane for the next row.
            let first = try .readSonyBayerRowStart(table0, table1, table2, table3, first0, first1, first2, first3, limit)
            first0    = first.lane0
            first1    = first.lane1
            first2    = first.lane2
            first3    = first.lane3
            top[0]    = cast(u16, first0)
            top[1]    = cast(u16, first1)
            bottom[0] = cast(u16, first2)
            bottom[1] = cast(u16, first3)

            var left0 = first0
            var left1 = first1
            var left2 = first2
            var left3 = first3
            for col in 1 until .width
            {
                left0 = try .entropy.reconstructSample(table0, left0, limit)
                left1 = try .entropy.reconstructSample(table1, left1, limit)
                left2 = try .entropy.reconstructSample(table2, left2, limit)
                left3 = try .entropy.reconstructSample(table3, left3, limit)
                let at = col * 2
                top[at]        = cast(u16, left0)
                top[at + 1]    = cast(u16, left1)
                bottom[at]     = cast(u16, left2)
                bottom[at + 1] = cast(u16, left3)
            }
        }
    }
}

internal func decodeSonyLosslessTile(output: Swag.Tile!{u16}, bytes: [..] const u8, bits, width, height: u32) fail
{
    // Sony fills up to fifteen bytes after EOI to align the TIFF tile on sixteen bytes.
    var length = bytes.count
    while length and bytes.count - length < 15 and bytes[length - 1] == 0xFF
    {
        length -= 1
    }

    var frame = try LosslessFrame.open!{LosslessLookahead, 4}(bytes[0 until length])
    if frame.components != 4 or
       frame.width * 2 != width or
       frame.height * 2 != height or
       output.width() != width or
       output.count() != height or
       frame.bitDepth != bits
    {
        fail InvalidFormatError{"Sony lossless JPEG frame differs from its Bayer tile"}
    }

    if frame.predictor != 1 or frame.pointTransform or frame.restartInterval
    {
        fail UnsupportedFormatError{"Sony lossless JPEG needs predictor one with no restart or point transform"}
    }

    if frame.dcSelectors[0] == frame.dcSelectors[1] and
       frame.dcSelectors[0] == frame.dcSelectors[2] and
       frame.dcSelectors[0] == frame.dcSelectors[3]
    {
        try frame.reconstructSonyBayer!{true}(output)
    }
    else
    {
        try frame.reconstructSonyBayer!{false}(output)
    }

    if frame.entropy.count > 7 or frame.entropy.next != frame.entropy.bytes.count
    {
        fail InvalidFormatError{"Sony lossless JPEG has surplus coded sample data"}
    }
}

internal struct CanonSliceLayout
{
    width, height: u32
    fullCount, fullWidth, lastWidth: u32
}

private func openCanonLossless(bytes: [..] const u8, layout: *const CanonSliceLayout)->LosslessFrame fail
{
    let frame = try LosslessFrame.open!{LosslessLookahead, 4}(bytes)
    if (frame.components != 2 and frame.components != 4) or
       (frame.bitDepth != 12 and frame.bitDepth != 14) or
       frame.predictor != 1 or
       frame.pointTransform or
       frame.restartInterval
    {
        fail UnsupportedFormatError{"Canon CR2 needs two- or four-component lossless Bayer JPEG"}
    }

    let samples    = cast(u64, frame.width) * frame.height * frame.components
    let sliceWidth = cast(u64, layout.fullCount) * layout.fullWidth + layout.lastWidth
    if not layout.width or
       not layout.height or
       not layout.lastWidth or
       (layout.fullCount and not layout.fullWidth) or
       sliceWidth != layout.width or
       layout.fullWidth % frame.components or
       layout.lastWidth % frame.components or
       samples != cast(u64, layout.width) * layout.height
    {
        fail InvalidFormatError{"Canon CR2 slice geometry differs from the lossless JPEG"}
    }

    // A JPEG Huffman difference takes at least one bit per sample.
    if frame.entropy.bytes.count < (samples + 7) / 8
    {
        fail InvalidFormatError{"Canon CR2 lossless JPEG has too little coded sample data"}
    }

    return frame
}

private impl LosslessFrame
{
    #[Swag.NoInline]
    mtd readCanonBayerRowStart!{Components: u32}(target: [..] u16, table0, table1, table2, table3: *const LosslessHuffman, first0, first1, first2, first3: s32, limit: u32)->struct {lane0, lane1, lane2, lane3: s32} fail
    {
        let lane0 = try .entropy.reconstructSample(table0, first0, limit)
        let lane1 = try .entropy.reconstructSample(table1, first1, limit)
        target[0] = cast(u16, lane0)
        target[1] = cast(u16, lane1)
        #static if Components == 4
        {
            let lane2 = try .entropy.reconstructSample(table2, first2, limit)
            let lane3 = try .entropy.reconstructSample(table3, first3, limit)
            target[2] = cast(u16, lane2)
            target[3] = cast(u16, lane3)
            return {lane0, lane1, lane2, lane3}
        }
        else
        {
            return {lane0, lane1, first2, first3}
        }
    }

    mtd reconstructCanon!{Components: u32, SharedTable: bool = false}(destination: [..] u16, layout: *const CanonSliceLayout) fail
    {
        let table0 = ref .tables[.dcSelectors[0]]
        let table1 = SharedTable ? table0 : ref .tables[.dcSelectors[1]]
        let table2 = SharedTable ? table0 : ref .tables[.dcSelectors[2]]
        let table3 = SharedTable ? table0 : ref .tables[.dcSelectors[3]]
        let limit  = 1_u32 << .bitDepth
        let middle = cast(s32, limit >> 1)
        var first0, first1, first2, first3 = middle

        var slice, column, row, origin: u32
        var width = layout.fullCount ? layout.fullWidth : layout.lastWidth
        for _ in .height
        {
            try Jpg.checkDecodeCancellation()

            var sample: u32
            var left0, left1, left2, left3 = 0_s32
            let scanWidth = .width * Components
            while sample < scanWidth
            {
                // A scan row can cross several rows of a vertical sensor slice.
                let count  = Math.min(scanWidth - sample, width - column)
                let place  = cast(u64, row) * layout.width + origin + column
                let target = destination[place until place + count]
                var at: u32
                if not sample
                {
                    let first = try .readCanonBayerRowStart!{Components}(target, table0, table1, table2, table3,
                                                                         first0, first1, first2, first3, limit)
                    first0 = first.lane0
                    first1 = first.lane1
                    left0  = first0
                    left1  = first1
                    #static if Components == 4
                    {
                        first2 = first.lane2
                        first3 = first.lane3
                        left2  = first2
                        left3  = first3
                    }

                    at = Components
                }

                while at < count
                {
                    left0          = try .entropy.reconstructSample(table0, left0, limit)
                    left1          = try .entropy.reconstructSample(table1, left1, limit)
                    target[at]     = cast(u16, left0)
                    target[at + 1] = cast(u16, left1)
                    #static if Components == 4
                    {
                        left2          = try .entropy.reconstructSample(table2, left2, limit)
                        left3          = try .entropy.reconstructSample(table3, left3, limit)
                        target[at + 2] = cast(u16, left2)
                        target[at + 3] = cast(u16, left3)
                    }

                    at += Components
                }

                sample += count
                column += count
                if column == width
                {
                    column = 0
                    row    += 1
                    if row == layout.height
                    {
                        row    = 0
                        origin += width
                        slice  += 1
                        if slice == layout.fullCount
                        {
                            width = layout.lastWidth
                        }
                    }
                }
            }
        }

        if .entropy.count > 7 or .entropy.next != .entropy.bytes.count
        {
            fail InvalidFormatError{"Canon CR2 has surplus coded sample data"}
        }
    }
}

internal func inspectCanonLossless(bytes: [..] const u8, layout: *const CanonSliceLayout)->u32 fail
{
    let frame = try openCanonLossless(bytes, layout)
    return frame.bitDepth
}

private impl LosslessFrame
{
    mtd const hasSharedCanonTable()->bool
    {
        // Canon can write the same canonical codebook under multiple selector IDs.
        let first = .dcSelectors[0]
        let table = ref .tables[first]
        for lane in 1 until .components
        {
            let selector = .dcSelectors[lane]
            if selector == first
            {
                continue
            }

            let other = ref .tables[selector]
            if not Slice.equals(table.count, other.count) or
               not Slice.equals(table.symbols, other.symbols)
            {
                return false
            }
        }

        return true
    }
}

internal func decodeCanonLossless(bytes: [..] const u8, layout: *const CanonSliceLayout, destination: [..] u16)->u32 fail
{
    var frame   = try openCanonLossless(bytes, layout)
    let uniform = layout.fullCount and
                  layout.fullWidth == layout.lastWidth and
                  (frame.width * frame.components) % layout.fullWidth == 0
    let shared = uniform and frame.hasSharedCanonTable()

    if frame.components == 2
    {
        if shared
        {
            try frame.reconstructCanon!{2, true}(destination, layout)
        }
        else
        {
            try frame.reconstructCanon!{2}(destination, layout)
        }
    }
    else if shared
    {
        try frame.reconstructCanon!{4, true}(destination, layout)
    }
    else
    {
        try frame.reconstructCanon!{4}(destination, layout)
    }

    return frame.bitDepth
}

private func openCanonSmallLossless(bytes: [..] const u8, layout: *const CanonSliceLayout)->LosslessFrame fail
{
    let frame = try LosslessFrame.open!{LosslessLookahead, 3, true}(bytes)
    if frame.components != 3 or
       frame.bitDepth != 15 or
       frame.predictor != 1 or
       frame.pointTransform or
       frame.restartInterval
    {
        fail UnsupportedFormatError{"Canon sRAW needs a three-component 15-bit lossless JPEG"}
    }

    let slices  = cast(u64, layout.fullCount) * layout.fullWidth + layout.lastWidth
    let samples = cast(u64, frame.width) * frame.height * 2
    if not layout.width or
       not layout.height or
       not layout.lastWidth or
       (layout.fullCount and not layout.fullWidth) or
       slices != layout.width or
       (layout.fullWidth | layout.lastWidth | frame.width) & 1 or
       samples != cast(u64, layout.width) * layout.height * 2 or
       frame.entropy.bytes.count < (samples + 7) / 8
    {
        fail InvalidFormatError{"Canon sRAW slice geometry differs from the lossless JPEG"}
    }

    return frame
}

private impl LosslessFrame
{
    #[Swag.NoInline]
    mtd readCanonSmallRowStart(lumaTable, blueTable, redTable: *const LosslessHuffman, firstY, firstCb, firstCr: s32, limit: u32)->struct {y0, y1, cb, cr: s32} fail
    {
        let y0 = try .entropy.reconstructSample(lumaTable, firstY, limit)
        let y1 = try .entropy.reconstructSample(lumaTable, y0, limit)
        let cb = try .entropy.reconstructSample(blueTable, firstCb, limit)
        let cr = try .entropy.reconstructSample(redTable, firstCr, limit)
        return {y0, y1, cb, cr}
    }

    mtd reconstructCanonSmall(destination: [..] u16, layout: *const CanonSliceLayout) fail
    {
        let lumaTable = ref .tables[.dcSelectors[0]]
        let blueTable = ref .tables[.dcSelectors[1]]
        let redTable  = ref .tables[.dcSelectors[2]]
        const Limit = 32768_u32
        var firstY, firstCb, firstCr = 16384_s32
        var slice, column, row, origin: u32
        var width = layout.fullCount ? layout.fullWidth : layout.lastWidth
        for _ in .height
        {
            try Jpg.checkDecodeCancellation()

            var sample:    u32
            var y, cb, cr: s32
            while sample < .width
            {
                let count  = Math.min(.width - sample, width - column)
                let place  = 2 * (cast(u64, row) * layout.width + origin + column)
                let target = destination[place until place + 2 * count]
                var at: u32
                if not sample
                {
                    let first = try .readCanonSmallRowStart(lumaTable, blueTable, redTable, firstY, firstCb, firstCr, Limit)
                    firstY    = first.y0
                    y         = first.y1
                    firstCb   = first.cb
                    firstCr   = first.cr
                    cb        = firstCb
                    cr        = firstCr
                    target[0] = cast(u16, firstY)
                    target[1] = cast(u16, y)
                    target[2] = cast(u16, cb)
                    target[3] = cast(u16, cr)
                    at        = 2
                }

                while at < count
                {
                    let y0 = try .entropy.reconstructSample(lumaTable, y, Limit)
                    y                  = try .entropy.reconstructSample(lumaTable, y0, Limit)
                    cb                 = try .entropy.reconstructSample(blueTable, cb, Limit)
                    cr                 = try .entropy.reconstructSample(redTable, cr, Limit)
                    target[at * 2]     = cast(u16, y0)
                    target[at * 2 + 1] = cast(u16, y)
                    target[at * 2 + 2] = cast(u16, cb)
                    target[at * 2 + 3] = cast(u16, cr)
                    at                 += 2
                }

                sample += count
                column += count
                if column == width
                {
                    column = 0
                    row    += 1
                    if row == layout.height
                    {
                        row    = 0
                        origin += width
                        slice  += 1
                        if slice == layout.fullCount
                        {
                            width = layout.lastWidth
                        }
                    }
                }
            }
        }

        if .entropy.count > 7 or .entropy.next != .entropy.bytes.count
        {
            fail InvalidFormatError{"Canon sRAW JPEG has surplus coded sample data"}
        }
    }
}

internal func decodeCanonSmallLossless(bytes: [..] const u8, layout: *const CanonSliceLayout, destination: [..] u16) fail
{
    var frame = try openCanonSmallLossless(bytes, layout)
    try frame.reconstructCanonSmall(destination, layout)
}

internal func inspectCanonSmallLossless(bytes: [..] const u8, layout: *const CanonSliceLayout) fail
{
    discard try openCanonSmallLossless(bytes, layout)
}
