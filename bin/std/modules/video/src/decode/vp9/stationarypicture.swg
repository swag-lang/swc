//! Format: VP9 zero-motion single-reference inter pictures.
//! Role: Reuses the last reference or reconstructs a lossless residual on a private surface.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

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

private func readStationaryProbabilities!{Switchable: bool}(bytes: [..] const u8, lossless, highPrecisionMotion: bool, previous: *const StationaryProbabilities, coefficients: maybe *InterCoefficientModel4)->StationaryProbabilities fail
{
    // Two zero bytes cover every lossless update flag, including switchable interpolation.
    if lossless and bytes.count == 2 and not (bytes[0] | bytes[1])
    {
        return deref previous
    }

    var reader  = try startRangeReader(bytes)
    let updates = try readInitialProbabilityUpdates(ref reader, lossless)
    var result  = deref previous
    if coefficients
    {
        coefficients.applyUpdates(ref updates)
    }

    for context in 3_u32
    {
        result.skip[context] = applyProbabilityUpdate(result.skip[context], updates.skip[context])
    }

    for context in 7_u32
    {
        for node in 3_u32
        {
            let update = try readProbabilityUpdate(ref reader)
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
                result.interpolation[context, node] = applyProbabilityUpdate(result.interpolation[context, node], try readProbabilityUpdate(ref reader))
            }
        }
    }

    // Every accepted neighbor is inter-coded, so the intra/inter context is zero.
    result.intra = applyProbabilityUpdate(result.intra, try readProbabilityUpdate(ref reader))
    for 3_u32
    {
        discard try readProbabilityUpdate(ref reader)
    }

    // With only single LAST references, the first decision uses context 2 or 4.
    for context in 5_u32
    {
        let update = try readProbabilityUpdate(ref reader)
        if context == 2
        {
            result.last[0] = applyProbabilityUpdate(result.last[0], update)
        }
        else if context == 4
        {
            result.last[1] = applyProbabilityUpdate(result.last[1], update)
        }

        discard try readProbabilityUpdate(ref reader)
    }

    // Intra prediction modes are absent in the tile but their probability updates are coded.
    for 4 * 9
    {
        discard try readProbabilityUpdate(ref reader)
    }

    for level in 4_u32
    {
        for context in 4_u32
        {
            for node in 3_u32
            {
                let update = try readProbabilityUpdate(ref reader)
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
private const NonSkipBlock       = 8_u8
private const SpanMask           = 7_u8
private const InterpolationShift = 4_u32

private struct StationaryCounts
{
    skip:          [3] u32
    motion:        [3, 3] u32
    interpolation: [4, 3] u32
    partition:     [4, 4, 4] u32
}

private func mergeModeProbability(previous: u8, zeros, ones: u32)->u8
{
    let count = zeros + ones
    if not count
    {
        return previous
    }

    // At most four decisions per 8x8 cell in a 4096x4096 picture fit this numerator.
    let observed = max(1_u32, min(255_u32, ((zeros << 8) + count / 2) / count))
    let factor   = 128 * min(count, 20_u32) / 20
    return cast(u8, (cast(u32, previous) * (256 - factor) + observed * factor + 128) >> 8)
}

private func adaptStationaryProbabilities!{Switchable: bool}(previous: *const StationaryProbabilities,
                                                             counts: *const StationaryCounts)->StationaryProbabilities
{
    var probs = deref previous
    for context in 3_u32
    {
        probs.skip[context] = mergeModeProbability(probs.skip[context], 0, counts.skip[context])

        let zero    = counts.motion[context, 0]
        let nearest = counts.motion[context, 1]
        let near    = counts.motion[context, 2]
        probs.motion[context, 0] = mergeModeProbability(probs.motion[context, 0], zero, nearest + near)
        probs.motion[context, 1] = mergeModeProbability(probs.motion[context, 1], nearest, near)
        probs.motion[context, 2] = mergeModeProbability(probs.motion[context, 2], near, 0)
    }

    // Every accepted skip block is inter and chooses the first LAST branch.
    let neighbors = counts.skip[1] + counts.skip[2]
    probs.intra   = mergeModeProbability(probs.intra, 0, counts.skip[0] + neighbors)
    probs.last[0] = mergeModeProbability(probs.last[0], counts.skip[0], 0)
    probs.last[1] = mergeModeProbability(probs.last[1], neighbors, 0)

    for level in 4_u32
    {
        for context in 4_u32
        {
            let none       = counts.partition[level, context, 0]
            let horizontal = counts.partition[level, context, 1]
            let vertical   = counts.partition[level, context, 2]
            let split      = counts.partition[level, context, 3]
            probs.partition[level, context, 0] = mergeModeProbability(probs.partition[level, context, 0], none, horizontal + vertical + split)
            probs.partition[level, context, 1] = mergeModeProbability(probs.partition[level, context, 1], horizontal, vertical + split)
            probs.partition[level, context, 2] = mergeModeProbability(probs.partition[level, context, 2], vertical, split)
        }
    }

    #static if Switchable
    {
        for context in 4_u32
        {
            let regular = counts.interpolation[context, 0]
            let smooth  = counts.interpolation[context, 1]
            let sharp   = counts.interpolation[context, 2]
            probs.interpolation[context, 0] = mergeModeProbability(probs.interpolation[context, 0], regular, smooth + sharp)
            probs.interpolation[context, 1] = mergeModeProbability(probs.interpolation[context, 1], smooth, sharp)
        }
    }

    return probs
}

struct LosslessInterBlocks
{
    frame:         PlanarFrame
    probabilities: maybe *const CoefficientProbabilities
    above:         [3] Array!{bool}
    left:          [3] Array!{bool}
}

struct LosslessInterResidual
{
    source:       maybe *const PlanarFrame
    coefficients: InterCoefficientModel4
    blocks:       maybe *LosslessInterBlocks
}

impl LosslessInterResidual
{
    private mtd prepare(columns, rows: u32)->*LosslessInterBlocks
    {
        let blocks = Memory.new!{LosslessInterBlocks}()
        blocks.probabilities = .coefficients.active()
        for plane in 3_u32
        {
            let scale = plane ? 1_u32 : 2_u32
            blocks.above[plane].resize(columns * scale)
            blocks.left[plane].resize(rows * scale)
        }

        .blocks = blocks
        return blocks
    }

    mtd readBlock(reader: *RangeReader, column, row, width, height, columns, rows, firstColumn: u32, skip: bool)->bool fail
    {
        let blocks        = .blocks orelse .prepare(columns, rows)
        let probabilities = unwrap blocks.probabilities
        var hasResidual: bool
        for plane in 3_u32
        {
            let chroma = plane != 0
            let scale  = chroma ? 1_u32 : 2_u32
            let x      = column * scale
            let y      = row * scale
            let endX   = x + width * scale
            let endY   = y + height * scale
            let start  = firstColumn * scale
            let above  = blocks.above[plane].storage()
            let left   = blocks.left[plane].storage()
            if skip
            {
                Memory.clear(above + x, endX - x)
                Memory.clear(left + y, endY - y)
                continue
            }

            for ty in y until endY
            {
                for tx in x until endX
                {
                    let context    = cast(u32, above[tx]) + cast(u32, tx != start and left[ty])
                    var coefficients: [16] s32
                    let endOfBlock = try readTransformCoefficients!{4}(reader, probabilities, chroma, 0, context, coefficients.buffer)
                    above[tx] = endOfBlock != 0
                    left[ty]  = endOfBlock != 0
                    if not endOfBlock
                    {
                        continue
                    }

                    // A copied PlanarFrame owns its own padded planes.
                    if not blocks.frame.width
                    {
                        blocks.frame = deref (unwrap .source)
                    }

                    let pixels = plane == 0 ? blocks.frame.luma.storage() :
                                 (plane == 1 ? blocks.frame.chromaB.storage() : blocks.frame.chromaR.storage())
                    let stride = chroma ? blocks.frame.strideChroma : blocks.frame.strideLuma
                    let dst    = pixels + cast(u64, ty * 4) * stride + tx * 4
                    addLosslessResidual4(dst, stride, coefficients.buffer, endOfBlock)
                    hasResidual = true
                }
            }
        }

        return hasResidual
    }
}

private struct StationaryTile
{
    reader:      RangeReader
    counts:      maybe *StationaryCounts
    residual:    *LosslessInterResidual
    probs:       StationaryProbabilities
    above:       [MaxCells] u8     // Span, effective non-skip, interpolation and final ZEROMV.
    left:        [MaxCells] u8
    firstColumn: u32
    columns:     u32
    rows:        u32
    tracksResidualContexts: bool
}

impl StationaryTile
{
    private mtd readInterpolation!{Adapt: bool}(column, row: u32, hasLeft: bool)->u8 fail
    {
        var context = hasLeft ? (.left[row] >> InterpolationShift) & 3 : 3_u8
        if row
        {
            let above = (.above[column] >> InterpolationShift) & 3
            context = not hasLeft or above == context ? above : 3_u8
        }

        let filter = (try .reader.read(.probs.interpolation[context, 0])) ?
                     1_u8 + cast(u8, try .reader.read(.probs.interpolation[context, 1])) : 0_u8
        #static if Adapt
        {
            let counts = unwrap .counts
            counts.interpolation[context, filter] += 1
        }

        return filter << InterpolationShift
    }

    #[Swag.Inline]
    private mtd readInterPrediction!{Switchable: bool, Adapt: bool}(column, row, log2Width, log2Height, neighborCount: u32, hasLeft: bool)->u8 fail
    {
        if not (try .reader.read(.probs.intra))
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs inter blocks"}
        }

        if try .reader.read(.probs.last[cast(u32, neighborCount != 0)])
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs single LAST references"}
        }

        #static if Adapt
        {
            let counts = unwrap .counts
            counts.skip[neighborCount] += 1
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
                interpolation = try .readInterpolation!{Adapt}(column, row, hasLeft)
            }
        }

        for subblocks
        {
            // NEARESTMV and NEARMV can only draw candidates from validated spatial or temporal
            // neighbors. Every inter motion vector in those pictures is zero.
            let nonzeroMode = try .reader.read(.probs.motion[context, 0])
            let nonNearest  = nonzeroMode and try .reader.read(.probs.motion[context, 1])
            if nonNearest and try .reader.read(.probs.motion[context, 2])
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs predicted or zero motion"}
            }

            #static if Adapt
            {
                let counts = unwrap .counts
                let mode   = cast(u32, nonzeroMode) + cast(u32, nonNearest)
                counts.motion[context, mode] += 1
            }

            zero = nonzeroMode ? 0_u8 : ZeroMotion
        }

        #static if Switchable
        {
            if subblocks == 1
            {
                interpolation = try .readInterpolation!{Adapt}(column, row, hasLeft)
            }
        }

        return interpolation | zero
    }

    #[Swag.Inline]
    private mtd recordBlock(column, row, log2Width, log2Height, columns, rows: u32, flags: u8)
    {
        for x in column until column + columns
        {
            .above[x] = cast(u8, log2Width) | flags
        }

        for y in row until row + rows
        {
            .left[y] = cast(u8, log2Height) | flags
        }
    }

    #[Swag.NoInline]
    private mtd readResidualBlock!{Switchable: bool}(column, row, log2Width, log2Height, neighborCount: u32, hasLeft, skip: bool) fail
    {
        let prediction  = try .readInterPrediction!{Switchable, false}(column, row, log2Width, log2Height, neighborCount, hasLeft)
        let columns     = min(.columns - column, 1_u32 << max(0, cast(s32, log2Width) - 3))
        let rows        = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))
        let hasResidual = try .residual.readBlock(ref .reader, column, row, columns, rows, .columns, .rows, .firstColumn, skip)
        .tracksResidualContexts = true

        // Blocks at least 8×8 become effectively skipped when every transform has zero EOB.
        let nonSkip = not skip and (hasResidual or log2Width == 2 or log2Height == 2) ? NonSkipBlock : 0_u8
        .recordBlock(column, row, log2Width, log2Height, columns, rows, prediction | nonSkip)
    }

    private mtd readBlock!{Switchable: bool, Adapt: bool, Residual: bool}(column, row, log2Width, log2Height: u32) fail
    {
        let hasLeft       = column != .firstColumn
        let neighborCount = cast(u32, hasLeft) + cast(u32, row != 0)
        var skipContext   = neighborCount
        let tracks        = .tracksResidualContexts
        #static if Residual
        {
            if tracks
            {
                skipContext -= cast(u32, hasLeft and (.left[row] & NonSkipBlock) != 0) +
                               cast(u32, row != 0 and (.above[column] & NonSkipBlock) != 0)
            }
        }

        let skip = try .reader.read(.probs.skip[skipContext])
        #static if Residual
        {
            if not skip or tracks
            {
                try .readResidualBlock!{Switchable}(column, row, log2Width, log2Height, neighborCount, hasLeft, skip)
                return
            }
        }

        #static if not Residual
        {
            if not skip
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs skipped inter blocks"}
            }
        }

        let prediction = try .readInterPrediction!{Switchable, Adapt}(column, row, log2Width, log2Height, neighborCount, hasLeft)

        // All three filters reproduce the source sample at zero motion on an unscaled reference.
        let columns = min(.columns - column, 1_u32 << max(0, cast(s32, log2Width) - 3))
        let rows    = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))
        .recordBlock(column, row, log2Width, log2Height, columns, rows, prediction)
    }

    mtd readTile!{Switchable: bool, Adapt: bool, Residual: bool}(firstColumn, endColumn, firstRow, endRow: u32) fail
    {
        .firstColumn = firstColumn * 8

        // Every left context is ignored on the first column. Above state continues between tile rows.
        for row in firstRow until endRow
        {
            for column in firstColumn until endColumn
            {
                try .readPartition!{Switchable, Adapt, Residual}(cast(u32, column) * 8, cast(u32, row) * 8, 6)
            }
        }
    }

    private mtd readPartition!{Switchable: bool, Adapt: bool, Residual: bool}(column, row, log2Size: u32) fail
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
        let probabilities = cast([*] const u8, ref .probs.partition[level, context, 0])
        let partition     = try readBlockPartition(ref .reader, probabilities, right, lower)
        #static if Adapt
        {
            // Implicit edge splits count as full partition symbols.
            let counts = unwrap .counts
            counts.partition[level, context, cast(u32, partition)] += 1
        }

        if partition == .Split and half
        {
            try .readPartition!{Switchable, Adapt, Residual}(column, row, log2Size - 1)
            try .readPartition!{Switchable, Adapt, Residual}(column + half, row, log2Size - 1)
            try .readPartition!{Switchable, Adapt, Residual}(column, row + half, log2Size - 1)
            try .readPartition!{Switchable, Adapt, Residual}(column + half, row + half, log2Size - 1)
            return
        }

        let width  = log2Size - cast(u32, partition == .Vertical or partition == .Split)
        let height = log2Size - cast(u32, partition == .Horizontal or partition == .Split)
        try .readBlock!{Switchable, Adapt, Residual}(column, row, width, height)
        if half and partition == .Horizontal and lower
        {
            try .readBlock!{Switchable, Adapt, Residual}(column, row + half, width, height)
        }
        else if half and partition == .Vertical and right
        {
            try .readBlock!{Switchable, Adapt, Residual}(column + half, row, width, height)
        }
    }
}

private func readStationaryTiles!{Switchable: bool, Adapt: bool, Residual: bool}(bytes: [..] const u8, info: *const ReferencePicture, layout: *const KeyFrameLayout, highPrecisionMotion: bool, previous: *const StationaryProbabilities, counts: maybe *StationaryCounts, residual: *LosslessInterResidual)->StationaryProbabilities fail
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

    // Backward adaptation retains the saved coefficient bank when every block is skipped.
    var coefficients: maybe *InterCoefficientModel4
    #static if not Adapt
    {
        if Residual or layout.refreshFrameContext
        {
            coefficients = ref residual.coefficients
        }
    }

    let end               = layout.compressedOffset + layout.compressedSize
    let probs             = try readStationaryProbabilities!{Switchable}(bytes[layout.compressedOffset until end], layout.quantization.lossless, highPrecisionMotion, previous, coefficients)
    var tile              = StationaryTile{reader: RangeReader{bytes: []}, counts: counts, residual: residual, probs: probs, columns: columns, rows: rows}
    let superblockRows    = (rows + 7) / 8
    let superblockColumns = (columns + 7) / 8
    if layout.tileColumns == 1 and layout.tileRows == 1
    {
        tile.reader = try startRangeReader(bytes[end until bytes.count])
        try tile.readTile!{Switchable, Adapt, Residual}(0, superblockColumns, 0, superblockRows)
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
            try tile.readTile!{Switchable, Adapt, Residual}(columnRange.first, columnRange.end, rowRange.first, rowRange.end)
        }
    }

    return probs
}

func readStationaryPicture!{Switchable: bool}(bytes: [..] const u8, info: *const ReferencePicture, layout: *const KeyFrameLayout, highPrecisionMotion: bool, previous: *const StationaryProbabilities, residual: *LosslessInterResidual)->StationaryProbabilities fail
{
    if layout.refreshFrameContext and not layout.frameParallel
    {
        var counts: StationaryCounts
        discard try readStationaryTiles!{Switchable, true, false}(bytes, info, layout, highPrecisionMotion, previous, ref counts, residual)

        // Backward adaptation starts from the saved context, even when a forward update was used above.
        return adaptStationaryProbabilities!{Switchable}(previous, ref counts)
    }

    if residual.source
    {
        return try readStationaryTiles!{Switchable, false, true}(bytes, info, layout, highPrecisionMotion, previous, null, residual)
    }

    return try readStationaryTiles!{Switchable, false, false}(bytes, info, layout, highPrecisionMotion, previous, null, residual)
}
