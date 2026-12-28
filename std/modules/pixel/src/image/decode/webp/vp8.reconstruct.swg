//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8 coefficient transforms and block reconstruction.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

const VP8_PLANE_Y1_WITH_Y2 = 0
const VP8_PLANE_Y2         = 1
const VP8_PLANE_UV         = 2
const VP8_PLANE_Y1         = 3

const VP8_WHT_COEFF_BASE = 384

const VP8_BAND_STRIDE = VP8_TOKEN_CONTEXTS * VP8_TOKEN_PROBS
const VP8_BAND_OFFSETS: [17] u8 = [
    0, VP8_BAND_STRIDE, 2 * VP8_BAND_STRIDE, 3 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE,
    4 * VP8_BAND_STRIDE, 5 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE,
    6 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE,
    6 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE, 6 * VP8_BAND_STRIDE, 7 * VP8_BAND_STRIDE, 0]
const VP8_ZIGZAG:        [16] u8 = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]
const VP8_CATEGORY_PROB: [48] u8 = [
    173, 148, 140, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    176, 155, 140, 135, 0, 0, 0, 0, 0, 0, 0, 0,
    180, 157, 141, 134, 130, 0, 0, 0, 0, 0, 0, 0,
    254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0]

func vp8Clip8(value: s32)->u8 => cast(u8, vp8Clip(value, 0, 255))

func vp8InverseDct4(decoder: *Vp8State, y, x, coeffBase: s32)
{
    using Math.Simd

    // Transform four columns together, then transpose the results for the next pass.
    #[Swag.Inline]
    func transform(sumEven, differenceEven, odd1, odd3: S32x4)->[4] S32x4
    {
        let cosine = splat(85627_s32)
        let sine   = splat(35468_s32)
        let c      = ((odd1 * sine) >> 16) - ((odd3 * cosine) >> 16)
        let d      = ((odd1 * cosine) >> 16) + ((odd3 * sine) >> 16)
        let r0     = cast #bit(U32x4, sumEven + d)
        let r1     = cast #bit(U32x4, differenceEven + c)
        let r2     = cast #bit(U32x4, differenceEven - c)
        let r3     = cast #bit(U32x4, sumEven - d)
        let low01  = cast #bit(U64x2, interleaveLow(r0, r1))
        let high01 = cast #bit(U64x2, interleaveHigh(r0, r1))
        let low23  = cast #bit(U64x2, interleaveLow(r2, r3))
        let high23 = cast #bit(U64x2, interleaveHigh(r2, r3))
        return [cast #bit(S32x4, interleaveLow(low01, low23)), cast #bit(S32x4, interleaveHigh(low01, low23)),
                cast #bit(S32x4, interleaveLow(high01, high23)), cast #bit(S32x4, interleaveHigh(high01, high23))]
    }

    let first        = cast(u64, coeffBase)
    let coefficients = decoder.coeff[first until first + 16]
    let top          = Slice.loadAt!{S16x8}(coefficients, 0)
    let bottom       = Slice.loadAt!{S16x8}(coefficients, 8)

    // The scalar first pass combines the even coefficients as s16 before widening.
    let columns = transform(widenLow(top + bottom), widenLow(top - bottom), widenHigh(top), widenHigh(bottom))
    let rounded = columns[0] + 4
    let rows    = transform(rounded + columns[2], rounded - columns[2], columns[1], columns[3])

    // Read and write four bytes per row, including the chroma blocks at the right edge.
    const Stride = VP8_YBR_STRIDE
    let start   = cast(u64, y) * Stride + cast(u64, x)
    let output  = Slice.asMutableBytes(decoder.ybr)[start until start + 3 * Stride + 4]
    let predicted: [4] u32 = [Slice.loadAt!{u32}(output, 0), Slice.loadAt!{u32}(output, Stride), Slice.loadAt!{u32}(output, 2 * Stride), Slice.loadAt!{u32}(output, 3 * Stride)]
    let pixels  = cast #bit(U8x16, predicted)
    let delta01 = packSigned(rows[0] >> 3, rows[1] >> 3)
    let delta23 = packSigned(rows[2] >> 3, rows[3] >> 3)
    let pair01  = addSaturating(cast #bit(S16x8, widenLow(pixels)), delta01)
    let pair23  = addSaturating(cast #bit(S16x8, widenHigh(pixels)), delta23)
    let result  = cast #bit(U32x4, packUnsigned(pair01, pair23))
    Slice.storeAt(output, 0, result[0])
    Slice.storeAt(output, Stride, result[1])
    Slice.storeAt(output, 2 * Stride, result[2])
    Slice.storeAt(output, 3 * Stride, result[3])
}

func vp8InverseDct4Dc(decoder: *Vp8State, y, x, coeffBase: s32)
{
    using Math.Simd

    let dc    = (cast(s32, decoder.coeff[coeffBase]) + 4) >> 3
    let delta = splat(cast(s16, dc))
    let zero  = splat(0_s16)
    let start = cast(u64, y) * VP8_YBR_STRIDE + cast(u64, x)
    let block = Slice.asMutableBytes(decoder.ybr)[start until start + 3 * VP8_YBR_STRIDE + 4]
    for j in 4_u64
    {
        // Load exactly four bytes so the last chroma block can use the same path.
        let bytes  = cast #bit(U8x16, splat(Slice.loadAt!{u32}(block, j * VP8_YBR_STRIDE)))
        let pixels = cast #bit(S16x8, widenLow(bytes))
        Slice.storeAt(block, j * VP8_YBR_STRIDE, cast #bit(U32x4, packUnsigned(pixels + delta, zero))[0])
    }
}

func vp8InverseWht(decoder: *Vp8Decoder)
{
    var matrix: [16] s32
    for i in 4
    {
        let c0 = cast(s32, decoder.coeff[VP8_WHT_COEFF_BASE + i])
        let c1 = cast(s32, decoder.coeff[VP8_WHT_COEFF_BASE + 4 + i])
        let c2 = cast(s32, decoder.coeff[VP8_WHT_COEFF_BASE + 8 + i])
        let c3 = cast(s32, decoder.coeff[VP8_WHT_COEFF_BASE + 12 + i])
        let a0 = c0 + c3
        let a1 = c1 + c2
        let a2 = c1 - c2
        let a3 = c0 - c3
        matrix[i + 0]  = a0 + a1
        matrix[i + 8]  = a0 - a1
        matrix[i + 4]  = a3 + a2
        matrix[i + 12] = a3 - a2
    }

    var output: s32
    for i in 4
    {
        let dc = matrix[i * 4] + 3
        let a0 = dc + matrix[i * 4 + 3]
        let a1 = matrix[i * 4 + 1] + matrix[i * 4 + 2]
        let a2 = matrix[i * 4 + 1] - matrix[i * 4 + 2]
        let a3 = dc - matrix[i * 4 + 3]
        decoder.coeff[output + 0]  = cast #wrap(s16, ((a0 + a1) >> 3))
        decoder.coeff[output + 16] = cast #wrap(s16, ((a3 + a2) >> 3))
        decoder.coeff[output + 32] = cast #wrap(s16, ((a0 - a1) >> 3))
        decoder.coeff[output + 48] = cast #wrap(s16, ((a3 - a2) >> 3))
        output += 64
    }
}

// Magnitudes above ten use a variable-length category suffix.
private func vp8ReadCoefficientCategory(partition: *Vp8Partition, probabilities: [..] const u8)->s32
{
    let high     = cast(s32, partition.readBit(probabilities[8]))
    let low      = cast(s32, partition.readBit(probabilities[9 + high]))
    let category = 2 * high + low
    var index    = category * 12
    var value: s32
    while VP8_CATEGORY_PROB[index]
    {
        value = value * 2 + cast(s32, partition.readBit(VP8_CATEGORY_PROB[index]))
        index += 1
    }

    return value + 3 + (8 << category)
}

func vp8ParseResiduals(decoder: *Vp8Decoder, mbX, mbY: s32)->bool
{
    let partition = ref decoder.otherParts[mbY & (decoder.otherPartCount - 1)]
    var rangeM1   = partition.rangeM1
    var bits      = partition.bits
    var bitCount  = partition.bitCount

    #[Swag.Mixin]
    func savePartition()
    {
        partition.rangeM1  = rangeM1
        partition.bits     = bits
        partition.bitCount = bitCount
    }

    // Keep the arithmetic state in the macroblock locals across coefficient blocks.
    // Returns the position past the last coded coefficient, with one as the coded-block minimum.
    #[Swag.Mixin]
    func vp8ParseResidualValues(probabilities: [..] const u8, firstProbability: u64, coefficients: [..] s16, dcQuant, acQuant: u16, first: s32)->u8
    {
        #[Swag.Mixin]
        func loadLocal()
        {
            rangeM1  = partition.rangeM1
            bits     = partition.bits
            bitCount = partition.bitCount
        }

        #[Swag.Mixin]
        func refillLocal()->bool
        {
            partition.bits     = bits
            partition.bitCount = bitCount
            let #uniq0 = partition.refill()
            bits     = partition.bits
            bitCount = partition.bitCount
            return #uniq0
        }

        #[Swag.Mixin]
        func readLocalBit(chance: u8)->bool
        {
            if bitCount < 0 and not refillLocal()
            {
                return false
            }

            return vp8AdvanceBit(chance)
        }

        #[Swag.Mixin]
        func readLocalSign(magnitude: s32)->s32
        {
            if bitCount < 0 and not refillLocal()
            {
                return magnitude
            }

            return vp8AdvanceSign(magnitude)
        }

        var coefficient = first
        var probability = probabilities[firstProbability until firstProbability + VP8_TOKEN_PROBS]
        for
        {
            let preceding = coefficient

            // A zero uses context zero and is followed by a value token, without an end token.
            while not readLocalBit(probability[1])
            {
                coefficient += 1
                if coefficient == 16
                {
                    return cast(u8, Math.max(preceding, 1))
                }

                let #uniq3 = cast(u64, VP8_BAND_OFFSETS[coefficient])
                probability = probabilities[#uniq3 until #uniq3 + VP8_TOKEN_PROBS]
            }

            var nextBand = cast(u64, VP8_BAND_OFFSETS[coefficient + 1]) + VP8_TOKEN_PROBS
            var value    = 1
            if readLocalBit(probability[2])
            {
                if readLocalBit(probability[3])
                {
                    if readLocalBit(probability[6])
                    {
                        savePartition()
                        value = vp8ReadCoefficientCategory(partition, probability)
                        loadLocal()
                    }
                    else if readLocalBit(probability[7])
                    {
                        let high = cast(s32, readLocalBit(165))
                        let low  = cast(s32, readLocalBit(145))
                        value = 7 + 2 * high + low
                    }
                    else
                    {
                        value = 5 + cast(s32, readLocalBit(159))
                    }
                }
                else if readLocalBit(probability[4])
                {
                    value = 3 + cast(s32, readLocalBit(probability[5]))
                }
                else
                {
                    value = 2
                }

                nextBand += VP8_TOKEN_PROBS
            }

            probability = probabilities[nextBand until nextBand + VP8_TOKEN_PROBS]

            let zigzag  = VP8_ZIGZAG[coefficient]
            let decoded = value * (coefficient ? acQuant : dcQuant)

            // A damaged stream can exceed 16 bits. The excess wraps, as in libwebp.
            coefficients[zigzag] = cast #wrap(s16, readLocalSign(decoded))
            coefficient += 1
            if coefficient == 16 or not readLocalBit(probability[0])
            {
                break
            }
        }

        return cast(u8, coefficient)
    }

    #[Swag.Mixin]
    func parseBlock(planeIndex: s32, context: u8, dcQuant, acQuant: u16, skipFirst: bool, coeffBase: s32)->u8
    {
        const PlaneProbs = VP8_TOKEN_BANDS * VP8_BAND_STRIDE
        let planeStart         = cast(u64, planeIndex) * PlaneProbs
        let tokenProbabilities = decoder.tokenProb[planeStart until planeStart + PlaneProbs]
        let firstCoefficient   = skipFirst ? 1 : 0
        let firstProbability   = cast(u64, VP8_BAND_OFFSETS[firstCoefficient]) + cast(u64, context) * VP8_TOKEN_PROBS
        if bitCount < 0
        {
            partition.bits     = bits
            partition.bitCount = bitCount
            let #uniq0 = partition.refill()
            bits     = partition.bits
            bitCount = partition.bitCount
            if not #uniq0
            {
                return 0
            }
        }

        // Empty blocks leave the range state local for the next block.
        if not vp8AdvanceBit(tokenProbabilities[firstProbability])
        {
            return 0
        }

        let coefficients = decoder.coeff[coeffBase until coeffBase + 16]
        return vp8ParseResidualValues(tokenProbabilities, firstProbability, coefficients, dcQuant, acQuant, firstCoefficient)
    }

    defer
    {
        savePartition()
    }

    var plane = VP8_PLANE_Y1
    let quant = ref decoder.quant[decoder.segment]

    if decoder.usePredY16
    {
        let context = decoder.leftMb.nzY16 + decoder.upMb[mbX].nzY16
        let count   = parseBlock(VP8_PLANE_Y2, context, quant.y2[0], quant.y2[1], false, VP8_WHT_COEFF_BASE)
        let nz      = count == 0 ? 0_u8 : 1_u8
        decoder.leftMb.nzY16    = nz
        decoder.upMb[mbX].nzY16 = nz
        if count > 1
        {
            vp8InverseWht(decoder)
        }
        else if count
        {
            let dc = cast(s16, ((cast(s32, decoder.coeff[VP8_WHT_COEFF_BASE]) + 3) >> 3))
            for block in 16
            {
                decoder.coeff[block * 16] = dc
            }
        }

        plane = VP8_PLANE_Y1_WITH_Y2
    }

    const BlockCount = 24
    var residualMasks: u64
    var coeffBase:     s32
    var coded:         u8
    var leftNz  = decoder.leftMb.nzMask
    let upperNz = decoder.upMb[mbX].nzMask
    var upperY  = upperNz & 0xF

    // Rotate each column context to the back after replacing it with the coded state.
    // Each block appends one flag to each half of the two packed 24-bit masks.
    for _ in 4
    {
        var nz = leftNz & 1
        for _ in 4
        {
            let count = parseBlock(plane, nz + (upperY & 1), quant.y1[0], quant.y1[1], decoder.usePredY16, coeffBase)
            nz     = cast(u8, count != 0)
            upperY = (upperY >> 1) | (nz << 3)
            coded  |= count
            let dc = cast(u64, decoder.coeff[coeffBase] != 0)
            let ac = cast(u64, count > 1)
            residualMasks = (residualMasks >> 1) | (dc << (BlockCount - 1)) | (ac << (2 * BlockCount - 1))
            coeffBase     += 16
        }

        leftNz = (leftNz >> 1) | (nz << 7)
    }

    var upperMask = upperY
    var shift     = 4
    while shift < 8
    {
        var upperUv = (upperNz >> shift) & 3
        for _ in 2
        {
            var nz = leftNz & 1
            for _ in 2
            {
                let count = parseBlock(VP8_PLANE_UV, nz + (upperUv & 1), quant.uv[0], quant.uv[1], false, coeffBase)
                nz      = cast(u8, count != 0)
                upperUv = (upperUv >> 1) | (nz << 1)
                coded   |= count
                let dc = cast(u64, decoder.coeff[coeffBase] != 0)
                let ac = cast(u64, count > 1)
                residualMasks = (residualMasks >> 1) | (dc << (BlockCount - 1)) | (ac << (2 * BlockCount - 1))
                coeffBase     += 16
            }

            leftNz = (leftNz >> 1) | (nz << 7)
        }

        upperMask |= upperUv << shift
        shift     += 2
    }

    let nzDcMask = cast(u32, (residualMasks & ((1_u64 << BlockCount) - 1)))
    let nzAcMask = cast(u32, (residualMasks >> BlockCount))
    decoder.leftMb.nzMask    = leftNz
    decoder.upMb[mbX].nzMask = upperMask
    decoder.nzDcMask         = nzDcMask
    decoder.nzAcMask         = nzAcMask
    return nzDcMask == 0 and coded == 0
}

func vp8PrepareYbr(decoder: *Vp8State, mbX, mbY: s32)
{
    if mbX == 0
    {
        for y in 1 until 17
        {
            decoder.ybr[y][7] = 0x81
        }

        var y = 18
        while y < 26
        {
            decoder.ybr[y][7]  = 0x81
            decoder.ybr[y][23] = 0x81
            y += 1
        }
    }
    else
    {
        for y in 1 until 17
        {
            decoder.ybr[y][7] = decoder.ybr[y][23]
        }

        var y = 18
        while y < 26
        {
            decoder.ybr[y][7]  = decoder.ybr[y][15]
            decoder.ybr[y][23] = decoder.ybr[y][31]
            y += 1
        }
    }

    if mbY == 0
    {
        var x = 7
        while x < 28
        {
            decoder.ybr[0][x] = 0x7F
            x += 1
        }

        x = 7
        while x < 16
        {
            decoder.ybr[17][x] = 0x7F
            x += 1
        }

        x = 23
        while x < 32
        {
            decoder.ybr[17][x] = 0x7F
            x += 1
        }
    }
    else
    {
        let column  = cast(u64, mbX)
        let yOffset = (16 * cast(u64, mbY) - 1) * cast(u64, decoder.yStride) + 16 * column
        let cOffset = (8 * cast(u64, mbY) - 1) * cast(u64, decoder.cStride) + 8 * column
        let luma    = decoder.y.toSlice()
        let cb      = decoder.cb.toSlice()
        let cr      = decoder.cr.toSlice()

        // The macroblock to the left may have used motion compensation, which
        // leaves its copy of the row above untouched.
        decoder.ybr[0][7]   = mbX ? luma[yOffset - 1] : 0x81
        decoder.ybr[17][7]  = mbX ? cb[cOffset - 1] : 0x81
        decoder.ybr[17][23] = mbX ? cr[cOffset - 1] : 0x81
        Slice.storeAt(decoder.ybr[0], 8, Slice.loadAt!{Math.Simd.U8x16}(luma, yOffset))
        Slice.storeAt(decoder.ybr[17], 8, Slice.loadAt!{u64}(cb, cOffset))
        Slice.storeAt(decoder.ybr[17], 24, Slice.loadAt!{u64}(cr, cOffset))

        for i in 4_u64
        {
            let sourceX = mbX == decoder.mbWidth - 1 ? 15_u64 : 16 + i
            decoder.ybr[0][24 + i] = luma[yOffset + sourceX]
        }
    }

    var y = 4
    while y < 16
    {
        decoder.ybr[y][24] = decoder.ybr[0][24]
        decoder.ybr[y][25] = decoder.ybr[0][25]
        decoder.ybr[y][26] = decoder.ybr[0][26]
        decoder.ybr[y][27] = decoder.ybr[0][27]
        y += 4
    }
}

func vp8ReconstructMacroblock(decoder: *Vp8Decoder, mbX, mbY: s32)
{
    #[Swag.Inline]
    func applyResidual!{CODED: bool}(decoder: *Vp8Decoder, y, x, block: s32)
    {
        let mask = 1_u32 << block
        if decoder.nzAcMask & mask
        {
            vp8InverseDct4(decoder, y, x, 16 * block)
        }
        else if CODED or (decoder.nzDcMask & mask)
        {
            vp8InverseDct4Dc(decoder, y, x, 16 * block)
        }
    }

    let coded = decoder.nzDcMask | decoder.nzAcMask
    if decoder.usePredY16
    {
        vp8PredictLarge!{16}(decoder, 1, 8, vp8TopLeftPredictor(mbX, mbY, decoder.predY16))
        var remaining = coded & 0xFFFF
        while remaining
        {
            let block = cast(s32, Math.trailingZeros(remaining))
            applyResidual!{true}(decoder, 4 * (block >> 2) + 1, 4 * (block & 3) + 8, block)
            remaining &= remaining - 1
        }
    }
    else
    {
        for j in 4
        {
            for i in 4
            {
                let y = 4 * j + 1
                let x = 4 * i + 8
                vp8Predict4(decoder, y, x, decoder.predY4[j][i])
                applyResidual!{false}(decoder, y, x, 4 * j + i)
            }
        }
    }

    let predictor = vp8TopLeftPredictor(mbX, mbY, decoder.predC8)
    for plane in 2
    {
        let x = 8 + 16 * plane
        vp8PredictLarge!{8}(decoder, 18, x, predictor)
        let first     = 16 + 4 * cast(s32, plane)
        var remaining = (coded >> first) & 0xF
        while remaining
        {
            let block = cast(s32, Math.trailingZeros(remaining))
            applyResidual!{true}(decoder, 18 + 4 * (block >> 1), cast(s32, x) + 4 * (block & 1), first + block)
            remaining &= remaining - 1
        }
    }
}

#[Swag.Inline]
func vp8ReadSegment(decoder: *Vp8Decoder)
{
    if decoder.segmentHeader.updateMap
    {
        if not decoder.firstPart.readBit(decoder.segmentHeader.probability[0])
        {
            decoder.segment = cast(s32, decoder.firstPart.readUint(decoder.segmentHeader.probability[1], 1))
        }
        else
        {
            decoder.segment = cast(s32, decoder.firstPart.readUint(decoder.segmentHeader.probability[2], 1)) + 2
        }
    }
}

#[Swag.Inline]
func vp8DecodeMacroblockResidual(decoder: *Vp8Decoder, mbX, mbY: s32, skipped: bool)->bool
{
    var skip = skipped
    if not skip
    {
        Slice.clear(decoder.coeff)
        skip = vp8ParseResiduals(decoder, mbX, mbY)
    }
    else
    {
        if decoder.usePredY16
        {
            decoder.leftMb.nzY16    = 0
            decoder.upMb[mbX].nzY16 = 0
        }

        decoder.leftMb.nzMask    = 0
        decoder.upMb[mbX].nzMask = 0
        decoder.nzDcMask         = 0
        decoder.nzAcMask         = 0
    }

    return skip
}

#[Swag.Inline]
func vp8StoreMacroblock(decoder: *Vp8State, mbX, storedRow: s32)
{
    const Stride = VP8_YBR_STRIDE
    let samples = Slice.asBytes(decoder.ybr)[Stride until 26 * Stride]
    let yStride = cast(u64, decoder.yStride)
    let yOffset = (cast(u64, storedRow) * yStride + cast(u64, mbX)) * 16
    let luma    = decoder.y.toSlice()[yOffset until yOffset + 15 * yStride + 16]
    for row in 16_u64
    {
        Slice.storeAt(luma, row * yStride, Slice.loadAt!{Math.Simd.U8x16}(samples, row * Stride + 8))
    }

    let cStride = cast(u64, decoder.cStride)
    let cOffset = (cast(u64, storedRow) * cStride + cast(u64, mbX)) * 8
    let cb      = decoder.cb.toSlice()[cOffset until cOffset + 7 * cStride + 8]
    let cr      = decoder.cr.toSlice()[cOffset until cOffset + 7 * cStride + 8]
    for row in 8_u64
    {
        Slice.storeAt(cb, row * cStride, Slice.loadAt!{u64}(samples, (row + 17) * Stride + 8))
        Slice.storeAt(cr, row * cStride, Slice.loadAt!{u64}(samples, (row + 17) * Stride + 24))
    }
}

// Reads the modes and the residual of a macroblock. Returns whether it has no residual.
func vp8ParseMacroblock(decoder: *Vp8Decoder, mbX, mbY: s32)->bool
{
    vp8ReadSegment(decoder)
    let skip = decoder.useSkipProb and decoder.firstPart.readBit(decoder.skipProb)
    decoder.usePredY16 = decoder.firstPart.readBit(145)
    if decoder.usePredY16
    {
        vp8ParsePredY16(decoder, mbX)
    }
    else
    {
        vp8ParsePredY4(decoder, mbX)
    }

    vp8ParsePredC8(decoder)
    return vp8DecodeMacroblockResidual(decoder, mbX, mbY, skip)
}

// Predicts a parsed macroblock, adds its residual, and stores it.
func vp8RenderMacroblock(decoder: *Vp8Decoder, mbX, mbY, storedRow: s32)
{
    vp8PrepareYbr(decoder, mbX, storedRow)
    vp8ReconstructMacroblock(decoder, mbX, mbY)
    vp8StoreMacroblock(decoder, mbX, storedRow)
}

// Records the strength of the delayed loop filter for a parsed macroblock.
#[Swag.Inline]
func vp8RecordFilter(decoder: *Vp8Decoder, mbX, storedRow: s32, noResidual: bool)
{
    var parameter = decoder.filterParams[decoder.segment][decoder.usePredY16 ? 0 : 1]
    parameter.inner = parameter.inner or not noResidual
    decoder.perMbFilterParams[decoder.mbWidth * storedRow + mbX] = parameter
}

// Reconstructs a macroblock row and records the strengths for its delayed loop filter.
func vp8DecodeMacroblockRow!{SAVE_SEGMENTS: bool}(decoder: *Vp8Decoder, row, storageRow: s32, segments: [..] u8 = [])
{
    decoder.leftMb = {}
    for column in decoder.mbWidth
    {
        let noResidual = vp8ParseMacroblock(decoder, column, row)
        vp8RenderMacroblock(decoder, column, row, storageRow)
        #static if SAVE_SEGMENTS
        {
            segments[column] = cast(u8, decoder.segment)
        }

        vp8RecordFilter(decoder, column, storageRow, noResidual)
    }
}
