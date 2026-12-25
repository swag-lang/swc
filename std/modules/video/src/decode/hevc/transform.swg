//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns inverse transforms and coefficient scaling.
//
#global namespace Hevc
#global internal

using Core, Core.Math

// Clause 8.6.3: the six scaling steps one quantization period cycles through.
const LevelScale: [6] u16 = [40, 45, 51, 57, 64, 72]

// Clause 7.4.3.2.1: the range a transform coefficient is kept in without the range extensions.
const Log2TransformRange = 15_u32
const CoeffMin = -32768_s32
const CoeffMax = 32767_s32

// The state one transform block needs from the coding unit that contains it.
struct TransformBlock
{
    x:             s32     // Luma position of the block, whatever the component.
    y:             s32
    size:          u32     // Block size in samples of its own component.
    log2Size:      u32
    component:     u32     // Zero luma, one blue-difference chroma, two red-difference chroma.
    isIntra:       bool
    transformSkip: bool
    bypass:        bool
    rdpcmMode:     RdpcmMode
    qp:            s32
    lastX:         u32     // Highest column holding a coefficient, for the column pass.
    lastY:         u32     // Highest row holding a coefficient, for the row pass.
}

// The bases of one inverse DCT, two at a time and interleaved, in the layout `pmaddwd` sums.
//
// Mirrored samples share the even bases and negate the odd ones, so a pair joins two bases of one
// parity, `k` and `k + 2`, and only states the first half of their samples. Pairs follow the order
// of their first basis: 0, 1, 4, 5, 8, and so on.
private const DctPairs8  = #run buildDctPairs!{8}()
private const DctPairs16 = #run buildDctPairs!{16}()
private const DctPairs32 = #run buildDctPairs!{32}()

// The first basis of every pair of even bases. The odd pairs start one above.
private const PairedBases = 0x11111111_u32

private func buildDctPairs!{Size: u32}()->[Size / 2 * Size] s16
{
    var result: #returntype
    for pair in Size / 2
    {
        let first = (pair >> 1) * 4 + (pair & 1)
        for sample in Size / 2
        {
            result[pair * Size + sample * 2]     = TransMatrix32[first * (32 / Size), sample]
            result[pair * Size + sample * 2 + 1] = TransMatrix32[(first + 2) * (32 / Size), sample]
        }
    }

    return result
}

// Returns where the pair starting at basis `first` sits among the pairs of its transform.
#[Swag.Inline]
private func dctPairIndex(first: u32)->u32 => (first >> 1) | (first & 1)

// Returns the first basis of every pair of one parity that `active` holds a member of.
#[Swag.Inline]
private func activeDctPairs(active, parity: u32)->u32 => ((active >> parity) | (active >> (parity + 2))) & PairedBases

// Reads the coefficients of two rows, two apart, as the pair their interleaved bases multiply.
#[Swag.Inline]
private func readCoefficientPair(coefficients: [*] const s16, size: u32)->u32
{
    let first  = cast(u32, cast #wrap(u16, coefficients[0]))
    let second = cast(u32, cast #wrap(u16, coefficients[2 * size]))
    return first | (second << 16)
}

// Repeats the weights two interleaved rows are multiplied by.
#[Swag.Inline]
private func basisPair(first, second: s16)->Simd.S16x8 => cast(Simd.S16x8, [first, second, first, second, first, second, first, second])

#[Swag.Inline]
private func basisPairWide(first, second: s16)->Simd.S16x16 => Simd.join(basisPair(first, second), basisPair(first, second))

#[Swag.Inline]
private func interleaveRows(first, second: Simd.U16x8)->Simd.S16x16
    => cast #bit(Simd.S16x16, Simd.join(Simd.interleaveLow(first, second), Simd.interleaveHigh(first, second)))

// Transforms one column of a block into a line of `size` samples, clause 8.6.4.2.
//
// Each half of the line comes from the sums of the even and the odd bases: added for the first
// half, subtracted for the mirrored one.
private func inverseDctColumn(line: [*] s16, coefficients: [*] const s16, bases: [*] const s16, size, activeRows: u32)
{
    const Reverse = cast(Simd.U8x16, [14_u8, 15, 12, 13, 10, 11, 8, 9, 6, 7, 4, 5, 2, 3, 0, 1])
    let half    = size / 2
    var segment = 0_u32
    while segment < half
    {
        var sums = [Simd.splatWide(64_s32), Simd.splatWide(0_s32)]
        for parity in 2_u32
        {
            var sum     = sums[parity]
            var pending = activeDctPairs(activeRows, parity)
            while pending
            {
                let first = Math.trailingZeros(pending) + parity
                pending &= pending - 1
                let pair  = Simd.splatWide(readCoefficientPair(coefficients + first * size, size))
                let basis = Simd.loadWide(bases + dctPairIndex(first) * size + segment * 2)
                sum += Simd.mulAddPairs(basis, cast #bit(Simd.S16x16, pair))
            }

            sums[parity] = sum
        }

        let mirrored = cast #bit(Simd.U8x16, Simd.packSigned((sums[0] - sums[1]) >> 7))
        Simd.store(line + segment, Simd.packSigned((sums[0] + sums[1]) >> 7))
        Simd.store(line + size - segment - 8, cast #bit(Simd.S16x8, Simd.shuffle(mirrored, Reverse)))
        segment += 8
    }
}

// Predictions and final samples are at most 4095. A residual outside signed
// 16 bits already clips to an endpoint after adding any valid prediction.
#[Swag.Inline]
private func addPackedResidual(prediction: Simd.U16x8, residual, zeros, maxima: Simd.S16x8)->Simd.U16x8
{
    let values = Simd.addSaturating(cast #bit(Simd.S16x8, prediction), residual)
    return cast #bit(Simd.U16x8, Math.clamp(values, zeros, maxima))
}

// Four predicted samples and their signed residuals fit in one clipped vector.
#[Swag.Inline]
private func addResidual4(prediction: [*] const u16, residual: [*] const s32, destination: [*] u16, zeros, maxima: Simd.S16x8)
{
    let pixels = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, prediction)[0]))
    let values = Simd.load(residual)
    let packed = addPackedResidual(pixels, Simd.packSigned(values, values), zeros, maxima)
    cast([*] u64, destination)[0] = cast #bit(Simd.U64x2, packed)[0]
}

// Transform blocks are at least 4x4, so the coefficient count is a multiple
// of eight and each packed load stays inside the block.
#[Swag.NoInline]
private func bypassResidual(coefficients: [*] const s16, residual: [*] s32, count: u32)
{
    var index = 0_u32
    while index < count
    {
        let values = Simd.load(coefficients + index)
        Simd.store(residual + index, Simd.widenLow(values))
        Simd.store(residual + index + 4, Simd.widenHigh(values))
        index += 8
    }
}

#[Swag.NoInline]
private func skippedResidual(coefficients: [*] const s16, residual: [*] s32, count: u32, tsShift, bdShift: s32)
{
    let rounding = Simd.splat(1_s32 << (bdShift - 1))
    var index    = 0_u32
    while index < count
    {
        let values = Simd.load(coefficients + index)
        let low    = ((Simd.widenLow(values) << tsShift) + rounding) >> bdShift
        let high   = ((Simd.widenHigh(values) << tsShift) + rounding) >> bdShift
        Simd.store(residual + index, low)
        Simd.store(residual + index + 4, high)
        index += 8
    }
}

// Recovers the horizontal or vertical residual prefix sums of clause 8.6.5.
#[Swag.NoInline]
func restoreRdpcm(residual: [*] s32, size: u32, mode: RdpcmMode)
{
    if mode == .Horizontal
    {
        for y in size
        {
            let row = residual + y * size
            for x in 1_u32 until size
            {
                row[x] += row[x - 1]
            }
        }

        return
    }

    for y in 1_u32 until size
    {
        let row      = residual + y * size
        let previous = row - size
        for x in size
        {
            row[x] += previous[x]
        }
    }
}

// A large level under a high quantizer pushes the scaled value past 32 bits before the 16-bit clamp.
#[Swag.Inline]
private func scaleCoefficient(level, factor: s32, shift: u32, rounding, bdShift: s32)->s16
{
    let scaled = (((cast(s64, level) * factor) << shift) + rounding) >> bdShift
    return cast(s16, Math.clamp(scaled, cast(s64, CoeffMin), cast(s64, CoeffMax)))
}

impl Decoder
{
    // Starts a quantization group and predicts its quantization parameter, clause 8.6.1.
    //
    // The prediction is the average of the parameters to the left and above the group, each of
    // which falls back to the last parameter decoded when it is not inside the same coding tree
    // block.
    mtd beginQuantizationGroup(x0, y0: s32)
    {
        let sps = unwrap .activeSps

        var left = .qpYPrev
        if x0 > 0 and (x0 & cast(s32, (sps.ctbSize - 1))) != 0 and .isAvailable(x0, y0, x0 - 1, y0)
        {
            left = cast(s32, .qpY[.blockIndex(x0 - 1, y0)])
        }

        var above = .qpYPrev
        if y0 > 0 and (y0 & cast(s32, (sps.ctbSize - 1))) != 0 and .isAvailable(x0, y0, x0, y0 - 1)
        {
            above = cast(s32, .qpY[.blockIndex(x0, y0 - 1)])
        }

        .qpYPred = (left + above + 1) >> 1
        .refreshQp()
    }

    // Recomputes the quantization parameter of the current unit, equation 8-283.
    mtd refreshQp()
    {
        let sps   = unwrap .activeSps
        let range = 52 + sps.qpBdOffsetY
        .currentQp = ((.qpYPred + .cuQpDeltaVal + 52 + 2 * sps.qpBdOffsetY) % range) - sps.qpBdOffsetY
    }

    // Returns the chroma quantization parameter of one component, clause 8.6.1.
    mtd const chromaQp(component: u32)->s32
    {
        let sps    = unwrap .activeSps
        let pps    = unwrap .activePps
        let header = ref .header
        let offset = component == 1 ? pps.cbQpOffset + header.cbQpOffset : pps.crQpOffset + header.crQpOffset

        let index = Math.clamp(.currentQp + offset + .cuChromaQpOffset[component - 1], -sps.qpBdOffsetC, 57)
        if sps.chromaFormatIdc >= 2
        {
            return Math.min(index, 51)
        }

        if index < 30
        {
            return index
        }

        if index > 43
        {
            return index - 6
        }

        return cast(s32, ChromaQpMapping[index - 30])
    }

    // Adds the residual of one transform block to samples already in the picture, clause 8.6.6.
    mtd addResidualInPlace(block: *const TransformBlock)
    {
        let sps      = unwrap .activeSps
        let frame    = unwrap .current
        let bitDepth = block.component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))
        let size     = block.size

        var destination: [*] u16
        var stride:      u64
        if not block.component
        {
            destination = frame.lumaAtMutable(block.x, block.y)
            stride      = frame.strideLuma
        }
        else
        {
            destination = frame.chromaAtMutable(block.component - 1, block.x / cast(s32, sps.subWidthC), block.y / cast(s32, sps.subHeightC))
            stride      = frame.strideChroma
        }

        if bitDepth > 12
        {
            addDeepResidual(destination, stride, destination, stride, ref .residual[0], size, maximum)
            return
        }

        let zeros  = Simd.splat(0_s16)
        let maxima = Simd.splat(cast(s16, maximum))

        if size == 4
        {
            for row in 4_u32
            {
                let out = destination + cast(u64, row) * stride
                addResidual4(out, ref .residual[row * 4], out, zeros, maxima)
            }

            return
        }

        for row in size
        {
            let out    = destination + cast(u64, row) * stride
            let base   = row * size
            var column = 0_u32
            while column + 8 <= size
            {
                let pixels = Simd.load(out + column)
                let low    = Simd.load(ref .residual[base + column])
                let high   = Simd.load(ref .residual[base + column + 4])
                Simd.store(out + column, addPackedResidual(pixels, Simd.packSigned(low, high), zeros, maxima))
                column += 8
            }

            while column < size
            {
                out[column] = cast(u16, Math.clamp(cast(s32, out[column]) + .residual[base + column], 0, maximum))
                column      += 1
            }
        }
    }

    // Returns one reconstructed sample of the picture being decoded, in its own component's grid.
    #[Swag.Inline]
    mtd const reconstructedSample(component: u32, x, y: s32)->u16
    {
        let frame = unwrap .current
        if not component
        {
            return frame.lumaAt(x, y)![0]
        }

        return frame.chromaAtMutable(component - 1, x, y)[0]
    }

    // Turns the parsed coefficients of one transform block into residual samples, clause 8.6.2.
    //
    // The coefficients are scaled in place and the result is left in `.residual`, in raster order.
    mtd reconstructResidual(block: *const TransformBlock)
    {
        let sps      = unwrap .activeSps
        let size     = block.size
        let bitDepth = block.component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma

        if sps.wideResiduals
        {
            .reconstructWideResidual(block)
            return
        }

        let isRotated = size == 4 and block.isIntra and sps.transformSkipRotation
        if block.bypass
        {
            if isRotated
            {
                .rotateCoefficients()
            }

            bypassResidual(ref .coefficients[0], ref .residual[0], size * size)
            if block.rdpcmMode != .None
            {
                restoreRdpcm(ref .residual[0], size, block.rdpcmMode)
            }

            return
        }

        .scaleCoefficients(block, bitDepth)

        let bdShift = Math.max(20 - cast(s32, bitDepth), 0)
        if block.transformSkip
        {
            // A skipped transform only rescales, clause 8-298.
            if isRotated
            {
                .rotateCoefficients()
            }

            let tsShift = 5 + cast(s32, block.log2Size)
            skippedResidual(ref .coefficients[0], ref .residual[0], size * size, tsShift, bdShift)
            if block.rdpcmMode != .None
            {
                restoreRdpcm(ref .residual[0], size, block.rdpcmMode)
            }

            return
        }

        // The intra 4x4 luma block is the only one that uses the sine transform, clause 8.6.4.1.
        if block.isIntra and size == 4 and block.component == 0
        {
            .inverseDst4(bdShift)
            return
        }

        .inverseTransform(size, block.lastX, block.lastY, bdShift)
    }

    // Turns a 4x4 block without a transform by half a turn, clause 8.6.2. Its largest residuals, far
    // from the reference samples, are coded where the scan expects large values.
    private mtd rotateCoefficients()
    {
        for index in 8_u32
        {
            let value = .coefficients[index]
            .coefficients[index]      = .coefficients[15 - index]
            .coefficients[15 - index] = value
        }
    }

    // Scales the parsed coefficients into the coefficient array, clause 8.6.3.
    private mtd scaleCoefficients(block: *const TransformBlock, bitDepth: u32)
    {
        let sps      = unwrap .activeSps
        let pps      = unwrap .activePps
        let size     = block.size
        let bdShift  = cast(s32, (bitDepth + block.log2Size + 10 - Log2TransformRange))
        let rounding = 1_s32 << (bdShift - 1)
        let scale    = cast(s32, LevelScale[block.qp % 6])
        let shift    = cast(u32, (block.qp / 6))

        // A flat matrix is the common case, and it collapses the whole derivation to one multiply.
        let flat = not sps.scalingListEnabled or (block.transformSkip and size > 4)
        if flat
        {
            let factor     = scale * 16
            var columnMask = .coefficientColumns
            while columnMask
            {
                let x = Math.trailingZeros(columnMask)
                columnMask &= columnMask - 1
                var rowMask = .coefficientRows[x]
                while rowMask
                {
                    let y = Math.trailingZeros(rowMask)
                    rowMask &= rowMask - 1
                    let index = y * size + x
                    let level = cast(s32, .coefficients[index])
                    .coefficients[index] = scaleCoefficient(level, factor, shift, rounding, bdShift)
                }
            }

            return
        }

        let sizeId     = block.log2Size - 2
        let matrixId   = (block.isIntra ? 0_u32 : 3_u32) + block.component
        var columnMask = .coefficientColumns
        while columnMask
        {
            let x = Math.trailingZeros(columnMask)
            columnMask &= columnMask - 1
            var rowMask = .coefficientRows[x]
            while rowMask
            {
                let y = Math.trailingZeros(rowMask)
                rowMask &= rowMask - 1
                let index  = y * size + x
                let level  = cast(s32, .coefficients[index])
                let factor = scale * cast(s32, .scalingFactor(ref pps.scalingLists, sizeId, matrixId, x, y, size))
                .coefficients[index] = scaleCoefficient(level, factor, shift, rounding, bdShift)
            }
        }
    }

    // Expands one entry of a quantization matrix to the sample grid, equations 7-44 to 7-49.
    mtd const scalingFactor(lists: *const ScalingLists, sizeId, matrixId, x, y, _: u32)->u32
    {
        if not sizeId
        {
            return cast(u32, lists.lists[0, matrixId, DiagScan4x4Index[y * 4 + x]])
        }

        // Above 8x8 the stored matrix is 8x8 and every entry covers a square of samples.
        let shift = sizeId - 1
        let inner = (y >> shift) * 8 + (x >> shift)
        if sizeId > 1 and not x and not y
        {
            return cast(u32, lists.dc[sizeId - 2, matrixId])
        }

        return cast(u32, lists.lists[sizeId, matrixId, DiagScan8x8Index[inner]])
    }

    // Applies the two-dimensional inverse transform of clause 8.6.4 to the scaled coefficients.
    private mtd inverseTransform(size, lastX, lastY: u32, bdShift: s32)
    {
        // Quantized video leaves a large share of transform blocks with a DC coefficient only.
        // The first DCT basis is constant, so both matrix passes collapse to one value.
        if not lastX and not lastY
        {
            let first    = Math.clamp((64 * cast(s32, .coefficients[0]) + 64) >> 7, CoeffMin, CoeffMax)
            let rounding = 1_s32 << (bdShift - 1)
            let value    = (64 * first + rounding) >> bdShift
            let values   = Simd.splat(value)
            var index    = 0_u32
            let count    = size * size
            while index < count
            {
                Simd.store(ref .residual[index], values)
                index += 4
            }

            return
        }

        // The four-point DCT is frequent at residual boundaries. Its even/odd factorization
        // produces exactly the same integer sums as the matrix form with twelve multiplies per
        // pass instead of sixty-four.
        if size == 4
        {
            .inverseDct4(bdShift)
            return
        }

        if size == 8
        {
            .inverseDct8(bdShift)
            return
        }

        .inverseDctWide(size, bdShift)
    }

    // Transforms a block of sixteen or thirty-two samples a side.
    //
    // Only significant coefficients contribute to the first pass, and only their columns contribute
    // to the second. Quantized large blocks are sparse even when one high-frequency coefficient
    // makes their rectangular extent cover most of the transform.
    //
    // The first pass leaves the lines of two columns interleaved, the way the bases they multiply
    // are, so the second pass reads each pair of values with one broadcast.
    private mtd inverseDctWide(size: u32, bdShift: s32)
    {
        const Reverse = cast(Simd.U32x8, [7_u32, 6, 5, 4, 3, 2, 1, 0])
        let bases = cast([*] const s16, size == 16 ? ref DctPairs16[0] : ref DctPairs32[0])
        let pairs = cast([*] u32, ref .transformIntermediate[0])
        var pairOffsets: [16] u32
        var count, evenCount = 0_u32
        for parity in 2_u32
        {
            evenCount = count
            var pending = activeDctPairs(.coefficientColumns, parity)
            while pending
            {
                let first = Math.trailingZeros(pending) + parity
                pending &= pending - 1

                var lines: [2, 32] s16
                for member in 2_u32 where .coefficientColumns & (1_u32 << (first + 2 * member))
                {
                    let column = first + 2 * member
                    inverseDctColumn(ref lines[member, 0], ref .coefficients[column], bases, size, .coefficientRows[column])
                }

                var sample = 0_u32
                while sample < size
                {
                    let one = cast #bit(Simd.U16x8, Simd.load(ref lines[0, sample]))
                    let two = cast #bit(Simd.U16x8, Simd.load(ref lines[1, sample]))
                    let out = pairs + count * size + sample
                    Simd.store(out, cast #bit(Simd.U32x4, Simd.interleaveLow(one, two)))
                    Simd.store(out + 4, cast #bit(Simd.U32x4, Simd.interleaveHigh(one, two)))
                    sample += 8
                }

                pairOffsets[count] = dctPairIndex(first) * size
                count += 1
            }
        }

        let rounding = Simd.splatWide(1_s32 << (bdShift - 1))
        let half     = size / 2
        for y in size
        {
            let out     = cast([*] s32, ref .residual[y * size])
            var segment = 0_u32
            while segment < half
            {
                var even = rounding
                for index in evenCount
                {
                    let pair = cast #bit(Simd.S16x16, Simd.splatWide(pairs[index * size + y]))
                    even += Simd.mulAddPairs(Simd.loadWide(bases + pairOffsets[index] + segment * 2), pair)
                }

                var odd = Simd.splatWide(0_s32)
                for index in evenCount until count
                {
                    let pair = cast #bit(Simd.S16x16, Simd.splatWide(pairs[index * size + y]))
                    odd += Simd.mulAddPairs(Simd.loadWide(bases + pairOffsets[index] + segment * 2), pair)
                }

                Simd.store(out + segment, (even + odd) >> cast(u32, bdShift))
                Simd.store(out + size - segment - 8, Simd.permute((even - odd) >> cast(u32, bdShift), Reverse))
                segment += 8
            }
        }
    }

    // Applies the four-point inverse DST in both directions. Each vector carries the four
    // independent columns or rows of one pass. Residual coding already clears uncoded entries.
    private mtd inverseDst4(bdShift: s32)
    {
        var rows: [4] Simd.U32x4
        for row in 4_u32
        {
            rows[row] = cast #bit(Simd.U32x4, Simd.widenLow(Simd.load(ref .coefficients[row * 4])))
        }

        inverseDst4Pass(ref rows)
        let minima = Simd.splat(CoeffMin)
        let maxima = Simd.splat(CoeffMax)
        for row in 4_u32
        {
            let values = (cast #bit(Simd.S32x4, rows[row]) + 64) >> 7
            rows[row] = cast #bit(Simd.U32x4, Math.clamp(values, minima, maxima))
        }

        Simd.transpose4x4(ref rows)
        inverseDst4Pass(ref rows)
        Simd.transpose4x4(ref rows)
        let rounding = 1_s32 << (bdShift - 1)
        for row in 4_u32
        {
            let values = (cast #bit(Simd.S32x4, rows[row]) + rounding) >> cast(u32, bdShift)
            Simd.store(ref .residual[row * 4], values)
        }
    }

    // Factors the matrix of equation 8-316 into the sums shared by the four outputs.
    #[Swag.Inline]
    private func inverseDst4Pass(rows: *[4] Simd.U32x4)
    {
        let a      = cast #bit(Simd.S32x4, (deref rows)[0])
        let b      = cast #bit(Simd.S32x4, (deref rows)[1])
        let c      = cast #bit(Simd.S32x4, (deref rows)[2])
        let d      = cast #bit(Simd.S32x4, (deref rows)[3])
        let ac     = a + c
        let cd     = c + d
        let ad     = a - d
        let scaled = b * 74
        (deref rows)[0] = cast #bit(Simd.U32x4, ac * 29 + cd * 55 + scaled)
        (deref rows)[1] = cast #bit(Simd.U32x4, ad * 55 - cd * 29 + scaled)
        (deref rows)[2] = cast #bit(Simd.U32x4, (a - c + d) * 74)
        (deref rows)[3] = cast #bit(Simd.U32x4, ac * 55 + ad * 29 - scaled)
    }

    // Applies both passes of the HEVC four-point inverse DCT.
    //
    // The block is held as two vectors of two rows each, so one interleave pairs the rows of each
    // parity.
    private mtd inverseDct4(bdShift: s32)
    {
        var rows: [4] Simd.U32x4
        inverseDct4Pass(ref rows, Simd.load(ref .coefficients[0]), Simd.load(ref .coefficients[8]), 7)
        let top    = cast #bit(Simd.U16x8, Simd.packSigned(cast #bit(Simd.S32x4, rows[0]), cast #bit(Simd.S32x4, rows[1])))
        let bottom = cast #bit(Simd.U16x8, Simd.packSigned(cast #bit(Simd.S32x4, rows[2]), cast #bit(Simd.S32x4, rows[3])))
        let even   = Simd.interleaveLow(top, bottom)
        let odd    = Simd.interleaveHigh(top, bottom)
        let left   = cast #bit(Simd.S16x8, Simd.interleaveLow(even, odd))
        let right  = cast #bit(Simd.S16x8, Simd.interleaveHigh(even, odd))
        inverseDct4Pass(ref rows, left, right, cast(u32, bdShift))
        Simd.transpose4x4(ref rows)
        for row in 4_u32
        {
            Simd.store(ref .residual[row * 4], cast #bit(Simd.S32x4, rows[row]))
        }
    }

    #[Swag.Inline]
    private func inverseDct4Pass(rows: *[4] Simd.U32x4, top, bottom: Simd.S16x8, shift: u32)
    {
        let rounding = Simd.splat(1_s32 << (shift - 1))
        let evenRows = cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, top), cast #bit(Simd.U16x8, bottom)))
        let oddRows  = cast #bit(Simd.S16x8, Simd.interleaveHigh(cast #bit(Simd.U16x8, top), cast #bit(Simd.U16x8, bottom)))
        let e0       = Simd.mulAddPairs(evenRows, basisPair(64, 64)) + rounding
        let e1       = Simd.mulAddPairs(evenRows, basisPair(64, -64)) + rounding
        let o0       = Simd.mulAddPairs(oddRows, basisPair(83, 36))
        let o1       = Simd.mulAddPairs(oddRows, basisPair(36, -83))
        (deref rows)[0] = cast #bit(Simd.U32x4, ((e0 + o0) >> shift))
        (deref rows)[1] = cast #bit(Simd.U32x4, ((e1 + o1) >> shift))
        (deref rows)[2] = cast #bit(Simd.U32x4, ((e1 - o1) >> shift))
        (deref rows)[3] = cast #bit(Simd.U32x4, ((e0 - o0) >> shift))
    }

    // Applies both passes of the eight-point inverse DCT to all eight columns at once.
    //
    // The second pass saturates to sixteen bits as well. Only a twelve-bit stream can exceed them,
    // and adding the prediction saturates the same way.
    private mtd inverseDct8(bdShift: s32)
    {
        var rows: [8] Simd.U16x8
        for row in 8_u32
        {
            rows[row] = cast #bit(Simd.U16x8, Simd.load(ref .coefficients[row * 8]))
        }

        inverseDct8Pass(ref rows, 7)
        Simd.transpose8x8(ref rows)
        inverseDct8Pass(ref rows, cast(u32, bdShift))
        Simd.transpose8x8(ref rows)
        for row in 8_u32
        {
            Simd.store(ref .residual[row * 8], Simd.widen(cast #bit(Simd.S16x8, rows[row])))
        }
    }

    #[Swag.Inline]
    private func inverseDct8Pass(rows: *[8] Simd.U16x8, shift: u32)
    {
        let rows04 = interleaveRows((deref rows)[0], (deref rows)[4])
        let rows26 = interleaveRows((deref rows)[2], (deref rows)[6])
        let rows13 = interleaveRows((deref rows)[1], (deref rows)[3])
        let rows57 = interleaveRows((deref rows)[5], (deref rows)[7])

        let rounding = Simd.splatWide(1_s32 << (shift - 1))
        let ee0      = Simd.mulAddPairs(rows04, basisPairWide(64, 64)) + rounding
        let ee1      = Simd.mulAddPairs(rows04, basisPairWide(64, -64)) + rounding
        let eo0      = Simd.mulAddPairs(rows26, basisPairWide(83, 36))
        let eo1      = Simd.mulAddPairs(rows26, basisPairWide(36, -83))
        let e0       = ee0 + eo0
        let e1       = ee1 + eo1
        let e2       = ee1 - eo1
        let e3       = ee0 - eo0
        let o0       = Simd.mulAddPairs(rows13, basisPairWide(89, 75)) + Simd.mulAddPairs(rows57, basisPairWide(50, 18))
        let o1       = Simd.mulAddPairs(rows13, basisPairWide(75, -18)) + Simd.mulAddPairs(rows57, basisPairWide(-89, -50))
        let o2       = Simd.mulAddPairs(rows13, basisPairWide(50, -89)) + Simd.mulAddPairs(rows57, basisPairWide(18, 75))
        let o3       = Simd.mulAddPairs(rows13, basisPairWide(18, -50)) + Simd.mulAddPairs(rows57, basisPairWide(75, -89))

        (deref rows)[0] = cast #bit(Simd.U16x8, Simd.packSigned((e0 + o0) >> shift))
        (deref rows)[1] = cast #bit(Simd.U16x8, Simd.packSigned((e1 + o1) >> shift))
        (deref rows)[2] = cast #bit(Simd.U16x8, Simd.packSigned((e2 + o2) >> shift))
        (deref rows)[3] = cast #bit(Simd.U16x8, Simd.packSigned((e3 + o3) >> shift))
        (deref rows)[4] = cast #bit(Simd.U16x8, Simd.packSigned((e3 - o3) >> shift))
        (deref rows)[5] = cast #bit(Simd.U16x8, Simd.packSigned((e2 - o2) >> shift))
        (deref rows)[6] = cast #bit(Simd.U16x8, Simd.packSigned((e1 - o1) >> shift))
        (deref rows)[7] = cast #bit(Simd.U16x8, Simd.packSigned((e0 - o0) >> shift))
    }

    // Adds the residual of one transform block to the reconstructed picture, clause 8.6.6.
    mtd addResidual(block: *const TransformBlock, hasResidual: bool)
    {
        let sps      = unwrap .activeSps
        let frame    = unwrap .current
        let bitDepth = block.component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))
        let size     = block.size

        var destination: [*] u16
        var stride:      u64
        if not block.component
        {
            destination = frame.lumaAtMutable(block.x, block.y)
            stride      = frame.strideLuma
        }
        else
        {
            destination = frame.chromaAtMutable(block.component - 1, block.x / cast(s32, sps.subWidthC), block.y / cast(s32, sps.subHeightC))
            stride      = frame.strideChroma
        }

        if not hasResidual
        {
            for row in size
            {
                let out = destination + cast(u64, row) * stride
                Memory.copy(out, ref .predSamples[row * size], cast(u64, size) * #sizeof(u16))
            }

            return
        }

        if bitDepth > 12
        {
            addDeepResidual(destination, stride, ref .predSamples[0], cast(u64, size), ref .residual[0], size, maximum)
            return
        }

        let zeros  = Simd.splat(0_s16)
        let maxima = Simd.splat(cast(s16, maximum))
        if size == 4
        {
            for row in 4_u32
            {
                let out = destination + cast(u64, row) * stride
                addResidual4(ref .predSamples[row * 4], ref .residual[row * 4], out, zeros, maxima)
            }

            return
        }

        for row in size
        {
            let out    = destination + cast(u64, row) * stride
            let base   = row * size
            var column = 0_u32
            while column + 8 <= size
            {
                let prediction = Simd.load(ref .predSamples[base + column])
                let low        = Simd.load(ref .residual[base + column])
                let high       = Simd.load(ref .residual[base + column + 4])
                Simd.store(out + column, addPackedResidual(prediction, Simd.packSigned(low, high), zeros, maxima))
                column += 8
            }

            while column < size
            {
                let value = cast(s32, .predSamples[base + column]) + .residual[base + column]
                out[column] = cast(u16, Math.clamp(value, 0, maximum))
                column      += 1
            }
        }
    }
}
