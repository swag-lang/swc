//! JPEG 2000 Tier-1 arithmetic-coded coefficient reconstruction.
//! Supports classic EBCOT passes, their code-block styles, and segmentation symbols.
#global namespace Jp2Tier1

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
    bytes:  const [..] u8
    passes: u32
}

private const Bypass        = 0x01_u8
private const ResetContexts = 0x02_u8
private const TerminateAll  = 0x04_u8
private const Vertical      = 0x08_u8
private const Segmentation  = 0x20_u8

private const Neighbors   = 0x00FF_u16
private const Significant = 0x1000_u16
private const Visited     = 0x2000_u16
private const Refined     = 0x4000_u16
private const RunContext  = 17_u32
private const Uniform     = 18_u32
private const MaxFlags    = (1024 + 2) * (4 + 2)

private struct Block
{
    flags:          [*] u16
    coefficients:   [*] s32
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
        case 0: return cast(u8, Math.min(axial, 2))
        case 1: return 3 + cast(u8, Math.min(axial, 2))
        case 2: return axial ? 7 : 6
        default: return 8
        }
    }

    if orientation == 1
    {
        let swap = horizontal
        horizontal = vertical
        vertical = swap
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

private impl Block
{
    #[Swag.Inline]
    mtd(RAW: bool) decision(context: u32)->u32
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
    mtd(RAW: bool) setSignificant(flag: [*] u16, coefficient: *s32, midpoint: s32, skipNorth: bool)
    {
        var negative: u32
        #static if RAW
        {
            negative = .coder.readRaw()
        }
        else
        {
            let sign = cast(u32, SignContexts[flag[0] & 0x0FFF])
            negative = .coder.read(sign & 31) ^ (sign >> 5)
        }

        coefficient[] = negative ? -midpoint : midpoint
        flag[0] |= Significant
        let signBit = cast(u16, negative)
        (flag - 1)[0] |= 0x10 | (signBit << 10)
        flag[1] |= 0x08 | (signBit << 9)
        let south = flag + .stride
        (south - 1)[0] |= 0x04
        south[0] |= 0x02 | (signBit << 8)
        south[1] |= 0x01
        if not skipNorth
        {
            let north = flag - .stride
            (north - 1)[0] |= 0x80
            north[0] |= 0x40 | (signBit << 11)
            north[1] |= 0x20
        }
    }

    #[Swag.Inline]
    mtd const zeroContext(flags: u16)->u32
    {
        return ZeroContexts[cast(u32, .orientation) * 256 + (flags & Neighbors)]
    }

    mtd(RAW: bool) significancePass(midpoint: s32)
    {
        for strip in (.height + 3) / 4
        {
            let y = strip * 4
            let rows = Math.min(4, .height - y)
            let flagStart = .flags + (y + 1) * .stride + 1
            let sampleStart = .coefficients + y * .width
            for x in .width
            {
                for row in rows
                {
                    let flag = flagStart + x + row * .stride
                    let state = flag[0]
                    if (state & (Significant | Visited)) or not (state & Neighbors)
                    {
                        continue
                    }

                    if .decision!{RAW}(.zeroContext(state))
                    {
                        .setSignificant!{RAW}(flag, &(sampleStart + x)[row * .width], midpoint, .verticalCausal and row == 0)
                    }
                    flag[0] |= Visited
                }
            }
        }
    }

    mtd(RAW: bool) refinementPass(half: s32)
    {
        for strip in (.height + 3) / 4
        {
            let y = strip * 4
            let rows = Math.min(4, .height - y)
            let flagStart = .flags + (y + 1) * .stride + 1
            let sampleStart = .coefficients + y * .width
            for x in .width
            {
                for row in rows
                {
                    let flag = flagStart + x + row * .stride
                    let state = flag[0]
                    if (state & (Significant | Visited)) != Significant
                    {
                        continue
                    }

                    let context = state & Refined ? 16 : (state & Neighbors ? 15 : 14)
                    let value = &(sampleStart + x)[row * .width]
                    let set = .decision!{RAW}(context) != 0
                    value[] += set != (value[] < 0) ? half : -half
                    flag[0] |= Refined
                }
            }
        }
    }

    mtd cleanupPass(midpoint: s32, segmentation: bool) fail
    {
        for strip in (.height + 3) / 4
        {
            let y = strip * 4
            let rows = Math.min(4, .height - y)
            let flagStart = .flags + (y + 1) * .stride + 1
            let sampleStart = .coefficients + y * .width
            for x in .width
            {
                let column = flagStart + x
                var begin = 0_u32
                if rows == 4 and not (column[0] | column[.stride] | column[2 * .stride] | column[3 * .stride])
                {
                    if not .coder.read(RunContext)
                    {
                        continue
                    }

                    let high = .coder.read(Uniform)
                    let row = (high << 1) | .coder.read(Uniform)
                    .setSignificant!{false}(column + row * .stride, &(sampleStart + x)[row * .width], midpoint, .verticalCausal and row == 0)
                    begin = row + 1
                }

                for row in begin until rows
                {
                    let flag = column + row * .stride
                    let state = flag[0]
                    if not (state & (Significant | Visited)) and .coder.read(.zeroContext(state))
                    {
                        .setSignificant!{false}(flag, &(sampleStart + x)[row * .width], midpoint, .verticalCausal and row == 0)
                    }
                    flag[0] &= ~Visited
                }
            }
        }

        if segmentation
        {
            var symbol: u32
            for 4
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

// Writes signed raster-order coefficients in half-coefficient units, before ROI or dequantization.
// This includes the midpoint of the quantization interval for a truncated sequence of passes.
internal func decodeBlock(output: [..] s32, width, height: u32, orientation: Orientation, bitPlanes: u32, codingStyle: u8, segments: const [..] Segment, roiShift = 0_u32) fail
{
    let samples = cast(u64, width) * height
    if not width or not height or width > 1024 or height > 1024 or samples > 4096 or samples != output.count or cast(u32, orientation) > 3
    {
        fail InvalidFormatError{"invalid JPEG 2000 code block geometry"}
    }

    if (codingStyle & 0xC0) or bitPlanes > 30 or roiShift > 30 - bitPlanes
    {
        fail UnsupportedFormatError{"unsupported JPEG 2000 code block style or precision"}
    }

    let planes = bitPlanes + roiShift
    let maxPasses = planes ? 3 * planes - 2 : 0
    var remaining = maxPasses
    for segment in segments
    {
        if not segment.passes or segment.passes > remaining or ((codingStyle & TerminateAll) and segment.passes != 1)
        {
            fail InvalidFormatError{"invalid JPEG 2000 coding-segment pass count"}
        }
        remaining -= segment.passes
    }

    Memory.clear(output.buffer, samples * #sizeof(s32))
    if not segments.count
    {
        return
    }

    var flags: [MaxFlags] u16
    var block: Block = {
        flags: flags.buffer, coefficients: output.buffer, width: width, height: height,
        stride: width + 2, orientation: orientation, verticalCausal: (codingStyle & Vertical) != 0, coder: {bytes: segments[0].bytes}
    }
    block.coder.resetContexts()
    var plane = planes
    var pass = 2_u32
    for segment in segments
    {
        let raw = isBypassed(codingStyle, plane, bitPlanes, pass)
        block.coder.start(segment.bytes, raw)
        for segment.passes
        {
            if raw != isBypassed(codingStyle, plane, bitPlanes, pass)
            {
                fail InvalidFormatError{"JPEG 2000 coding segment crosses an arithmetic bypass boundary"}
            }

            let half = 1_s32 << (plane - 1)
            let midpoint = half + (half << 1)
            switch pass
            {
            case 0:
                if raw { block.significancePass!{true}(midpoint) }
                else { block.significancePass!{false}(midpoint) }
            case 1:
                if raw { block.refinementPass!{true}(half) }
                else { block.refinementPass!{false}(half) }
            default:
                try block.cleanupPass(midpoint, (codingStyle & Segmentation) != 0)
            }

            if not raw and (codingStyle & ResetContexts)
            {
                block.coder.resetContexts()
            }
            pass += 1
            if pass == 3
            {
                pass = 0
                plane -= 1
            }
        }

        if block.coder.unexpectedMarker
        {
            fail InvalidFormatError{"marker inside JPEG 2000 code block segment"}
        }
    }
}
