//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr pictures with 4:2:0, 4:2:2, or 4:4:4 sampling and matching depths from 8 to 10, I/P/B slices, tiles, wavefront parallel processing, dependent slice segments, sample adaptive offset, and in-loop deblocking.
//! Not supported: GBR 4:4:4, bit depths above 10, pulse code modulation blocks, separate colour planes, additional range-extension tools, and multilayer, 3D, and screen content extensions.
//! Role: This file owns the luma and chroma sample interpolation filters.
//
#global namespace Hevc
#global internal

using Core, Core.Math

// A two-dimensional luma filter can reach 33271 before final clipping. Center the twelve-bit
// predictor after the vertical filter, where its range is then [-25085, 25079].
private const LumaPredictionBias12 = 8192_s32

const LumaPairWeights: [4, 4] Simd.S16x8 = [[cast(Simd.S16x8, [0_s16, 0, 0, 0, 0, 0, 0, 0]), cast(Simd.S16x8, [0_s16, 64, 0, 64, 0, 64, 0, 64]), cast(Simd.S16x8, [0_s16, 0, 0, 0, 0, 0, 0, 0]), cast(Simd.S16x8, [0_s16, 0, 0, 0, 0, 0, 0, 0])], [cast(Simd.S16x8, [-1_s16, 4, -1, 4, -1, 4, -1, 4]), cast(Simd.S16x8, [-10_s16, 58, -10, 58, -10, 58, -10, 58]), cast(Simd.S16x8, [17_s16, -5, 17, -5, 17, -5, 17, -5]), cast(Simd.S16x8, [1_s16, 0, 1, 0, 1, 0, 1, 0])], [cast(Simd.S16x8, [-1_s16, 4, -1, 4, -1, 4, -1, 4]), cast(Simd.S16x8, [-11_s16, 40, -11, 40, -11, 40, -11, 40]), cast(Simd.S16x8, [40_s16, -11, 40, -11, 40, -11, 40, -11]), cast(Simd.S16x8, [4_s16, -1, 4, -1, 4, -1, 4, -1])], [cast(Simd.S16x8, [0_s16, 1, 0, 1, 0, 1, 0, 1]), cast(Simd.S16x8, [-5_s16, 17, -5, 17, -5, 17, -5, 17]), cast(Simd.S16x8, [58_s16, -10, 58, -10, 58, -10, 58, -10]), cast(Simd.S16x8, [4_s16, -1, 4, -1, 4, -1, 4, -1])]]

const ChromaPairWeights: [8, 2] Simd.S16x8 = [[cast(Simd.S16x8, [0_s16, 64, 0, 64, 0, 64, 0, 64]), cast(Simd.S16x8, [0_s16, 0, 0, 0, 0, 0, 0, 0])], [cast(Simd.S16x8, [-2_s16, 58, -2, 58, -2, 58, -2, 58]), cast(Simd.S16x8, [10_s16, -2, 10, -2, 10, -2, 10, -2])], [cast(Simd.S16x8, [-4_s16, 54, -4, 54, -4, 54, -4, 54]), cast(Simd.S16x8, [16_s16, -2, 16, -2, 16, -2, 16, -2])], [cast(Simd.S16x8, [-6_s16, 46, -6, 46, -6, 46, -6, 46]), cast(Simd.S16x8, [28_s16, -4, 28, -4, 28, -4, 28, -4])], [cast(Simd.S16x8, [-4_s16, 36, -4, 36, -4, 36, -4, 36]), cast(Simd.S16x8, [36_s16, -4, 36, -4, 36, -4, 36, -4])], [cast(Simd.S16x8, [-4_s16, 28, -4, 28, -4, 28, -4, 28]), cast(Simd.S16x8, [46_s16, -6, 46, -6, 46, -6, 46, -6])], [cast(Simd.S16x8, [-2_s16, 16, -2, 16, -2, 16, -2, 16]), cast(Simd.S16x8, [54_s16, -4, 54, -4, 54, -4, 54, -4])], [cast(Simd.S16x8, [-2_s16, 10, -2, 10, -2, 10, -2, 10]), cast(Simd.S16x8, [58_s16, -2, 58, -2, 58, -2, 58, -2])]]

// The taps of one filter, in the pair layout `pmaddwd` sums, read once for a whole block.
//
// The fraction a block is filtered at does not change inside it, and reading the table in the
// loop costs an address computation per pair per group of samples plus the register that holds
// it - which is a register the accumulators then spill to the frame to make room for.
struct LumaTaps
{
    pair0, pair1, pair2, pair3: Simd.S16x8
}

struct ChromaTaps
{
    pair0, pair1: Simd.S16x8
}

#[Swag.Inline]
private func lumaTaps(fraction: u32)->LumaTaps => LumaTaps{LumaPairWeights[fraction, 0], LumaPairWeights[fraction, 1], LumaPairWeights[fraction, 2], LumaPairWeights[fraction, 3]}

#[Swag.Inline]
private func chromaTaps(fraction: u32)->ChromaTaps => ChromaTaps{ChromaPairWeights[fraction, 0], ChromaPairWeights[fraction, 1]}

#[Swag.Inline]
private func storeLow4(destination: [*] s16, value: Simd.S16x8)
{
    cast([*] u64, destination)[0] = cast #bit(Simd.U64x2, value)[0]
}

#[Swag.Inline]
private func storeLow4(destination: [*] u16, value: Simd.U16x8)
{
    cast([*] u64, destination)[0] = cast #bit(Simd.U64x2, value)[0]
}

// At the supported bit depths, the sample range ends below 32768 even before the
// final shift. Saturating the intermediate sum only affects values that clip anyway.
#[Swag.Inline]
private func roundPrediction(samples, rounding, maxima: Simd.S16x8, shift: u32)->Simd.U16x8
{
    let rounded = Simd.addSaturating(samples, rounding) >> shift
    return cast #bit(Simd.U16x8, Math.max(Math.min(rounded, maxima), Simd.splat(0_s16)))
}

#[Swag.Inline]
private func filterLumaUnsigned4(source: [*] const u16, stride: u64, taps: LumaTaps, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source), Simd.load(source + stride))), taps.pair0)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source + 2 * stride), Simd.load(source + 3 * stride))), taps.pair1)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source + 4 * stride), Simd.load(source + 5 * stride))), taps.pair2)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source + 6 * stride), Simd.load(source + 7 * stride))), taps.pair3)
    return Simd.packSigned(sum >> shift, sum >> shift)
}

#[Swag.Inline]
private func filterLumaSigned4!{Bias: s32}(source: [*] const s16, stride: u64, taps: LumaTaps, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source)), cast #bit(Simd.U16x8, Simd.load(source + stride)))), taps.pair0)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source + 2 * stride)), cast #bit(Simd.U16x8, Simd.load(source + 3 * stride)))), taps.pair1)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source + 4 * stride)), cast #bit(Simd.U16x8, Simd.load(source + 5 * stride)))), taps.pair2)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source + 6 * stride)), cast #bit(Simd.U16x8, Simd.load(source + 7 * stride)))), taps.pair3)
    let filtered = (sum >> shift) - Simd.splat(Bias)
    return Simd.packSigned(filtered, filtered)
}

#[Swag.Inline]
private func filterChromaUnsigned4(source: [*] const u16, stride: u64, taps: ChromaTaps, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source), Simd.load(source + stride))), taps.pair0)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(Simd.load(source + 2 * stride), Simd.load(source + 3 * stride))), taps.pair1)
    return Simd.packSigned(sum >> shift, sum >> shift)
}

#[Swag.Inline]
private func filterChromaSigned4(source: [*] const s16, stride: u64, taps: ChromaTaps, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source)), cast #bit(Simd.U16x8, Simd.load(source + stride)))), taps.pair0)
    sum += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.load(source + 2 * stride)), cast #bit(Simd.U16x8, Simd.load(source + 3 * stride)))), taps.pair1)
    return Simd.packSigned(sum >> shift, sum >> shift)
}

#[Swag.Inline]
private func filterLumaUnsigned8(source: [*] const u16, stride: u64, taps: LumaTaps, shift: u32)->Simd.S16x8
{
    var first0  = Simd.load(source)
    var second0 = Simd.load(source + stride)
    var low     = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first0, second0)), taps.pair0)
    var high    = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first0, second0)), taps.pair0)
    var first1  = Simd.load(source + 2 * stride)
    var second1 = Simd.load(source + 3 * stride)
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first1, second1)), taps.pair1)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first1, second1)), taps.pair1)
    var first2  = Simd.load(source + 4 * stride)
    var second2 = Simd.load(source + 5 * stride)
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first2, second2)), taps.pair2)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first2, second2)), taps.pair2)
    var first3  = Simd.load(source + 6 * stride)
    var second3 = Simd.load(source + 7 * stride)
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first3, second3)), taps.pair3)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first3, second3)), taps.pair3)
    return Simd.packSigned(low >> shift, high >> shift)
}

#[Swag.Inline]
private func filterLumaSigned8(source: [*] const s16, stride: u64, taps: LumaTaps, shift: u32)->Simd.S16x8
{
    var first0  = cast #bit(Simd.U16x8, Simd.load(source))
    var second0 = cast #bit(Simd.U16x8, Simd.load(source + stride))
    var low     = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first0, second0)), taps.pair0)
    var high    = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first0, second0)), taps.pair0)
    var first1  = cast #bit(Simd.U16x8, Simd.load(source + 2 * stride))
    var second1 = cast #bit(Simd.U16x8, Simd.load(source + 3 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first1, second1)), taps.pair1)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first1, second1)), taps.pair1)
    var first2  = cast #bit(Simd.U16x8, Simd.load(source + 4 * stride))
    var second2 = cast #bit(Simd.U16x8, Simd.load(source + 5 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first2, second2)), taps.pair2)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first2, second2)), taps.pair2)
    var first3  = cast #bit(Simd.U16x8, Simd.load(source + 6 * stride))
    var second3 = cast #bit(Simd.U16x8, Simd.load(source + 7 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first3, second3)), taps.pair3)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first3, second3)), taps.pair3)
    return Simd.packSigned(low >> shift, high >> shift)
}

// Horizontal tap pairs are adjacent in memory. Compute even and odd outputs separately so
// the filter only interleaves the sums, after multiplying the samples by their weights.
#[Swag.Inline]
private func interleaveHorizontal8(even, odd: Simd.S32x4, shift: u32)->Simd.S16x8
{
    let a    = cast #bit(Simd.U32x4, even)
    let b    = cast #bit(Simd.U32x4, odd)
    let low  = cast #bit(Simd.S32x4, Simd.interleaveLow(a, b))
    let high = cast #bit(Simd.S32x4, Simd.interleaveHigh(a, b))
    return Simd.packSigned(low >> shift, high >> shift)
}

#[Swag.Inline]
private func filterLumaHorizontal8(source: [*] const u16, pair0, pair1, pair2, pair3: Simd.S16x8, shift: u32)->Simd.S16x8
{
    let samples = cast([*] const s16, source)
    var even    = Simd.mulAddPairs(Simd.load(samples), pair0)
    var odd     = Simd.mulAddPairs(Simd.load(samples + 1), pair0)
    even += Simd.mulAddPairs(Simd.load(samples + 2), pair1)
    odd  += Simd.mulAddPairs(Simd.load(samples + 3), pair1)
    even += Simd.mulAddPairs(Simd.load(samples + 4), pair2)
    odd  += Simd.mulAddPairs(Simd.load(samples + 5), pair2)
    even += Simd.mulAddPairs(Simd.load(samples + 6), pair3)
    odd  += Simd.mulAddPairs(Simd.load(samples + 7), pair3)
    return interleaveHorizontal8(even, odd, shift)
}

#[Swag.Inline]
private func filterChromaHorizontal8(source: [*] const u16, taps: ChromaTaps, shift: u32)->Simd.S16x8
{
    let samples = cast([*] const s16, source)
    let even    = Simd.mulAddPairs(Simd.load(samples), taps.pair0) + Simd.mulAddPairs(Simd.load(samples + 2), taps.pair1)
    let odd     = Simd.mulAddPairs(Simd.load(samples + 1), taps.pair0) + Simd.mulAddPairs(Simd.load(samples + 3), taps.pair1)
    return interleaveHorizontal8(even, odd, shift)
}

#[Swag.Inline]
private func filterLumaSigned8Parts!{Bias: s32}(source: [*] const s16, stride: u64, pair0, pair1, pair2, pair3: Simd.S16x8, shift: u32)->Simd.S16x8
{
    var first0  = cast #bit(Simd.U16x8, Simd.load(source))
    var second0 = cast #bit(Simd.U16x8, Simd.load(source + stride))
    var low     = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first0, second0)), pair0)
    var high    = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first0, second0)), pair0)
    var first1  = cast #bit(Simd.U16x8, Simd.load(source + 2 * stride))
    var second1 = cast #bit(Simd.U16x8, Simd.load(source + 3 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first1, second1)), pair1)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first1, second1)), pair1)
    var first2  = cast #bit(Simd.U16x8, Simd.load(source + 4 * stride))
    var second2 = cast #bit(Simd.U16x8, Simd.load(source + 5 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first2, second2)), pair2)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first2, second2)), pair2)
    var first3  = cast #bit(Simd.U16x8, Simd.load(source + 6 * stride))
    var second3 = cast #bit(Simd.U16x8, Simd.load(source + 7 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first3, second3)), pair3)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first3, second3)), pair3)
    return Simd.packSigned((low >> shift) - Simd.splat(Bias), (high >> shift) - Simd.splat(Bias))
}

#[Swag.Inline]
private func filterChromaUnsigned8(source: [*] const u16, stride: u64, taps: ChromaTaps, shift: u32)->Simd.S16x8
{
    var first0  = Simd.load(source)
    var second0 = Simd.load(source + stride)
    var low     = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first0, second0)), taps.pair0)
    var high    = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first0, second0)), taps.pair0)
    var first1  = Simd.load(source + 2 * stride)
    var second1 = Simd.load(source + 3 * stride)
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first1, second1)), taps.pair1)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first1, second1)), taps.pair1)
    return Simd.packSigned(low >> shift, high >> shift)
}

#[Swag.Inline]
private func filterChromaSigned8(source: [*] const s16, stride: u64, taps: ChromaTaps, shift: u32)->Simd.S16x8
{
    var first0  = cast #bit(Simd.U16x8, Simd.load(source))
    var second0 = cast #bit(Simd.U16x8, Simd.load(source + stride))
    var low     = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first0, second0)), taps.pair0)
    var high    = Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first0, second0)), taps.pair0)
    var first1  = cast #bit(Simd.U16x8, Simd.load(source + 2 * stride))
    var second1 = cast #bit(Simd.U16x8, Simd.load(source + 3 * stride))
    low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first1, second1)), taps.pair1)
    high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first1, second1)), taps.pair1)
    return Simd.packSigned(low >> shift, high >> shift)
}

impl Decoder
{
    // Predicts one inter block into the current picture, clause 8.5.3.3.
    //
    // Each list is interpolated into its own buffer at the internal precision the standard keeps
    // between the two stages, and the two are combined once, so a bi-predicted block rounds once
    // rather than twice.
    mtd interPredict(xPb, yPb, nPbW, nPbH: s32, motion: *const PuMotion)
    {
        let sps        = unwrap .activeSps
        let usesL0     = (motion.predFlags & 1) != 0
        let usesL1     = (motion.predFlags & 2) != 0
        let weighted   = .header.hasWeights and ((.header.sliceType == SliceTypeP and .activePps!.weightedPred) or (.header.sliceType == SliceTypeB and .activePps!.weightedBipred))
        let components = sps.chromaArrayType ? 3_u32 : 1_u32

        // A picture decoded beside its references waits here for the rows this block reads: the
        // last line the luma filter touches is four below the block, and the chroma filter stays
        // inside that. Any other picture found its references complete before it started.
        for list in ListCount where .rowFiltering and (cast(u32, motion.predFlags) & (1_u32 << list)) != 0
        {
            let reference = .refList.frames[list, cast(u32, motion.refIdx[list])]
            if reference
            {
                reference.waitLines(yPb + (cast(s32, motion.mv[list, 1]) >> 2) + nPbH + 4)
            }
        }

        for component in components
        {
            let shiftX = component == 0 or sps.subWidthC == 1 ? 0_u32 : 1_u32
            let shiftY = component == 0 or sps.subHeightC == 1 ? 0_u32 : 1_u32
            let width  = cast(u32, (nPbW >> shiftX))
            let height = cast(u32, (nPbH >> shiftY))
            let x      = xPb >> shiftX
            let y      = yPb >> shiftY
            if not width or not height
            {
                continue
            }

            // A signaled weight table often carries the identity weights. Those samples follow
            // the same direct paths as an unweighted prediction.
            var identityWeights = not weighted
            if weighted
            {
                identityWeights = true
                let denominator = component == 0 ? .header.lumaLog2WeightDenom : .header.chromaLog2WeightDenom
                for list in ListCount where (cast(u32, motion.predFlags) & (1_u32 << list)) != 0
                {
                    let entry = ref .header.weights[list, cast(u32, motion.refIdx[list])]
                    if (not component and (entry.lumaWeight != 1 << denominator or entry.lumaOffset != 0)) or (component and (entry.chromaWeight[component - 1] != 1 << denominator or entry.chromaOffset[component - 1] != 0))
                    {
                        identityWeights = false
                        break
                    }
                }
            }

            let motionShiftX = 2 + shiftX
            let motionShiftY = 2 + shiftY
            let motionMaskX  = (1_s32 << motionShiftX) - 1
            let motionMaskY  = (1_s32 << motionShiftY) - 1
            if identityWeights and usesL0 and usesL1
            {
                let mv0X = cast(s32, motion.mv[0, 0])
                let mv0Y = cast(s32, motion.mv[0, 1])
                let mv1X = cast(s32, motion.mv[1, 0])
                let mv1Y = cast(s32, motion.mv[1, 1])
                if ((mv0X | mv1X) & motionMaskX) == 0 and
                   ((mv0Y | mv1Y) & motionMaskY) == 0
                {
                    let reference0 = .refList.frames[0, cast(u32, motion.refIdx[0])]
                    let reference1 = .refList.frames[1, cast(u32, motion.refIdx[1])]
                    if reference0 and reference1
                    {
                        .averageIntegerPrediction(reference0, reference1, component, x + (mv0X >> motionShiftX), y + (mv0Y >> motionShiftY), x + (mv1X >> motionShiftX), y + (mv1Y >> motionShiftY), x, y, width, height)
                        continue
                    }
                }
            }

            // An unweighted prediction from one list at an integer sample position is already
            // the final block. Routing it through the interpolation and combination buffers
            // would copy every sample three times and shift it out and back for no change.
            if identityWeights and usesL0 != usesL1
            {
                let list = usesL0 ? 0_u32 : 1_u32
                let mvX  = cast(s32, motion.mv[list, 0])
                let mvY  = cast(s32, motion.mv[list, 1])
                if (mvX & motionMaskX) == 0 and (mvY & motionMaskY) == 0
                {
                    let reference = .refList.frames[list, cast(u32, motion.refIdx[list])]
                    if reference
                    {
                        .copyIntegerPrediction(reference, component, x + (mvX >> motionShiftX), y + (mvY >> motionShiftY), x, y, width, height)
                        continue
                    }
                }
            }

            for list in ListCount
            {
                if (cast(u32, motion.predFlags) & (1_u32 << list)) == 0
                {
                    continue
                }

                let refIdx = cast(u32, motion.refIdx[list])
                let frame  = .refList.frames[list, refIdx]
                if not frame
                {
                    continue
                }

                if not component
                {
                    .interpolateLuma(frame, x, y, width, height, motion.mv[list, 0], motion.mv[list, 1], list)
                }
                else
                {
                    // The filter table uses eighth-sample positions. Each
                    // unsubsampled axis has quarter-sample motion like luma.
                    let motionX = cast(s32, motion.mv[list, 0]) << (1 - shiftX)
                    let motionY = cast(s32, motion.mv[list, 1]) << (1 - shiftY)
                    .interpolateChroma(frame, component, x, y, width, height, motionX, motionY, list)
                }
            }

            .combinePrediction(component, x, y, width, height, motion, sps, identityWeights)
        }
    }

    // Averages two integer-position predictions directly into the reconstructed picture.
    private mtd averageIntegerPrediction(reference0, reference1: *Frame, component: u32, source0X, source0Y, source1X, source1Y, destinationX, destinationY: s32, width, height: u32)
    {
        var source0, source1:             [*] const u16
        var source0Stride, source1Stride: u64
        var source0Width, source0Height:  s32
        var source1Width, source1Height:  s32
        var destination:                  [*] u16
        var destinationStride:            u64
        if not component
        {
            source0           = reference0.luma.storage()
            source1           = reference1.luma.storage()
            source0Stride     = reference0.strideLuma
            source1Stride     = reference1.strideLuma
            source0Width      = cast(s32, reference0.width)
            source0Height     = cast(s32, reference0.height)
            source1Width      = cast(s32, reference1.width)
            source1Height     = cast(s32, reference1.height)
            destination       = .current!.lumaAtMutable(destinationX, destinationY)
            destinationStride = .current.strideLuma
        }
        else
        {
            source0           = component == 1 ? reference0.chromaB.storage() : reference0.chromaR.storage()
            source1           = component == 1 ? reference1.chromaB.storage() : reference1.chromaR.storage()
            source0Stride     = reference0.strideChroma
            source1Stride     = reference1.strideChroma
            source0Width      = cast(s32, reference0.chromaWidth)
            source0Height     = cast(s32, reference0.chromaHeight)
            source1Width      = cast(s32, reference1.chromaWidth)
            source1Height     = cast(s32, reference1.chromaHeight)
            destination       = .current!.chromaAtMutable(component - 1, destinationX, destinationY)
            destinationStride = .current.strideChroma
        }

        // The padding of a completed reference already holds the clamped edge samples, so a
        // block that reaches past an edge but stays inside it is still read where it lies.
        let pad = cast(s32, FramePadding)
        if source0X >= -pad and
           source0Y >= -pad and
           source1X >= -pad and
           source1Y >= -pad and
           source0X + cast(s32, width) <= source0Width + pad and
           source1X + cast(s32, width) <= source1Width + pad and
           source0Y + cast(s32, height) <= source0Height + pad and
           source1Y + cast(s32, height) <= source1Height + pad
        {
            let first0 = source0 + cast(u64, (source0Y + cast(s32, FramePadding))) * source0Stride + cast(u64, (source0X + cast(s32, FramePadding)))
            let first1 = source1 + cast(u64, (source1Y + cast(s32, FramePadding))) * source1Stride + cast(u64, (source1X + cast(s32, FramePadding)))
            for row in height
            {
                let line0  = first0 + cast(u64, row) * source0Stride
                let line1  = first1 + cast(u64, row) * source1Stride
                let out    = destination + cast(u64, row) * destinationStride
                var column = 0_u32
                while column + 8 <= width
                {
                    Simd.store(out + column, Simd.average(Simd.load(line0 + column), Simd.load(line1 + column)))
                    column += 8
                }

                if column + 4 <= width
                {
                    storeLow4(out + column, Simd.average(Simd.load(line0 + column), Simd.load(line1 + column)))
                    column += 4
                }

                while column < width
                {
                    out[column] = cast(u16, ((cast(u32, line0[column]) + cast(u32, line1[column]) + 1) >> 1))
                    column      += 1
                }
            }

            return
        }

        for row in height
        {
            let y0    = Math.clamp(source0Y + cast(s32, row), 0, source0Height - 1)
            let y1    = Math.clamp(source1Y + cast(s32, row), 0, source1Height - 1)
            let line0 = source0 + cast(u64, (y0 + cast(s32, FramePadding))) * source0Stride + cast(u64, FramePadding)
            let line1 = source1 + cast(u64, (y1 + cast(s32, FramePadding))) * source1Stride + cast(u64, FramePadding)
            let out   = destination + cast(u64, row) * destinationStride
            for column in width
            {
                let x0 = Math.clamp(source0X + cast(s32, column), 0, source0Width - 1)
                let x1 = Math.clamp(source1X + cast(s32, column), 0, source1Width - 1)
                out[column] = cast(u16, ((cast(u32, line0[cast(u64, x0)]) + cast(u32, line1[cast(u64, x1)]) + 1) >> 1))
            }
        }
    }

    // Copies one integer-position prediction directly into the reconstructed picture.
    private mtd copyIntegerPrediction(reference: *Frame, component: u32, sourceX, sourceY, destinationX, destinationY: s32, width, height: u32)
    {
        var source:                    [*] const u16
        var sourceStride:              u64
        var sourceWidth, sourceHeight: s32
        var destination:               [*] u16
        var destinationStride:         u64
        if not component
        {
            source            = reference.luma.storage()
            sourceStride      = reference.strideLuma
            sourceWidth       = cast(s32, reference.width)
            sourceHeight      = cast(s32, reference.height)
            destination       = .current!.lumaAtMutable(destinationX, destinationY)
            destinationStride = .current.strideLuma
        }
        else
        {
            source            = component == 1 ? reference.chromaB.storage() : reference.chromaR.storage()
            sourceStride      = reference.strideChroma
            sourceWidth       = cast(s32, reference.chromaWidth)
            sourceHeight      = cast(s32, reference.chromaHeight)
            destination       = .current!.chromaAtMutable(component - 1, destinationX, destinationY)
            destinationStride = .current.strideChroma
        }

        // Motion vectors normally keep the whole block inside the picture or inside the padding
        // that repeats its edges. Copying complete rows is the common path; only a vector past that
        // padding needs per-sample clamping.
        let pad = cast(s32, FramePadding)
        if sourceX >= -pad and
           sourceY >= -pad and
           sourceX + cast(s32, width) <= sourceWidth + pad and
           sourceY + cast(s32, height) <= sourceHeight + pad
        {
            func copyRows!{RowSamples: u64}(dst: [*] u16, src: [*] const u16, dstStride, srcStride: u64, rows: u32)
            {
                var out  = dst
                var line = src
                for rows
                {
                    Swag.memcpy(out, line, RowSamples * #sizeof(u16))
                    out  += dstStride
                    line += srcStride
                }
            }

            let first = source + cast(u64, (sourceY + cast(s32, FramePadding))) * sourceStride + cast(u64, (sourceX + cast(s32, FramePadding)))

            // Fixed row widths keep the common integer predictions in the caller's copy loop.
            switch width
            {
            case 2:
                copyRows!{2}(destination, first, destinationStride, sourceStride, height)

            case 4:
                copyRows!{4}(destination, first, destinationStride, sourceStride, height)

            case 8:
                copyRows!{8}(destination, first, destinationStride, sourceStride, height)

            case 16:
                copyRows!{16}(destination, first, destinationStride, sourceStride, height)

            case 32:
                copyRows!{32}(destination, first, destinationStride, sourceStride, height)

            case 64:
                copyRows!{64}(destination, first, destinationStride, sourceStride, height)

            default:
                let bytes = cast(u64, width) * #sizeof(u16)
                for row in height
                {
                    Memory.copy(destination + cast(u64, row) * destinationStride, first + cast(u64, row) * sourceStride, bytes)
                }
            }

            return
        }

        for row in height
        {
            let sy   = Math.clamp(sourceY + cast(s32, row), 0, sourceHeight - 1)
            let line = source + cast(u64, (sy + cast(s32, FramePadding))) * sourceStride + cast(u64, FramePadding)
            let out  = destination + cast(u64, row) * destinationStride
            for column in width
            {
                out[column] = line[cast(u64, Math.clamp(sourceX + cast(s32, column), 0, sourceWidth - 1))]
            }
        }
    }

    // Copies the reference samples one interpolation reads, clamping to the picture edges.
    //
    // A motion vector may point arbitrarily far outside the picture, and the standard answers
    // every such sample with the nearest edge one; gathering first turns that into one bounded
    // copy instead of a clamp inside the filter loop.
    private mtd const gatherReference(frame: *Frame, component: u32, xInt, yInt: s32, width, height, before, taps: u32, destination: [*] u16, destinationStride: u64)
    {
        var plane:  [*] const u16
        var stride: u64
        var planeWidth, planeHeight: s32
        if not component
        {
            plane       = frame.luma.storage()
            stride      = frame.strideLuma
            planeWidth  = cast(s32, frame.width)
            planeHeight = cast(s32, frame.height)
        }
        else
        {
            plane       = component == 1 ? frame.chromaB.storage() : frame.chromaR.storage()
            stride      = frame.strideChroma
            planeWidth  = cast(s32, frame.chromaWidth)
            planeHeight = cast(s32, frame.chromaHeight)
        }

        let rows    = height + taps - 1
        let columns = width + taps - 1
        for row in rows
        {
            let sourceY = Math.clamp(yInt - cast(s32, before) + cast(s32, row), 0, planeHeight - 1)
            let line    = plane + cast(u64, (sourceY + cast(s32, FramePadding))) * stride + cast(u64, FramePadding)
            let out     = destination + cast(u64, row) * destinationStride

            // The common case is a block entirely inside the picture, where the clamp is a copy.
            let firstX = xInt - cast(s32, before)
            if firstX >= 0 and firstX + cast(s32, columns) <= planeWidth
            {
                Memory.copy(out, line + cast(u64, firstX), cast(u64, columns) * #sizeof(u16))
                continue
            }

            for column in columns
            {
                out[column] = line[cast(u64, Math.clamp(firstX + cast(s32, column), 0, planeWidth - 1))]
            }
        }
    }

    // Interpolates one luma prediction block, clause 8.5.3.3.3.2.
    private mtd interpolateLuma(frame: *Frame, x, y: s32, width, height: u32, mvX, mvY: s16, list: u32)
    {
        let xInt  = x + (cast(s32, mvX) >> 2)
        let yInt  = y + (cast(s32, mvY) >> 2)
        let xFrac = cast(u32, (cast(s32, mvX) & 3))
        let yFrac = cast(u32, (cast(s32, mvY) & 3))

        let firstX = xInt - 3
        let firstY = yInt - 3

        // A complete reference already replicates its edge through the padding.
        let pad = cast(s32, FramePadding)
        if firstX >= -pad and
           firstY >= -pad and
           firstX + cast(s32, width) + 7 <= cast(s32, frame.width) + pad and
           firstY + cast(s32, height) + 7 <= cast(s32, frame.height) + pad
        {
            .interpolateLumaWindow(unwrap frame.lumaAt(firstX, firstY), frame.strideLuma, width, height, xFrac, yFrac, list)
            return
        }

        .interpolateLumaGathered(frame, xInt, yInt, width, height, xFrac, yFrac, list)
    }

    // The uncommon out-of-padding path owns the scratch window, so the direct
    // path does not initialize it before using the completed reference.
    #[Swag.NoInline]
    private mtd interpolateLumaGathered(frame: *Frame, xInt, yInt: s32, width, height, xFrac, yFrac, list: u32)
    {
        var gathered: [MaxRefSide * MaxRefSide] u16
        .gatherReference(frame, 0, xInt, yInt, width, height, 3, 8, ref gathered[0], cast(u64, MaxRefSide))
        .interpolateLumaWindow(ref gathered[0], cast(u64, MaxRefSide), width, height, xFrac, yFrac, list)
    }

    #[Swag.NoInline]
    private mtd interpolateLumaWindow(reference: [*] const u16, referenceStride: u64, width, height, xFrac, yFrac, list: u32)
    {
        let bitDepth = .activeSps!.bitDepthLuma
        let shift1   = Math.min(4_u32, bitDepth - 8)
        let shift3   = Math.max(2_u32, 14 - bitDepth)

        let lumaTapsX = lumaTaps(xFrac)
        let lumaTapsY = lumaTaps(yFrac)

        if not xFrac and not yFrac
        {
            if width >= 8
            {
                for row in height
                {
                    let source = cast(u64, (row + 3)) * referenceStride + 3
                    var column = 0_u32
                    while column + 8 <= width
                    {
                        let pixels = Simd.load(ref reference[source + cast(u64, column)]) << shift3
                        Simd.store(ref .predBuffer[list, row * width + column], cast #bit(Simd.S16x8, pixels))
                        column += 8
                    }

                    while column < width
                    {
                        .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                        column += 1
                    }
                }
            }
            else
            {
                // The interpolation window includes four samples beyond the right edge, so this
                // eight-lane load is inside the window even when only four lanes are stored.
                if width >= 4
                {
                    for row in height
                    {
                        let source = cast(u64, (row + 3)) * referenceStride + 3
                        let pixels = Simd.load(ref reference[source]) << shift3
                        storeLow4(ref .predBuffer[list, row * width], cast #bit(Simd.S16x8, pixels))
                        var column = 4_u32
                        while column < width
                        {
                            .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                            column += 1
                        }
                    }
                }
                else
                {
                    for row in height
                    {
                        let source = cast(u64, (row + 3)) * referenceStride + 3
                        for column in width
                        {
                            .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                        }
                    }
                }
            }

            return
        }

        if not yFrac
        {
            for row in height
            {
                let source = cast(u64, (row + 3)) * referenceStride
                var column = 0_u32
                while column + 8 <= width
                {
                    let samples  = ref reference[source + cast(u64, column)]
                    let filtered = filterLumaHorizontal8(samples, lumaTapsX.pair0, lumaTapsX.pair1, lumaTapsX.pair2, lumaTapsX.pair3, shift1)
                    Simd.store(ref .predBuffer[list, row * width + column], filtered)
                    column += 8
                }

                if column + 4 <= width
                {
                    storeLow4(ref .predBuffer[list, row * width + column], filterLumaUnsigned4(ref reference[source + cast(u64, column)], 1, lumaTapsX, shift1))
                    column += 4
                }

                while column < width
                {
                    var sum = 0_s32
                    for tap in 8_u32
                    {
                        sum += cast(s32, LumaFilter[xFrac, tap]) * cast(s32, reference[source + cast(u64, (column + tap))])
                    }

                    .predBuffer[list, row * width + column] = cast(s16, (sum >> shift1))
                    column += 1
                }
            }

            return
        }

        if not xFrac
        {
            for row in height
            {
                var column = 0_u32
                while column + 8 <= width
                {
                    let source = ref reference[cast(u64, row) * referenceStride + cast(u64, (column + 3))]
                    Simd.store(ref .predBuffer[list, row * width + column], filterLumaUnsigned8(source, referenceStride, lumaTapsY, shift1))
                    column += 8
                }

                if column + 4 <= width
                {
                    let source = ref reference[cast(u64, row) * referenceStride + cast(u64, (column + 3))]
                    storeLow4(ref .predBuffer[list, row * width + column], filterLumaUnsigned4(source, referenceStride, lumaTapsY, shift1))
                    column += 4
                }

                while column < width
                {
                    var sum = 0_s32
                    for tap in 8_u32
                    {
                        sum += cast(s32, LumaFilter[yFrac, tap]) * cast(s32, reference[cast(u64, (row + tap)) * referenceStride + cast(u64, (column + 3))])
                    }

                    .predBuffer[list, row * width + column] = cast(s16, (sum >> shift1))
                    column += 1
                }
            }

            return
        }

        // Both directions need the horizontal result until the vertical filter consumes it.
        // Most blocks fit the decoder-local scratch; the largest block needs a separate buffer.
        // Four extra samples cover the high lanes of the final four-lane SIMD load.
        if cast(u64, width) * cast(u64, (height + 7)) + 4 <= 64 * 64
        {
            .interpolateLumaBoth(reference, referenceStride, width, height, xFrac, yFrac, list, cast([*] s16, ref .predSamples[0]))
        }
        else
        {
            .interpolateLumaBothLarge(reference, referenceStride, width, height, xFrac, yFrac, list)
        }
    }

    #[Swag.NoInline]
    private mtd interpolateLumaBothLarge(reference: [*] const u16, referenceStride: u64, width, height, xFrac, yFrac, list: u32)
    {
        var intermediate: [MaxRefSide * MaxPredSide] s16
        .interpolateLumaBoth(reference, referenceStride, width, height, xFrac, yFrac, list, ref intermediate[0])
    }

    #[Swag.Inline]
    private mtd interpolateLumaBoth(reference: [*] const u16, referenceStride: u64, width, height, xFrac, yFrac, list: u32, intermediate: [*] s16)
    {
        if .activeSps!.bitDepthLuma == 12
        {
            .interpolateLumaBothCentered!{LumaPredictionBias12}(reference, referenceStride, width, height, xFrac, yFrac, list, intermediate)
        }
        else
        {
            .interpolateLumaBothCentered!{0}(reference, referenceStride, width, height, xFrac, yFrac, list, intermediate)
        }
    }

    #[Swag.NoInline]
    private mtd interpolateLumaBothCentered!{Bias: s32}(reference: [*] const u16, referenceStride: u64, width, height, xFrac, yFrac, list: u32, intermediate: [*] s16)
    {
        let shift1    = Math.min(4_u32, .activeSps!.bitDepthLuma - 8)
        let shift2    = 6_u32
        let lumaTapsX = lumaTaps(xFrac)
        let lumaTapsY = lumaTaps(yFrac)
        let x0        = lumaTapsX.pair0
        let x1        = lumaTapsX.pair1
        let x2        = lumaTapsX.pair2
        let x3        = lumaTapsX.pair3
        let y0        = lumaTapsY.pair0
        let y1        = lumaTapsY.pair1
        let y2        = lumaTapsY.pair2
        let y3        = lumaTapsY.pair3
        for row in height + 7
        {
            let source = cast(u64, row) * referenceStride
            var column = 0_u32
            while column + 8 <= width
            {
                Simd.store(ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)], filterLumaHorizontal8(ref reference[source + cast(u64, column)], x0, x1, x2, x3, shift1))
                column += 8
            }

            if column + 4 <= width
            {
                storeLow4(ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)], filterLumaUnsigned4(ref reference[source + cast(u64, column)], 1, lumaTapsX, shift1))
                column += 4
            }

            while column < width
            {
                var sum = 0_s32
                for tap in 8_u32
                {
                    sum += cast(s32, LumaFilter[xFrac, tap]) * cast(s32, reference[source + cast(u64, (column + tap))])
                }

                intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)] = cast(s16, (sum >> shift1))
                column += 1
            }
        }

        for row in height
        {
            var column = 0_u32
            while column + 8 <= width
            {
                let source = ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)]
                Simd.store(ref .predBuffer[list, row * width + column], filterLumaSigned8Parts!{Bias}(source, cast(u64, width), y0, y1, y2, y3, shift2))
                column += 8
            }

            if column + 4 <= width
            {
                let source = ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)]
                storeLow4(ref .predBuffer[list, row * width + column], filterLumaSigned4!{Bias}(source, cast(u64, width), lumaTapsY, shift2))
                column += 4
            }

            while column < width
            {
                var sum = 0_s32
                for tap in 8_u32
                {
                    sum += cast(s32, LumaFilter[yFrac, tap]) * cast(s32, intermediate[cast(u64, (row + tap)) * cast(u64, width) + cast(u64, column)])
                }

                .predBuffer[list, row * width + column] = cast(s16, ((sum >> shift2) - Bias))
                column += 1
            }
        }
    }

    // Interpolates one chroma prediction block, clause 8.5.3.3.3.3.
    private mtd interpolateChroma(frame: *Frame, component: u32, x, y: s32, width, height: u32, mvX, mvY: s32, list: u32)
    {
        let xInt  = x + (mvX >> 3)
        let yInt  = y + (mvY >> 3)
        let xFrac = cast(u32, (mvX & 7))
        let yFrac = cast(u32, (mvY & 7))

        let firstX = xInt - 1
        let firstY = yInt - 1
        let pad    = cast(s32, FramePadding)
        if firstX >= -pad and
           firstY >= -pad and
           firstX + cast(s32, width) + 3 <= cast(s32, frame.chromaWidth) + pad and
           firstY + cast(s32, height) + 3 <= cast(s32, frame.chromaHeight) + pad
        {
            let plane     = component == 1 ? frame.chromaB.storage() : frame.chromaR.storage()
            let reference = plane + cast(u64, (firstY + cast(s32, FramePadding))) * frame.strideChroma + cast(u64, (firstX + cast(s32, FramePadding)))
            .interpolateChromaWindow(reference, frame.strideChroma, width, height, xFrac, yFrac, list)
            return
        }

        .interpolateChromaGathered(frame, component, xInt, yInt, width, height, xFrac, yFrac, list)
    }

    #[Swag.NoInline]
    private mtd interpolateChromaGathered(frame: *Frame, component: u32, xInt, yInt: s32, width, height, xFrac, yFrac, list: u32)
    {
        let stride = cast(u64, (width + 3))
        if stride * (height + 3) <= #sizeof(.residual) / #sizeof(u16)
        {
            // Residual reconstruction starts after prediction, so its scratch can hold
            // the small window without allocating or initializing a second buffer.
            let gathered = cast([*] u16, ref .residual[0])
            .gatherReference(frame, component, xInt, yInt, width, height, 1, 4, gathered, stride)
            .interpolateChromaWindow(gathered, stride, width, height, xFrac, yFrac, list)
            return
        }

        // A full-size 4:4:4 prediction needs 64x64 chroma samples plus filter taps.
        var gathered: [67 * 67] u16
        .gatherReference(frame, component, xInt, yInt, width, height, 1, 4, ref gathered[0], stride)
        .interpolateChromaWindow(ref gathered[0], stride, width, height, xFrac, yFrac, list)
    }

    #[Swag.NoInline]
    private mtd interpolateChromaWindow(reference: [*] const u16, referenceStride: u64, width, height, xFrac, yFrac, list: u32)
    {
        let bitDepth = .activeSps!.bitDepthChroma
        let shift1   = Math.min(4_u32, bitDepth - 8)
        let shift2   = 6_u32
        let shift3   = Math.max(2_u32, 14 - bitDepth)

        let chromaTapsX = chromaTaps(xFrac)
        let chromaTapsY = chromaTaps(yFrac)

        if not xFrac and not yFrac
        {
            if width >= 8
            {
                for row in height
                {
                    let source = cast(u64, (row + 1)) * referenceStride + 1
                    var column = 0_u32
                    while column + 8 <= width
                    {
                        let pixels = Simd.load(ref reference[source + cast(u64, column)]) << shift3
                        Simd.store(ref .predBuffer[list, row * width + column], cast #bit(Simd.S16x8, pixels))
                        column += 8
                    }

                    while column < width
                    {
                        .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                        column += 1
                    }
                }
            }
            else
            {
                if width >= 4
                {
                    for row in height
                    {
                        let source = cast(u64, (row + 1)) * referenceStride + 1

                        // The chroma window may not contain eight samples; read only four.
                        let low    = cast([*] const u64, ref reference[source])[0]
                        let pixels = cast #bit(Simd.U16x8, Simd.splat(low)) << shift3
                        storeLow4(ref .predBuffer[list, row * width], cast #bit(Simd.S16x8, pixels))
                        var column = 4_u32
                        while column < width
                        {
                            .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                            column += 1
                        }
                    }
                }
                else
                {
                    for row in height
                    {
                        let source = cast(u64, (row + 1)) * referenceStride + 1
                        for column in width
                        {
                            .predBuffer[list, row * width + column] = cast(s16, (cast(s32, reference[source + cast(u64, column)]) << shift3))
                        }
                    }
                }
            }

            return
        }

        if not yFrac
        {
            for row in height
            {
                let source = cast(u64, (row + 1)) * referenceStride
                var column = 0_u32
                while column + 8 <= width
                {
                    Simd.store(ref .predBuffer[list, row * width + column], filterChromaHorizontal8(ref reference[source + cast(u64, column)], chromaTapsX, shift1))
                    column += 8
                }

                if column + 4 <= width
                {
                    storeLow4(ref .predBuffer[list, row * width + column], filterChromaUnsigned4(ref reference[source + cast(u64, column)], 1, chromaTapsX, shift1))
                    column += 4
                }

                while column < width
                {
                    var sum = 0_s32
                    for tap in 4_u32
                    {
                        sum += cast(s32, ChromaFilter[xFrac, tap]) * cast(s32, reference[source + cast(u64, (column + tap))])
                    }

                    .predBuffer[list, row * width + column] = cast(s16, (sum >> shift1))
                    column += 1
                }
            }

            return
        }

        if not xFrac
        {
            for row in height
            {
                var column = 0_u32
                while column + 8 <= width
                {
                    let source = ref reference[cast(u64, row) * referenceStride + cast(u64, (column + 1))]
                    Simd.store(ref .predBuffer[list, row * width + column], filterChromaUnsigned8(source, referenceStride, chromaTapsY, shift1))
                    column += 8
                }

                if column + 4 <= width
                {
                    let source = ref reference[cast(u64, row) * referenceStride + cast(u64, (column + 1))]
                    storeLow4(ref .predBuffer[list, row * width + column], filterChromaUnsigned4(source, referenceStride, chromaTapsY, shift1))
                    column += 4
                }

                while column < width
                {
                    var sum = 0_s32
                    for tap in 4_u32
                    {
                        sum += cast(s32, ChromaFilter[yFrac, tap]) * cast(s32, reference[cast(u64, (row + tap)) * referenceStride + cast(u64, (column + 1))])
                    }

                    .predBuffer[list, row * width + column] = cast(s16, (sum >> shift1))
                    column += 1
                }
            }

            return
        }

        // Intra and inter prediction do not overlap on a decoder. The chroma window is at
        // most 64 by 67 samples, including the three filter rows.
        let intermediate = cast([*] s16, ref .predSamples[0])
        for row in height + 3
        {
            let source = cast(u64, row) * referenceStride
            var column = 0_u32
            while column + 8 <= width
            {
                Simd.store(ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)], filterChromaHorizontal8(ref reference[source + cast(u64, column)], chromaTapsX, shift1))
                column += 8
            }

            if column + 4 <= width
            {
                storeLow4(ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)], filterChromaUnsigned4(ref reference[source + cast(u64, column)], 1, chromaTapsX, shift1))
                column += 4
            }

            while column < width
            {
                var sum = 0_s32
                for tap in 4_u32
                {
                    sum += cast(s32, ChromaFilter[xFrac, tap]) * cast(s32, reference[source + cast(u64, (column + tap))])
                }

                intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)] = cast(s16, (sum >> shift1))
                column += 1
            }
        }

        for row in height
        {
            var column = 0_u32
            while column + 8 <= width
            {
                let source = ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)]
                Simd.store(ref .predBuffer[list, row * width + column], filterChromaSigned8(source, cast(u64, width), chromaTapsY, shift2))
                column += 8
            }

            if column + 4 <= width
            {
                let source = ref intermediate[cast(u64, row) * cast(u64, width) + cast(u64, column)]
                storeLow4(ref .predBuffer[list, row * width + column], filterChromaSigned4(source, cast(u64, width), chromaTapsY, shift2))
                column += 4
            }

            while column < width
            {
                var sum = 0_s32
                for tap in 4_u32
                {
                    sum += cast(s32, ChromaFilter[yFrac, tap]) * cast(s32, intermediate[cast(u64, (row + tap)) * cast(u64, width) + cast(u64, column)])
                }

                .predBuffer[list, row * width + column] = cast(s16, (sum >> shift2))
                column += 1
            }
        }
    }

    // Combines the interpolated lists into the picture, clause 8.5.3.3.4.
    private mtd combinePrediction(component: u32, x, y: s32, width, height: u32, motion: *const PuMotion, sps: *const Sps, identityWeights: bool)
    {
        let header   = ref .header
        let frame    = unwrap .current
        let bitDepth = component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma
        let maximum  = cast(s32, ((1_u32 << bitDepth) - 1))

        var destination: [*] u16
        var stride:      u64
        if not component
        {
            destination = frame.lumaAtMutable(x, y)
            stride      = frame.strideLuma
        }
        else
        {
            destination = frame.chromaAtMutable(component - 1, x, y)
            stride      = frame.strideChroma
        }

        let usesL0   = (motion.predFlags & 1) != 0
        let usesL1   = (motion.predFlags & 2) != 0
        let centered = bitDepth == 12 and component == 0
        let bias0    = centered and usesL0 and (motion.mv[0, 0] & 3) and (motion.mv[0, 1] & 3) ? LumaPredictionBias12 : 0_s32
        let bias1    = centered and usesL1 and (motion.mv[1, 0] & 3) and (motion.mv[1, 1] & 3) ? LumaPredictionBias12 : 0_s32

        let weighted = not identityWeights and
                       header.hasWeights and
                       ((header.sliceType == SliceTypeP and .activePps!.weightedPred) or (header.sliceType == SliceTypeB and .activePps!.weightedBipred))
        if weighted
        {
            .combineWeighted(destination, stride, component, width, height, motion, usesL0, usesL1, bitDepth, maximum, bias0, bias1)
            return
        }

        let shift1  = Math.max(2_u32, 14 - bitDepth)
        let shift2  = Math.max(3_u32, 15 - bitDepth)
        let offset2 = (1_s32 << (shift2 - 1)) + bias0 + bias1
        let maxima  = Simd.splat(cast(s16, maximum))

        if usesL0 and usesL1
        {
            let rounding = Simd.splat(cast(s16, offset2))
            for row in height
            {
                let out    = destination + cast(u64, row) * stride
                let base   = row * width
                var column = 0_u32
                while column + 8 <= width
                {
                    let first  = Simd.load(ref .predBuffer[0, base + column])
                    let second = Simd.load(ref .predBuffer[1, base + column])
                    Simd.store(out + column, roundPrediction(Simd.addSaturating(first, second), rounding, maxima, shift2))
                    column += 8
                }

                if column + 4 <= width
                {
                    let first  = Simd.load(ref .predBuffer[0, base + column])
                    let second = Simd.load(ref .predBuffer[1, base + column])
                    storeLow4(out + column, roundPrediction(Simd.addSaturating(first, second), rounding, maxima, shift2))
                    column += 4
                }

                while column < width
                {
                    let index = base + column
                    let sum   = cast(s32, .predBuffer[0, index]) + cast(s32, .predBuffer[1, index]) + offset2
                    out[column] = cast(u16, Math.clamp(sum >> shift2, 0, maximum))
                    column      += 1
                }
            }

            return
        }

        let list     = usesL0 ? 0_u32 : 1_u32
        let offset1  = (1_s32 << (shift1 - 1)) + (usesL0 ? bias0 : bias1)
        let rounding = Simd.splat(cast(s16, offset1))
        for row in height
        {
            let out    = destination + cast(u64, row) * stride
            let base   = row * width
            var column = 0_u32
            while column + 8 <= width
            {
                let pixels = Simd.load(ref .predBuffer[list, base + column])
                Simd.store(out + column, roundPrediction(pixels, rounding, maxima, shift1))
                column += 8
            }

            if column + 4 <= width
            {
                let pixels = Simd.load(ref .predBuffer[list, base + column])
                storeLow4(out + column, roundPrediction(pixels, rounding, maxima, shift1))
                column += 4
            }

            while column < width
            {
                let value = cast(s32, .predBuffer[list, base + column]) + offset1
                out[column] = cast(u16, Math.clamp(value >> shift1, 0, maximum))
                column      += 1
            }
        }
    }

    // Combines the interpolated lists with the weights the slice header carries, clause 8.5.3.3.4.3.
    private mtd combineWeighted(destination: [*] u16, stride: u64, component, width, height: u32, motion: *const PuMotion, usesL0, usesL1: bool, bitDepth: u32, maximum, bias0, bias1: s32)
    {
        let header      = ref .header
        let shift1      = Math.max(2_u32, 14 - bitDepth)
        let denom       = component == 0 ? header.lumaLog2WeightDenom : header.chromaLog2WeightDenom
        let log2Wd      = denom + shift1
        let offsetShift = bitDepth - 8

        var weight: [ListCount] s32
        var offset: [ListCount] s32
        for list in ListCount
        {
            if (cast(u32, motion.predFlags) & (1_u32 << list)) == 0
            {
                continue
            }

            let entry = ref header.weights[list, cast(u32, motion.refIdx[list])]
            if not component
            {
                weight[list] = entry.lumaWeight
                offset[list] = entry.lumaOffset << offsetShift
            }
            else
            {
                weight[list] = entry.chromaWeight[component - 1]
                offset[list] = entry.chromaOffset[component - 1] << offsetShift
            }
        }

        let zeros  = Simd.splat(0_s32)
        let maxima = Simd.splat(maximum)

        if usesL0 and usesL1
        {
            let rounding = ((offset[0] + offset[1] + 1) << log2Wd) + bias0 * weight[0] + bias1 * weight[1]
            for row in height
            {
                let out    = destination + cast(u64, row) * stride
                let base   = row * width
                var column = 0_u32
                while column + 8 <= width
                {
                    let first  = Simd.load(ref .predBuffer[0, base + column])
                    let second = Simd.load(ref .predBuffer[1, base + column])
                    let low    = (Simd.widenLow(first) * weight[0] + Simd.widenLow(second) * weight[1] + rounding) >> (log2Wd + 1)
                    let high   = (Simd.widenHigh(first) * weight[0] + Simd.widenHigh(second) * weight[1] + rounding) >> (log2Wd + 1)
                    Simd.store(out + column, Simd.packUnsigned(Math.max(Math.min(low, maxima), zeros), Math.max(Math.min(high, maxima), zeros)))
                    column += 8
                }

                if column + 4 <= width
                {
                    let first  = Simd.load(ref .predBuffer[0, base + column])
                    let second = Simd.load(ref .predBuffer[1, base + column])
                    let low    = (Simd.widenLow(first) * weight[0] + Simd.widenLow(second) * weight[1] + rounding) >> (log2Wd + 1)
                    storeLow4(out + column, Simd.packUnsigned(Math.max(Math.min(low, maxima), zeros), Math.max(Math.min(low, maxima), zeros)))
                    column += 4
                }

                while column < width
                {
                    let index = base + column
                    let sum   = cast(s32, .predBuffer[0, index]) * weight[0] + cast(s32, .predBuffer[1, index]) * weight[1] + rounding
                    out[column] = cast(u16, Math.clamp(sum >> (log2Wd + 1), 0, maximum))
                    column      += 1
                }
            }

            return
        }

        let list     = usesL0 ? 0_u32 : 1_u32
        let rounding = (1_s32 << (log2Wd - 1)) + (usesL0 ? bias0 : bias1) * weight[list]
        for row in height
        {
            let out    = destination + cast(u64, row) * stride
            let base   = row * width
            var column = 0_u32
            while column + 8 <= width
            {
                let pixels = Simd.load(ref .predBuffer[list, base + column])
                let low    = ((Simd.widenLow(pixels) * weight[list] + rounding) >> log2Wd) + offset[list]
                let high   = ((Simd.widenHigh(pixels) * weight[list] + rounding) >> log2Wd) + offset[list]
                Simd.store(out + column, Simd.packUnsigned(Math.max(Math.min(low, maxima), zeros), Math.max(Math.min(high, maxima), zeros)))
                column += 8
            }

            if column + 4 <= width
            {
                let pixels = Simd.load(ref .predBuffer[list, base + column])
                let low    = ((Simd.widenLow(pixels) * weight[list] + rounding) >> log2Wd) + offset[list]
                storeLow4(out + column, Simd.packUnsigned(Math.max(Math.min(low, maxima), zeros), Math.max(Math.min(low, maxima), zeros)))
                column += 4
            }

            while column < width
            {
                let value = ((cast(s32, .predBuffer[list, base + column]) * weight[list] + rounding) >> log2Wd) + offset[list]
                out[column] = cast(u16, Math.clamp(value, 0, maximum))
                column      += 1
            }
        }
    }
}
