//! JPEG 2000 Tier-1 arithmetic-coded coefficient reconstruction.
//! Supports classic EBCOT passes, their code-block styles, and segmentation symbols.
#global namespace Jp2Tier1
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

// Band index bit 0 denotes horizontal high frequency and bit 1 vertical high frequency.
internal enum Orientation: u8
{
    LL = 0
    HL = 1
    LH = 2
    HH = 3
}

// A complete coding segment; packet fragments that belong to one segment are concatenated.
internal struct Segment
{
    bytes:  [..] const u8
    passes: u32
}

private const Bypass        = 0x01_u8
private const ResetContexts = 0x02_u8
private const TerminateAll  = 0x04_u8
private const Vertical      = 0x08_u8
private const Segmentation  = 0x20_u8

internal const Neighbors   = 0x00FF_u16
internal const Significant = 0x1000_u16
internal const Visited     = 0x2000_u16
internal const Refined     = 0x4000_u16
internal const RunContext  = 17_u32
internal const Uniform     = 18_u32

// Four rows per column, with a surrounding column and stripe on each side.
// The checked width and area limits keep this padded grid below MaxFlags entries.
internal const MaxFlags         = 16384
private const LaneStride        = 0x0001_0001_0001_0001_u64
internal const GroupNeighbors   = Neighbors * LaneStride
internal const GroupSignificant = Significant * LaneStride
internal const GroupVisited     = Visited * LaneStride

private struct Block
{
    #[Swag.View]
    flags:          [..] u16
    #[Swag.View]
    coefficients:   [..] s32
    width, height:  u32
    stride:         u32
    orientation:    Orientation
    verticalCausal: bool
    coder:          Coder
}

private func population(pattern: u32)->u32
{
    var result: u32
    for bit in 8
    {
        result += (pattern >> bit) & 1
    }

    return result
}

private func significanceContext(orientation, pattern: u32)->u8
{
    var horizontal = population(pattern & 0x18)
    var vertical   = population(pattern & 0x42)
    let diagonals  = population(pattern & 0xA5)
    if orientation == 3
    {
        let axial = horizontal + vertical
        switch diagonals
        {
        case 0:  return cast(u8, Math.min(axial, 2))
        case 1:  return 3 + cast(u8, Math.min(axial, 2))
        case 2:  return axial ? 7 : 6
        default: return 8
        }
    }

    if orientation == 1
    {
        let swap = horizontal
        horizontal = vertical
        vertical   = swap
    }

    if not horizontal
    {
        return vertical ? cast(u8, vertical + 2) : cast(u8, Math.min(diagonals, 2))
    }

    if horizontal == 1
    {
        return vertical ? 7 : (diagonals ? 6 : 5)
    }

    return 8
}

private func buildSignificance()->[4 * 256] u8
{
    var result: #returntype
    for orientation in 4_u32
    {
        for pattern in 256_u32
        {
            result[orientation * 256 + pattern] = significanceContext(orientation, pattern)
        }
    }

    return result
}

private func signContribution(flags, significant, negative: u32)->s32
{
    return flags & significant ? (flags & negative ? -1 : 1) : 0
}

private func buildSign()->[4096] u8
{
    var result: #returntype
    for flags in 4096_u32
    {
        let horizontal = Math.clamp(signContribution(flags, 0x08, 0x200) + signContribution(flags, 0x10, 0x400), -1, 1)
        let vertical   = Math.clamp(signContribution(flags, 0x02, 0x100) + signContribution(flags, 0x40, 0x800), -1, 1)
        let prediction = horizontal ? horizontal < 0 : vertical < 0
        let context    = horizontal ? 12 + (horizontal < 0 ? -vertical : vertical) : (vertical ? 10 : 9)
        result[flags] = cast(u8, context) | (prediction ? 0x20_u8 : 0_u8)
    }

    return result
}

private const ZeroContexts = #run buildSignificance()
private const SignContexts = #run buildSign()

#[Swag.Inline]
internal func zeroCoding(orientation: Orientation, flags: u16)->u32
{
    return ZeroContexts[cast(u32, orientation) * 256 + (flags & Neighbors)]
}

#[Swag.Inline]
internal func signCoding(flags: u16)->u32 => SignContexts[flags & 0x0FFF]

private struct SignificanceColumnMasks
{
    left, middle, right: u64
}

private func significanceWordShift(row: u32)->u32 => (Core.BIG_ENDIAN ? 3 - row : row) * 16

private func buildSignificanceMasks()->[2][4] SignificanceColumnMasks
{
    var masks: #returntype
    for negative in 2
    {
        let sign = cast(u64, negative)
        for row in 4
        {
            let shift = significanceWordShift(cast(u32, row))
            var group = SignificanceColumnMasks{(0x10_u64 | (sign << 10)) << shift,
                                                cast(u64, Significant) << shift,
                                                (0x08_u64 | (sign << 9)) << shift}
            if row
            {
                let above = significanceWordShift(cast(u32, row - 1))
                group.left   |= 0x80_u64 << above
                group.middle |= (0x40_u64 | (sign << 11)) << above
                group.right  |= 0x20_u64 << above
            }

            if row < 3
            {
                let below = significanceWordShift(cast(u32, row + 1))
                group.left   |= 0x04_u64 << below
                group.middle |= (0x02_u64 | (sign << 8)) << below
                group.right  |= 0x01_u64 << below
            }

            masks[negative][row] = group
        }
    }

    return masks
}

private const SignificanceMasks = #run buildSignificanceMasks()

// Adds the neighbor bits of one column of four flags, read and written as one word.
#[Swag.Inline]
private func orColumn(flags: [..] u16, at: u64, mask: u64)
{
    Slice.storeAt(flags, at, Slice.loadAt!{u64}(flags, at) | mask)
}

// Tells the neighbors of the sample whose flag is at `at`, on the row `row` of its stripe, that it is significant.
#[Swag.Inline]
internal func updateSignificance(flags: [..] u16, at: u64, negative, row, stride: u32, verticalCausal: bool)
{
    let signBit = cast(u16, negative)

    // Merge the neighbors on this stripe using one word per column.
    let columns = at - row
    let group   = SignificanceMasks[negative][row]
    orColumn(flags, columns - 4, group.left)
    orColumn(flags, columns, group.middle)
    orColumn(flags, columns + 4, group.right)
    if row == 3
    {
        let south = at + stride - 3
        flags[south - 4] |= 0x04
        flags[south]     |= 0x02 | (signBit << 8)
        flags[south + 4] |= 0x01
    }
    else if row == 0 and not verticalCausal
    {
        let north = at - stride + 3
        flags[north - 4] |= 0x80
        flags[north]     |= 0x40 | (signBit << 11)
        flags[north + 4] |= 0x20
    }
}

private impl Block
{
    #[Swag.Inline]
    mtd decision!{RAW: bool}(context: u32)->u32
    {
        #static if RAW
        {
            return .coder.readRaw()
        }
        else
        {
            return .coder.read(context)
        }
    }

    #[Swag.Inline]
    mtd setSignificant!{RAW: bool}(flag: u64, sample: u64, midpoint: s32, row: u32)
    {
        var negative: u32
        #static if RAW
        {
            negative = .coder.readRaw()
        }
        else
        {
            let sign = signCoding(.flags[flag])
            negative = .coder.read(sign & 31) ^ (sign >> 5)
        }

        .coefficients[sample] = negative ? -midpoint : midpoint
        updateSignificance(.flags, flag, negative, row, .stride, .verticalCausal)
    }

    #[Swag.Inline]
    mtd const zeroContext(flags: u16)->u32
    {
        return zeroCoding(.orientation, flags)
    }

    mtd significancePass!{RAW: bool, BLOCK64: bool}(midpoint: s32)
    {
        let width  = BLOCK64 ? 64_u32 : .width
        let height = BLOCK64 ? 64_u32 : .height
        let stride = BLOCK64 ? (64 + 2) * 4 : .stride
        for strip in (height + 3) / 4
        {
            let y           = strip * 4
            let rows        = BLOCK64 ? 4_u32 : Math.min(4, height - y)
            let flagStart   = cast(u64, (strip + 1) * stride + 4)
            let sampleStart = cast(u64, y * width)
            for x in width
            {
                let column = flagStart + x * 4
                let group  = Slice.loadAt!{u64}(.flags, column)
                if not (group & GroupNeighbors) or ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    continue
                }

                for row in rows
                {
                    let flag  = column + row
                    let state = .flags[flag]
                    if (state & (Significant | Visited)) or not (state & Neighbors)
                    {
                        continue
                    }

                    if .decision!{RAW}(.zeroContext(state))
                    {
                        .setSignificant!{RAW}(flag, sampleStart + x + row * width, midpoint, cast(u32, row))
                    }

                    .flags[flag] |= Visited
                }
            }
        }
    }

    mtd refinementPass!{RAW: bool, BLOCK64: bool}(half: s32)
    {
        let width  = BLOCK64 ? 64_u32 : .width
        let height = BLOCK64 ? 64_u32 : .height
        let stride = BLOCK64 ? (64 + 2) * 4 : .stride
        for strip in (height + 3) / 4
        {
            let y           = strip * 4
            let flagStart   = cast(u64, (strip + 1) * stride + 4)
            let sampleStart = cast(u64, y * width)
            for x in width
            {
                let column  = flagStart + x * 4
                let group   = Slice.loadAt!{u64}(.flags, column)
                var pending = group & GroupSignificant & ~(group >> 1)
                while pending
                {
                    let row     = Math.trailingZeros(pending) / 16
                    let flag    = column + row
                    let state   = .flags[flag]
                    let context = state & Refined ? 16 : (state & Neighbors ? 15 : 14)
                    let value   = ref .coefficients[sampleStart + x + row * width]
                    let set     = .decision!{RAW}(context) != 0
                    deref value += set != (deref value < 0) ? half : -half
                    .flags[flag] |= Refined
                    pending     &= pending - 1
                }
            }
        }
    }

    mtd cleanupPass!{BLOCK64: bool}(midpoint: s32, segmentation: bool) fail
    {
        let width  = BLOCK64 ? 64_u32 : .width
        let height = BLOCK64 ? 64_u32 : .height
        let stride = BLOCK64 ? (64 + 2) * 4 : .stride
        for strip in (height + 3) / 4
        {
            let y           = strip * 4
            let rows        = BLOCK64 ? 4_u32 : Math.min(4, height - y)
            let flagStart   = cast(u64, (strip + 1) * stride + 4)
            let sampleStart = cast(u64, y * width)
            for x in width
            {
                let column = flagStart + x * 4
                let group  = Slice.loadAt!{u64}(.flags, column)
                if ((group | (group >> 1)) & GroupSignificant) == GroupSignificant
                {
                    Slice.storeAt(.flags, column, group & ~GroupVisited)
                    continue
                }

                var begin = 0_u32
                if rows == 4 and not group
                {
                    if not .coder.read(RunContext)
                    {
                        continue
                    }

                    let high = .coder.read(Uniform)
                    let row  = (high << 1) | .coder.read(Uniform)
                    .setSignificant!{false}(column + row, sampleStart + x + row * width, midpoint, cast(u32, row))
                    begin = row + 1
                }

                for row in begin until rows
                {
                    let flag  = column + row
                    let state = .flags[flag]
                    if not (state & (Significant | Visited)) and .coder.read(.zeroContext(state))
                    {
                        .setSignificant!{false}(flag, sampleStart + x + row * width, midpoint, cast(u32, row))
                    }

                    .flags[flag] &= ~Visited
                }
            }
        }

        if segmentation
        {
            var symbol: u32
            for _ in 4
            {
                symbol = (symbol << 1) | .coder.read(Uniform)
            }

            if symbol != 0xA
            {
                fail InvalidFormatError{"invalid JPEG 2000 cleanup segmentation symbol"}
            }
        }
    }
}

private func isBypassed(codingStyle: u8, plane, bitPlanes, pass: u32)->bool
{
    return (codingStyle & Bypass) != 0 and pass != 2 and bitPlanes > 4 and plane <= bitPlanes - 4
}

// Writes signed raster-order coefficients in half-coefficient units, before dequantization or the region-of-interest shift.
// This includes the midpoint of the quantization interval for a truncated sequence of passes.
internal func decodeBlock(output: [..] s32, width, height: u32, orientation: Orientation, bitPlanes: u32, codingStyle: u8, segments: [..] const Segment) fail
{
    let samples = cast(u64, width) * height
    if not width or
       not height or
       width > 1024 or
       height > 1024 or
       samples > 4096 or
       samples != output.count or
       cast(u32, orientation) > 3
    {
        fail InvalidFormatError{"invalid JPEG 2000 code block geometry"}
    }

    if (codingStyle & 0xC0) or bitPlanes > 30
    {
        fail UnsupportedFormatError{"unsupported JPEG 2000 code block style or precision"}
    }

    let maxPasses = bitPlanes ? 3 * bitPlanes - 2 : 0
    var remaining = maxPasses
    for segment in segments
    {
        if not segment.passes or
           segment.passes > remaining or
           ((codingStyle & TerminateAll) and segment.passes != 1)
        {
            fail InvalidFormatError{"invalid JPEG 2000 coding-segment pass count"}
        }

        remaining -= segment.passes
    }

    Slice.clear(output)
    if not segments.count
    {
        return
    }

    var flags: [MaxFlags] u16
    var block: Block = {
        flags: flags, coefficients: output, width: width, height: height,
        stride: (width + 2) * 4, orientation: orientation, verticalCausal: (codingStyle & Vertical) != 0, coder: {bytes: segments[0].bytes}}
    if width == 64 and height == 64
    {
        try decodeSegments!{true}(ref block, codingStyle, bitPlanes, segments)
    }
    else
    {
        try decodeSegments!{false}(ref block, codingStyle, bitPlanes, segments)
    }
}

private func decodeSegments!{BLOCK64: bool}(block: *Block, codingStyle: u8, bitPlanes: u32, segments: [..] const Segment) fail
{
    block.coder.resetContexts()
    var plane = bitPlanes
    var pass  = 2_u32
    for segment in segments
    {
        let raw = isBypassed(codingStyle, plane, bitPlanes, pass)
        block.coder.start(segment.bytes, raw)
        for _ in segment.passes
        {
            if raw != isBypassed(codingStyle, plane, bitPlanes, pass)
            {
                fail InvalidFormatError{"JPEG 2000 coding segment crosses an arithmetic bypass boundary"}
            }

            let half     = 1_s32 << (plane - 1)
            let midpoint = half + (half << 1)
            switch pass
            {
            case 0:
                if raw
                {
                    block.significancePass!{true, BLOCK64}(midpoint)
                }
                else
                {
                    block.significancePass!{false, BLOCK64}(midpoint)
                }

            case 1:
                if raw
                {
                    block.refinementPass!{true, BLOCK64}(half)
                }
                else
                {
                    block.refinementPass!{false, BLOCK64}(half)
                }

            default:
                try block.cleanupPass!{BLOCK64}(midpoint, (codingStyle & Segmentation) != 0)
            }

            if not raw and (codingStyle & ResetContexts)
            {
                block.coder.resetContexts()
            }

            pass += 1
            if pass == 3
            {
                pass  = 0
                plane -= 1
            }
        }

        if block.coder.unexpectedMarker()
        {
            fail InvalidFormatError{"marker inside JPEG 2000 code block segment"}
        }
    }
}
