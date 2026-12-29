#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: Overlap smoothing, and the loop filter of progressive pictures, of fields and of interlaced frames.
//! Not supported: Post-processing, which the standard leaves to the display.
//! Role: This file owns what happens to samples after the macroblocks of a slice.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

// Quarters of a block along each of its sides.
private const QuarterTopLeft     = 1_u8
private const QuarterTopRight    = 2_u8
private const QuarterBottomLeft  = 4_u8
private const QuarterBottomRight = 8_u8

// Smooths the four samples across an edge, section 8.5. `at` is the second one after the edge.
#[Swag.Inline]
private func smoothPair(samples: [..] s16, at, across: u64, isOdd: bool)
{
    let x0    = cast(s32, samples[at - 2 * across])
    let x1    = cast(s32, samples[at - across])
    let x2    = cast(s32, samples[at])
    let x3    = cast(s32, samples[at + across])
    let outer = isOdd ? 3_s32 : 4_s32
    let inner = 7 - outer
    samples[at - 2 * across] = cast(s16, (7 * x0 + x3 + outer) >> 3)
    samples[at - across]     = cast(s16, (7 * x1 - x0 + x2 + x3 + inner) >> 3)
    samples[at]              = cast(s16, (x0 + x1 + 7 * x2 - x3 + outer) >> 3)
    samples[at + across]     = cast(s16, (x0 + 7 * x3 + inner) >> 3)
}

// Filters one pair of samples across an edge, figures 82 and 83. `at` is the one after the edge.
// The result tells whether the pair lets the others of its segment change.
#[Swag.Inline]
private func filterPair(samples: [..] u8, at, across: u64, quantizer: s32)->bool
{
    let p1 = cast(s32, samples[at - 4 * across])
    let p2 = cast(s32, samples[at - 3 * across])
    let p3 = cast(s32, samples[at - 2 * across])
    let p4 = cast(s32, samples[at - across])
    let p5 = cast(s32, samples[at])
    let p6 = cast(s32, samples[at + across])
    let a0 = (2 * (p3 - p6) - 5 * (p4 - p5) + 4) >> 3
    if Math.abs(a0) >= quantizer
    {
        return false
    }

    let p7     = cast(s32, samples[at + 2 * across])
    let p8     = cast(s32, samples[at + 3 * across])
    let before = Math.abs((2 * (p1 - p4) - 5 * (p2 - p3) + 4) >> 3)
    let after  = Math.abs((2 * (p5 - p8) - 5 * (p6 - p7) + 4) >> 3)
    let least  = Math.min(before, after)
    let limit  = (p4 - p5) / 2
    if least >= Math.abs(a0) or not limit
    {
        return false
    }

    var change = 5 * ((a0 < 0 ? -least : least) - a0) / 8
    change = limit > 0 ? Math.clamp(change, 0, limit) : Math.clamp(change, limit, 0)
    samples[at - across] = cast(u8, p4 - change)
    samples[at]          = cast(u8, p5 + change)
    return true
}

// Filters `count` segments of four pairs that stand `along` apart.
private func filterEdge(samples: [..] u8, at, across, along: u64, quantizer: s32, count: u64)
{
    for segment in count
    {
        let start = at + segment * 4 * along
        if filterPair(samples, start + 2 * along, across, quantizer)
        {
            discard filterPair(samples, start, across, quantizer)
            discard filterPair(samples, start + along, across, quantizer)
            discard filterPair(samples, start + 3 * along, across, quantizer)
        }
    }
}

impl SliceDecoder
{
    // Finishes the rows of a slice, across whose ends nothing is filtered.
    mtd finishRows(first, end: s32)
    {
        if .smooths
        {
            .smoothOverlaps(first, end)
        }

        if not .sequence.loopFilter
        {
            return
        }

        if .header.coding == .Frame
        {
            .filterFrameRows(first, end)
            .filterFrameColumns(first, end)
            return
        }

        for plane in 3_u64
        {
            .filterEdges(first, end, plane, true, false)
            .filterEdges(first, end, plane, true, true)
            .filterEdges(first, end, plane, false, false)
            .filterEdges(first, end, plane, false, true)
        }
    }

    #[Swag.Inline]
    private mtd const macroAt(column, row: s32)->*const Macroblock => ref .macroblocks[cast(u64, row * .columns + column)]

    // Reports whether the blocks on both sides of an edge are intra ones that take part.
    #[Swag.Inline]
    private func overlaps(a, b: *const Macroblock, blockA, blockB: u32)->bool
    {
        return a.isSmoothed and
               b.isSmoothed and
               a.intra & (1_u8 << blockA) != 0 and
               b.intra & (1_u8 << blockB) != 0
    }

    private mtd smoothOverlaps(first, end: s32)
    {
        for plane in 3_u64
        {
            let stride = .frame.stride(plane)
            let base   = .differences[plane]
            let sides  = plane ? 1_u32 : 2_u32
            for isVertical in [true, false] where isVertical or .header.coding != .Frame
            {
                for row in first until end
                {
                    for column in .columns
                    {
                        let macro = .macroAt(column, row)
                        if not macro.isSmoothed or not macro.intra
                        {
                            continue
                        }

                        for y in sides
                        {
                            for x in sides
                            {
                                let block = plane ? cast(u32, plane) + 3 : y * 2 + x
                                var other = macro
                                var beside: u32
                                if isVertical
                                {
                                    beside = plane ? block : block ^ 1
                                    if not x
                                    {
                                        if not column
                                        {
                                            continue
                                        }

                                        other = .macroAt(column - 1, row)
                                    }
                                }
                                else
                                {
                                    beside = plane ? block : block ^ 2
                                    if not y
                                    {
                                        if row == first
                                        {
                                            continue
                                        }

                                        other = .macroAt(column, row - 1)
                                    }
                                }

                                if not overlaps(macro, other, block, beside)
                                {
                                    continue
                                }

                                let at = (cast(u64, row) * sides + y) * 8 * stride + (cast(u64, column) * sides + x) * 8
                                for index in 8_u64
                                {
                                    if isVertical
                                    {
                                        smoothPair(base, at + index * stride, 1, index & 1 != 0)
                                    }
                                    else
                                    {
                                        smoothPair(base, at + index, stride, index & 1 != 0)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            for row in first until end
            {
                for column in .columns
                {
                    let intra = .macroAt(column, row).intra
                    for block in sides * sides
                    {
                        let bit = plane ? cast(u32, plane) + 3 : block
                        if intra & (1_u8 << bit)
                        {
                            let y = (cast(u64, row) * sides + (block >> 1)) * 8
                            let x = (cast(u64, column) * sides + (block & 1)) * 8
                            storeSamples(.targets[plane][y * .strides[plane] + x to], .strides[plane], base[y * stride + x to], stride, 128)
                        }
                    }
                }
            }
        }
    }

    // Filters the edges of one direction in one plane: those between blocks of 8 samples, or those
    // within them.
    private mtd filterEdges(first, end: s32, plane: u64, isRows, isInner: bool)
    {
        let isPlain = .header.isIntra() or (.header.isBidirectional() and .header.coding == .Progressive)
        if isInner and isPlain
        {
            return
        }

        let stride = .strides[plane]
        let across = isRows ? stride : 1_u64
        let along  = isRows ? 1_u64 : stride
        let sides  = plane ? 1_u32 : 2_u32
        for row in first until end
        {
            for column in .columns
            {
                let macro = .macroAt(column, row)
                for y in sides
                {
                    for x in sides
                    {
                        let block = plane ? cast(u32, plane) + 3 : y * 2 + x
                        var at    = (cast(u64, row) * sides + y) * 8 * stride + (cast(u64, column) * sides + x) * 8
                        var parts = 3_u32
                        if isInner
                        {
                            at    += 4 * across
                            parts = innerParts(macro, block, isRows)
                        }
                        else
                        {
                            if isRows ? (not y and row == first) : (not x and not column)
                            {
                                continue
                            }

                            var other = macro
                            if isRows and not y
                            {
                                other = .macroAt(column, row - 1)
                            }
                            else if not isRows and not x
                            {
                                other = .macroAt(column - 1, row)
                            }

                            if not isPlain and not .header.isBidirectional()
                            {
                                parts = .outerParts(macro, other, column, row, block, isRows)
                            }
                        }

                        if parts & 1
                        {
                            filterEdge(.targets[plane], at, across, along, .header.quantizer, 1)
                        }

                        if parts & 2
                        {
                            filterEdge(.targets[plane], at + 4 * along, across, along, .header.quantizer, 1)
                        }
                    }
                }
            }
        }
    }

    // Returns the halves of the edge within a block that are filtered.
    private func innerParts(macro: *const Macroblock, block: u32, isRows: bool)->u32
    {
        let transform = macro.transforms[block]
        if transform != Transform4x4 and transform != (isRows ? Transform8x4 : Transform4x8)
        {
            return 0
        }

        let coded  = macro.coded[block]
        let second = isRows ? QuarterTopRight | QuarterBottomRight : QuarterBottomLeft | QuarterBottomRight
        let first  = isRows ? QuarterTopLeft | QuarterBottomLeft : QuarterTopLeft | QuarterTopRight
        return (coded & first ? 1_u32 : 0_u32) | (coded & second ? 2_u32 : 0_u32)
    }

    // Returns the halves of the edge before a block that are filtered in a predicted picture,
    // section 8.6.2.
    private mtd const outerParts(macro, other: *const Macroblock, column, row: s32, block: u32, isRows: bool)->u32
    {
        const All = 3_u32
        let isLuma = block < 4
        var beside = block
        if isLuma
        {
            beside ^= isRows ? 2_u32 : 1_u32
        }

        if macro.intra & (1_u8 << block) or other.intra & (1_u8 << beside)
        {
            return All
        }

        if isLuma
        {
            let grid  = .vectors[Forward]
            let at    = cast(u64, row * 2 + cast(s32, block >> 1)) * .vectorStride + cast(u64, column * 2 + cast(s32, block & 1))
            let ahead = isRows ? at - .vectorStride : at - 1
            if grid[at] != grid[ahead]
            {
                return All
            }
        }
        else if macro.chroma != other.chroma
        {
            return All
        }

        // Section 8.6.4.1.
        var otherCoded     = other.coded[beside]
        var otherTransform = other.transforms[beside]
        if .sequence.profile != .Advanced
        {
            if macro.isWhole and .macroblocks[0].intra & 1
            {
                return All
            }

            if block == 3 and not isRows
            {
                otherCoded     = macro.intra & 2 ? (macro.pattern & 0x10 ? 0x0F_u8 : 0_u8) : macro.coded[1]
                otherTransform = macro.transforms[1]
            }

            if macro.transforms[block] == Transform4x4 or otherTransform == Transform4x4
            {
                return All
            }
        }

        let coded = macro.coded[block]
        if isRows
        {
            return (coded & QuarterTopLeft or otherCoded & QuarterBottomLeft ? 1_u32 : 0_u32) | (coded & QuarterTopRight or otherCoded & QuarterBottomRight ? 2_u32 : 0_u32)
        }

        return (coded & QuarterTopLeft or otherCoded & QuarterTopRight ? 1_u32 : 0_u32) | (coded & QuarterBottomLeft or otherCoded & QuarterBottomRight ? 2_u32 : 0_u32)
    }

    // Filters the edges between rows of an interlaced frame, figures 153 and 155. The lines on both
    // sides belong to one field.
    private mtd filterFrameRows(first, end: s32)
    {
        let quantizer = .header.quantizer

        func filterFields(samples: [..] u8, at, stride: u64, quantizer: s32, count: u64)
        {
            filterEdge(samples, at, stride * 2, 1, quantizer, count)
            filterEdge(samples, at + stride, stride * 2, 1, quantizer, count)
        }

        for row in first until end
        {
            for column in .columns
            {
                let macro  = .macroAt(column, row)
                let stride = .strides[0]
                let luma   = cast(u64, row) * 16 * stride + cast(u64, column) * 16
                for block in 4_u32
                {
                    let at      = luma + (block & 1) * 8
                    let isLower = block >= 2
                    let isSplit = macro.transforms[block] == Transform8x4 or macro.transforms[block] == Transform4x4
                    if macro.isFieldTransform
                    {
                        let line = at + (isLower ? stride : 0)
                        if isSplit
                        {
                            filterEdge(.targets[0], line + 8 * stride, stride * 2, 1, quantizer, 2)
                        }

                        if row + 1 < end
                        {
                            filterEdge(.targets[0], line + 16 * stride, stride * 2, 1, quantizer, 2)
                        }

                        continue
                    }

                    if isSplit and (isLower ? row + 1 < end : row > first)
                    {
                        filterFields(.targets[0], at + (isLower ? 12_u64 : 4_u64) * stride, stride, quantizer, 2)
                    }

                    if not isLower or row + 1 < end
                    {
                        filterFields(.targets[0], at + (isLower ? 16_u64 : 8_u64) * stride, stride, quantizer, 2)
                    }
                }

                if row + 1 == end
                {
                    continue
                }

                for plane in 1_u64 to 2
                {
                    let step      = .strides[plane]
                    let at        = cast(u64, row) * 8 * step + cast(u64, column) * 8
                    let transform = macro.transforms[plane + 3]
                    if row > first and (transform == Transform8x4 or transform == Transform4x4)
                    {
                        filterFields(.targets[plane], at + 4 * step, step, quantizer, 2)
                    }

                    filterFields(.targets[plane], at + 8 * step, step, quantizer, 2)
                }
            }
        }
    }

    // Filters the edges between columns of an interlaced frame, figures 154 and 156.
    private mtd filterFrameColumns(first, end: s32)
    {
        let quantizer = .header.quantizer
        for row in first until end
        {
            for column in .columns
            {
                let macro  = .macroAt(column, row)
                let stride = .strides[0]
                let luma   = cast(u64, row) * 16 * stride + cast(u64, column) * 16
                let isLast = column + 1 == .columns
                for block in 4_u32
                {
                    let isRight = block & 1 != 0
                    let isLower = block >= 2
                    let isSplit = macro.transforms[block] == Transform4x8 or macro.transforms[block] == Transform4x4
                    var at      = luma + (isRight ? 8 : 0)
                    if macro.isFieldTransform
                    {
                        at += isLower ? stride : 0
                        if isSplit
                        {
                            filterEdge(.targets[0], at + 4, 1, stride * 2, quantizer, 2)
                        }

                        if not isRight or not isLast
                        {
                            filterEdge(.targets[0], at + 8, 1, stride * 2, quantizer, 2)
                        }

                        continue
                    }

                    at += isLower ? 8 * stride : 0
                    if isSplit
                    {
                        filterEdge(.targets[0], at + 4, 1, stride * 2, quantizer, 1)
                        filterEdge(.targets[0], at + stride + 4, 1, stride * 2, quantizer, 1)
                    }

                    if not isRight or not isLast
                    {
                        filterEdge(.targets[0], at + 8, 1, stride * 2, quantizer, 1)
                        filterEdge(.targets[0], at + stride + 8, 1, stride * 2, quantizer, 1)
                    }
                }

                for plane in 1_u64 to 2
                {
                    let step      = .strides[plane]
                    let at        = cast(u64, row) * 8 * step + cast(u64, column) * 8
                    let transform = macro.transforms[plane + 3]
                    if transform == Transform4x8 or transform == Transform4x4
                    {
                        filterEdge(.targets[plane], at + 4, 1, step * 2, quantizer, 1)
                        filterEdge(.targets[plane], at + step + 4, 1, step * 2, quantizer, 1)
                    }

                    if not isLast
                    {
                        filterEdge(.targets[plane], at + 8, 1, step * 2, quantizer, 1)
                        filterEdge(.targets[plane], at + step + 8, 1, step * 2, quantizer, 1)
                    }
                }
            }
        }
    }
}
