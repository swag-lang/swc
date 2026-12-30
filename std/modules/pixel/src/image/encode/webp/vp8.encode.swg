#global #[Swag.StrictSafety]

//! Format: Intra-only VP8 WebP encoder component.
//! Supported: RGB, BGR and grayscale input with optional exact alpha, and one 4:2:0 VP8 frame.
//! Not supported: Metadata or interframe encoding.
//! Role: This file owns VP8 coefficients, entropy coding, and optional ALPH emission.
//
// References: RFC 6386 for VP8 coding, RFC 9649 for RIFF, and ITU-R BT.601-7 for color.
#global namespace Webp

using Core, Core.Errors, Core.Math.Simd

#[Swag.Inline]
private func vp8BoolSplit(width: u32, probability: u8)->u32 => 1 + (((width - 1) * probability) >> 8)

private struct Vp8ControlStep
{
    width, shift: u8
}

private func makeVp8ControlSteps()->[128] Vp8ControlStep
{
    func appendZero(width, totalShift: *u32, probability: u8)
    {
        let lower = vp8BoolSplit(deref width, probability)
        let shift = Math.leadingZeros(lower) - 24
        deref width      = lower << shift
        deref totalShift += shift
    }

    var result: #returntype
    for i in result.count
    {
        var width = cast(u32, i) + 128
        var shift = 0_u32
        appendZero(ref width, ref shift, 145)     // Four-by-four luma blocks.
        for _ in 16
        {
            appendZero(ref width, ref shift, VP8_PRED_PROB[0])     // DC luma predictors.
        }

        appendZero(ref width, ref shift, 142)     // DC chroma predictor.
        Swag.require(shift < 8)
        result[i] = {cast(u8, width), cast(u8, shift)}
    }

    return result
}

private const Vp8ControlSteps = #run makeVp8ControlSteps()

private struct Vp8TokenCounts
{
    zeros, ones: [1056] u64
}

// Accumulates the lower endpoint of the interval defined by RFC 6386 section 7.2.
internal struct Vp8BoolWriter!{TrackShortcuts: bool, TrackTokenCounts: bool, UseTokenProbabilities: bool}
{
    bytes:         Array!{u8}
    width      = 255_u32
    lower:         u32
    outputBits = -8_s32
    probabilities: [..] const u8 = []
    #[Swag.View]
    counts: maybe *Vp8TokenCounts

    #static if TrackShortcuts
    {
        zeroShortcutBlocks: u64
    }
}

impl Vp8BoolWriter
{
    #[Swag.Inline]
    mtd probability(index: u64)->u8
    {
        if .probabilities.count
        {
            return .probabilities[index]
        }

        return VP8_DEFAULT_TOKEN_PROB[index]
    }

    #[Swag.Inline]
    mtd putToken(bit: bool, index: u64)
        where ends .bytes
    {
        #static if TrackTokenCounts
        {
            if .counts
            {
                if bit
                {
                    .counts.ones[index] += 1
                }
                else
                {
                    .counts.zeros[index] += 1
                }
            }
        }

        #static if UseTokenProbabilities
        {
            .put(bit, .probability(index))
        }
        else
        {
            .put(bit, VP8_DEFAULT_TOKEN_PROB[index])
        }
    }

    mtd writePrefixByte()
        where ends .bytes
    {
        let remaining = 8 + .outputBits
        let next      = .lower >> remaining
        .lower      -= next << remaining
        .outputBits -= 8

        // The extra bit increments the prefix previously written to the buffer.
        if next > 255
        {
            var position = .bytes.count
            while position
            {
                position -= 1
                let next = cast(u32, .bytes[position]) + 1
                .bytes[position] = cast #wrap (u8, next)
                if .bytes[position]
                {
                    break
                }
            }
        }

        .bytes.add(cast(u8, (next & 255)))
    }

    #[Swag.Inline]
    mtd put(bit: bool, probability: u8 = 128)
        where ends .bytes
    {
        let lowerWidth = vp8BoolSplit(.width, probability)
        if bit
        {
            .lower += lowerWidth
            .width -= lowerWidth
        }
        else
        {
            .width = lowerWidth
        }

        // A width already in [128, 255] gives a zero shift.
        let shift = Math.leadingZeros(.width) - 24
        .width      <<= shift
        .lower      <<= shift
        .outputBits += cast(s32, shift)
        if .outputBits >= 0
        {
            .writePrefixByte()
        }
    }

    #[Swag.Inline]
    mtd putMacroblockControl()
        where ends .bytes
    {
        let step = Vp8ControlSteps[.width - 128]

        // Zero decisions only shift the lower endpoint. This sequence emits at most one byte.
        .width      = step.width
        .lower      <<= step.shift
        .outputBits += cast(s32, step.shift)
        if .outputBits >= 0
        {
            .writePrefixByte()
        }
    }

    mtd putY4Mode(mode: u8, topMode, leftMode: u8)
        where ends .bytes
    {
        let probabilityIndex = cast(u64, topMode) * 90 + cast(u64, leftMode) * 9
        let probability      = VP8_PRED_PROB[probabilityIndex until probabilityIndex + 9]
        if mode == VP8_PRED_DC
        {
            .put(false, probability[0])
        }
        else
        {
            .put(true, probability[0])
            if mode == VP8_PRED_TM
            {
                .put(false, probability[1])
            }
            else
            {
                .put(true, probability[1])
                if mode == VP8_PRED_VE
                {
                    .put(false, probability[2])
                }
                else
                {
                    .put(true, probability[2])

                    // Follow the VP8 4x4 predictor tree used by the decoder.
                    switch mode
                    {
                    case VP8_PRED_HE:
                        .put(false, probability[3])
                        .put(false, probability[4])

                    case VP8_PRED_RD, VP8_PRED_VR:
                        .put(false, probability[3])
                        .put(true, probability[4])
                        .put(mode == VP8_PRED_VR, probability[5])

                    case VP8_PRED_LD:
                        .put(true, probability[3])
                        .put(false, probability[6])

                    case VP8_PRED_VL:
                        .put(true, probability[3])
                        .put(true, probability[6])
                        .put(false, probability[7])

                    case VP8_PRED_HD, VP8_PRED_HU:
                        .put(true, probability[3])
                        .put(true, probability[6])
                        .put(true, probability[7])
                        .put(mode == VP8_PRED_HU, probability[8])

                    default:
                        Swag.assert(false)
                    }
                }
            }
        }
    }

    mtd putUint(value, count: u32)
        where ends .bytes
    {
        for bit in count
        {
            .put((value & (1_u32 << (count - 1 - bit))) != 0)
        }
    }

    mtd finish()
        where ends .bytes
    {
        // The lower endpoint belongs to the final interval. Append the two
        // bytes containing it to leave enough lookahead at the partition end.
        .lower      <<= cast(u32, -.outputBits)
        .outputBits = 0
        .writePrefixByte()
        .bytes.add(cast(u8, .lower))
    }

    mtd putMagnitude(magnitude: u32, index: u64)
        where ends .bytes
    {
        .putToken(magnitude != 1, index + 2)
        if magnitude == 1
        {
            return
        }

        .putToken(magnitude > 4, index + 3)
        if magnitude <= 4
        {
            .putToken(magnitude > 2, index + 4)
            if magnitude > 2
            {
                .putToken(magnitude == 4, index + 5)
            }

            return
        }

        .putToken(magnitude >= 11, index + 6)
        if magnitude < 11
        {
            .putToken(magnitude >= 7, index + 7)
            if magnitude < 7
            {
                .put(magnitude == 6, 159)
            }
            else
            {
                let offset = magnitude - 7
                .put((offset & 2) != 0, 165)
                .put((offset & 1) != 0, 145)
            }

            return
        }

        let category = magnitude < 19 ? 0_u32 : magnitude < 35 ? 1_u32 : magnitude < 67 ? 2_u32 : 3_u32
        let residual = magnitude - 3 - (8_u32 << category)
        let high     = category >> 1
        .putToken(high != 0, index + 8)
        .putToken((category & 1) != 0, index + 9 + high)
        let count = category == 3 ? 11_u32 : 3 + category
        for i in count
        {
            .put((residual & (1_u32 << (count - i - 1))) != 0, VP8_CATEGORY_PROB[category * 12 + i])
        }
    }

    mtd putBlock(levels: *const ([16] s16), plane: s32, initialContext: u8)->u8
        where ends .bytes
    {
        let bandIndex = plane * VP8_TOKEN_BANDS * VP8_BAND_STRIDE
        var end: s32  = 16
        while end and not (deref levels)[VP8_ZIGZAG[end - 1]]
        {
            end -= 1
        }

        var index = bandIndex + initialContext * VP8_TOKEN_PROBS
        .putToken(end != 0, index)
        if not end
        {
            return 0
        }

        var position: s32
        while position < end
        {
            var value = cast(s32, (deref levels)[VP8_ZIGZAG[position]])
            while not value
            {
                .putToken(false, index + 1)
                position += 1
                index    = bandIndex + VP8_BAND_OFFSETS[position]
                value    = cast(s32, (deref levels)[VP8_ZIGZAG[position]])
            }

            let magnitude = cast(u32, (value < 0 ? -value : value))
            .putToken(true, index + 1)
            .putMagnitude(magnitude, index)
            .put(value < 0)
            position += 1
            if position < 16
            {
                index = bandIndex + VP8_BAND_OFFSETS[position] + (magnitude == 1 ? VP8_TOKEN_PROBS : 2 * VP8_TOKEN_PROBS)
                .putToken(position < end, index)
            }
        }

        return cast(u8, end)
    }

    mtd putZeroBlock(plane: s32, initialContext: u8)
        where ends .bytes
    {
        let index = plane * VP8_TOKEN_BANDS * VP8_BAND_STRIDE + initialContext * VP8_TOKEN_PROBS
        .putToken(false, index)
    }
}

// Transforms the difference between four rows of `source`, which are `stride` bytes apart, and of the predicted block.
private func forwardVp8Dct(source, prediction: [..] const u8, stride: u64)->[16] s32
{
    using Math.Simd

    // Q14 orthonormal basis for the first and third cosine rows.
    const CosLow  = 10703
    const CosHigh = 4433

    // Each load reads exactly four pixels, including at a padded macroblock edge.
    #[Swag.Inline]
    func readRows(bytes: [..] const u8, pitch: u64)->U32x4
    {
        return cast(U32x4, [Slice.loadAt!{u32}(bytes, 0),
                            Slice.loadAt!{u32}(bytes, pitch),
                            Slice.loadAt!{u32}(bytes, pitch * 2),
                            Slice.loadAt!{u32}(bytes, pitch * 3)])
    }

    let original           = readRows(source, stride)
    let reference          = readRows(prediction, VP8_YBR_STRIDE)
    let byte               = splat(255_u32)
    let d0                 = cast #bit(S32x4, (original & byte)) - cast #bit(S32x4, (reference & byte))
    let d1                 = cast #bit(S32x4, ((original >> 8) & byte)) - cast #bit(S32x4, ((reference >> 8) & byte))
    let d2                 = cast #bit(S32x4, ((original >> 16) & byte)) - cast #bit(S32x4, ((reference >> 16) & byte))
    let d3                 = cast #bit(S32x4, (original >> 24)) - cast #bit(S32x4, (reference >> 24))
    let horizontalOuter    = d0 + d3
    let horizontalInner    = d1 + d2
    let horizontalDifOuter = d0 - d3
    let horizontalDifInner = d1 - d2
    let lo                 = splat(cast(s32, CosLow))
    let hi                 = splat(cast(s32, CosHigh))
    let col0               = (horizontalOuter + horizontalInner) << 2
    let col1               = (horizontalDifOuter * lo + horizontalDifInner * hi + splat(1024_s32)) >> 11
    let col2               = (horizontalOuter - horizontalInner) << 2
    let col3               = (horizontalDifOuter * hi - horizontalDifInner * lo + splat(1024_s32)) >> 11

    // Transpose the horizontal outputs so each lane holds a vertical column.
    let low01  = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, col0), cast #bit(U32x4, col1)))
    let high01 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, col0), cast #bit(U32x4, col1)))
    let low23  = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, col2), cast #bit(U32x4, col3)))
    let high23 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, col2), cast #bit(U32x4, col3)))
    let row0   = cast #bit(S32x4, interleaveLow(low01, low23))
    let row1   = cast #bit(S32x4, interleaveHigh(low01, low23))
    let row2   = cast #bit(S32x4, interleaveLow(high01, high23))
    let row3   = cast #bit(S32x4, interleaveHigh(high01, high23))

    // VP8's inverse transform expects twice the orthonormal coefficients.
    let sumOuter = row0 + row3
    let sumInner = row1 + row2
    let difOuter = row0 - row3
    let difInner = row1 - row2
    var result: #returntype
    Slice.storeAt(result, 0, (sumOuter + sumInner + splat(4_s32)) >> 3)
    Slice.storeAt(result, 4, (difOuter * lo + difInner * hi + splat(32768_s32)) >> 16)
    Slice.storeAt(result, 8, (sumOuter - sumInner + splat(4_s32)) >> 3)
    Slice.storeAt(result, 12, (difOuter * hi - difInner * lo + splat(32768_s32)) >> 16)

    return result
}

// BT.601 studio-range 4:2:0 divisors for luma and the sum of four chroma samples.
private const Vp8LumaDenominator = 255_u32 * 1000
private const Vp8CbDenominator   = 4_u32 * 255 * 886
private const Vp8CrDenominator   = 4_u32 * 255 * 701

// Exact with the shift chosen for each bounded BT.601 numerator.
#[Swag.Inline]
private func divideColorLanes!{Denominator: u32, Shift: u8}(numerator: Math.Simd.U32x4)->Math.Simd.U32x4
{
    const Reciprocal = cast(u32, (((1_u64 << Shift) + Denominator - 1) / Denominator))
    return Math.Simd.mulHigh(numerator, Math.Simd.splat(Reciprocal)) >> (Shift - 32)
}

private struct Vp8SourceMacroblock
{
    y:  [16][16] u8
    cb: [8][8] u8
    cr: [8][8] u8
}

impl Vp8SourceMacroblock
{
    mtd load(image: *const Image, mbX, mbY: s32)
    {
        let source = image.pixels.toSlice()
        let width  = image.width
        let height = image.height
        let stride = image.rowStride
        switch image.pixelFormat
        {
        case .RGB8:       .loadPixels!{3, false}(source, width, height, stride, mbX, mbY)
        case .BGR8:       .loadPixels!{3, true}(source, width, height, stride, mbX, mbY)
        case .RGBA8:      .loadPixels!{4, false}(source, width, height, stride, mbX, mbY)
        case .BGRA8:      .loadPixels!{4, true}(source, width, height, stride, mbX, mbY)
        case .Gray8:      .loadPixels!{1, false}(source, width, height, stride, mbX, mbY)
        case .GrayAlpha8: .loadPixels!{2, false}(source, width, height, stride, mbX, mbY)
        default:          unreachable
        }
    }

    // Eight RGB pixels cover four 4:2:0 samples. The last RGB3 load ends
    // exactly at the eighth pixel so complete edge macroblocks are safe.
    #[Swag.Inline]
    mtd loadColorPair!{Channels: s32, Bgr: bool}(row0, row1: [..] const u8, x, cy: s32)
    {
        using Math.Simd

        #[Swag.Inline]
        func loadColorPairLanes(row: [..] const u8)->[2] U32x4
        {
            #static if Channels == 3
            {
                const Start = cast(U8x16, [0_u8, 1, 2, 0x80, 3, 4, 5, 0x80, 6, 7, 8, 0x80, 9, 10, 11, 0x80])
                const End   = cast(U8x16, [4_u8, 5, 6, 0x80, 7, 8, 9, 0x80, 10, 11, 12, 0x80, 13, 14, 15, 0x80])
                return [cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(row, 0), Start)), cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(row, 8), End))]
            }
            else
            {
                return [Slice.loadAt!{U32x4}(row, 0), Slice.loadAt!{U32x4}(row, 16)]
            }
        }

        #[Swag.Inline]
        func unpackColor(pixels: U32x4)->[3] U32x4
        {
            let channel = splat(255_u32)
            let red     = (pixels >> (Bgr ? 16 : 0)) & channel
            let green   = (pixels >> 8) & channel
            let blue    = (pixels >> (Bgr ? 0 : 16)) & channel
            return [red, blue, splat(299_u32) * red + splat(587_u32) * green + splat(114_u32) * blue]
        }

        #[Swag.Inline]
        func lumaLane(weighted: U32x4)->U32x4
        {
            // The ceiling reciprocal gives exact division throughout the
            // bounded BT.601 luma numerator range 127500 through 55972500.
            let num = splat(219_u32) * weighted + splat(Vp8LumaDenominator / 2)
            return splat(16_u32) + divideColorLanes!{Vp8LumaDenominator, 43}(num)
        }

        #[Swag.Inline]
        func storeLuma(target: [..] u8, low, high: U32x4)
        {
            let words       = packUnsigned(cast #bit(S32x4, lumaLane(low)), cast #bit(S32x4, lumaLane(high)))
            let signedWords = cast #bit(S16x8, words)
            Slice.storeAt(target, 0, cast #bit(U64x2, packUnsigned(signedWords, signedWords))[0])
        }

        #[Swag.Inline]
        func pairSum(low, high: U32x4)->U32x4
        {
            let even = cast(U32x4, [0_u32, 2, 4, 6])
            let odd  = cast(U32x4, [1_u32, 3, 5, 7])
            return permute2(low, high, even) + permute2(low, high, odd)
        }

        let top     = loadColorPairLanes(row0)
        let bottom  = loadColorPairLanes(row1)
        let topLow  = unpackColor(top[0])
        let topHigh = unpackColor(top[1])
        let botLow  = unpackColor(bottom[0])
        let botHigh = unpackColor(bottom[1])
        storeLuma(.y[2 * cy][x until x + 8], topLow[2], topHigh[2])
        storeLuma(.y[2 * cy + 1][x until x + 8], botLow[2], botHigh[2])

        let weighted = pairSum(topLow[2] + botLow[2], topHigh[2] + botHigh[2])
        let red      = pairSum(topLow[0] + botLow[0], topHigh[0] + botHigh[0])
        let blue     = pairSum(topLow[1] + botLow[1], topHigh[1] + botHigh[1])
        let cb       = splat(112_000_u32) * blue + splat(128 * Vp8CbDenominator + Vp8CbDenominator / 2) - splat(112_u32) * weighted
        let cr       = splat(112_000_u32) * red + splat(128 * Vp8CrDenominator + Vp8CrDenominator / 2) - splat(112_u32) * weighted

        // Cb and Cr cover studio values 16 through 240. All possible rounded
        // numerators in those ranges divide exactly by these ceiling reciprocals.
        let cbValues = cast #bit(S32x4, divideColorLanes!{Vp8CbDenominator, 46}(cb))
        let crValues = cast #bit(S32x4, divideColorLanes!{Vp8CrDenominator, 47}(cr))
        let chroma   = cast #bit(S16x8, packUnsigned(cbValues, crValues))
        let words    = cast #bit(U32x4, packUnsigned(chroma, chroma))
        Slice.storeAt(.cb[cy], x >> 1, words[0])
        Slice.storeAt(.cr[cy], x >> 1, words[1])
    }

    #[Swag.Inline]
    mtd loadGrayRow!{Alpha: bool}(source: [..] const u8, row: s32)
    {
        using Math.Simd

        #[Swag.Inline]
        func studioLuma(gray: U16x8)->S16x8
        {
            // High half of the product divides the rounded BT.601 numerator by 255 exactly.
            let rounded = gray * splat(219_u16) + splat(128_u16)
            let luma    = splat(16_u16) + mulHigh(rounded, splat(257_u16))
            return cast #bit(S16x8, luma)
        }

        var low, high: U16x8
        #static if Alpha
        {
            let mask = splat(0xFF_u16)
            low  = Slice.loadAt!{U16x8}(source, 0) & mask
            high = Slice.loadAt!{U16x8}(source, 16) & mask
        }
        else
        {
            let gray = Slice.loadAt!{U8x16}(source, 0)
            low  = widenLow(gray)
            high = widenHigh(gray)
        }

        Slice.storeAt(.y[row], 0, packUnsigned(studioLuma(low), studioLuma(high)))
    }

    mtd loadPixels!{Channels: s32, Bgr: bool}(rgb: [..] const u8, width, height, rowStride, mbX, mbY: s32)
    {
        // BT.601 uses luma weights 299, 587, and 114 on a scale of 1000.
        // Map RGB to studio ranges Y 16–235 and Cb/Cr 16–240.
        #[Swag.Inline]
        func readSample(row: [..] const u8, offset: s64)->struct { red, blue, weighted: s32 }
        {
            let pixel = row[offset until offset + Channels]
            #static if Channels < 3
            {
                let gray = cast(s32, pixel[0])
                return {gray, gray, 1000 * gray}
            }
            else
            {
                let red  = cast(s32, pixel[Bgr ? 2 : 0])
                let blue = cast(s32, pixel[Bgr ? 0 : 2])
                return {red, blue, 299 * red + 587 * cast(s32, pixel[1]) + 114 * blue}
            }
        }

        #[Swag.Inline]
        func luma(weighted: s32)->u8
            => cast(u8, (16 + (219 * cast(u32, weighted) + Vp8LumaDenominator / 2) / Vp8LumaDenominator))

        let firstX = 16 * mbX
        let firstY = 16 * mbY
        for cy in 8
        {
            let y        = 2 * cy
            let sourceY0 = Math.min(firstY + y, height - 1)
            let sourceY1 = Math.min(firstY + y + 1, height - 1)
            let start0   = cast(u64, height - 1 - sourceY0) * cast(u64, rowStride)
            let start1   = cast(u64, height - 1 - sourceY1) * cast(u64, rowStride)
            let row0     = rgb[start0 until start0 + cast(u64, width) * Channels]
            let row1     = rgb[start1 until start1 + cast(u64, width) * Channels]
            if firstX <= width - 16
            {
                let upper = row0[Channels * firstX until Channels * (firstX + 16)]
                let lower = row1[Channels * firstX until Channels * (firstX + 16)]
                #static if Channels < 3
                {
                    .loadGrayRow!{Channels == 2}(upper, y)
                    .loadGrayRow!{Channels == 2}(lower, y + 1)
                }
                else
                {
                    .loadColorPair!{Channels, Bgr}(upper[0 until Channels * 8], lower[0 until Channels * 8], 0, cy)
                    .loadColorPair!{Channels, Bgr}(upper[Channels * 8 until Channels * 16], lower[Channels * 8 until Channels * 16], 8, cy)
                }

                continue
            }

            for cx in 8
            {
                let x          = 2 * cx
                let offset0    = Channels * Math.min(firstX + x, width - 1)
                let offset1    = Channels * Math.min(firstX + x + 1, width - 1)
                let upperLeft  = readSample(row0, offset0)
                let upperRight = readSample(row0, offset1)
                let lowerLeft  = readSample(row1, offset0)
                let lowerRight = readSample(row1, offset1)
                .y[y][x]         = luma(upperLeft.weighted)
                .y[y][x + 1]     = luma(upperRight.weighted)
                .y[y + 1][x]     = luma(lowerLeft.weighted)
                .y[y + 1][x + 1] = luma(lowerRight.weighted)

                #static if Channels < 3
                {
                    continue
                }

                // Four source samples share one centered chroma value.
                let weighted = upperLeft.weighted + upperRight.weighted + lowerLeft.weighted + lowerRight.weighted
                let red      = upperLeft.red + upperRight.red + lowerLeft.red + lowerRight.red
                let blue     = upperLeft.blue + upperRight.blue + lowerLeft.blue + lowerRight.blue
                let cb       = 112 * (1000 * blue - weighted) + 128 * cast(s32, Vp8CbDenominator)
                let cr       = 112 * (1000 * red - weighted) + 128 * cast(s32, Vp8CrDenominator)
                .cb[cy][cx] = cast(u8, (cast(u32, (cb + cast(s32, Vp8CbDenominator / 2))) / Vp8CbDenominator))
                .cr[cy][cx] = cast(u8, (cast(u32, (cr + cast(s32, Vp8CrDenominator / 2))) / Vp8CrDenominator))
            }
        }
    }
}

// A Q22 ceiling reciprocal gives exact rounded division for the transform range.
private struct Vp8EncodeQuantizer
{
    step:       s32
    reciprocal: s32
}

private func vp8PredictionError(source: [..] const u8, stride: u64, y, x: s32, decoder: *const Vp8State)->u64
{
    var error: u64
    for row in 4_u32
    {
        let original = source[row * stride until row * stride + 4]
        for column in 4
        {
            let difference = cast(s32, original[column]) - cast(s32, decoder.ybr[y + row][x + column])
            error += cast(u64, difference * difference)
        }
    }

    return error
}

private func vp8EncodeQuantizer(step: s32)->Vp8EncodeQuantizer
{
    return {step, reciprocal: ((1 << 22) + step - 1) / step}
}

private func encodeVp8Plane!{FastPath: bool, TrackShortcuts: bool, TrackTokenCounts: bool, UseTokenProbabilities: bool, AdaptivePrediction: bool}(writer: *Vp8BoolWriter!{TrackShortcuts, TrackTokenCounts, UseTokenProbabilities},
                                                                                                                                                  control: *Vp8BoolWriter!{TrackShortcuts, TrackTokenCounts, UseTokenProbabilities},
                                                                                                                                                  decoder: *Vp8State,
                                                                                                                                                  source: [..] const u8,
                                                                                                                                                  dc,
                                                                                                                                                  ac: Vp8EncodeQuantizer,
                                                                                                                                                  mbX,
                                                                                                                                                  startY,
                                                                                                                                                  startX,
                                                                                                                                                  blocks,
                                                                                                                                                  maskOffset: s32,
                                                                                                                                                  luma: bool)
{
    using Math.Simd

    #[Swag.Inline]
    func quantize(values: S32x4, bias, reciprocal: U32x4)->S32x4
    {
        let mask      = values >> 31
        let magnitude = cast #bit(U32x4, ((values ^ mask) - mask))
        let level     = cast #bit(S32x4, (((magnitude + bias) * reciprocal) >> 22))
        return (level ^ mask) - mask
    }

    let stride     = cast(u64, blocks) * 4
    let stepVector = splat(ac.step)
    let bias       = splat(cast(u32, (ac.step >> 1)))
    let reciprocal = splat(cast(u32, ac.reciprocal))
    var left       = decoder.leftMb.nzMask
    var upper      = decoder.upMb[mbX].nzMask
    for row in blocks
    {
        let leftBit  = cast(u8, (1 << (maskOffset + row)))
        var fromLeft = cast(u8, (left & leftBit) != 0)
        for column in blocks
        {
            let upperBit = cast(u8, (1 << (maskOffset + column)))
            let y        = startY + row * 4
            let x        = startX + column * 4
            if luma
            {
                #static if AdaptivePrediction
                {
                    vp8Predict4(decoder, y, x, VP8_PRED_DC)
                    let start       = (cast(u64, row) * stride + cast(u64, column)) * 4
                    let sourceBlock = source[start until start + 3 * stride + 4]
                    var bestMode    = VP8_PRED_DC
                    var bestError   = vp8PredictionError(sourceBlock, stride, y, x, decoder)
                    const Candidates: [9] u8 = [
                        VP8_PRED_TM, VP8_PRED_VE, VP8_PRED_HE,
                        VP8_PRED_RD, VP8_PRED_VR, VP8_PRED_LD,
                        VP8_PRED_VL, VP8_PRED_HD, VP8_PRED_HU]
                    for mode in Candidates
                    {
                        vp8Predict4(decoder, y, x, mode)
                        let error = vp8PredictionError(sourceBlock, stride, y, x, decoder)
                        if error < bestError
                        {
                            bestMode  = mode
                            bestError = error
                        }
                    }

                    let mode = bestMode
                    vp8Predict4(decoder, y, x, mode)
                    control.putY4Mode(mode, decoder.upMb[mbX].predictor[column], decoder.leftMb.predictor[row])
                    decoder.upMb[mbX].predictor[column] = mode
                    decoder.leftMb.predictor[row]       = mode
                }
                else
                {
                    vp8Predict4(decoder, y, x, VP8_PRED_DC)
                }
            }

            let start     = (cast(u64, row) * stride + cast(u64, column)) * 4
            let original  = source[start until start + 3 * stride + 4]
            let place     = cast(u64, y) * VP8_YBR_STRIDE + cast(u64, x)
            let predictor = Slice.asBytes(decoder.ybr)[place until place + 3 * VP8_YBR_STRIDE + 4]

            #static if FastPath
            {
                if Slice.loadAt!{u32}(original, 0) == Slice.loadAt!{u32}(predictor, 0) and
                   Slice.loadAt!{u32}(original, stride) == Slice.loadAt!{u32}(predictor, VP8_YBR_STRIDE) and
                   Slice.loadAt!{u32}(original, 2 * stride) == Slice.loadAt!{u32}(predictor, 2 * VP8_YBR_STRIDE) and
                   Slice.loadAt!{u32}(original, 3 * stride) == Slice.loadAt!{u32}(predictor, 3 * VP8_YBR_STRIDE)
                {
                    let zeroContext = fromLeft + cast(u8, (upper & upperBit) != 0)
                    writer.putZeroBlock(luma ? VP8_PLANE_Y1 : VP8_PLANE_UV, zeroContext)
                    #static if TrackShortcuts
                    {
                        writer.zeroShortcutBlocks += 1
                    }

                    fromLeft = 0
                    upper    = upper & ~upperBit
                    continue
                }
            }

            let frequency = forwardVp8Dct(original, predictor, stride)
            var levels: [16] s16
            for group in 2
            {
                let offset = 8 * group
                let low    = quantize(Slice.loadAt!{S32x4}(frequency, offset), bias, reciprocal)
                let high   = quantize(Slice.loadAt!{S32x4}(frequency, offset + 4), bias, reciprocal)
                Slice.storeAt(levels, offset, packSigned(low, high))
                Slice.storeAt(decoder.coeff, offset, packSigned(low * stepVector, high * stepVector))
            }

            // The DC coefficient uses the separate DC quantization step.
            let first       = frequency[0]
            let magnitude   = first < 0 ? -first : first
            let level       = cast(s32, ((cast(u32, (magnitude + (dc.step >> 1))) * cast(u32, dc.reciprocal)) >> 22))
            let signedLevel = first < 0 ? -level : level
            levels[0]        = cast(s16, signedLevel)
            decoder.coeff[0] = cast(s16, (signedLevel * dc.step))

            let context = fromLeft + cast(u8, (upper & upperBit) != 0)
            let extent  = writer.putBlock(ref levels, luma ? VP8_PLANE_Y1 : VP8_PLANE_UV, context)
            fromLeft = cast(u8, extent != 0)
            upper    = (upper & ~upperBit) | (extent ? upperBit : 0_u8)
            if extent > 1
            {
                vp8InverseDct4(decoder, y, x, 0)
            }
            else if extent
            {
                vp8InverseDct4Dc(decoder, y, x, 0)
            }
        }

        left = (left & ~leftBit) | (fromLeft ? leftBit : 0_u8)
    }

    decoder.leftMb.nzMask    = left
    decoder.upMb[mbX].nzMask = upper
}

// Copies the last channel of each pixel. Returns whether they are all opaque.
private func copyVp8Alpha(input: [..] const u8, output: [..] u8, channels: u64)->bool
{
    using Math.Simd

    let count     = output.count
    let allOpaque = splat(255_u8)
    var opaque    = allOpaque
    var i: u64
    if channels == 4
    {
        const AlphaLanes = cast(U8x16, [3_u8, 7, 11, 15, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        while count - i >= 16
        {
            let at    = input[4 * i until 4 * i + 64]
            let a     = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(at, 0), AlphaLanes))
            let b     = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(at, 16), AlphaLanes))
            let c     = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(at, 32), AlphaLanes))
            let d     = cast #bit(U32x4, shuffle(Slice.loadAt!{U8x16}(at, 48), AlphaLanes))
            let ab    = cast #bit(U64x2, interleaveLow(a, b))
            let cd    = cast #bit(U64x2, interleaveLow(c, d))
            let alpha = cast #bit(U8x16, interleaveLow(ab, cd))
            Slice.storeAt(output, i, alpha)
            opaque &= alpha
            i      += 16
        }
    }
    else
    {
        const AlphaLanes = cast(U8x16, [1_u8, 3, 5, 7, 9, 11, 13, 15, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        while count - i >= 16
        {
            let at    = input[2 * i until 2 * i + 32]
            let a     = cast #bit(U64x2, shuffle(Slice.loadAt!{U8x16}(at, 0), AlphaLanes))
            let b     = cast #bit(U64x2, shuffle(Slice.loadAt!{U8x16}(at, 16), AlphaLanes))
            let alpha = cast #bit(U8x16, interleaveLow(a, b))
            Slice.storeAt(output, i, alpha)
            opaque &= alpha
            i      += 16
        }
    }

    var tail = 255_u8
    for at in i until count
    {
        let alpha = input[at * channels + channels - 1]
        output[at] = alpha
        tail       &= alpha
    }

    return tail == 255 and allTrue(opaque == allOpaque)
}

private func reserveVp8WithAlpha(result: *ConcatBuffer, image: *const Image, vp8Bytes: u64)->[..] u8 fail
    where result from result
    where ends result.firstBucket
{
    if not image.pixelFormat.hasAlpha()
    {
        return try Encoder.reserveRiffChunk(result, WEBP_FOURCC_VP8, vp8Bytes)
    }

    let width      = cast(u64, image.width)
    let height     = cast(u64, image.height)
    let pixelCount = width * height
    let channels   = cast(u64, image.bytesPerPixel)
    var alpha      = Image.create(image.width, image.height, .Gray8)
    let samples    = alpha.pixels.toSlice()
    if copyVp8Alpha(image.pixels.toSlice()[0 until pixelCount * channels], samples, channels)
    {
        return try Encoder.reserveRiffChunk(result, WEBP_FOURCC_VP8, vp8Bytes)
    }

    // RFC 9649 section 2.7.1.2 stores compressed alpha in the green plane of a
    // VP8L bitstream whose five-byte signature and image header are omitted.
    const LosslessHeader = 5
    let lossless        = Encoder.encodeLossless(alpha, alphaPlane: true)
    let compressedBytes = lossless.count - LosslessHeader
    let compressed      = compressedBytes < pixelCount
    let alphaBytes      = 1 + (compressed ? compressedBytes : pixelCount)
    const ExtendedBytes = 10
    let chunks   = Encoder.riffChunkSize(ExtendedBytes) + Encoder.riffChunkSize(alphaBytes) + Encoder.riffChunkSize(vp8Bytes)
    let start    = try Encoder.reserveRiff(result, chunks)
    let extended = Encoder.writeRiffChunkHeader(start, WEBP_FOURCC_VP8X, ExtendedBytes)
    Math.writeLittleEndian!{u32}(extended, 0, WEBP_FEATURE_ALPHA)
    Encoder.writeU24(extended[4 until 7], cast(u32, width - 1))
    Encoder.writeU24(extended[7 until 10], cast(u32, height - 1))

    let alphaChunk = start[Encoder.riffChunkSize(ExtendedBytes) to]
    let packed     = Encoder.writeRiffChunkHeader(alphaChunk, WEBP_FOURCC_ALPH, alphaBytes)[0 until alphaBytes]
    packed[0] = cast(u8, compressed)
    if compressed
    {
        Slice.copy(packed[1 to], lossless.toSlice()[LosslessHeader to])
    }
    else
    {
        for row in height
        {
            Slice.copy(packed[1 + row * width until 1 + (row + 1) * width], samples[(height - 1 - row) * width until (height - row) * width])
        }
    }

    return Encoder.writeRiffChunkHeader(alphaChunk[Encoder.riffChunkSize(alphaBytes) to], WEBP_FOURCC_VP8, vp8Bytes)
}

func encodeLossyVp8Core!{FastPath: bool, TrackShortcuts: bool, TrackTokenCounts: bool, UseTokenProbabilities: bool, AdaptivePrediction: bool}(result: *ConcatBuffer,
                                                                                                                                              image: *const Image,
                                                                                                                                              quality: u8,
                                                                                                                                              probabilities: [..] const u8 = [],
                                                                                                                                              counts: maybe *Vp8TokenCounts = null)->u64 fail
    where ends result.firstBucket
{
    if image.pixelFormat != .RGB8 and
       image.pixelFormat != .BGR8 and
       image.pixelFormat != .RGBA8 and
       image.pixelFormat != .BGRA8 and
       image.pixelFormat != .Gray8 and
       image.pixelFormat != .GrayAlpha8
    {
        fail UnsupportedFormatError{"lossy WebP encoding requires 8-bit RGB, BGR or grayscale pixels"}
    }

    let width  = image.width
    let height = image.height
    if width > 16383 or height > 16383
    {
        fail UnsupportedFormatError{"WebP lossy dimensions cannot exceed 16383 pixels"}
    }

    if quality > 100
    {
        fail BadParameterError{"WebP lossy quality must be between 0 and 100"}
    }

    let q    = ((100 - cast(u32, quality)) * 127 + 50) / 100
    let yDc  = vp8EncodeQuantizer(cast(s32, VP8_DEQUANT_DC[q]))
    let uvDc = vp8EncodeQuantizer(cast(s32, VP8_DEQUANT_DC[Math.min(q, 117_u32)]))
    let ac   = vp8EncodeQuantizer(cast(s32, VP8_DEQUANT_AC[q]))
    var control, tokens: Vp8BoolWriter!{TrackShortcuts, TrackTokenCounts, UseTokenProbabilities}
    control.putUint(0, 16)     // Color, clamp, segmentation, filter, and token partition count.
    control.putUint(q, 7)
    control.putUint(0, 6)     // Five unchanged quantizer deltas and unrefreshed probabilities.
    for index in VP8_TOKEN_PROB_COUNT
    {
        let probability = probabilities.count ? probabilities[index] : VP8_DEFAULT_TOKEN_PROB[index]
        let updated     = probability != VP8_DEFAULT_TOKEN_PROB[index]
        control.put(updated, VP8_TOKEN_UPDATE_PROB[index])
        if updated
        {
            control.putUint(cast(u32, probability), 8)
        }
    }

    control.put(false)     // Every macroblock carries residual tokens.
    tokens.probabilities = probabilities
    tokens.counts        = counts
    var decoder: Vp8State
    decoder.mbWidth  = (width + 15) >> 4
    decoder.mbHeight = (height + 15) >> 4
    decoder.planes.allocate(decoder.mbWidth, Math.min(2, decoder.mbHeight))
    var tile: Vp8SourceMacroblock
    let gray    = image.bytesPerPixel <= 2
    let yStride = cast(u64, decoder.yStride)
    let cStride = cast(u64, decoder.cStride)
    for mbY in decoder.mbHeight
    {
        // Prediction reads only the bottom row of the previous macroblock row.
        if mbY > 1
        {
            let y  = decoder.y.toSlice()
            let cb = decoder.cb.toSlice()
            let cr = decoder.cr.toSlice()
            Slice.copy(y[15 * yStride until 16 * yStride], y[31 * yStride until 32 * yStride])
            Slice.copy(cb[7 * cStride until 8 * cStride], cb[15 * cStride until 16 * cStride])
            Slice.copy(cr[7 * cStride until 8 * cStride], cr[15 * cStride until 16 * cStride])
        }

        let storageRow = Math.min(mbY, 1)
        decoder.leftMb = {}
        for mbX in decoder.mbWidth
        {
            #static if AdaptivePrediction
            {
                control.put(false, 145)     // Use the 4x4 luma predictor tree.
            }
            else
            {
                control.putMacroblockControl()
            }

            tile.load(image, mbX, mbY)
            vp8PrepareYbr(ref decoder, mbX, storageRow)
            let chroma = vp8TopLeftPredictor(mbX, mbY, VP8_PRED_DC)
            vp8PredictLarge!{8}(ref decoder, 18, 8, chroma)
            vp8PredictLarge!{8}(ref decoder, 18, 24, chroma)
            encodeVp8Plane!{FastPath, TrackShortcuts, TrackTokenCounts, UseTokenProbabilities, AdaptivePrediction}(ref tokens, ref control, ref decoder, Slice.asBytes(tile.y), yDc, ac, mbX, 1, 8, 4, 0, true)
            #static if AdaptivePrediction
            {
                control.put(false, 142)     // Keep the chroma predictor at DC.
            }

            if gray
            {
                // DC prediction reproduces the constant chroma value 128.
                // Both neighboring chroma masks stay clear, so each block
                // writes its end marker with the zero-context probability.
                const EndChroma = VP8_DEFAULT_TOKEN_PROB[VP8_PLANE_UV * VP8_TOKEN_BANDS * VP8_BAND_STRIDE]
                for _ in 8
                {
                    tokens.put(false, EndChroma)
                }
            }
            else
            {
                encodeVp8Plane!{FastPath, TrackShortcuts, TrackTokenCounts, UseTokenProbabilities, AdaptivePrediction}(ref tokens, ref control, ref decoder, Slice.asBytes(tile.cb), uvDc, ac, mbX, 18, 8, 2, 4, false)
                encodeVp8Plane!{FastPath, TrackShortcuts, TrackTokenCounts, UseTokenProbabilities, AdaptivePrediction}(ref tokens, ref control, ref decoder, Slice.asBytes(tile.cr), uvDc, ac, mbX, 18, 24, 2, 6, false)
            }

            vp8StoreMacroblock(ref decoder, mbX, storageRow)
        }
    }

    control.finish()
    tokens.finish()
    if control.bytes.count >= 1_u64 << 19
    {
        fail UnsupportedFormatError{"WebP VP8 control partition exceeds the frame tag limit"}
    }

    let payloadSize = 10 + control.bytes.count + tokens.bytes.count
    let start       = try reserveVp8WithAlpha(result, image, payloadSize)
    let tag         = cast(u32, (control.bytes.count << 5)) | 16
    Encoder.writeU24(start[0 until 3], tag)
    start[3] = 0x9D
    start[4] = 0x01
    start[5] = 0x2A
    Math.writeLittleEndian!{u16}(start, 6, cast(u16, width))
    Math.writeLittleEndian!{u16}(start, 8, cast(u16, height))
    let body = start[10 to]
    Slice.copy(body[0 until control.bytes.count], control.bytes.toSlice())
    Slice.copy(body[control.bytes.count until control.bytes.count + tokens.bytes.count], tokens.bytes.toSlice())

    #static if TrackShortcuts
    {
        return tokens.zeroShortcutBlocks
    }

    return 0
}

func encodeLossyVp8!{FastPath: bool}(result: *ConcatBuffer, image: *const Image, quality: u8) fail
    where ends result.firstBucket
{
    discard try encodeLossyVp8Core!{FastPath, false, false, false, false}(result, image, quality)
}

// Appends the smaller of two encodings of one image. An empty candidate is an encoding that failed.
func writeSmaller(result: *ConcatBuffer, baseline, candidate: [..] const u8)
    where ends result.firstBucket
{
    let bytes = candidate.count > 0 and candidate.count < baseline.count ? candidate : baseline
    Slice.copy(result.reserveInPlace(bytes.count), bytes)
}

func encodeLossyVp8AdaptivePrediction!{FastPath: bool}(result: *ConcatBuffer, image: *const Image, quality: u8) fail
    where ends result.firstBucket
{
    var baseline, candidate: ConcatBuffer
    discard try encodeLossyVp8Core!{FastPath, false, false, false, false}(ref baseline, image, quality)

    var candidateError: Swag.Error
    catch
    {
        discard try encodeLossyVp8Core!{FastPath, false, false, false, true}(ref candidate, image, quality)
    } into candidateError
    {
        if not (candidateError.value() is UnsupportedFormatError)
        {
            fail candidateError.value()
        }
    }

    writeSmaller(result, unwrap baseline.toSlice(), candidate.count() > 0 ? unwrap candidate.toSlice() : [])
}

func encodeLossyVp8AdaptiveCompact!{FastPath: bool}(result: *ConcatBuffer, image: *const Image, quality: u8) fail
    where ends result.firstBucket
{
    var standard, adaptive, candidate: ConcatBuffer
    discard try encodeLossyVp8!{FastPath}(ref standard, image, quality)

    var adaptiveError: Swag.Error
    catch
    {
        discard try encodeLossyVp8Core!{FastPath, false, false, false, true}(ref adaptive, image, quality)
    } into adaptiveError
    {
        if not (adaptiveError.value() is UnsupportedFormatError)
        {
            fail adaptiveError.value()
        }
    }

    let useAdaptive = adaptive.count() > 0 and adaptive.count() < standard.count()
    var candidateError: Swag.Error
    catch
    {
        if useAdaptive
        {
            try encodeLossyVp8Compact!{FastPath, true}(ref candidate, image, quality)
        }
        else
        {
            try encodeLossyVp8Compact!{FastPath, false}(ref candidate, image, quality)
        }
    } into candidateError
    {
        if not (candidateError.value() is UnsupportedFormatError)
        {
            fail candidateError.value()
        }
    }

    let baseline = useAdaptive ? unwrap adaptive.toSlice() : unwrap standard.toSlice()
    writeSmaller(result, baseline, candidate.count() > 0 ? unwrap candidate.toSlice() : [])
}

func encodeLossyVp8Compact!{FastPath: bool, AdaptivePrediction: bool}(result: *ConcatBuffer, image: *const Image, quality: u8) fail
    where ends result.firstBucket
{
    var baseline, candidate: ConcatBuffer
    var counts: Vp8TokenCounts
    discard try encodeLossyVp8Core!{FastPath, false, true, false, AdaptivePrediction}(ref baseline, image, quality, [], ref counts)

    var probabilities: [1056] u8
    var hasChanges = false
    for index in probabilities.count
    {
        let defaultProbability = VP8_DEFAULT_TOKEN_PROB[index]
        probabilities[index] = defaultProbability
        let total = counts.zeros[index] + counts.ones[index]
        if total < 8
        {
            continue
        }

        let rounded  = (256 * counts.zeros[index] + total / 2) / total
        let estimate = cast(u8, Math.min(255_u64, Math.max(1_u64, rounded)))
        if estimate == defaultProbability
        {
            continue
        }

        // Avoid spending more update-header bits than the estimated token savings.
        let defaultZero   = cast(f64, defaultProbability) / 256
        let candidateZero = cast(f64, estimate) / 256
        let update        = cast(f64, VP8_TOKEN_UPDATE_PROB[index]) / 256
        let gain          = cast(f64, counts.zeros[index]) * Math.log2(candidateZero / defaultZero) +
                            cast(f64, counts.ones[index]) * Math.log2((1 - candidateZero) / (1 - defaultZero))
        let overhead = 8 + Math.log2((1 - update) / update)
        if gain > overhead + 8
        {
            probabilities[index] = estimate
            hasChanges = true
        }
    }

    var hasCandidate = false
    if hasChanges
    {
        var candidateError: Swag.Error
        catch
        {
            discard try encodeLossyVp8Core!{FastPath, false, false, true, AdaptivePrediction}(ref candidate, image, quality, probabilities)
            hasCandidate = true
        } into candidateError
        {
            if not (candidateError.value() is UnsupportedFormatError)
            {
                fail candidateError.value()
            }
        }
    }

    writeSmaller(result, unwrap baseline.toSlice(), hasCandidate ? unwrap candidate.toSlice() : [])
}
