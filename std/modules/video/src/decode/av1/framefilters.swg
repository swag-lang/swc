//! Format: AV1 frame filters.
//! Role: Walks the edges, blocks and units of a decoded frame and smooths them in place.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Planes the filters write to, which trade places with those of the picture.
struct FilterPlanes
{
    planes: [3] Array!{u8}
}

// The rows of one stage are independent, so workers take them by bands of this many cells.
private const BandRows = 32_u32

struct FrameFilters
{
    private
    {
        spares: [3] FilterPlanes
        levels: [4, 8, 8, 2] u8     // By edge kind, segment, reference and whether the block has motion of its own.
    }
}

impl FrameFilters
{
    // Applies every filter the header of a frame chooses.
    mtd filter!{T}(state: *FrameState)
        where .spares keeps state
    {
        let header   = ref state.header
        let picture  = unwrap state.picture
        let restores = header.restoration.enabled
        var enhanced: bool
        if header.deblock.levels[0] or header.deblock.levels[1]
        {
            let filters = me
            .prepareLevels(header)
            for plane in picture.planeCount where not plane or header.deblock.levels[plane + 1]
            {
                for horizontal in [false, true]
                {
                    parallel for |filters, state, plane, horizontal| band in bandCount(header.rows)
                    {
                        filters.deblockEdges!{T}(state, plane, horizontal, cast(u32, band) * BandRows)
                    }
                }
            }
        }

        // The first spare then holds the picture before its enhancement, which restoration reads too.
        if header.directional.enabled
        {
            .prepareSpare(picture, 0, true)
            enhancePlanes!{T}(state, picture, .spares[0].planes[0].toSlice(), .spares[0].planes[1].toSlice(), .spares[0].planes[2].toSlice())
            swapPlanes(picture, ref .spares[0])
            enhanced = true
        }

        if header.upscaledWidth != header.width
        {
            .prepareSpare(picture, 1, false)
            for plane in picture.planeCount
            {
                widenPlane!{T}(state, plane, .spares[1].planes[plane].toSlice(), picture.planes[plane].toSlice())
            }

            swapPlanes(picture, ref .spares[1])
            if enhanced and restores
            {
                for plane in picture.planeCount
                {
                    widenPlane!{T}(state, plane, .spares[1].planes[plane].toSlice(), .spares[0].planes[plane].toSlice())
                    Core.swap(ref .spares[0].planes[plane], ref .spares[1].planes[plane])
                }
            }
        }

        if restores
        {
            .prepareSpare(picture, 2, true)
            for plane in picture.planeCount where header.restoration.kinds[plane] != .None
            {
                let original = enhanced ? .spares[0].planes[plane].storage() : picture.planes[plane].storage()
                restorePlane!{T}(state, plane, .spares[2].planes[plane].toSlice(), original)
            }

            swapPlanes(picture, ref .spares[2])
        }
    }

    // Sizes spare planes for a picture, whose samples they can start from.
    private mtd prepareSpare(picture: *const Picture, index: u32, copies: bool)
    {
        for plane in picture.planeCount
        {
            let source = ref picture.planes[plane]
            let target = ref .spares[index].planes[plane]
            target.resize(source.count)
            if copies
            {
                Memory.copy(target.storage(), source.storage(), source.count)
            }
        }
    }

    private mtd prepareLevels(header: *const FrameHeader)
    {
        for edge in 4_u32
        {
            for segment in 8_u32
            {
                for reference in 8_u32
                {
                    for moves in 2_u32
                    {
                        .levels[edge, segment, reference, moves] = cast(u8, edgeLevel(header, edge, segment, reference, moves, 0))
                    }
                }
            }
        }
    }

    #[Swag.Inline]
    private mtd const level(header: *const FrameHeader, block: *const BlockInfo, edge: u32)->u32
    {
        let reference = cast(u32, max(block.references[0], IntraReference))
        let moves     = cast(u32,
                             block.mode >= NearestMotion and
                             block.mode != GlobalMotionMode and
                             block.mode != GlobalGlobalMotion and
                             reference != 0)
        if header.filterDeltas
        {
            return edgeLevel(header, edge, block.segment, reference, moves, block.filterDeltas[header.filterDeltasPerEdge ? edge : 0])
        }

        return .levels[edge, block.segment, reference, moves]
    }

    // Filters the edges of a plane in one direction: between columns, or between rows when `horizontal`.
    //
    // Handles the edges of one band of luma cells from `first` on.
    private mtd deblockEdges!{T}(state: *FrameState, plane: u32, horizontal: bool, first: u32)
    {
        let header  = ref state.header
        let picture = unwrap state.picture
        let grid    = ref state.grid
        let shiftX  = plane ? picture.shiftX : 0
        let shiftY  = plane ? picture.shiftY : 0
        let edge    = plane ? plane + 1 : cast(u32, horizontal)
        let stride  = picture.strides[plane]
        let columns = ((header.width + 3) / 4 + shiftX) >> shiftX
        let rows    = ((header.height + 3) / 4 + shiftY) >> shiftY
        let backX   = horizontal ? 0_u32 : 1_u32 << shiftX
        let backY   = horizontal ? 1_u32 << shiftY : 0_u32
        let origin  = picture.planeAt!{T}(plane)
        for row in max(first >> shiftY, cast(u32, horizontal)) until min((first + BandRows) >> shiftY, rows)
        {
            let cellY = (row << shiftY) | shiftY
            var next  = horizontal ? 0_u32 : 1_u32
            while next < columns
            {
                let column = next
                let cellX  = (column << shiftX) | shiftX
                let block  = grid.at(cellX, cellY)
                let size   = cast(u32, transformAt(state, block, plane, cellX, cellY))
                let side   = cast(u32, horizontal ? TransformHeightLog2[size] : TransformWidthLog2[size])
                let across = horizontal ? row : column

                // The rest of a transform holds no edge between columns, nor does a row of cells inside of one.
                let cells  = 1_u32 << (TransformWidthLog2[size] - 2)
                let inside = (across & ((1_u32 << (side - 2)) - 1)) != 0
                next = horizontal and not inside ? column + 1 : (column | (cells - 1)) + 1
                if inside
                {
                    continue
                }

                if block.skip and block.usesReferences()
                {
                    let planeSize = plane ? planeBlockSize(block.size, shiftX, shiftY) : block.size
                    let extent    = 1_u32 << (horizontal ? BlockRowsLog2[planeSize] : BlockColumnsLog2[planeSize])
                    if across & (extent - 1)
                    {
                        continue
                    }
                }

                let before = grid.at(cellX - backX, cellY - backY)
                var level  = .level(header, block, edge)
                if not level
                {
                    level = .level(header, before, edge)
                    if not level
                    {
                        continue
                    }
                }

                let previous = cast(u32, transformAt(state, before, plane, cellX - backX, cellY - backY))
                let shorter  = min(side, cast(u32, horizontal ? TransformHeightLog2[previous] : TransformWidthLog2[previous]))
                let length   = shorter == 2 ? LoopFilterLength.Taps4 : (plane ? LoopFilterLength.Taps6 : (shorter == 3 ? LoopFilterLength.Taps8 : LoopFilterLength.Taps14))
                let samples  = origin + cast(u64, row * 4) * stride + column * 4
                filterLoopEdge!{T}(samples, horizontal ? stride : 1, horizontal ? 1 : stride, 4, length, loopThresholds(level, header.deblock.sharpness), picture.bitDepth)
            }
        }
    }
}

private func swapPlanes(picture: *Picture, spare: *FilterPlanes)
{
    for plane in picture.planeCount
    {
        Core.swap(ref picture.planes[plane], ref spare.planes[plane])
    }
}

// Returns the size of the transform that covers a cell of luma, in a plane.
#[Swag.Inline]
private func transformAt(state: *FrameState, block: *const BlockInfo, plane, column, row: u32)->TransformSize
{
    if not plane
    {
        return state.transforms[cast(u64, row) * state.grid.columns + column]
    }

    return state.header.lossless[block.segment] ? .Size4x4 : chromaTransformSize(block.size, state.sequence.shiftX, state.sequence.shiftY)
}

// Returns how strongly to filter an edge: vertical and horizontal ones of luma, then those of the chroma planes.
private func edgeLevel(header: *const FrameHeader, edge, segment, reference, moves: u32, delta: s8)->u32
{
    const Most     = 63_s32
    const Features = [SegmentFeature.VerticalLumaFilter, .HorizontalLumaFilter, .ChromaBFilter, .ChromaRFilter]
    let deblock = ref header.deblock
    var level   = clamp(cast(s32, deblock.levels[edge]) + delta, 0, Most)
    if header.segmentFeature(segment, Features[edge])
    {
        level = clamp(level + header.segmentValue(segment, Features[edge]), 0, Most)
    }

    if deblock.usesDeltas
    {
        let scale  = 1_s32 << cast(u8, level >> 5)
        var change = deblock.referenceDeltas[reference]
        if reference
        {
            change += deblock.modeDeltas[moves]
        }

        level = clamp(level + change * scale, 0, Most)
    }

    return cast(u32, level)
}

private func bandCount(rows: u32)->u32 => (rows + BandRows - 1) / BandRows

// Enhances the blocks of a picture. Each plane is split alone: a band of cells has its rows of each one.
private func enhancePlanes!{T}(state: *const FrameState, picture: *const Picture, luma, blue, red: [..] u8)
{
    let lumaBands = bandsOf!{T}(picture, 0, luma)
    let blueBands = bandsOf!{T}(picture, 1, blue)
    let redBands  = bandsOf!{T}(picture, 2, red)
    parallel for |state, const lumaBands, const blueBands, const redBands| band in bandCount(state.header.rows)
    {
        let hasChroma = blueBands.count() != 0
        let rows      = BandPlanes{[lumaBands[band], hasChroma ? blueBands[band] : [], hasChroma ? redBands[band] : []]}
        enhanceRows!{T}(state, rows, cast(u32, band) * BandRows)
    }
}

// The rows of each plane that one band of cells writes.
private struct BandPlanes
{
    planes: [3] [..] u8
}

private func bandsOf!{T}(picture: *const Picture, plane: u32, target: [..] u8)->Swag.Parts!{u8}
    where result from target
{
    let rowBytes = cast(u64, picture.strides[plane]) * #sizeof(T)
    let present  = plane < picture.planeCount ? target : target[until 0]
    return Swag.partsOf(present, max(cast(u64, (BandRows * 4) >> (plane ? picture.shiftY : 0)) * rowBytes, 1))
}

// Enhances the blocks of one band of cells from `first` on, from the picture to `target`.
private func enhanceRows!{T}(state: *const FrameState, target: BandPlanes, first: u32)
{
    let header  = ref state.header
    let filter  = ref header.directional
    let picture = unwrap state.picture
    let grid    = ref state.grid
    let depth   = picture.bitDepth
    let extra   = depth - 8
    let wide    = (header.columns + 15) >> 4
    var row     = first
    while row < min(first + BandRows, header.rows)
    {
        var column: u32
        while column < header.columns
        {
            let index = state.directionalIndices[cast(u64, row >> 4) * wide + (column >> 4)]
            if index < 0
            {
                column = (column | 15) + 1
                continue
            }

            let x = column
            column += 2
            if grid.readAt(x, row).skip and
               grid.readAt(x + 1, row).skip and
               grid.readAt(x, row + 1).skip and
               grid.readAt(x + 1, row + 1).skip
            {
                continue
            }

            var sides: BlockSides
            if x
            {
                sides |= .Left
            }

            if x + 2 < header.columns
            {
                sides |= .Right
            }

            if row
            {
                sides |= .Top
            }

            if row + 2 < header.rows
            {
                sides |= .Bottom
            }

            let found = findDirection!{T}(picture.planeAt!{T}(0) + cast(u64, row * 4) * picture.strides[0] + x * 4, picture.strides[0], depth)
            for plane in picture.planeCount
            {
                let shiftX    = plane ? picture.shiftX : 0
                let shiftY    = plane ? picture.shiftY : 0
                let primary   = (plane ? filter.chromaPrimary[index] : filter.lumaPrimary[index]) << extra
                let secondary = (plane ? filter.chromaSecondary[index] : filter.lumaSecondary[index]) << extra
                if not primary and not secondary
                {
                    continue
                }

                let direction = not primary ? 0 : (plane ? chromaDirection(found.direction, shiftX, shiftY) : found.direction)
                let strength  = plane ? primary : adjustLumaStrength(primary, found.variance)
                let stride    = picture.strides[plane]
                let offset    = cast(u64, (row * 4) >> shiftY) * stride + ((x * 4) >> shiftX)
                let start     = cast(u64, (first * 4) >> shiftY) * stride
                filterDirectional!{T}(cast([*] T, target.planes[plane].buffer) + (offset - start),
                                      stride,
                                      picture.planeAt!{T}(plane) + offset,
                                      stride,
                                      8 >> shiftX,
                                      8 >> shiftY,
                                      strength,
                                      secondary,
                                      filter.damping + extra - cast(u32, plane != 0),
                                      direction,
                                      sides,
                                      depth)
            }
        }

        row += 2
    }
}

private func widenPlane!{T}(state: *FrameState, plane: u32, target: [..] u8, source: [..] const u8)
{
    let header      = ref state.header
    let picture     = unwrap state.picture
    let shiftX      = plane ? picture.shiftX : 0
    let shiftY      = plane ? picture.shiftY : 0
    let stride      = picture.strides[plane]
    let rows        = (header.height + shiftY) >> shiftY
    let width       = (header.upscaledWidth + shiftX) >> shiftX
    let sourceWidth = (header.width + shiftX) >> shiftX
    let lastColumn  = ((header.columns * 4) >> shiftX) - 1
    let depth       = picture.bitDepth
    let rowBytes    = cast(u64, stride) * #sizeof(T)
    let bands       = Swag.partsOf(target[until rows * rowBytes], BandRows * rowBytes)
    parallel for |const bands, source, stride, rowBytes, rows, width, sourceWidth, lastColumn, depth| band in bands.count()
    {
        let first = cast(u32, band) * BandRows
        let count = min(BandRows, rows - first)
        upscaleRows!{T}(bands[band],
                        stride,
                        source[first * rowBytes until (first + count) * rowBytes],
                        stride,
                        width,
                        sourceWidth,
                        lastColumn,
                        count,
                        depth)
    }
}

// Restores a plane from the picture to `target`. `original` holds the samples before their enhancement.
private func restorePlane!{T}(state: *const FrameState, plane: u32, target: [..] u8, original: [*] const u8)
{
    let picture  = unwrap state.picture
    let shiftY   = plane ? picture.shiftY : 0
    let height   = (state.header.height + shiftY) >> shiftY
    let rowBytes = cast(u64, picture.strides[plane]) * #sizeof(T)

    // Stripes start eight rows of luma higher than the superblocks.
    let stripes = Swag.partsOf(target[until height * rowBytes], (64_u32 >> shiftY) * rowBytes, (56_u32 >> shiftY) * rowBytes)
    parallel for |const stripes, state, plane, original| stripe in stripes.count()
    {
        restoreStripe!{T}(state, plane, cast(u32, stripe), stripes[stripe], original)
    }
}

// Restores one stripe of a plane to `target`, which has the rows of this stripe.
private func restoreStripe!{T}(state: *const FrameState, plane, index: u32, target: [..] u8, original: [*] const u8)
{
    let header   = ref state.header
    let picture  = unwrap state.picture
    let grid     = ref state.restoration[plane]
    let shiftX   = plane ? picture.shiftX : 0
    let shiftY   = plane ? picture.shiftY : 0
    let width    = (header.upscaledWidth + shiftX) >> shiftX
    let height   = (header.height + shiftY) >> shiftY
    let sizeLog2 = header.restoration.unitSizeLog2[plane]
    let stride   = picture.strides[plane]
    let source   = picture.planeAt!{T}(plane)
    let around   = cast([*] const T, original)
    let output   = cast([*] T, target.buffer)
    let offset   = 8_u32 >> shiftY
    let step     = 64_u32 >> shiftY
    let scratch  = Memory.new!{RestorationScratch}()
    defer Memory.delete(scratch)
    let top     = index ? index * step - offset : 0
    let bottom  = min((index + 1) * step - offset, height)
    let unitRow = min((top + offset) >> sizeLog2, grid.rows - 1)
    for unitColumn in grid.columns
    {
        let left  = unitColumn << sizeLog2
        let right = unitColumn + 1 == grid.columns ? width : left + (1_u32 << sizeLog2)
        let unit  = ref grid.units[cast(u64, unitRow) * grid.columns + unitColumn]
        if unit.kind == .None
        {
            continue
        }

        var stripe = RestorationStripe{
            samples: cast([*] const u8, source + cast(u64, top) * stride + left),
            stride: stride,
            width: right - left,
            height: bottom - top,
            columnsBefore: left,
            columnsAfter: width - right}
        for line in 2_u32
        {
            let above = top ? around + cast(u64, top - 1 - line) * stride : source
            let below = bottom == height ? source + cast(u64, height - 1) * stride : around + cast(u64, min(bottom + line, height - 1)) * stride
            stripe.above[line] = cast([*] const u8, above + left)
            stripe.below[line] = cast([*] const u8, below + left)
        }

        let place = output + left
        if unit.kind == .Wiener
        {
            restoreWiener!{T}(place, stride, ref stripe, unit.filter, picture.bitDepth, scratch)
        }
        else
        {
            restoreGuided!{T}(place, stride, ref stripe, unit.set, unit.weights[0], unit.weights[1], picture.bitDepth, scratch)
        }
    }
}
