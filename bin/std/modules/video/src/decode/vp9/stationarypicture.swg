//! Format: VP9 stationary single-reference inter pictures.
//! Role: Verifies the complete coded picture before the decoder reuses its last reference.
//
#global namespace Vp9
#global internal

using Core.Errors, Core.Math

struct StationaryProbabilities
{
    skip:          [3] u8       = [192, 128, 64]
    intra:         u8           = 9
    last:          [2] u8       = [142, 238]
    motion:        [3, 3] u8    = [[2, 173, 34], [7, 145, 85], [7, 166, 63]]
    interpolation: [4, 2] u8    = [[235, 162], [36, 255], [34, 3], [149, 144]]
    partition:     [4, 4, 3] u8 = [
        [[199, 122, 141], [147, 63, 159], [148, 133, 118], [121, 104, 114]],
        [[174, 73, 87], [92, 41, 83], [82, 99, 50], [53, 39, 39]],
        [[177, 58, 59], [68, 26, 63], [52, 79, 25], [17, 14, 12]],
        [[222, 34, 30], [72, 16, 44], [58, 32, 12], [10, 7, 6]]]
}

private func(Switchable: bool) readStationaryProbabilities(bytes: const [..] u8, lossless, highPrecisionMotion: bool, previous: const *StationaryProbabilities)->StationaryProbabilities fail
{
    // Two zero bytes cover every lossless update flag, including switchable interpolation.
    if lossless and bytes.count == 2 and not (bytes[0] | bytes[1])
    {
        return previous[]
    }

    var reader  = try startRangeReader(bytes)
    let updates = try readInitialProbabilityUpdates(&reader, lossless)
    var result  = previous[]
    for context in 3_u32
    {
        result.skip[context] = applyProbabilityUpdate(result.skip[context], updates.skip[context])
    }

    for context in 7_u32
    {
        for node in 3_u32
        {
            let update = try readProbabilityUpdate(&reader)
            if context < 3
            {
                result.motion[context, node] = applyProbabilityUpdate(result.motion[context, node], update)
            }
        }
    }

    #static if Switchable
    {
        for context in 4_u32
        {
            for node in 2_u32
            {
                result.interpolation[context, node] = applyProbabilityUpdate(result.interpolation[context, node], try readProbabilityUpdate(&reader))
            }
        }
    }

    // Every accepted neighbor is inter-coded, so the intra/inter context is zero.
    result.intra = applyProbabilityUpdate(result.intra, try readProbabilityUpdate(&reader))
    for 3_u32
    {
        discard try readProbabilityUpdate(&reader)
    }

    // With only single LAST references, the first decision uses context 2 or 4.
    for context in 5_u32
    {
        let update = try readProbabilityUpdate(&reader)
        if context == 2
        {
            result.last[0] = applyProbabilityUpdate(result.last[0], update)
        }
        else if context == 4
        {
            result.last[1] = applyProbabilityUpdate(result.last[1], update)
        }

        discard try readProbabilityUpdate(&reader)
    }

    // Intra prediction modes are absent in the tile but their probability updates are coded.
    for 4 * 9
    {
        discard try readProbabilityUpdate(&reader)
    }

    for level in 4_u32
    {
        for context in 4_u32
        {
            for node in 3_u32
            {
                let update = try readProbabilityUpdate(&reader)
                result.partition[level, context, node] = applyProbabilityUpdate(result.partition[level, context, node], update)
            }
        }
    }

    // Motion components use literal updates and are only needed for NEWMV.
    const MotionComponents = 3 + 2 * (22 + 9)     // Joint, sign, class, integer and fractional components.
    for MotionComponents + (highPrecisionMotion ? 4 : 0)
    {
        if try reader.read(252)
        {
            discard try reader.literal(7)
        }
    }

    return result
}

private const MaxCells           = 512_u32     // 4096 samples at eight samples per cell.
private const ZeroMotion         = 0x80_u8
private const SpanMask           = 7_u8
private const InterpolationShift = 4_u32

private struct StationaryTile
{
    reader:      RangeReader
    probs:       StationaryProbabilities
    above:       [MaxCells] u8     // Block span, interpolation filter and final ZEROMV flag.
    left:        [MaxCells] u8
    firstColumn: u32
    columns:     u32
    rows:        u32
}

impl StationaryTile
{
    private mtd readInterpolation(column, row: u32, hasLeft: bool)->u8 fail
    {
        var context = hasLeft ? (.left[row] >> InterpolationShift) & 3 : 3_u8
        if row
        {
            let above = (.above[column] >> InterpolationShift) & 3
            context = not hasLeft or above == context ? above : 3_u8
        }

        if not (try .reader.read(.probs.interpolation[context, 0]))
        {
            return 0
        }

        return (1_u8 + cast(u8, try .reader.read(.probs.interpolation[context, 1]))) << InterpolationShift
    }

    private mtd(Switchable: bool) readBlock(column, row, log2Width, log2Height: u32) fail
    {
        let hasLeft       = column != .firstColumn
        let neighborCount = cast(u32, hasLeft) + cast(u32, row != 0)
        if not (try .reader.read(.probs.skip[neighborCount])) or not (try .reader.read(.probs.intra))
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs skipped inter blocks"}
        }

        if try .reader.read(.probs.last[cast(u32, neighborCount != 0)])
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs single LAST references"}
        }

        // The two mode neighbors sit at the edge centers for 32x32 and 64x64 squares.
        let offset    = log2Width == log2Height and log2Width >= 5 ? (1_u32 << (log2Width - 4)) - 1 : 0_u32
        let aboveZero = row != 0 and column + offset < .columns and (.above[column + offset] & ZeroMotion) != 0
        let leftZero  = hasLeft and row + offset < .rows and (.left[row + offset] & ZeroMotion) != 0
        let context   = 2 - cast(u32, aboveZero) - cast(u32, leftZero)
        let subblocks = 1_u32 << (cast(u32, log2Width == 2) + cast(u32, log2Height == 2))
        var interpolation, zero: u8
        #static if Switchable
        {
            // A sub-8x8 block signals one filter before its multiple motion modes.
            if subblocks > 1
            {
                interpolation = try .readInterpolation(column, row, hasLeft)
            }
        }

        for subblocks
        {
            // NEARESTMV and NEARMV can only draw candidates from validated spatial or temporal
            // neighbors. Every inter motion vector in those pictures is zero.
            zero = try .reader.read(.probs.motion[context, 0]) ? 0_u8 : ZeroMotion
            if not zero and
               try .reader.read(.probs.motion[context, 1]) and
               try .reader.read(.probs.motion[context, 2])
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs predicted or zero motion"}
            }
        }

        #static if Switchable
        {
            if subblocks == 1
            {
                interpolation = try .readInterpolation(column, row, hasLeft)
            }
        }

        // All three filters reproduce the source sample at zero motion on an unscaled reference.
        let columns = min(.columns - column, 1_u32 << max(0, cast(s32, log2Width) - 3))
        let rows    = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))
        for x in column until column + columns
        {
            .above[x] = cast(u8, log2Width) | interpolation | zero
        }

        for y in row until row + rows
        {
            .left[y] = cast(u8, log2Height) | interpolation | zero
        }
    }

    mtd(Switchable: bool) readTile(firstColumn, endColumn, firstRow, endRow: u32) fail
    {
        .firstColumn = firstColumn * 8

        // Every left context is ignored on the first column. Above state continues between tile rows.
        for row in firstRow until endRow
        {
            for column in firstColumn until endColumn
            {
                try .readPartition!{Switchable}(cast(u32, column) * 8, cast(u32, row) * 8, 6)
            }
        }
    }

    private mtd(Switchable: bool) readPartition(column, row, log2Size: u32) fail
    {
        if column >= .columns or row >= .rows
        {
            return
        }

        let level         = log2Size - 3
        let half          = (1_u32 << level) / 2
        let right         = column + half < .columns
        let lower         = row + half < .rows
        let above         = row != 0 and (.above[column] & SpanMask) < log2Size
        let left          = column != .firstColumn and (.left[row] & SpanMask) < log2Size
        let context       = cast(u32, above) + 2 * cast(u32, left)
        let probabilities = cast(const [*] u8, &.probs.partition[level, context, 0])
        let partition     = try readBlockPartition(&.reader, probabilities, right, lower)
        if partition == .Split and half
        {
            try .readPartition!{Switchable}(column, row, log2Size - 1)
            try .readPartition!{Switchable}(column + half, row, log2Size - 1)
            try .readPartition!{Switchable}(column, row + half, log2Size - 1)
            try .readPartition!{Switchable}(column + half, row + half, log2Size - 1)
            return
        }

        let width  = log2Size - cast(u32, partition == .Vertical or partition == .Split)
        let height = log2Size - cast(u32, partition == .Horizontal or partition == .Split)
        try .readBlock!{Switchable}(column, row, width, height)
        if half and partition == .Horizontal and lower
        {
            try .readBlock!{Switchable}(column, row + half, width, height)
        }
        else if half and partition == .Vertical and right
        {
            try .readBlock!{Switchable}(column + half, row, width, height)
        }
    }
}

func(Switchable: bool) readStationaryPicture(bytes: const [..] u8, info: const *ReferencePicture, layout: const *KeyFrameLayout, highPrecisionMotion: bool, previous: const *StationaryProbabilities)->StationaryProbabilities fail
{
    let columns = (info.width + 7) / 8
    let rows    = (info.height + 7) / 8
    if columns > MaxCells or rows > MaxCells
    {
        fail UnsupportedFormatError{"VP9 stationary inter picture exceeds 4096 samples per dimension"}
    }

    if layout.loopFilter.level or layout.segmentation.enabled
    {
        fail UnsupportedFormatError{"VP9 stationary inter decoding needs loop filtering and segmentation disabled"}
    }

    if layout.refreshFrameContext and not layout.frameParallel
    {
        fail UnsupportedFormatError{"VP9 stationary inter decoding does not support backward entropy updates"}
    }

    let end               = layout.compressedOffset + layout.compressedSize
    let probs             = try readStationaryProbabilities!{Switchable}(bytes[layout.compressedOffset until end], layout.quantization.lossless, highPrecisionMotion, previous)
    var tile              = StationaryTile{reader: RangeReader{bytes: []}, probs: probs, columns: columns, rows: rows}
    let superblockRows    = (rows + 7) / 8
    let superblockColumns = (columns + 7) / 8
    if layout.tileColumns == 1 and layout.tileRows == 1
    {
        tile.reader = try startRangeReader(bytes[end until bytes.count])
        try tile.readTile!{Switchable}(0, superblockColumns, 0, superblockRows)
        return probs
    }

    var cursor = layout.tileCursor()
    for tileRow in layout.tileRows
    {
        let rowRange = tileSuperblockRange(cast(u32, tileRow), layout.tileRows, superblockRows)
        for tileColumn in layout.tileColumns
        {
            let columnRange = tileSuperblockRange(cast(u32, tileColumn), layout.tileColumns, superblockColumns)
            let span        = try cursor.next(bytes)
            tile.reader = try startRangeReader(bytes[span.offset until span.offset + span.size])
            try tile.readTile!{Switchable}(columnRange.first, columnRange.end, rowRange.first, rowRange.end)
        }
    }

    return probs
}
