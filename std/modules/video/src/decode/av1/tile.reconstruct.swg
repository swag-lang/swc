#global #[Swag.StrictSafety]
//! Format: AV1 block reconstruction.
//! Role: Predicts a block, reads its residual and adds it, transform by transform.
//
#global namespace Av1
#global internal

using Core, Core.Errors, Core.Math

const Interpolations: [4] Interpolation = [.Regular, .Smooth, .Sharp, .Bilinear]

private const PartStride = 128_u32

// What the predictions of a block pass through.
struct PredictionScratch
{
    intra:  IntraScratch
    inter:  InterScratch
    detail: LumaDetail
    parts:  [2, 128 * 128] s16
    mask:   [128 * 128] u8
    beside: [128 * 128] u16     // The prediction to blend with the block, in native samples.
}

// A part of a plane to predict from references.
private struct InterRegion
{
    plane:  u32
    column: u32     // In samples of the plane.
    row:    u32
    width:  u32
    height: u32
}

impl Tile
{
    mtd reconstruct!{T}() fail
    {
        let block = ref .block
        let info  = block.info
        if info.skip
        {
            .clearContexts()
        }

        if not info.isInter
        {
            if info.paletteSizes[0]
            {
                .paintPlane!{T}(0)
            }

            if info.paletteSizes[1]
            {
                .paintPlane!{T}(1)
                .paintPlane!{T}(2)
            }

            try .readResidual!{T}()
            return
        }

        .predictInter!{T}()
        if not info.skip
        {
            try .readResidual!{T}()
        }

        let sequence = ref .state.sequence
        .markDecoded(0, block.column, block.row, block.columns, block.rows)
        if block.hasChroma
        {
            let columns = max(block.columns >> sequence.shiftX, 1_u32)
            let rows    = max(block.rows >> sequence.shiftY, 1_u32)
            .markDecoded(1, block.column >> sequence.shiftX, block.row >> sequence.shiftY, columns, rows)
            .markDecoded(2, block.column >> sequence.shiftX, block.row >> sequence.shiftY, columns, rows)
        }
    }

    // Addresses a sample of the picture being decoded.
    #[Swag.Inline]
    private mtd sampleAt!{T}(plane, column, row: u32)->[*] T
    {
        let picture = unwrap .state.picture
        return picture.planeAt!{T}(plane) + cast(u64, row) * picture.strides[plane] + column
    }

    private mtd paintPlane!{T}(plane: u32)
    {
        let block    = ref .block
        let sequence = ref .state.sequence
        let shiftX   = plane ? sequence.shiftX : 0
        let shiftY   = plane ? sequence.shiftY : 0
        let target   = .sampleAt!{T}(plane, (block.column >> shiftX) * 4, (block.row >> shiftY) * 4)
        .paintPalette!{T}(plane, target, .state.picture!.strides[plane], max((block.columns * 4) >> shiftX, 4_u32), max((block.rows * 4) >> shiftY, 4_u32))
    }

    // Reads the residual by squares of at most 64 luma samples, luma before chroma in each one.
    private mtd readResidual!{T}() fail
    {
        let block    = ref .block
        let info     = block.info
        let sequence = ref .state.sequence
        let columns  = min(block.columns, 16_u32)
        let rows     = min(block.rows, 16_u32)
        var row: u32
        while row < block.rows
        {
            var column: u32
            while column < block.columns
            {
                if info.isInter and not block.lossless
                {
                    try .readTransformTree!{T}(block.column + column, block.row + row, columns, rows)
                }
                else
                {
                    try .readPlane!{T}(0, block.column + column, block.row + row, columns, rows, block.transform)
                }

                if block.hasChroma
                {
                    let width  = max(columns >> sequence.shiftX, 1_u32)
                    let height = max(rows >> sequence.shiftY, 1_u32)
                    let x      = (block.column + column) >> sequence.shiftX
                    let y      = (block.row + row) >> sequence.shiftY
                    let size   = .chromaTransform()
                    try .readPlane!{T}(1, x, y, width, height, size)
                    try .readPlane!{T}(2, x, y, width, height, size)
                }

                column += 16
            }

            row += 16
        }
    }

    private mtd chromaTransform()->TransformSize
    {
        let block = ref .block
        return block.lossless ? .Size4x4 : chromaTransformSize(block.size, .state.sequence.shiftX, .state.sequence.shiftY)
    }

    // Decodes the transforms of a part of a plane, in cells of the plane.
    private mtd readPlane!{T}(plane, column, row, columns, rows: u32, size: TransformSize) fail
    {
        let sequence = ref .state.sequence
        let width    = 1_u32 << (TransformWidthLog2[cast(u32, size)] - 2)
        let height   = 1_u32 << (TransformHeightLog2[cast(u32, size)] - 2)
        let endX     = min(column + columns, .state.grid.columns >> (plane ? sequence.shiftX : 0))
        let endY     = min(row + rows, .state.grid.rows >> (plane ? sequence.shiftY : 0))
        var y        = row
        while y < endY
        {
            var x = column
            while x < endX
            {
                if not .block.info.isInter
                {
                    .predictIntraTransform!{T}(plane, x, y, size)
                    .markDecoded(plane, x, y, width, height)
                }

                if not .block.info.skip
                {
                    try .addResidual!{T}(plane, x, y, size)
                }

                x += width
            }

            y += height
        }
    }

    private mtd readTransformTree!{T}(column, row, columns, rows: u32) fail
    {
        let grid = ref .state.grid
        if column >= grid.columns or row >= grid.rows
        {
            return
        }

        let size   = .state.transforms[cast(u64, row) * grid.columns + column]
        let width  = 1_u32 << (TransformWidthLog2[cast(u32, size)] - 2)
        let height = 1_u32 << (TransformHeightLog2[cast(u32, size)] - 2)
        if columns <= width and rows <= height
        {
            try .addResidual!{T}(0, column, row, size)
            return
        }

        let partColumns = columns >= rows ? columns / 2 : columns
        let partRows    = rows >= columns ? rows / 2 : rows
        var y           = row
        while y < row + rows
        {
            var x = column
            while x < column + columns
            {
                try .readTransformTree!{T}(x, y, partColumns, partRows)
                x += partColumns
            }

            y += partRows
        }
    }

    private mtd addResidual!{T}(plane, column, row: u32, size: TransformSize) fail
    {
        let residual = try .readCoefficients(plane, column, row, size)
        if residual.columns
        {
            addInverseTransform!{T}(.sampleAt!{T}(plane, column * 4, row * 4),
                                    .state.picture!.strides[plane],
                                    ref .coefficients[0],
                                    size,
                                    residual.kind,
                                    .block.lossless,
                                    residual.columns,
                                    residual.rows,
                                    .state.sequence.bitDepth)
        }
    }

    private mtd predictIntraTransform!{T}(plane, column, row: u32, size: TransformSize)
    {
        let block = ref .block
        if block.info.paletteSizes[cast(u32, plane != 0)]
        {
            return
        }

        let sequence   = ref .state.sequence
        let shiftX     = plane ? sequence.shiftX : 0
        let shiftY     = plane ? sequence.shiftY : 0
        let follows    = plane != 0 and block.chromaMode == ChromaFromLuma
        let mode       = plane ? (follows ? IntraMode.Dc : CodedIntraModes[block.chromaMode]) : CodedIntraModes[block.info.mode]
        let above      = plane ? block.aboveChroma : block.above
        let left       = plane ? block.leftChroma : block.left
        let haveAbove  = above != null or row > block.row >> shiftY
        let haveLeft   = left != null or column > block.column >> shiftX
        let widthLog2  = cast(u32, TransformWidthLog2[cast(u32, size)])
        let heightLog2 = cast(u32, TransformHeightLog2[cast(u32, size)])
        .predictIntraRegion!{T}(plane, column, row, widthLog2, heightLog2, mode, plane ? block.chromaAngleDelta : block.angleDelta, block.recursive and not plane, haveAbove, haveLeft)
        if not follows
        {
            return
        }

        // Luma is known up to the last transform that starts inside of the frame.
        let luma    = .state.transforms[cast(u64, block.row) * .state.grid.columns + block.column]
        let cellsX  = 1_u32 << (TransformWidthLog2[cast(u32, luma)] - 2)
        let cellsY  = 1_u32 << (TransformHeightLog2[cast(u32, luma)] - 2)
        let endX    = block.column + ((block.knownColumns + cellsX - 1) & ~(cellsX - 1))
        let endY    = block.row + ((block.knownRows + cellsY - 1) & ~(cellsY - 1))
        let x       = column << shiftX
        let y       = row << shiftY
        let width   = 1_u32 << widthLog2
        let height  = 1_u32 << heightLog2
        let picture = unwrap .state.picture
        if plane == 1
        {
            gatherLumaDetail!{T}(ref .scratch.detail, .sampleAt!{T}(0, x * 4, y * 4), picture.strides[0], (endX - x) * 4, (endY - y) * 4, width, height, shiftX, shiftY)
        }

        addChromaFromLuma!{T}(.sampleAt!{T}(plane, column * 4, row * 4), picture.strides[plane], ref .scratch.detail, width, height, block.alphas[plane - 1], sequence.bitDepth)
    }

    private mtd predictIntraRegion!{T}(plane, column, row, widthLog2, heightLog2: u32, mode: IntraMode, angleDelta: s8, recursive, haveAbove, haveLeft: bool)
    {
        let block    = ref .block
        let state    = .state
        let sequence = ref state.sequence
        let shiftX   = plane ? sequence.shiftX : 0
        let shiftY   = plane ? sequence.shiftY : 0
        let picture  = unwrap state.picture
        let above    = plane ? block.aboveChroma : block.above
        let left     = plane ? block.leftChroma : block.left
        var region   = IntraBlock{
            column: column * 4,
            row: row * 4,
            lastColumn: ((state.grid.columns * 4) >> shiftX) - 1,
            lastRow: ((state.grid.rows * 4) >> shiftY) - 1,
            widthLog2: widthLog2,
            heightLog2: heightLog2,
            bitDepth: sequence.bitDepth,
            mode: mode,
            recursive: recursive,
            recursiveMode: block.recursiveMode,
            angleDelta: angleDelta,
            haveAbove: haveAbove,
            haveLeft: haveLeft,
            haveAboveRight: .isDecodedBeside(plane, column, row, 1_u32 << (widthLog2 - 2)),
            haveBelowLeft: .isDecodedBelow(plane, column, row, 1_u32 << (heightLog2 - 2)),
            filterEdges: sequence.intraEdgeFilter,
            smoothNeighbour: isSmoothNeighbor(above, plane) or isSmoothNeighbor(left, plane)}
        predictIntra!{T}(picture.planeAt!{T}(plane), picture.strides[plane], ref region, ref .scratch.intra)
    }

    // Predicts every plane of a block from references.
    private mtd predictInter!{T}()
    {
        let state    = .state
        let block    = ref .block
        let info     = block.info
        let sequence = ref state.sequence
        var local: WarpModel
        if block.motionKind == .Warped
        {
            local = fitWarpModel(ref .search.samples, .search.sampleCount, block.column * 4, block.row * 4, block.columns * 4, block.rows * 4, info.motion[0].row, info.motion[0].column)
        }

        for plane in block.hasChroma ? 3_u32 : 1_u32
        {
            let shiftX  = plane ? sequence.shiftX : 0
            let shiftY  = plane ? sequence.shiftY : 0
            let column  = (block.column >> shiftX) * 4
            let row     = (block.row >> shiftY) * 4
            var width   = (block.columns * 4) >> shiftX
            var height  = (block.rows * 4) >> shiftY
            let isSmall = (width < 4 or height < 4) and .usesOwnMotion()
            if isSmall
            {
                // The luma blocks this chroma covers predict their part each.
                var y: u32
                while y < max(height, 4_u32)
                {
                    var x: u32
                    while x < max(width, 4_u32)
                    {
                        let candidate = state.grid.readAt((block.column & ~shiftX) + cast(u32, x != 0), (block.row & ~shiftY) + cast(u32, y != 0))
                        .predictRegion!{T}({plane, column + x, row + y, width, height}, candidate, null)
                        x += width
                    }

                    y += height
                }

                continue
            }

            width  = max(width, 4_u32)
            height = max(height, 4_u32)
            let region = InterRegion{plane, column, row, width, height}
            if block.interIntra
            {
                const Modes: [4] IntraMode = [.Dc, .Vertical, .Horizontal, .Smooth]
                let above = plane ? block.aboveChroma : block.above
                let left  = plane ? block.leftChroma : block.left
                .predictIntraRegion!{T}(plane, column / 4, row / 4, 31 - Swag.leadingZeros(width), 31 - Swag.leadingZeros(height), Modes[block.interIntraMode], 0, false, above != null, left != null)
            }

            .predictRegion!{T}(region, info, ref local)
            if block.motionKind == .Overlapped
            {
                .overlap!{T}(region)
            }
        }
    }

    // Whether every luma block below a small chroma one refers to other frames.
    private mtd usesOwnMotion()->bool
    {
        let block    = ref .block
        let sequence = ref .state.sequence
        for row in block.row & ~(block.rows == 1 ? sequence.shiftY : 0) until block.row + 1
        {
            for column in block.column & ~(block.columns == 1 ? sequence.shiftX : 0) until block.column + 1
            {
                if not .state.grid.readAt(column, row).usesReferences()
                {
                    return false
                }
            }
        }

        return true
    }

    // Predicts a region with the motion of `source`, and blends its parts as the block states.
    private mtd predictRegion!{T}(region: InterRegion, source: *const BlockInfo, local: maybe *const WarpModel)
    {
        let state      = .state
        let block      = ref .block
        let scratch    = ref .scratch
        let picture    = unwrap state.picture
        let depth      = state.sequence.bitDepth
        let stride     = picture.strides[region.plane]
        let target     = .sampleAt!{T}(region.plane, region.column, region.row)
        let shiftX     = region.plane ? state.sequence.shiftX : 0
        let shiftY     = region.plane ? state.sequence.shiftY : 0
        let vertical   = Interpolations[source.interpolation[0]]
        let horizontal = Interpolations[source.interpolation[1]]
        let compound   = source.isCompound()
        for list in compound ? 2_u32 : 1_u32
        {
            let index         = source.references[list]
            let plane         = ref state.referencePlanes[index, region.plane]
            let model         = .warpFor(region, source, index, local)
            let part: [*] s16 = ref scratch.parts[list, 0]
            let output        = block.interIntra ? cast([*] T, ref scratch.beside[0]) : target
            let outStride     = block.interIntra ? PartStride : stride
            if model
            {
                if compound
                {
                    warpPart!{T}(part, plane, unwrap model, region.column, region.row, region.width, region.height, shiftX, shiftY, depth)
                }
                else
                {
                    warpBlock!{T}(output, outStride, plane, unwrap model, region.column, region.row, region.width, region.height, shiftX, shiftY, depth)
                }

                continue
            }

            let vector   = source.motion[list]
            let position = referencePosition(state.scales[index], region.column, region.row, vector.row, vector.column, shiftX, shiftY)
            if compound
            {
                predictPart!{T}(part, plane, position, region.width, region.height, horizontal, vertical, depth, ref scratch.inter)
            }
            else
            {
                predictBlock!{T}(output, outStride, plane, position, region.width, region.height, horizontal, vertical, depth, ref scratch.inter)
            }
        }

        if block.interIntra
        {
            .blendIntra!{T}(region, target, stride)
        }
        else if compound
        {
            .joinParts!{T}(region, target, stride)
        }
    }

    // Returns the model that moves a region, or null when its vector does.
    private mtd warpFor(region: InterRegion, source: *const BlockInfo, reference: s8, local: maybe *const WarpModel)->maybe *const WarpModel
    {
        let header = ref .state.header
        if region.width < 8 or region.height < 8 or header.integerMotion
        {
            return null
        }

        if .block.motionKind == .Warped and local and local.valid
        {
            return local
        }

        let isGlobal = (source.mode == GlobalMotionMode or source.mode == GlobalGlobalMotion) and
                       header.globalMotion[reference].kind > .Translation and
                       not .state.isScaled(reference) and
                       .state.warps[reference].valid
        return isGlobal ? ref .state.warps[reference] : null
    }

    private mtd blendIntra!{T}(region: InterRegion, target: [*] T, stride: u32)
    {
        let block        = ref .block
        let mask: [*] u8 = ref .scratch.mask[0]
        let beside       = cast([*] const T, ref .scratch.beside[0])
        if not block.usesWedge
        {
            const Modes: [4] InterIntraMode = [.Dc, .Vertical, .Horizontal, .Smooth]
            fillInterIntraMask(mask, PartStride, Modes[block.interIntraMode], region.width, region.height)
            blendInterIntra!{T}(target, stride, beside, PartStride, region.width, region.height, mask, PartStride, 0, 0)
            return
        }

        if not region.plane
        {
            fillWedgeMask(mask, PartStride, region.width, region.height, block.wedge, false)
        }

        let shiftX = region.plane ? .state.sequence.shiftX : 0
        let shiftY = region.plane ? .state.sequence.shiftY : 0
        blendInterIntra!{T}(target, stride, beside, PartStride, region.width, region.height, mask, PartStride, shiftX, shiftY)
    }

    private mtd joinParts!{T}(region: InterRegion, target: [*] T, stride: u32)
    {
        let state                 = .state
        let header                = ref state.header
        let block                 = ref .block
        let depth                 = state.sequence.bitDepth
        let mask:   [*] u8        = ref .scratch.mask[0]
        let first:  [*] const s16 = ref .scratch.parts[0, 0]
        let second: [*] const s16 = ref .scratch.parts[1, 0]
        let shiftX                = region.plane ? state.sequence.shiftX : 0
        let shiftY                = region.plane ? state.sequence.shiftY : 0
        switch block.compound
        {
        case .Average:
            averageParts!{T}(target, stride, first, second, region.width, region.height, depth)

        case .Distance:
            let info     = block.info
            let forward  = abs(state.sequence.distance(header.orderHints[info.references[0]], header.orderHint))
            let backward = abs(state.sequence.distance(header.orderHints[info.references[1]], header.orderHint))
            let weights  = distanceWeights(cast(u32, forward), cast(u32, backward))
            weighParts!{T}(target, stride, first, second, region.width, region.height, weights, depth)

        case .Wedge:
            if not region.plane
            {
                fillWedgeMask(mask, PartStride, region.width, region.height, block.wedge, block.invertsMask)
            }

            maskParts!{T}(target, stride, first, second, region.width, region.height, mask, PartStride, shiftX, shiftY, depth)

        case .Difference:
            if not region.plane
            {
                fillDifferenceMask!{T}(mask, PartStride, first, second, region.width, region.height, block.invertsMask, depth)
            }

            maskParts!{T}(target, stride, first, second, region.width, region.height, mask, PartStride, shiftX, shiftY, depth)
        }
    }

    // Blends the predictions the neighbors would make into the sides of the block.
    private mtd overlap!{T}(region: InterRegion)
    {
        let state    = .state
        let block    = ref .block
        let sequence = ref state.sequence
        let shiftX   = region.plane ? sequence.shiftX : 0
        let shiftY   = region.plane ? sequence.shiftY : 0
        let size     = region.plane ? planeBlockSize(block.size, shiftX, shiftY) : block.size
        if block.above and size >= Block8x8
        {
            let limit  = min(4_u32, cast(u32, BlockColumnsLog2[block.size]))
            var count: u32
            var column = block.column
            while count < limit and column < block.column + block.knownColumns
            {
                let source = state.grid.readAt(column | 1, block.row - 1)
                let step   = clamp(source.columns(), 2_u32, 16_u32)
                if source.usesReferences()
                {
                    count += 1
                    let width  = min(region.width, (step * 4) >> shiftX)
                    let height = min(region.height / 2, 32_u32 >> shiftY)
                    .overlapSide!{T}({region.plane, (column * 4) >> shiftX, region.row, width, height}, source, true)
                }

                column += step
            }
        }

        if block.left
        {
            let limit = min(4_u32, cast(u32, BlockRowsLog2[block.size]))
            var count: u32
            var row   = block.row
            while count < limit and row < block.row + block.knownRows
            {
                let source = state.grid.readAt(block.column - 1, row | 1)
                let step   = clamp(source.rows(), 2_u32, 16_u32)
                if source.usesReferences()
                {
                    count += 1
                    let width  = min(region.width / 2, 32_u32 >> shiftX)
                    let height = min(region.height, (step * 4) >> shiftY)
                    .overlapSide!{T}({region.plane, region.column, (row * 4) >> shiftY, width, height}, source, false)
                }

                row += step
            }
        }
    }

    private mtd overlapSide!{T}(region: InterRegion, source: *const BlockInfo, above: bool)
    {
        let state    = .state
        let beside   = cast([*] T, ref .scratch.beside[0])
        let index    = source.references[0]
        let vector   = source.motion[0]
        let shiftX   = region.plane ? state.sequence.shiftX : 0
        let shiftY   = region.plane ? state.sequence.shiftY : 0
        let position = referencePosition(state.scales[index], region.column, region.row, vector.row, vector.column, shiftX, shiftY)
        predictBlock!{T}(beside, PartStride, ref state.referencePlanes[index, region.plane], position, region.width, region.height,
                         Interpolations[source.interpolation[1]], Interpolations[source.interpolation[0]], state.sequence.bitDepth, ref .scratch.inter)
        blendOverlap!{T}(.sampleAt!{T}(region.plane, region.column, region.row), state.picture!.strides[region.plane], beside, PartStride, region.width, region.height, above)
    }
}

private func isSmoothNeighbor(neighbor: maybe *const BlockInfo, plane: u32)->bool
{
    if not neighbor
    {
        return false
    }

    return plane ? not neighbor.usesReferences() and neighbor.chromaSmooth : neighbor.mode >= 9 and neighbor.mode <= 11
}

// The transform the chroma of a block uses unless it is lossless.
func chromaTransformSize(size: u8, shiftX, shiftY: u32)->TransformSize
{
    let plane = planeBlockSize(size, shiftX, shiftY)
    return transformSize(min(cast(u32, BlockColumnsLog2[plane]) + 2, 5_u32), min(cast(u32, BlockRowsLog2[plane]) + 2, 5_u32))
}
