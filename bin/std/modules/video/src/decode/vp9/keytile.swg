//! Format: VP9 8-bit 4:2:0 key pictures with transforms through 32x32.
//! Role: Walks the tile partition tree and reconstructs intra predictions and residuals.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

private struct KeyTileNeighbor
{
    span: u32
    skip: bool
    transformSize: u8
    mode: [2] IntraMode
}

private struct KeyTile
{
    reader:           RangeReader
    frame:            PlanarFrame
    layout:           KeyFrameLayout
    updates:          KeyProbabilityUpdates
    coefficientProbs: KeyCoefficientProbs
    quantizers:       [8, 2] KeyQuantizer
    loopMasks:        KeyLoopMasks
    above:            Array!{KeyTileNeighbor}
    left:             Array!{KeyTileNeighbor}
    aboveHasResidual: [3] Array!{bool}
    leftHasResidual:  [3] Array!{bool}
    firstColumn:      u32
    columns:          u32
    rows:             u32
    filterLevels:     [8] u8
}

impl KeyTile
{
    private mtd readPlane!{Lossless: bool, Units: u32}(data: [*] u8, stride, plane, x, y, columns, rows, width: u32, block: *const KeyBlockModes) fail
    {
        const Scan = [0_u32, 1, 2, 0]
        const Size = 4 * Units
        let chroma    = plane != 0
        let first     = .firstColumn << cast(u32, not chroma)
        let quantizer = .quantizers[block.segment, cast(u32, chroma)]
        var above     = .aboveHasResidual[plane].storage() + x
        var left      = .leftHasResidual[plane].storage() + y
        let start     = data + cast(u64, y * 4) * stride + x * 4
        for yBlock in (rows + Units - 1) / Units
        {
            let row = cast(u32, yBlock) * Units
            for xBlock in (columns + Units - 1) / Units
            {
                let column          = cast(u32, xBlock) * Units
                let dst             = start + cast(u64, row * 4) * stride + column * 4
                let mode            = plane ? block.uvMode : block.yModes[row & 1, column & 1]
                let availableWidth  = Units == 1 ? 4_u32 : (columns - column) * 4
                let availableHeight = Units == 1 ? 4_u32 : (rows - row) * 4
                let aboveRight      = Units == 1 and column + 1 < min(width, columns)
                predictIntraSquare!{Size}(dst, stride, availableWidth, availableHeight, mode, y + row != 0, x + column != first, aboveRight)
                var endOfBlock: u32
                if not block.skip
                {
                    var coefficients: [Size * Size] s32
                    var aboveHasResidual = above[column] or (Units == 2 and column + 1 < columns and above[column + 1])
                    var leftHasResidual  = left[row] or (Units == 2 and row + 1 < rows and left[row + 1])
                    #static if Units >= 4
                    {
                        for unit in 1_u32 until min(Units, columns - column)
                        {
                            aboveHasResidual = aboveHasResidual or above[column + unit]
                        }

                        for unit in 1_u32 until min(Units, rows - row)
                        {
                            leftHasResidual = leftHasResidual or left[row + unit]
                        }
                    }

                    let context   = cast(u32, aboveHasResidual) + cast(u32, leftHasResidual)
                    let transform = (Lossless or Units == 8) ? IntraTransform.DctDct : keyTransformType(mode, chroma)
                    let scan = Scan[cast(u32, transform)]
                    endOfBlock = try readKeyCoefficients!{Size}(ref .reader, ref .coefficientProbs, chroma, scan, context, coefficients.buffer)
                    if endOfBlock
                    {
                        if Lossless
                        {
                            addLosslessResidual4(dst, stride, coefficients.buffer, endOfBlock)
                        }
                        else if Units <= 2 and endOfBlock == 1 and transform == .DctDct
                        {
                            addLossyDcResidual!{Size}(dst, stride, coefficients[0], quantizer)
                        }
                        else if Units == 1
                        {
                            addLossyResidual4(dst, stride, coefficients.buffer, quantizer, transform)
                        }
                        else if Units == 2
                        {
                            addLossyResidual8(dst, stride, coefficients.buffer, quantizer, transform)
                        }
                        else if Units == 4
                        {
                            addLossyResidual16(dst, stride, coefficients.buffer, quantizer, transform, scan, endOfBlock)
                        }
                        else
                        {
                            addLossyResidual32(dst, stride, coefficients.buffer, quantizer, endOfBlock)
                        }
                    }
                }

                above[column] = endOfBlock != 0
                left[row]     = endOfBlock != 0
                #static if Units == 2
                {
                    if column + 1 < columns
                    {
                        above[column + 1] = endOfBlock != 0
                    }

                    if row + 1 < rows
                    {
                        left[row + 1] = endOfBlock != 0
                    }
                }

                #static if Units >= 4
                {
                    for unit in 1_u32 until min(Units, columns - column)
                    {
                        above[column + unit] = endOfBlock != 0
                    }

                    for unit in 1_u32 until min(Units, rows - row)
                    {
                        left[row + unit] = endOfBlock != 0
                    }
                }
            }
        }
    }

    #[Swag.Inline]
    private mtd readTransformPlane!{Lossless: bool}(data: [*] u8, stride, plane, x, y, columns, rows, width, transformSize: u32, block: *const KeyBlockModes) fail
    {
        if Lossless or transformSize == 0
        {
            try .readPlane!{Lossless, 1}(data, stride, plane, x, y, columns, rows, width, block)
        }
        else if transformSize == 1
        {
            try .readPlane!{false, 2}(data, stride, plane, x, y, columns, rows, width, block)
        }
        else if transformSize == 2
        {
            try .readPlane!{false, 4}(data, stride, plane, x, y, columns, rows, width, block)
        }
        else
        {
            try .readPlane!{false, 8}(data, stride, plane, x, y, columns, rows, width, block)
        }
    }

    private mtd readBlock!{Lossless: bool, SegmentFilter: bool}(column, row, log2Width, log2Height: u32) fail
    {
        let above     = .above[column]
        let left      = .left[row]
        let neighbors = KeyBlockNeighbors{hasAbove: row != 0, hasLeft: column != .firstColumn,
                                          aboveSkip: above.skip, leftSkip: left.skip,
                                          aboveTransform: above.transformSize, leftTransform: left.transformSize,
                                          aboveY: above.mode, leftY: left.mode}
        let block   = try readKeyBlockModes(ref .reader, log2Width, log2Height, ref .layout, ref .updates, ref neighbors)
        let width   = 1_u32 << max(0, cast(s32, log2Width) - 3)
        let columns = min(.columns - column, width)
        let rows    = min(.rows - row, 1_u32 << max(0, cast(s32, log2Height) - 3))

        let chromaMaxTransform = cast(u32, max(0, cast(s32, min(log2Width, log2Height)) - 3))
        let chromaTransform    = min(block.transformSize, chromaMaxTransform)
        if not Lossless and .loopMasks.luma.columns and (not SegmentFilter or .filterLevels[block.segment])
        {
            let segment = SegmentFilter ? cast(u32, block.segment) << LoopSegmentShift : 0_u32
            .loopMasks.luma.recordBlock!{SegmentFilter}(column * 2, row * 2, columns * 2, rows * 2, block.transformSize | segment, false)
            .loopMasks.chroma.recordBlock!{SegmentFilter}(column, row, columns, rows, chromaTransform | segment, true)
        }

        try .readTransformPlane!{Lossless}(.frame.luma.storage(), .frame.strideLuma, 0, column * 2, row * 2, columns * 2, rows * 2, width * 2, block.transformSize, ref block)
        try .readTransformPlane!{Lossless}(.frame.chromaB.storage(), .frame.strideChroma, 1, column, row, columns, rows, width, chromaTransform, ref block)
        try .readTransformPlane!{Lossless}(.frame.chromaR.storage(), .frame.strideChroma, 2, column, row, columns, rows, width, chromaTransform, ref block)

        let transformSize = cast(u8, block.transformSize)
        for x in column until column + columns
        {
            .above[x] = KeyTileNeighbor{span: log2Width, skip: block.skip, transformSize: transformSize,
                                        mode: [block.yModes[1, 0], block.yModes[1, 1]]}
        }

        for y in row until row + rows
        {
            .left[y] = KeyTileNeighbor{span: log2Height, skip: block.skip, transformSize: transformSize,
                                       mode: [block.yModes[0, 1], block.yModes[1, 1]]}
        }
    }

    mtd readTile!{Lossless: bool, SegmentFilter: bool}(firstColumn, endColumn, firstRow, endRow: u32) fail
    {
        .firstColumn = firstColumn * 8

        // Previous tile rows supply above contexts. No residual context crosses a tile column.
        if firstColumn
        {
            for ref plane in .leftHasResidual
            {
                Memory.clear(plane.storage(), plane.count)
            }
        }

        for row in firstRow until endRow
        {
            for column in firstColumn until endColumn
            {
                try .readPartition!{Lossless, SegmentFilter}(cast(u32, column) * 8, cast(u32, row) * 8, 6)
            }
        }
    }

    private mtd readPartition!{Lossless: bool, SegmentFilter: bool}(column, row, log2Size: u32) fail
    {
        if column >= .columns or row >= .rows
        {
            return
        }

        let half      = (1_u32 << (log2Size - 3)) / 2
        let hasRight  = column + half < .columns
        let hasBottom = row + half < .rows
        let partition = try readKeyPartition(ref .reader,
                                             log2Size,
                                             aboveSplit: row != 0 and .above[column].span < log2Size,
                                             leftSplit: column != .firstColumn and .left[row].span < log2Size,
                                             hasRight: hasRight,
                                             hasBottom: hasBottom)
        if partition == .Split and half
        {
            try .readPartition!{Lossless, SegmentFilter}(column, row, log2Size - 1)
            try .readPartition!{Lossless, SegmentFilter}(column + half, row, log2Size - 1)
            try .readPartition!{Lossless, SegmentFilter}(column, row + half, log2Size - 1)
            try .readPartition!{Lossless, SegmentFilter}(column + half, row + half, log2Size - 1)
            return
        }

        let width  = log2Size - cast(u32, partition == .Vertical or partition == .Split)
        let height = log2Size - cast(u32, partition == .Horizontal or partition == .Split)
        try .readBlock!{Lossless, SegmentFilter}(column, row, width, height)
        if half and partition == .Horizontal and hasBottom
        {
            try .readBlock!{Lossless, SegmentFilter}(column, row + half, width, height)
        }
        else if half and partition == .Vertical and hasRight
        {
            try .readBlock!{Lossless, SegmentFilter}(column + half, row, width, height)
        }
    }
}

func decodeKeyPicture(bytes: [..] const u8)->PlanarFrame fail
{
    let layout = try parseKeyFrameLayout(bytes)
    return try decodeIntraPicture(bytes, ref layout)
}

func decodeIntraPicture(bytes: [..] const u8, layout: *const KeyFrameLayout, skipUpdates: maybe *[3] u8 = null)->PlanarFrame fail
{
    let header = layout.header
    if header.profile != 0
    {
        fail UnsupportedFormatError{"VP9 key picture reconstruction needs 8-bit 4:2:0"}
    }

    let segmentation = ref layout.segmentation
    var segmentFilter = false
    if segmentation.enabled
    {
        if header.kind != .Key or layout.quantization.lossless or segmentation.temporalUpdate
        {
            fail UnsupportedFormatError{"VP9 segmentation currently needs a lossy key picture with an independent map"}
        }

        for segment in 8_u32
        {
            if segmentation.features[segment, 2].enabled
            {
                fail UnsupportedFormatError{"VP9 key segmentation supports quantizer, filter and skip features"}
            }

            segmentFilter = segmentFilter or segmentation.features[segment, 1].enabled
        }
    }

    if header.width > 4096 or header.height > 4096
    {
        fail UnsupportedFormatError{"VP9 key picture exceeds 4096 samples per dimension"}
    }

    if header.colorSpace == 4 or header.colorSpace == 6
    {
        fail UnsupportedFormatError{"VP9 key picture reconstruction does not support this color space"}
    }

    let compressedEnd = layout.compressedOffset + layout.compressedSize
    let updates       = try readKeyProbabilityUpdates(bytes[layout.compressedOffset until compressedEnd], layout.quantization.lossless)
    var cursor        = layout.tileCursor()
    var span          = try cursor.next(bytes)
    var tile          = KeyTile{reader: (try startRangeReader(bytes[span.offset until span.offset + span.size])),
                                layout: deref layout, updates: updates, coefficientProbs: keyCoefficientProbs(ref updates)}
    if not layout.quantization.lossless
    {
        for segment in segmentation.enabled ? 8_u32 : 1_u32
        {
            var quantization = layout.quantization
            let feature = segmentation.features[segment, 0]
            if feature.enabled
            {
                let base = segmentation.absolute ? 0_s32 : cast(s32, quantization.baseIndex)
                quantization.baseIndex = cast(u8, clamp(base + feature.value, 0, 255))
            }

            tile.quantizers[segment, 0] = keyQuantizer(ref quantization, false)
            tile.quantizers[segment, 1] = keyQuantizer(ref quantization, true)
        }
    }

    tile.columns = (header.width + 7) / 8
    tile.rows    = (header.height + 7) / 8
    segmentFilter = segmentFilter and layout.loopFilter.level != 0
    if segmentFilter
    {
        tile.filterLevels = keySegmentFilterLevels(ref layout.loopFilter, segmentation)
    }

    if layout.loopFilter.level and (updates.transformMode or segmentFilter)
    {
        tile.loopMasks.luma.resize(tile.columns * 2, tile.rows * 2)
        tile.loopMasks.chroma.resize(tile.columns, tile.rows)
    }

    tile.above.resize(tile.columns)
    tile.left.resize(tile.rows)
    for plane in 3_u32
    {
        let scale = plane ? 1_u32 : 2_u32
        tile.aboveHasResidual[plane].resize(tile.columns * scale)
        tile.leftHasResidual[plane].resize(tile.rows * scale)
    }

    // A clipped edge transform still writes its whole square into the storage planes.
    let alignment = 1_u32 << min(3_u32, updates.transformMode)
    let columns   = (tile.columns + alignment - 1) & ~(alignment - 1)
    let rows      = (tile.rows + alignment - 1) & ~(alignment - 1)
    tile.frame.resize(cast(s32, columns * 8), cast(s32, rows * 8))
    tile.frame.studioRange = not header.fullRange
    tile.frame.matrix      = header.colorSpace == 2 ? .Bt709 : (header.colorSpace == 5 ? .Bt2020 : .Bt601)

    let superblockRows    = (tile.rows + 7) / 8
    let superblockColumns = (tile.columns + 7) / 8
    for tileRow in layout.tileRows
    {
        let rowRange = tileSuperblockRange(cast(u32, tileRow), layout.tileRows, superblockRows)
        for tileColumn in layout.tileColumns
        {
            let columnRange = tileSuperblockRange(cast(u32, tileColumn), layout.tileColumns, superblockColumns)
            if tileRow or tileColumn
            {
                span        = try cursor.next(bytes)
                tile.reader = try startRangeReader(bytes[span.offset until span.offset + span.size])
            }

            if layout.quantization.lossless
            {
                try tile.readTile!{true, false}(columnRange.first, columnRange.end, rowRange.first, rowRange.end)
            }
            else if segmentFilter
            {
                try tile.readTile!{false, true}(columnRange.first, columnRange.end, rowRange.first, rowRange.end)
            }
            else
            {
                try tile.readTile!{false, false}(columnRange.first, columnRange.end, rowRange.first, rowRange.end)
            }
        }
    }

    if segmentFilter
    {
        filterSegmentedKeyPicture(ref tile.frame, tile.columns, tile.rows, layout.loopFilter.sharpness, ref tile.filterLevels, ref tile.loopMasks)
    }
    else if layout.loopFilter.level
    {
        filterKeyPicture(ref tile.frame, tile.columns, tile.rows, ref layout.loopFilter, updates.transformMode ? ref tile.loopMasks : null)
    }

    if skipUpdates
    {
        deref skipUpdates = updates.skip
    }

    tile.frame.width  = cast(s32, header.width)
    tile.frame.height = cast(s32, header.height)
    return #move tile.frame
}
