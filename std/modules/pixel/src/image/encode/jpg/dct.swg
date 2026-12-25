//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Sequential and progressive Huffman-coded output from 8-bit RGB/BGR and grayscale images.
//! Not supported: Arithmetic, lossless, CMYK/YCCK, and alpha output.
//! Role: This file owns forward DCT and quantization.
//
#global namespace Jpg

using Core

impl Encoder
{
    // Rounds the fixed-point dot product to the nearest sample. Chroma ties round down so
    // the top half-step (127.5) fits in the signed range of the centered sample.
    #[Swag.Inline]
    func componentOf!{T}(red, green, blue: T, coeffRed, coeffGreen, coeffBlue, rounding: s32)->T
    {
        let total = coeffRed * red + coeffGreen * green + coeffBlue * blue
        return (total + rounding) >> 16
    }

    #[Swag.Inline]
    func pairLanes(first, second: Math.Simd.U8x16)->Math.Simd.U8x16
    {
        using Math.Simd
        let low  = cast #bit(U32x4, first) & 0xFFFF_u32
        let high = cast #bit(U32x4, second) << 16
        return cast #bit(U8x16, (low | high))
    }

    // Reads the eight-by-eight block at the given position as the three components of the format.
    //
    // Each component is a dot product of the pixel, so a row is converted eight pixels at a time
    // and the luma one carries the level shift of the format.
    mtd loadFromRGB!{Complete: bool}(source: [*] const u8, columns, rows: u32)
    {
        using Math.Simd

        #[Swag.Inline]
        func pairComponent!{A: s32, B: s32, Rounding: s32}(lowPairs, highPairs: S16x8)->S16x8
        {
            const Weights = cast(S16x8, [cast(s16, A), cast(s16, B), cast(s16, A), cast(s16, B),
                                         cast(s16, A), cast(s16, B), cast(s16, A), cast(s16, B)])
            let low  = mulAddPairs(lowPairs, Weights)
            let high = mulAddPairs(highPairs, Weights)
            return packSigned((low + Rounding) >> 16, (high + Rounding) >> 16)
        }

        // Fold the centered luma offset into the fixed-point rounding term.
        const LumaRounding = 32_768 - 128 * 65_536
        var edge: [32] u8
        let luma = cast([*] s16, ref .duY[0])
        let blue = cast([*] s16, ref .duCb[0])
        let red  = cast([*] s16, ref .duCr[0])

        let colorLanes     = .colorLanes
        let greenLanes     = .greenLanes
        let colorLanesHigh = .colorLanesHigh
        let greenLanesHigh = .greenLanesHigh
        var pos            = 0

        for line in 8
        {
            var row: [*] const u8
            #static if Complete
            {
                row = source - line * .stride
            }
            else
            {
                // Rows are stored bottom up. Repeat the last source row or column at a partial block.
                row = source - Math.min(line, rows - 1) * .stride
                if columns < 8
                {
                    let padded = cast([*] u8, edge)
                    let bytes  = columns * .pixelSize
                    let last   = bytes - .pixelSize
                    Memory.copy(padded, row, bytes)
                    for column in columns until 8
                    {
                        Memory.copy(padded + column * .pixelSize, padded + last, .pixelSize)
                    }

                    row = padded
                }
            }

            let low       = load(row)
            let high      = load(row + .rightOffset)
            let lowGreen  = cast #bit(S16x8, shuffle(low, greenLanes))
            let highGreen = cast #bit(S16x8, shuffle(high, greenLanesHigh))

            // Use G-R and G-B so both half-scale chroma weights fit signed 16-bit lanes.
            let lowPairs  = lowGreen - cast #bit(S16x8, shuffle(low, colorLanes))
            let highPairs = highGreen - cast #bit(S16x8, shuffle(high, colorLanesHigh))
            let green     = packSigned(cast #bit(S32x4, lowGreen) & 255, cast #bit(S32x4, highGreen) & 255)
            let y         = pairComponent!{-CoeffYR, -CoeffYB, LumaRounding}(lowPairs, highPairs) + green
            let cb        = pairComponent!{-CoeffCbR, -CoeffCbB, 32_767}(lowPairs, highPairs)
            let cr        = pairComponent!{-CoeffCrR, -CoeffCrB, 32_767}(lowPairs, highPairs)
            store(luma + pos, y)
            store(blue + pos, cb)
            store(red + pos, cr)

            pos += 8
        }
    }

    // Reads one block of a grayscale image, repeating the last row and column of a partial one.
    mtd loadFromGray!{Complete: bool}(source: [*] const u8, columns, rows: u32)
    {
        using Math.Simd

        let samples = cast([*] s16, ref .duY[0])
        for y in 8
        {
            var word: u64
            #static if Complete
            {
                word = cast([*] const u64, source - y * .stride)[0]
            }
            else
            {
                let row   = source - Math.min(y, rows - 1) * .stride
                let bytes = cast([*] u8, ref word)
                for x in 8
                {
                    bytes[x] = row[Math.min(x, columns - 1)]
                }
            }

            let values = widenLow(cast #bit(U8x16, splat(word)))
            store(samples + y * 8, cast #bit(S16x8, values) - 128)
        }
    }

    // Applies one AAN forward transform to each of the vector's four lanes.
    func transformFourLines(values: [*] Math.Simd.F32x4)
    {
        let tmp0 = values[0] + values[7]
        let tmp7 = values[0] - values[7]
        let tmp1 = values[1] + values[6]
        let tmp6 = values[1] - values[6]
        let tmp2 = values[2] + values[5]
        let tmp5 = values[2] - values[5]
        let tmp3 = values[3] + values[4]
        let tmp4 = values[3] - values[4]

        let tmp10 = tmp0 + tmp3
        let tmp13 = tmp0 - tmp3
        let tmp11 = tmp1 + tmp2
        let tmp12 = tmp1 - tmp2
        values[0] = tmp10 + tmp11
        values[4] = tmp10 - tmp11

        let z1 = (tmp12 + tmp13) * 0.707106781_f32
        values[2] = tmp13 + z1
        values[6] = tmp13 - z1

        let odd10 = tmp4 + tmp5
        let odd11 = tmp5 + tmp6
        let odd12 = tmp6 + tmp7
        let z5    = (odd10 - odd12) * 0.382683433_f32

        // Match the scalar transform's separately rounded z2 product.
        let z2 = Math.mulAdd(odd10, Math.Simd.splat(0.541196100_f32), z5)
        let z4 = odd12 * 1.306562965_f32 + z5
        let z3 = odd11 * 0.707106781_f32

        let z11 = tmp7 + z3
        let z13 = tmp7 - z3
        values[5] = z13 + z2
        values[3] = z13 - z2
        values[1] = z11 + z4
        values[7] = z11 - z4
    }

    #[Swag.Inline]
    func transposeFour(a, b, c, d: Math.Simd.F32x4, destination: [*] Math.Simd.F32x4)
    {
        let row0  = cast #bit(Math.Simd.U32x4, a)
        let row1  = cast #bit(Math.Simd.U32x4, b)
        let row2  = cast #bit(Math.Simd.U32x4, c)
        let row3  = cast #bit(Math.Simd.U32x4, d)
        let low0  = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(row0, row1))
        let high0 = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveHigh(row0, row1))
        let low1  = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(row2, row3))
        let high1 = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveHigh(row2, row3))
        destination[0] = cast #bit(Math.Simd.F32x4, Math.Simd.interleaveLow(low0, low1))
        destination[1] = cast #bit(Math.Simd.F32x4, Math.Simd.interleaveHigh(low0, low1))
        destination[2] = cast #bit(Math.Simd.F32x4, Math.Simd.interleaveLow(high0, high1))
        destination[3] = cast #bit(Math.Simd.F32x4, Math.Simd.interleaveHigh(high0, high1))
    }

    // Interleave each biased word with the high half of 2^23, then subtract 2^23 + 32768.
    #[Swag.Inline]
    func floatSamples!{High: bool}(biased: Math.Simd.U16x8)->Math.Simd.F32x4
    {
        using Math.Simd

        let exponent = splat(0x4B00_u16)
        #static if High
        {
            return cast #bit(F32x4, interleaveHigh(biased, exponent)) - 8421376.0_f32
        }
        else
        {
            return cast #bit(F32x4, interleaveLow(biased, exponent)) - 8421376.0_f32
        }
    }

    #[Swag.Inline]
    func finishHorizontal!{High: bool}(dc, even4, evenBase, evenMix, odd10, odd11, odd12, odd7: Math.Simd.U16x8, left, right: [*] Math.Simd.F32x4)
    {
        using Math.Simd

        let base = floatSamples!{High}(evenBase)
        let z1   = floatSamples!{High}(evenMix) * 0.707106781_f32
        let o10  = floatSamples!{High}(odd10)
        let o11  = floatSamples!{High}(odd11)
        let o12  = floatSamples!{High}(odd12)
        let tmp7 = floatSamples!{High}(odd7)
        let z5   = (o10 - o12) * 0.382683433_f32
        let z2   = Math.mulAdd(o10, splat(0.541196100_f32), z5)
        let z4   = o12 * 1.306562965_f32 + z5
        let z3   = o11 * 0.707106781_f32
        let z11  = tmp7 + z3
        let z13  = tmp7 - z3

        transposeFour(floatSamples!{High}(dc), z11 + z4, base + z1, z13 - z2, left)
        transposeFour(floatSamples!{High}(even4), z13 + z2, base - z1, z11 - z4, right)
    }

    // The integer part of the horizontal pass fits in signed words for centered byte samples.
    // Only the terms that involve an AAN factor need floating point here.
    func transformHorizontal(data: [*] const s16, left, right: [*] Math.Simd.F32x4)
    {
        using Math.Simd

        let input = cast([*] const U16x8, data)

        // Transpose directly from the source rows into the horizontal butterfly lanes.
        let word0 = interleaveLow(input[0], input[1])
        let word1 = interleaveLow(input[2], input[3])
        let word2 = interleaveLow(input[4], input[5])
        let word3 = interleaveLow(input[6], input[7])
        let word4 = interleaveHigh(input[0], input[1])
        let word5 = interleaveHigh(input[2], input[3])
        let word6 = interleaveHigh(input[4], input[5])
        let word7 = interleaveHigh(input[6], input[7])

        let quad0 = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, word0), cast #bit(U32x4, word1)))
        let quad1 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, word0), cast #bit(U32x4, word1)))
        let quad2 = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, word2), cast #bit(U32x4, word3)))
        let quad3 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, word2), cast #bit(U32x4, word3)))
        let quad4 = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, word4), cast #bit(U32x4, word5)))
        let quad5 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, word4), cast #bit(U32x4, word5)))
        let quad6 = cast #bit(U64x2, interleaveLow(cast #bit(U32x4, word6), cast #bit(U32x4, word7)))
        let quad7 = cast #bit(U64x2, interleaveHigh(cast #bit(U32x4, word6), cast #bit(U32x4, word7)))

        let x0 = cast #bit(S16x8, interleaveLow(quad0, quad2))
        let x1 = cast #bit(S16x8, interleaveHigh(quad0, quad2))
        let x2 = cast #bit(S16x8, interleaveLow(quad1, quad3))
        let x3 = cast #bit(S16x8, interleaveHigh(quad1, quad3))
        let x4 = cast #bit(S16x8, interleaveLow(quad4, quad6))
        let x5 = cast #bit(S16x8, interleaveHigh(quad4, quad6))
        let x6 = cast #bit(S16x8, interleaveLow(quad5, quad7))
        let x7 = cast #bit(S16x8, interleaveHigh(quad5, quad7))

        let tmp0  = x0 + x7
        let tmp7  = x0 - x7
        let tmp1  = x1 + x6
        let tmp6  = x1 - x6
        let tmp2  = x2 + x5
        let tmp5  = x2 - x5
        let tmp3  = x3 + x4
        let tmp4  = x3 - x4
        let tmp10 = tmp0 + tmp3
        let tmp13 = tmp0 - tmp3
        let tmp11 = tmp1 + tmp2
        let tmp12 = tmp1 - tmp2

        let dc        = tmp10 + tmp11
        let even4     = tmp10 - tmp11
        let evenMix   = tmp12 + tmp13
        let odd10     = tmp4 + tmp5
        let odd11     = tmp5 + tmp6
        let odd12     = tmp6 + tmp7
        let biasedDc  = cast #bit(U16x8, dc) ^ 0x8000_u16
        let biased4   = cast #bit(U16x8, even4) ^ 0x8000_u16
        let biased13  = cast #bit(U16x8, tmp13) ^ 0x8000_u16
        let biasedMix = cast #bit(U16x8, evenMix) ^ 0x8000_u16
        let biased10  = cast #bit(U16x8, odd10) ^ 0x8000_u16
        let biased11  = cast #bit(U16x8, odd11) ^ 0x8000_u16
        let biased12  = cast #bit(U16x8, odd12) ^ 0x8000_u16
        let biased7   = cast #bit(U16x8, tmp7) ^ 0x8000_u16
        finishHorizontal!{false}(biasedDc, biased4, biased13, biasedMix, biased10, biased11, biased12, biased7, left, right)
        finishHorizontal!{true}(biasedDc, biased4, biased13, biasedMix, biased10, biased11, biased12, biased7, left + 4, right + 4)
    }

    // Expands a row's inverted occupancy bits to the corresponding entropy-order positions.
    func makeZigzagOccupancyMasks()->[8 * 256] u64
    {
        var result: #returntype
        for row in 8
        {
            for bits in 256
            {
                var mask: u64
                for col in 8 where not (bits & (1 << col))
                {
                    mask |= 1_u64 << ZigZag[row * 8 + col]
                }

                result[row * 256 + bits] = mask
            }
        }

        return result
    }

    func makeZigzagToBlock()->[64] u8
    {
        var result: #returntype
        for offset in 64
        {
            result[ZigZag[offset]] = cast(u8, offset)
        }

        return result
    }

    const ZigzagOccupancyMasks = #run makeZigzagOccupancyMasks()
    const ZigzagToBlock        = #run makeZigzagToBlock()

    // Stores eight quantized coefficients at once. Only their occupancy is reordered.
    func quantization(data: [*] s16, fdtbl: [*] f32, outData: [*] s16)->u64
    {
        var left, right: [8] Math.Simd.F32x4
        transformHorizontal(data, left, right)
        transformFourLines(left)
        transformFourLines(right)

        var occupied: u64
        let zero     = Math.Simd.splat(0_s16)
        let rounding = Math.Simd.splat(16384.5_f32)
        for row in 8
        {
            let offset = row * 8

            // Keep the scalar transform's separate roundings for scaling and bias.
            let low    = Math.mulAdd(left[row], Math.Simd.load(fdtbl + offset), rounding)
            let high   = Math.mulAdd(right[row], Math.Simd.load(fdtbl + offset + 4), rounding)
            let values = Math.Simd.packSigned(Math.Simd.truncateToS32(low) - 16384,
                                              Math.Simd.truncateToS32(high) - 16384)
            let rowMask = Math.Simd.bitmask(values == zero)
            Math.Simd.store(outData + offset, values)
            occupied |= ZigzagOccupancyMasks[row * 256 + rowMask]
        }

        return occupied & ~1_u64
    }

    // A coefficient category is the number of bits needed for its absolute magnitude.
    #[Swag.Inline]
    func magnitudeCategory(value: s32)->u8
    {
        let sign      = value >> 31
        let magnitude = cast(u32, ((value ^ sign) - sign))
        return cast(u8, (32 - Math.leadingZeros(magnitude)))
    }

    const ShortAcRadius = 128_u32
    const ShortAcRuns   = 4
    const ShortAcWidth  = ShortAcRadius * 2

    func makeShortAcCodes(table: [*] const u32)->[ShortAcRuns * ShortAcWidth] u32
    {
        var result: #returntype
        for run in ShortAcRuns
        {
            for index in ShortAcWidth
            {
                let value     = cast(s32, index) - cast(s32, ShortAcRadius)
                let category  = magnitudeCategory(value)
                let mask      = (1_u32 << category) - 1
                let amplitude = cast #bit(u32, (value + (value >> 31))) & mask
                result[run * ShortAcWidth + index] = table[run * 16 + category] | amplitude
            }
        }

        return result
    }

    const ShortLumaAcCodes   = #run makeShortAcCodes(LumaAcCodes)
    const ShortChromaAcCodes = #run makeShortAcCodes(ChromaAcCodes)

    #[Swag.Inline]
    func rgbWord(source: [*] const u8)->u32
        where never writes
    {
        return cast(u32, cast([*] const u16, source)[0]) | (cast(u32, source[2]) << 16)
    }

    func flatColorBlock(source: [*] const u8, stride: u64, pixelSize, columns, rows: u32)->bool
    {
        let color = rgbWord(source)
        let last  = (columns - 1) * pixelSize
        if rgbWord(source + last) != color or rgbWord(source - (rows - 1) * stride + last) != color
        {
            return false
        }

        if columns != 8 or rows != 8
        {
            for y in rows
            {
                let row = source - y * stride
                for x in columns where rgbWord(row + x * pixelSize) != color
                {
                    return false
                }
            }

            return true
        }

        if pixelSize == 4
        {
            let rgbMask  = Math.Simd.splat(0xFF_FFFF_u32)
            let repeated = Math.Simd.splat(color)
            for y in 8
            {
                let row = cast([*] const u32, source - y * stride)
                if Math.Simd.anyTrue(((Math.Simd.load(row) & rgbMask) != repeated) |
                                     ((Math.Simd.load(row + 4) & rgbMask) != repeated))
                {
                    return false
                }
            }
        }
        else
        {
            const Head = cast(Math.Simd.U8x16, [0_u8, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2, 0])
            const Tail = cast(Math.Simd.U8x16, [2_u8, 0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2])
            let seed = Math.Simd.load(source)
            let head = Math.Simd.shuffle(seed, Head)
            let tail = Math.Simd.shuffle(seed, Tail)
            for y in 8
            {
                let row = source - y * stride
                if Math.Simd.anyTrue((Math.Simd.load(row) != head) | (Math.Simd.load(row + 8) != tail))
                {
                    return false
                }
            }
        }

        return true
    }

    #[Swag.Inline]
    mtd writeDc!{Raw: bool = false}(dc: s16, prior: *s16, table: [*] const u32)
    {
        let difference = dc - deref prior
        deref prior = dc
        let category = magnitudeCategory(difference)
        .writePackedCode!{Raw}(withAmplitude(table[category], difference, category))
    }

    #[Swag.Inline]
    mtd writeFlatComponent!{Raw: bool = false}(sample: s32, scale: f32, prior: *s16, dcTable, acTable: [*] const u32)
    {
        // A uniform block has one DC term, scaled by eight in each AAN pass.
        let scaled = cast(f32, sample * 64) * scale
        let value  = cast(s16, (cast(s16, (scaled + 16384.5)) - 16384))
        .writeDc!{Raw}(value, prior, dcTable)
        .writePackedCode!{Raw}(acTable[0])
    }

    mtd processDU!{Luma: bool, Raw: bool = false}(componentDU: [*] s16, fdtbl: [*] f32, dC: *s16)
    {
        let occupied = quantization(componentDU, fdtbl, .du)
        const DcCodes = Luma ? LumaDcCodes : ChromaDcCodes
        .writeDc!{Raw}(.du[0], dC, DcCodes)
        .writeAc!{Luma, Raw}(.du, occupied)
    }

    #[Swag.Inline]
    mtd writeAc!{Luma: bool, Raw: bool = false}(coefficients: [*] const s16, occupied: u64)
    {
        const AcCodes    = Luma ? LumaAcCodes : ChromaAcCodes
        const ShortCodes = Luma ? ShortLumaAcCodes : ShortChromaAcCodes
        var remaining = occupied
        var next      = 1_u64
        while remaining
        {
            let index = Math.trailingZeros(remaining)
            var run   = index - next
            while run >= 16
            {
                .writePackedCode!{Raw}(AcCodes[0xF0])
                run -= 16
            }

            let value      = coefficients[ZigzagToBlock[index]]
            let shortIndex = cast #bit(u32, (cast(s32, value) + cast(s32, ShortAcRadius)))
            var code: u32
            if run < ShortAcRuns and shortIndex < ShortAcWidth
            {
                code = ShortCodes[run * ShortAcWidth + shortIndex]
            }
            else
            {
                let category = magnitudeCategory(value)
                code = withAmplitude(AcCodes[run * 16 + category], value, category)
            }

            .writePackedCode!{Raw}(code)

            next      = index + 1
            remaining &= remaining - 1
        }

        if next < 64
        {
            .writePackedCode!{Raw}(AcCodes[0])
        }
    }
}
