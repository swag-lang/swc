//! Format: VP9 block reconstruction.
//! Role: Predicts a block, reads its residual coefficients and adds their inverse transforms.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Core.Math

impl Tile
{
    // Reconstructs a block whose coding choices are known. `columns` and `rows` count its visible 8x8 cells.
    mtd reconstruct(block: *BlockInfo, columns, rows: u32) fail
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
            try .predictInter(block, width, rows)
            if block.skip
            {
                return
            }
        }

        var coded: bool
        for plane in 3_u32
        {
            let scale     = plane ? 1_u32 : 2_u32
            let transform = plane ? block.chromaTransform : block.transform
            let output    = state.plane(plane)
            let area      = PlaneArea{samples: output.samples + cast(u64, .search.row * scale * 4) * output.stride + .search.column * scale * 4,
                                      stride: output.stride,
                                      plane: plane,
                                      width: width * scale,
                                      columns: columns * scale,
                                      rows: rows * scale}
            if state.layout.quantization.lossless
            {
                coded = (try .reconstructPlane!{u8, 1, true}(block, ref area, inter)) or coded
                continue
            }

            switch transform
            {
            case 0:  coded = (try .reconstructPlane!{u8, 1, false}(block, ref area, inter)) or coded
            case 1:  coded = (try .reconstructPlane!{u16, 2, false}(block, ref area, inter)) or coded
            case 2:  coded = (try .reconstructPlane!{u32, 4, false}(block, ref area, inter)) or coded
            default: coded = (try .reconstructPlane!{u64, 8, false}(block, ref area, inter)) or coded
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
        Memory.clear(state.aboveResiduals[0].storage() + column * 2, width * 2)
        Memory.clear(state.aboveResiduals[1].storage() + column, width)
        Memory.clear(state.aboveResiduals[2].storage() + column, width)
        Memory.clear(ref .leftResiduals[0, row * 2], height * 2)
        Memory.clear(ref .leftResiduals[1, row], height)
        Memory.clear(ref .leftResiduals[2, row], height)
    }

    // Predicts and completes one plane from transforms of `Units` 4x4 units a side.
    //
    // `Contexts` packs the residual contexts of one transform side. Returns whether any transform holds
    // coefficients.
    private mtd reconstructPlane!{Contexts, Units: u32, Lossless: bool}(block: *const BlockInfo, area: *const PlaneArea, inter: bool)->bool fail
    {
        const Size      = 4 * Units
        const SizeIndex = Units == 1 ? 0_u32 : (Units == 2 ? 1_u32 : (Units == 4 ? 2_u32 : 3_u32))
        const Scans     = [0_u32, 1, 2, 0]
        let state     = .state
        let plane     = area.plane
        let chroma    = plane != 0
        let kind      = cast(u32, chroma)
        let scale     = chroma ? 1_u32 : 2_u32
        let x         = .search.column * scale
        let y         = .search.row * scale
        let firstX    = .search.firstColumn * scale
        let above     = state.aboveResiduals[plane].storage() + x
        let left      = cast([*] u8, ref .leftResiduals[plane, 0]) + (y & (8 * scale - 1))
        let quantizer = state.quantizers[block.segment, kind]
        let nodes     = ref state.context.coefficients[SizeIndex, kind, cast(u32, inter), 0, 0, 0]
        let counts    = ref .counts.coefficients[SizeIndex, kind, cast(u32, inter), 0, 0, 0]
        var coded: bool
        for line in (area.rows + Units - 1) / Units
        {
            let row = line * Units
            for cell in (area.columns + Units - 1) / Units
            {
                let column    = cell * Units
                let dst       = area.samples + cast(u64, row * 4) * area.stride + column * 4
                var transform = IntraTransform.DctDct
                if not inter
                {
                    let mode       = chroma ? block.chromaMode : block.intraModes[Units == 1 ? (row & 1) * 2 + (column & 1) : 0]
                    let aboveRight = Units == 1 and column + 1 < min(area.width, area.columns)
                    predictIntraSquare!{Size}(dst, area.stride, (area.columns - column) * 4, (area.rows - row) * 4, mode, y + row != 0, x + column != firstX, aboveRight)
                    if block.skip
                    {
                        continue
                    }

                    if not Lossless and Units != 8
                    {
                        transform = intraTransformType(mode, chroma)
                    }
                }

                let aboveContexts = cast(*Contexts, above + column)
                let leftContexts  = cast(*Contexts, left + row)
                let context       = cast(u32, deref aboveContexts != 0) + cast(u32, deref leftContexts != 0)
                let scan          = Scans[cast(u32, transform)]
                let coefficients  = .coefficients.buffer
                let endOfBlock    = state.counting ?
                                    (try readTransformCoefficients!{Size, true}(ref .reader, nodes, counts, scan, context, coefficients)) :
                                    (try readTransformCoefficients!{Size, false}(ref .reader, nodes, null, scan, context, coefficients))
                deref aboveContexts = residualContexts!{Contexts, Units}(endOfBlock != 0, area.columns - column)
                deref leftContexts  = residualContexts!{Contexts, Units}(endOfBlock != 0, area.rows - row)
                if not endOfBlock
                {
                    continue
                }

                coded = true
                #static if Lossless
                {
                    addLosslessResidual4(dst, area.stride, coefficients, endOfBlock)
                    Memory.clear(coefficients, 16 * 4)
                }
                else if Units == 1
                {
                    if endOfBlock == 1 and transform == .DctDct
                    {
                        addLossyDcResidual!{4}(dst, area.stride, coefficients[0], quantizer)
                        coefficients[0] = 0
                        continue
                    }

                    addLossyResidual4(dst, area.stride, coefficients, quantizer, transform)
                    Memory.clear(coefficients, 16 * 4)
                }
                else if Units == 2
                {
                    if endOfBlock == 1 and transform == .DctDct
                    {
                        addLossyDcResidual!{8}(dst, area.stride, coefficients[0], quantizer)
                        coefficients[0] = 0
                        continue
                    }

                    addLossyResidual8(dst, area.stride, coefficients, quantizer, transform)
                    Memory.clear(coefficients, 64 * 4)
                }
                else if Units == 4
                {
                    addLossyResidual16(dst, area.stride, coefficients, quantizer, transform, scan, endOfBlock)
                    Memory.clear(coefficients, coefficientRows16(scan, endOfBlock) * 16 * 4)
                }
                else
                {
                    addLossyResidual32(dst, area.stride, coefficients, quantizer, endOfBlock)
                    Memory.clear(coefficients, coefficientRows32(endOfBlock) * 32 * 4)
                }
            }
        }

        return coded
    }

    // Predicts the visible rows of a block from its references.
    private mtd predictInter(block: *const BlockInfo, width, rows: u32) fail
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
                if block.size >= Size8x8
                {
                    let unit = plane ? 4_u32 : 8_u32
                    .predictPart(block, reference, plane, side, 0, 0, width * unit, rows * unit, block.vectors[0, side])
                }
                else if plane
                {
                    // One chroma block covers the four luma quarters and takes the mean of their vectors.
                    var row, column: s32
                    for quarter in 4_u32
                    {
                        row    += block.vectors[quarter, side].row
                        column += block.vectors[quarter, side].column
                    }

                    let mean = MotionVector{row: cast(s16, (row < 0 ? row - 2 : row + 2) / 4),
                                            column: cast(s16, (column < 0 ? column - 2 : column + 2) / 4)}
                    .predictPart(block, reference, plane, side, 0, 0, 4, 4, mean)
                }
                else
                {
                    for quarter in 4_u32
                    {
                        .predictPart(block, reference, plane, side, (quarter & 1) * 4, (quarter >> 1) * 4, 4, 4, block.vectors[quarter, side])
                    }
                }
            }
        }
    }

    // Predicts the part of a block at (`x`, `y`) samples from its corner.
    private mtd predictPart(block: *const BlockInfo, reference: *const FrameReference, plane, side, x, y, width, height: u32, vector: MotionVector)
    {
        let shift       = plane ? 2_u32 : 3_u32     // Samples of the plane in one 8x8 cell.
        let left        = cast(s32, (.search.column << shift) + x)
        let top         = cast(s32, (.search.row << shift) + y)
        let output      = .state.plane(plane)
        let destination = output.samples + cast(u64, top) * output.stride + left
        let source      = ref reference.planes[plane]
        let filter      = block.interpolation
        let unit        = plane ? 1_s32 : 2_s32     // Sixteenths of a sample in one unit of the vector.
        if not reference.scaled
        {
            let atX = left * 16 + vector.column * unit
            let atY = top * 16 + vector.row * unit
            if side
            {
                predictUnscaled!{true}(destination, output.stride, source, atX, atY, width, height, filter, ref .scratch)
            }
            else
            {
                predictUnscaled!{false}(destination, output.stride, source, atX, atY, width, height, filter, ref .scratch)
            }

            return
        }

        // A vector into a resampled reference first stays close to the frame, then follows its scale. The
        // offset of the block uses its luma position for every plane.
        let state       = .state
        let cell        = 1_s32 << shift
        let blockWidth  = cell * BlockColumns[block.size]
        let blockHeight = cell * BlockRows[block.size]
        let blockLeft   = cast(s32, .search.column) * cell
        let blockTop    = cast(s32, .search.row) * cell
        let endX        = cast(s32, state.columns) * cell - blockLeft - blockWidth
        let endY        = cast(s32, state.rows) * cell - blockTop - blockHeight
        let column      = clamp(vector.column * unit, (-blockLeft - blockWidth - 4) * 16, (endX + blockWidth + 4) * 16 - 16)
        let row         = clamp(vector.row * unit, (-blockTop - blockHeight - 4) * 16, (endY + blockHeight + 4) * 16 - 16)
        let offsetX     = reference.mapX(cast(s32, .search.column * 8 + x) * 16) & 15
        let offsetY     = reference.mapY(cast(s32, .search.row * 8 + y) * 16) & 15
        let atX         = cast(s64, reference.mapX(left)) * 16 + reference.mapX(column) + offsetX
        let atY         = cast(s64, reference.mapY(top)) * 16 + reference.mapY(row) + offsetY
        let stepX       = reference.mapX(16)
        let stepY       = reference.mapY(16)
        if side
        {
            predictScaled!{true}(destination, output.stride, source, atX, atY, stepX, stepY, width, height, filter, ref .scratch)
        }
        else
        {
            predictScaled!{false}(destination, output.stride, source, atX, atY, stepX, stepY, width, height, filter, ref .scratch)
        }
    }
}

// The part of a plane that one block covers. Lengths count 4x4 units.
private struct PlaneArea
{
    samples: [*] u8
    stride:  u32
    plane:   u32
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
