//! Format: VP9 block reconstruction.
//! Role: Predicts a block, reads its residual coefficients and adds their inverse transforms.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

impl Tile
{
    // Reconstructs a block whose coding choices are known. `columns` and `rows` count its visible 8x8 cells.
    mtd reconstruct!{T}(block: *BlockInfo, columns, rows: u32) fail
    {
        let state  = .state
        let inter  = block.isInter()
        let width  = cast(u32, BlockColumns[block.size])
        let height = cast(u32, BlockRows[block.size])
        if block.skip
        {
            .clearResiduals(width, height)
        }

        if inter
        {
            try .predictInter!{T}(block, width, rows)
            if block.skip
            {
                return
            }
        }

        var coded: bool
        for plane in 3_u32
        {
            let output    = ref state.planes[plane]
            let unitsX    = output.unitsX
            let unitsY    = output.unitsY
            let transform = plane ? block.chromaTransform : block.transform
            let samples   = mutableSamplesOf!{T}(output.samples)
            let at        = cast(u64, .search.row * unitsY * 4) * output.stride + .search.column * unitsX * 4
            let area      = PlaneArea{stride: output.stride,
                                      plane: plane,
                                      unitsX: unitsX,
                                      unitsY: unitsY,
                                      width: width * unitsX,
                                      columns: columns * unitsX,
                                      rows: rows * unitsY}
            if state.layout.quantization.lossless
            {
                coded = (try .reconstructPlane!{T, u8, 1, true}(block, samples, at, ref area, inter)) or coded
                continue
            }

            switch transform
            {
            case 0:  coded = (try .reconstructPlane!{T, u8, 1, false}(block, samples, at, ref area, inter)) or coded
            case 1:  coded = (try .reconstructPlane!{T, u16, 2, false}(block, samples, at, ref area, inter)) or coded
            case 2:  coded = (try .reconstructPlane!{T, u32, 4, false}(block, samples, at, ref area, inter)) or coded
            default: coded = (try .reconstructPlane!{T, u64, 8, false}(block, samples, at, ref area, inter)) or coded
            }
        }

        // The loop filter and the neighbors treat a block without any coefficient as a skipped one.
        if inter and not coded and block.size >= Size8x8
        {
            block.skip = true
        }
    }

    private mtd clearResiduals(width, height: u32)
    {
        let state  = .state
        let column = .search.column
        let row    = .search.row & 7
        for plane in 3_u32
        {
            let unitsX = state.planes[plane].unitsX
            let unitsY = state.planes[plane].unitsY
            let above = cast(u64, column) * unitsX
            Slice.clear(state.aboveResiduals[plane].toSlice()[above until above + width * unitsX])
            Slice.clear(.leftResiduals[plane][row * unitsY until row * unitsY + height * unitsY])
        }
    }

    // Predicts and completes one plane from transforms of `Units` 4x4 units a side.
    //
    // `Contexts` packs the residual contexts of one transform side. Returns whether any transform holds
    // coefficients.
    private mtd reconstructPlane!{T, Contexts, Units: u32, Lossless: bool}(block: *const BlockInfo, samples: [..] T, origin: u64, area: *const PlaneArea, inter: bool)->bool fail
    {
        const Size      = 4 * Units
        const SizeIndex = Units == 1 ? 0_u32 : (Units == 2 ? 1_u32 : (Units == 4 ? 2_u32 : 3_u32))
        const Scans     = [0_u32, 1, 2, 0]
        let state     = .state
        let plane     = area.plane
        let chroma    = plane != 0
        let kind      = cast(u32, chroma)
        let bitDepth  = state.bitDepth
        let x         = .search.column * area.unitsX
        let y         = .search.row * area.unitsY
        let firstX    = .search.firstColumn * area.unitsX
        let above     = state.aboveResiduals[plane].toSlice()[x until state.aboveResiduals[plane].count]
        let left      = .leftResiduals[plane][y & (8 * area.unitsY - 1) until 16]
        let quantizer = state.quantizers[block.segment, kind]
        let nodes: *const CoefficientNodes = ref state.context.coefficients[SizeIndex, kind, cast(u32, inter)]
        let counts:    *CoefficientCounts = ref .counts.coefficients[SizeIndex, kind, cast(u32, inter)]
        var coded: bool
        for line in (area.rows + Units - 1) / Units
        {
            let row = line * Units
            for cell in (area.columns + Units - 1) / Units
            {
                let column    = cell * Units
                let at        = origin + cast(u64, row * 4) * area.stride + column * 4
                let dst       = samples[at until samples.count]
                var transform = IntraTransform.DctDct
                if not inter
                {
                    let mode       = chroma ? block.chromaMode : block.intraModes[Units == 1 ? (row & 1) * 2 + (column & 1) : 0]
                    let aboveRight = Units == 1 and column + 1 < min(area.width, area.columns)
                    predictIntraSquare!{T, Size}(samples, at, area.stride, (area.columns - column) * 4, (area.rows - row) * 4, mode, y + row != 0, x + column != firstX, aboveRight, bitDepth)
                    if block.skip
                    {
                        continue
                    }

                    if not Lossless and Units != 8
                    {
                        transform = intraTransformType(mode, chroma)
                    }
                }

                let context       = cast(u32, Slice.loadAt!{Contexts}(above, column) != 0) + cast(u32, Slice.loadAt!{Contexts}(left, row) != 0)
                let scan          = Scans[cast(u32, transform)]
                let coefficients  = .coefficients[0 until .coefficients.count]
                let endOfBlock    = state.counting ?
                                    (try readTransformCoefficients!{Size, true}(ref .reader, nodes, counts, scan, context, bitDepth, coefficients)) :
                                    (try readTransformCoefficients!{Size, false}(ref .reader, nodes, null, scan, context, bitDepth, coefficients))
                Slice.storeAt(above, column, residualContexts!{Contexts, Units}(endOfBlock != 0, area.columns - column))
                Slice.storeAt(left, row, residualContexts!{Contexts, Units}(endOfBlock != 0, area.rows - row))
                if not endOfBlock
                {
                    continue
                }

                coded = true
                #static if Lossless
                {
                    // A segment may code its own quantizer in a lossless picture. Four is the neutral one.
                    if quantizer.dc != 4 or quantizer.ac != 4
                    {
                        for index in 16_u32
                        {
                            let factor = index ? quantizer.ac : quantizer.dc
                            coefficients[index] = cast #wrap(s32, cast(s64, coefficients[index]) * factor) >> 2
                        }
                    }

                    addLosslessResidual4!{T}(dst, area.stride, coefficients, endOfBlock, bitDepth)
                    Slice.clear(coefficients[until 16])
                }
                else if Units == 1
                {
                    if endOfBlock == 1 and transform == .DctDct
                    {
                        addLossyDcResidual!{T, 4}(dst, area.stride, coefficients[0], quantizer, bitDepth)
                        coefficients[0] = 0
                        continue
                    }

                    addLossyResidual4!{T}(dst, area.stride, coefficients, quantizer, transform, bitDepth)
                    Slice.clear(coefficients[until 16])
                }
                else if Units == 2
                {
                    if endOfBlock == 1 and transform == .DctDct
                    {
                        addLossyDcResidual!{T, 8}(dst, area.stride, coefficients[0], quantizer, bitDepth)
                        coefficients[0] = 0
                        continue
                    }

                    addLossyResidual8!{T}(dst, area.stride, coefficients, quantizer, transform, bitDepth)
                    Slice.clear(coefficients[until 64])
                }
                else if Units == 4
                {
                    addLossyResidual16!{T}(dst, area.stride, coefficients, quantizer, transform, scan, endOfBlock, bitDepth)
                    Slice.clear(coefficients[until coefficientRows16(scan, endOfBlock) * 16])
                }
                else
                {
                    addLossyResidual32!{T}(dst, area.stride, coefficients, quantizer, endOfBlock, bitDepth)
                    Slice.clear(coefficients[until coefficientRows32(endOfBlock) * 32])
                }
            }
        }

        return coded
    }

    // Predicts the visible rows of a block from its references.
    private mtd predictInter!{T}(block: *const BlockInfo, width, rows: u32) fail
    {
        for side in block.isCompound() ? 2_u32 : 1_u32
        {
            let reference = ref .state.references[block.references[side]]
            if not reference.valid
            {
                fail InvalidFormatError{"VP9 reference frame size is too far from the frame size"}
            }

            for plane in 3_u32
            {
                let shiftX = .state.planes[plane].shiftX
                let shiftY = .state.planes[plane].shiftY
                if block.size >= Size8x8
                {
                    .predictPart!{T}(block, reference, plane, side, 0, 0, (width * 8) >> shiftX, (rows * 8) >> shiftY, block.vectors[0, side])
                    continue
                }

                // The format numbers the 4x4 parts of a plane in a row, which names the wrong quarters for the
                // lower part of chroma halved along its rows only. The parts still predict from those.
                var part: u32
                for y in 2_u32 >> shiftY
                {
                    for x in 2_u32 >> shiftX
                    {
                        let vector = meanVector(block, side, part, shiftX, shiftY)
                        .predictPart!{T}(block, reference, plane, side, x * 4, y * 4, 4, 4, vector)
                        part += 1
                    }
                }
            }
        }
    }

    // Predicts the part of a block at (`x`, `y`) samples from its corner.
    private mtd predictPart!{T}(block: *const BlockInfo, reference: *const FrameReference, plane, side, x, y, width, height: u32, vector: MotionVector)
    {
        let output      = ref .state.planes[plane]
        let cellX       = 8_s32 >> output.shiftX     // Samples of the plane in one 8x8 cell.
        let cellY       = 8_s32 >> output.shiftY
        let left        = cast(s32, .search.column * cellX + x)
        let top         = cast(s32, .search.row * cellY + y)
        let samples     = mutableSamplesOf!{T}(output.samples)
        let destination = samples[cast(u64, top) * output.stride + cast(u64, left) until samples.count]
        let source      = ref reference.planes[plane]
        let filter      = block.interpolation
        let unitX       = cast(s32, output.unitsX)     // Sixteenths of a sample in one unit of the vector.
        let unitY       = cast(s32, output.unitsY)
        if not reference.scaled
        {
            let atX = left * 16 + vector.column * unitX
            let atY = top * 16 + vector.row * unitY
            if side
            {
                predictUnscaled!{T, true}(destination, output.stride, source, atX, atY, width, height, filter, ref .scratch)
            }
            else
            {
                predictUnscaled!{T, false}(destination, output.stride, source, atX, atY, width, height, filter, ref .scratch)
            }

            return
        }

        // A vector into a resampled reference first stays close to the frame, then follows its scale. The
        // offset of the block uses its luma position for every plane.
        let state       = .state
        let blockWidth  = cellX * BlockColumns[block.size]
        let blockHeight = cellY * BlockRows[block.size]
        let blockLeft   = cast(s32, .search.column) * cellX
        let blockTop    = cast(s32, .search.row) * cellY
        let endX        = cast(s32, state.columns) * cellX - blockLeft - blockWidth
        let endY        = cast(s32, state.rows) * cellY - blockTop - blockHeight
        let column      = clamp(vector.column * unitX, (-blockLeft - blockWidth - 4) * 16, (endX + blockWidth + 4) * 16 - 16)
        let row         = clamp(vector.row * unitY, (-blockTop - blockHeight - 4) * 16, (endY + blockHeight + 4) * 16 - 16)
        let offsetX     = reference.mapX(cast(s32, .search.column * 8 + x) * 16) & 15
        let offsetY     = reference.mapY(cast(s32, .search.row * 8 + y) * 16) & 15
        let atX         = cast(s64, reference.mapX(left)) * 16 + reference.mapX(column) + offsetX
        let atY         = cast(s64, reference.mapY(top)) * 16 + reference.mapY(row) + offsetY
        let stepX       = reference.mapX(16)
        let stepY       = reference.mapY(16)
        if side
        {
            predictScaled!{T, true}(destination, output.stride, source, atX, atY, stepX, stepY, width, height, filter, ref .scratch)
        }
        else
        {
            predictScaled!{T, false}(destination, output.stride, source, atX, atY, stepX, stepY, width, height, filter, ref .scratch)
        }
    }
}

// Returns the mean motion of the quarters under one 4x4 part, starting at `quarter`.
#[Swag.Inline]
private func meanVector(block: *const BlockInfo, side, quarter, shiftX, shiftY: u32)->MotionVector
{
    if not shiftX and not shiftY
    {
        return block.vectors[quarter, side]
    }

    var row, column: s32
    for y in 1_u32 << shiftY
    {
        for x in 1_u32 << shiftX
        {
            let vector = block.vectors[quarter + 2 * y + x, side]
            row    += vector.row
            column += vector.column
        }
    }

    let count = 1_s32 << (shiftX + shiftY)
    let half  = count / 2
    return {row: cast(s16, (row < 0 ? row - half : row + half) / count),
            column: cast(s16, (column < 0 ? column - half : column + half) / count)}
}

// The part of a plane that one block covers. Lengths count 4x4 units.
private struct PlaneArea
{
    stride:  u32
    plane:   u32
    unitsX:  u32     // In one 8x8 cell.
    unitsY:  u32
    width:   u32     // Including what lies beyond the frame.
    columns: u32
    rows:    u32
}

// Marks the units a transform covers, except those beyond the frame, as holding coefficients or not.
#[Swag.Inline]
private func residualContexts!{T, Units: u32}(coded: bool, visible: u32)->T
{
    const Marks = 0x0101010101010101_u64 >> (64 - 8 * Units)
    let marks = visible < Units ? Marks >> (8 * (Units - visible)) : Marks
    return coded ? cast(T, marks) : 0
}
