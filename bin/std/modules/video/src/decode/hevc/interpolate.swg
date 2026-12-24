//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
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

// The same filters for 8-bit samples, as signed byte pairs.
//
// Samples of an 8-bit stream fit a byte, and their filter sum fits sixteen bits. Two loads
// narrowed into one vector then hold every sample eight outputs read, a byte shuffle lines up
// each tap pair, and one multiply-add per pair forms sixteen-bit sums directly: half the
// multiplies of the word-lane filter and no interleave, shift or pack after them.
const LumaByteWeights:   [4, 4] Simd.S8x16 = [[cast(Simd.S8x16, [0_s8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), cast(Simd.S8x16, [0_s8, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64]), cast(Simd.S8x16, [0_s8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), cast(Simd.S8x16, [0_s8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])], [cast(Simd.S8x16, [-1_s8, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4]), cast(Simd.S8x16, [-10_s8, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58]), cast(Simd.S8x16, [17_s8, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5]), cast(Simd.S8x16, [1_s8, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0])], [cast(Simd.S8x16, [-1_s8, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4]), cast(Simd.S8x16, [-11_s8, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40]), cast(Simd.S8x16, [40_s8, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11, 40, -11]), cast(Simd.S8x16, [4_s8, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1])], [cast(Simd.S8x16, [0_s8, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1]), cast(Simd.S8x16, [-5_s8, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17, -5, 17]), cast(Simd.S8x16, [58_s8, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10, 58, -10]), cast(Simd.S8x16, [4_s8, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1, 4, -1])]]
const ChromaByteWeights: [8, 2] Simd.S8x16 = [[cast(Simd.S8x16, [0_s8, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64, 0, 64]), cast(Simd.S8x16, [0_s8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])], [cast(Simd.S8x16, [-2_s8, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58]), cast(Simd.S8x16, [10_s8, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2])], [cast(Simd.S8x16, [-4_s8, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54]), cast(Simd.S8x16, [16_s8, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2])], [cast(Simd.S8x16, [-6_s8, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46]), cast(Simd.S8x16, [28_s8, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4])], [cast(Simd.S8x16, [-4_s8, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36]), cast(Simd.S8x16, [36_s8, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4, 36, -4])], [cast(Simd.S8x16, [-4_s8, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28, -4, 28]), cast(Simd.S8x16, [46_s8, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6, 46, -6])], [cast(Simd.S8x16, [-2_s8, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16, -2, 16]), cast(Simd.S8x16, [54_s8, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4, 54, -4])], [cast(Simd.S8x16, [-2_s8, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10, -2, 10]), cast(Simd.S8x16, [58_s8, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2, 58, -2])]]

// Where the narrowed vector holds each tap pair of the eight outputs. The second load overlaps
// the first so that neither reads past the samples the filter needs.
const LumaByteOrder:   [4] Simd.U8x16 = [cast(Simd.U8x16, [0_u8, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 9]), cast(Simd.U8x16, [2_u8, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 9, 9, 10, 10, 11]), cast(Simd.U8x16, [4_u8, 5, 5, 6, 6, 7, 7, 9, 9, 10, 10, 11, 11, 12, 12, 13]), cast(Simd.U8x16, [6_u8, 7, 7, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15])]
const ChromaByteOrder: [2] Simd.U8x16 = [cast(Simd.U8x16, [0_u8, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 13]), cast(Simd.U8x16, [2_u8, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 13, 13, 14, 14, 15])]

// The same for four outputs, whose seven samples one load holds.
const ChromaByteOrder4: [2] Simd.U8x16 = [cast(Simd.U8x16, [0_u8, 1, 1, 2, 2, 3, 3, 4, 128, 128, 128, 128, 128, 128, 128, 128]), cast(Simd.U8x16, [2_u8, 3, 3, 4, 4, 5, 5, 6, 128, 128, 128, 128, 128, 128, 128, 128])]

// Where two rows narrowed into one vector hold each vertical tap pair of eight columns.
const RowPairByteOrder: Simd.U8x16 = cast(Simd.U8x16, [0_u8, 8, 1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15])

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
    return cast #bit(Simd.U16x8, Math.clamp(rounded, Simd.splat(0_s16), maxima))
}

// A single-axis 8-bit filter has no preliminary shift and fits signed 16 bits.
#[Swag.Inline]
private func finishLumaAxis8!{Final: bool}(samples: Simd.S16x8)->Simd.S16x8
{
    if Final
    {
        return cast #bit(Simd.S16x8, roundPrediction(samples, Simd.splat(32_s16), Simd.splat(255_s16), 6))
    }

    return samples
}

#[Swag.Inline]
private func roundPrediction(samples, rounding, maxima: Simd.S16x16, shift: u32)->Simd.U16x16
{
    let rounded = Simd.addSaturating(samples, rounding) >> shift
    return cast #bit(Simd.U16x16, Math.clamp(rounded, Simd.splatWide(0_s16), maxima))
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

// Filters eight luma outputs of an 8-bit row; `source` holds fifteen samples.
#[Swag.Inline]
private func filterLumaHorizontalBytes8(source: [*] const u16, pair0, pair1, pair2, pair3: Simd.S8x16)->Simd.S16x8
{
    let samples = Simd.packUnsigned(cast #bit(Simd.S16x8, Simd.load(source)), cast #bit(Simd.S16x8, Simd.load(source + 7)))
    var sum     = Simd.mulAddPairs(Simd.shuffle(samples, LumaByteOrder[0]), pair0)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, LumaByteOrder[1]), pair1)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, LumaByteOrder[2]), pair2)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, LumaByteOrder[3]), pair3)
    return sum
}

// Filters eight chroma outputs of an 8-bit row; `source` holds eleven samples.
#[Swag.Inline]
private func filterChromaHorizontalBytes8(source: [*] const u16, pair0, pair1: Simd.S8x16)->Simd.S16x8
{
    let samples = Simd.packUnsigned(cast #bit(Simd.S16x8, Simd.load(source)), cast #bit(Simd.S16x8, Simd.load(source + 3)))
    return Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder[0]), pair0) + Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder[1]), pair1)
}

// Filters four chroma outputs of an 8-bit row into the low lanes; `source` holds seven samples
// and the load reads an eighth.
#[Swag.Inline]
private func filterChromaHorizontalBytes4(source: [*] const u16, pair0, pair1: Simd.S8x16)->Simd.S16x8
{
    let words   = cast #bit(Simd.S16x8, Simd.load(source))
    let samples = Simd.packUnsigned(words, words)
    return Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder4[0]), pair0) + Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder4[1]), pair1)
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
private func filterLumaHorizontalBlock8!{Final: bool}(reference: [*] const u16, referenceStride: u64, destination: [*] s16, destinationStride, width: u64, height, fraction: u32)
{
    let b0   = LumaByteWeights[fraction, 0]
    let b1   = LumaByteWeights[fraction, 1]
    let b2   = LumaByteWeights[fraction, 2]
    let b3   = LumaByteWeights[fraction, 3]
    let taps = lumaTaps(fraction)
    var src  = reference
    var dst  = destination
    for height
    {
        var column = 0_u64
        while column + 8 <= width
        {
            let samples = filterLumaHorizontalBytes8(src + column, b0, b1, b2, b3)
            Simd.store(dst + column, finishLumaAxis8!{Final}(samples))
            column += 8
        }

        if column + 4 <= width
        {
            let samples = filterLumaUnsigned4(src + column, 1, taps, 0)
            storeLow4(dst + column, finishLumaAxis8!{Final}(samples))
        }

        src += referenceStride
        dst += destinationStride
    }
}

#[Swag.Inline]
private func rowPairLow(first, second: Simd.S16x8)->Simd.S16x8 => cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))

#[Swag.Inline]
private func rowPairHigh(first, second: Simd.S16x8)->Simd.S16x8 => cast #bit(Simd.S16x8, Simd.interleaveHigh(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))

#[Swag.Inline]
private func rowPairBytes(first, second: [*] const u16)->Simd.U8x16
{
    return Simd.shuffle(Simd.packUnsigned(cast #bit(Simd.S16x8, Simd.load(first)), cast #bit(Simd.S16x8, Simd.load(second))), RowPairByteOrder)
}

// Filters every other row of an eight-sample column strip of 8-bit reference rows vertically.
//
// The rows are narrowed two at a time into the byte pairs one multiply-add sums, and an output
// row shares three of its four pairs with the one two below it.
#[Swag.NoInline]
private func filterLumaParityBytes8!{Final: bool}(source: [*] const u16, stride: u64, out: [*] s16, outStride: u64, count: u32, pair0, pair1, pair2, pair3: Simd.S8x16)
{
    var cursor = source
    var sink   = out
    var a0     = rowPairBytes(cursor, cursor + stride)
    var a1     = rowPairBytes(cursor + 2 * stride, cursor + 3 * stride)
    var a2     = rowPairBytes(cursor + 4 * stride, cursor + 5 * stride)
    cursor += 6 * stride
    for count
    {
        let a3      = rowPairBytes(cursor, cursor + stride)
        let samples = Simd.mulAddPairs(a0, pair0) + Simd.mulAddPairs(a1, pair1) + Simd.mulAddPairs(a2, pair2) + Simd.mulAddPairs(a3, pair3)
        Simd.store(sink, finishLumaAxis8!{Final}(samples))
        a0     = a1
        a1     = a2
        a2     = a3
        cursor += 2 * stride
        sink   += 2 * outStride
    }
}

#[Swag.Inline]
private func filterLumaVerticalBlock8!{Final: bool}(reference: [*] const u16, referenceStride: u64, destination: [*] s16, destinationStride, width: u64, height, fraction: u32)
{
    let b0     = LumaByteWeights[fraction, 0]
    let b1     = LumaByteWeights[fraction, 1]
    let b2     = LumaByteWeights[fraction, 2]
    let b3     = LumaByteWeights[fraction, 3]
    var column = 0_u64
    while column + 8 <= width
    {
        filterLumaParityBytes8!{Final}(reference + column, referenceStride, destination + column, destinationStride, (height + 1) >> 1, b0, b1, b2, b3)
        filterLumaParityBytes8!{Final}(reference + column + referenceStride, referenceStride, destination + column + destinationStride, destinationStride, height >> 1, b0, b1, b2, b3)
        column += 8
    }

    if column + 4 <= width
    {
        let taps = lumaTaps(fraction)
        var src  = reference + column
        var dst  = destination + column
        for height
        {
            let samples = filterLumaUnsigned4(src, referenceStride, taps, 0)
            storeLow4(dst, finishLumaAxis8!{Final}(samples))
            src += referenceStride
            dst += destinationStride
        }
    }
}

// Filters every other row of an eight-sample column strip of the intermediate rows vertically.
//
// An output row and the one two below it share three of their four row pairs, so walking one row
// parity keeps those pairs interleaved and each output costs two loads, not eight. The second
// stage always shifts by six.
#[Swag.Inline]
private func filterLumaParitySigned8!{Bias: s32}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, count: u32, pair0, pair1, pair2, pair3: Simd.S16x8)
{
    var cursor = source
    var sink   = out
    let r0     = Simd.load(cursor)
    let r1     = Simd.load(cursor + stride)
    let r2     = Simd.load(cursor + 2 * stride)
    let r3     = Simd.load(cursor + 3 * stride)
    let r4     = Simd.load(cursor + 4 * stride)
    let r5     = Simd.load(cursor + 5 * stride)
    var a0l    = rowPairLow(r0, r1)
    var a0h    = rowPairHigh(r0, r1)
    var a1l    = rowPairLow(r2, r3)
    var a1h    = rowPairHigh(r2, r3)
    var a2l    = rowPairLow(r4, r5)
    var a2h    = rowPairHigh(r4, r5)
    cursor += 6 * stride
    for count
    {
        let r6   = Simd.load(cursor)
        let r7   = Simd.load(cursor + stride)
        let a3l  = rowPairLow(r6, r7)
        let a3h  = rowPairHigh(r6, r7)
        let low  = Simd.mulAddPairs(a0l, pair0) + Simd.mulAddPairs(a1l, pair1) + Simd.mulAddPairs(a2l, pair2) + Simd.mulAddPairs(a3l, pair3)
        let high = Simd.mulAddPairs(a0h, pair0) + Simd.mulAddPairs(a1h, pair1) + Simd.mulAddPairs(a2h, pair2) + Simd.mulAddPairs(a3h, pair3)
        if Bias != 0
        {
            Simd.store(sink, Simd.packSigned((low >> 6) - Simd.splat(Bias), (high >> 6) - Simd.splat(Bias)))
        }
        else
        {
            Simd.store(sink, Simd.packSigned(low >> 6, high >> 6))
        }

        a0l    = a1l
        a0h    = a1h
        a1l    = a2l
        a1h    = a2h
        a2l    = a3l
        a2h    = a3h
        cursor += 2 * stride
        sink   += 2 * outStride
    }
}

// Filters both parities of an eight-column strip with the same four coefficients.
#[Swag.NoInline]
private func filterLumaSignedBand8!{Bias: s32}(source: [*] const s16, step: u64, out: [*] s16, height, fraction: u32)
{
    let taps  = LumaPairWeights.buffer + cast(u64, fraction) * 4
    let pair0 = taps[0]
    let pair1 = taps[1]
    let pair2 = taps[2]
    let pair3 = taps[3]

    filterLumaParitySigned8!{Bias}(source, step, out, step, (height + 1) >> 1, pair0, pair1, pair2, pair3)
    filterLumaParitySigned8!{Bias}(source + step, step, out + step, step, height >> 1, pair0, pair1, pair2, pair3)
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

// Filters the columns the packed passes leave at the right of a block.
//
// A block is a multiple of four samples wide except for the two-sample chroma columns of the
// narrowest blocks, so the row loops carry no scalar tail: a call inside them, even one never
// taken, costs every row the registers the call may clobber.
#[Swag.NoInline]
private func filterTailColumns(source: [*] const s16, sourceStride, tapStep: u64, out: [*] s16, outStride, width: u64, rows: u32, luma: bool, fraction, shift: u32, bias: s32)
{
    let taps = luma ? 8_u64 : 4_u64
    for row in cast(u64, rows)
    {
        let line   = source + row * sourceStride
        var column = width & ~3_u64
        while column < width
        {
            var sum = 0_s32
            for tap in taps
            {
                let weight = luma ? LumaFilter[fraction, tap] : ChromaFilter[fraction, tap]
                sum += cast(s32, weight) * cast(s32, line[column + tap * tapStep])
            }

            out[row * outStride + column] = cast(s16, ((sum >> shift) - bias))
            column += 1
        }
    }
}

// Scales the whole-sample columns a packed copy leaves at the right of a block.
#[Swag.NoInline]
private func copyTailColumns(source: [*] const u16, sourceStride: u64, out: [*] s16, outStride, width: u64, rows, shift: u32)
{
    for row in cast(u64, rows)
    {
        var column = width & ~3_u64
        while column < width
        {
            out[row * outStride + column] = cast(s16, (cast(s32, source[row * sourceStride + column]) << shift))
            column += 1
        }
    }
}

// Rounds the prediction columns a packed pass leaves at the right of a block, of one list or of two.
#[Swag.NoInline]
private func combineTailColumns(first: [*] const s16, second: maybe [*] const s16, out: [*] u16, outStride, width: u64, rows: u32, offset: s32, shift: u32, maximum: s32)
{
    for row in cast(u64, rows)
    {
        var column = width & ~3_u64
        while column < width
        {
            let index = row * width + column
            var sum   = cast(s32, first[index]) + offset
            if second
            {
                sum += cast(s32, second[index])
            }

            out[row * outStride + column] = cast(u16, Math.clamp(sum >> shift, 0, maximum))
            column += 1
        }
    }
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

        for list in ListCount where (cast(u32, motion.predFlags) & (1_u32 << list)) != 0
        {
            if not .refList.frames[list, cast(u32, motion.refIdx[list])]
            {
                .usesMissingReference = true
                return
            }
        }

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

            if isDeepSample(component ? sps.bitDepthChroma : sps.bitDepthLuma)
            {
                .predictDeepInter(component, x, y, width, height, motion, weighted)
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

            // An unweighted prediction from one list can write the final block at an integer
            // position or after filtering one axis of an 8-bit luma block.
            if identityWeights and usesL0 != usesL1
            {
                let list  = usesL0 ? 0_u32 : 1_u32
                let mvX   = cast(s32, motion.mv[list, 0])
                let mvY   = cast(s32, motion.mv[list, 1])
                let xFrac = cast(u32, (mvX & motionMaskX))
                let yFrac = cast(u32, (mvY & motionMaskY))
                if not xFrac and not yFrac
                {
                    let reference = .refList.frames[list, cast(u32, motion.refIdx[list])]
                    if reference
                    {
                        .copyIntegerPrediction(reference, component, x + (mvX >> motionShiftX), y + (mvY >> motionShiftY), x, y, width, height)
                        continue
                    }
                }
                else if not component and
                        sps.bitDepthLuma == 8 and
                        (not xFrac or not yFrac) and
                        (width & 3) == 0
                {
                    let reference = .refList.frames[list, cast(u32, motion.refIdx[list])]
                    if reference and .tryPredictLumaAxis8(reference, x, y, width, height, mvX, mvY, xFrac, yFrac)
                    {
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
    mtd const gatherReference(frame: *Frame, component: u32, xInt, yInt: s32, width, height, before, taps: u32, destination: [*] u16, destinationStride: u64)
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

    #[Swag.NoInline]
    private mtd tryPredictLumaAxis8(frame: *Frame, x, y: s32, width, height: u32, mvX, mvY: s32, xFrac, yFrac: u32)->bool
    {
        let reference = lumaPaddedWindow(frame, x + (mvX >> 2), y + (mvY >> 2), width, height)
        if not reference
        {
            return false
        }

        let destination = cast([*] s16, .current!.lumaAtMutable(x, y))
        let stride      = .current.strideLuma
        let step        = cast(u64, width)
        if xFrac
        {
            filterLumaHorizontalBlock8!{true}(reference + 3 * frame.strideLuma, frame.strideLuma, destination, stride, step, height, xFrac)
        }
        else
        {
            filterLumaVerticalBlock8!{true}(reference + 3, frame.strideLuma, destination, stride, step, height, yFrac)
        }

        return true
    }

    // Interpolates one luma prediction block, clause 8.5.3.3.3.2.
    private mtd interpolateLuma(frame: *Frame, x, y: s32, width, height: u32, mvX, mvY: s16, list: u32)
    {
        let xInt  = x + (cast(s32, mvX) >> 2)
        let yInt  = y + (cast(s32, mvY) >> 2)
        let xFrac = cast(u32, (cast(s32, mvX) & 3))
        let yFrac = cast(u32, (cast(s32, mvY) & 3))

        let reference = lumaPaddedWindow(frame, xInt, yInt, width, height)
        if reference
        {
            .interpolateLumaWindow(reference, frame.strideLuma, width, height, xFrac, yFrac, list)
            return
        }

        .interpolateLumaGathered(frame, xInt, yInt, width, height, xFrac, yFrac, list)
    }

    // A complete reference already replicates its edge through the padding.
    #[Swag.Inline]
    private func lumaPaddedWindow(frame: *Frame, x, y: s32, width, height: u32)->maybe [*] const u16
    {
        let firstX = x - 3
        let firstY = y - 3
        let pad    = cast(s32, FramePadding)
        if firstX >= -pad and
           firstY >= -pad and
           firstX + cast(s32, width) + 7 <= cast(s32, frame.width) + pad and
           firstY + cast(s32, height) + 7 <= cast(s32, frame.height) + pad
        {
            return frame.lumaAt(firstX, firstY)
        }

        return null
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

        let step = cast(u64, width)
        var out  = cast([*] s16, ref .predBuffer[list, 0])
        if not xFrac and not yFrac
        {
            // The interpolation window includes four samples beyond the right edge, so an
            // eight-lane load is inside the window even when only four lanes are stored.
            var source = reference + 3 * referenceStride + 3
            if (step & 3) != 0
            {
                copyTailColumns(source, referenceStride, out, step, step, height, shift3)
            }

            for height
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(out + column, cast #bit(Simd.S16x8, Simd.load(source + column) << shift3))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(out + column, cast #bit(Simd.S16x8, Simd.load(source + column) << shift3))
                    column += 4
                }

                source += referenceStride
                out    += step
            }

            return
        }

        if not yFrac
        {
            var source = reference + 3 * referenceStride
            if (step & 3) != 0
            {
                filterTailColumns(cast([*] const s16, source), referenceStride, 1, out, step, step, height, true, xFrac, shift1, 0)
            }

            if bitDepth == 8
            {
                filterLumaHorizontalBlock8!{false}(source, referenceStride, out, step, step, height, xFrac)
            }
            else
            {
                for height
                {
                    var column = 0_u64
                    while column + 8 <= step
                    {
                        Simd.store(out + column, filterLumaHorizontal8(source + column, lumaTapsX.pair0, lumaTapsX.pair1, lumaTapsX.pair2, lumaTapsX.pair3, shift1))
                        column += 8
                    }

                    if column + 4 <= step
                    {
                        storeLow4(out + column, filterLumaUnsigned4(source + column, 1, lumaTapsX, shift1))
                        column += 4
                    }

                    source += referenceStride
                    out    += step
                }
            }

            return
        }

        if not xFrac
        {
            var source = reference + 3
            if (step & 3) != 0
            {
                filterTailColumns(cast([*] const s16, source), referenceStride, referenceStride, out, step, step, height, true, yFrac, shift1, 0)
            }

            if bitDepth == 8
            {
                filterLumaVerticalBlock8!{false}(source, referenceStride, out, step, step, height, yFrac)

                return
            }

            for height
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(out + column, filterLumaUnsigned8(source + column, referenceStride, lumaTapsY, shift1))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(out + column, filterLumaUnsigned4(source + column, referenceStride, lumaTapsY, shift1))
                    column += 4
                }

                source += referenceStride
                out    += step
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
        let x0        = lumaTapsX.pair0
        let x1        = lumaTapsX.pair1
        let x2        = lumaTapsX.pair2
        let x3        = lumaTapsX.pair3
        let step      = cast(u64, width)
        var source    = reference
        var middle    = intermediate
        if (step & 3) != 0
        {
            filterTailColumns(cast([*] const s16, source), referenceStride, 1, middle, step, step, height + 7, true, xFrac, shift1, 0)
        }

        if .activeSps!.bitDepthLuma == 8
        {
            let b0 = LumaByteWeights[xFrac, 0]
            let b1 = LumaByteWeights[xFrac, 1]
            let b2 = LumaByteWeights[xFrac, 2]
            let b3 = LumaByteWeights[xFrac, 3]
            for height + 7
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(middle + column, filterLumaHorizontalBytes8(source + column, b0, b1, b2, b3))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(middle + column, filterLumaUnsigned4(source + column, 1, lumaTapsX, shift1))
                    column += 4
                }

                source += referenceStride
                middle += step
            }
        }
        else
        {
            for height + 7
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(middle + column, filterLumaHorizontal8(source + column, x0, x1, x2, x3, shift1))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(middle + column, filterLumaUnsigned4(source + column, 1, lumaTapsX, shift1))
                    column += 4
                }

                source += referenceStride
                middle += step
            }
        }

        var out = cast([*] s16, ref .predBuffer[list, 0])
        middle = intermediate
        if (step & 3) != 0
        {
            filterTailColumns(middle, step, step, out, step, step, height, true, yFrac, shift2, Bias)
        }

        var column = 0_u64
        while column + 8 <= step
        {
            filterLumaSignedBand8!{Bias}(middle + column, step, out + column, height, yFrac)
            column += 8
        }

        if column + 4 <= step
        {
            let lumaTapsY = lumaTaps(yFrac)
            middle += column
            out    += column
            for height
            {
                storeLow4(out, filterLumaSigned4!{Bias}(middle, step, lumaTapsY, shift2))
                middle += step
                out    += step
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

        // Every pass walks its rows with pointers: a row is often a single group of samples, so
        // what a row costs beside its filter decides the cost of the block.
        let step = cast(u64, width)
        var out  = cast([*] s16, ref .predBuffer[list, 0])
        if not xFrac and not yFrac
        {
            var source = reference + referenceStride + 1
            if (step & 3) != 0
            {
                copyTailColumns(source, referenceStride, out, step, step, height, shift3)
            }

            for height
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(out + column, cast #bit(Simd.S16x8, Simd.load(source + column) << shift3))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(out + column, cast #bit(Simd.S16x8, cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, source + column)[0])) << shift3))
                    column += 4
                }

                source += referenceStride
                out    += step
            }

            return
        }

        if not yFrac
        {
            var source = reference + referenceStride
            if (step & 3) != 0
            {
                filterTailColumns(cast([*] const s16, source), referenceStride, 1, out, step, step, height, false, xFrac, shift1, 0)
            }

            if bitDepth == 8
            {
                let b0 = ChromaByteWeights[xFrac, 0]
                let b1 = ChromaByteWeights[xFrac, 1]
                for height
                {
                    var column = 0_u64
                    while column + 8 <= step
                    {
                        Simd.store(out + column, filterChromaHorizontalBytes8(source + column, b0, b1))
                        column += 8
                    }

                    if column + 4 <= step
                    {
                        storeLow4(out + column, filterChromaHorizontalBytes4(source + column, b0, b1))
                        column += 4
                    }

                    source += referenceStride
                    out    += step
                }
            }
            else
            {
                for height
                {
                    var column = 0_u64
                    while column + 8 <= step
                    {
                        Simd.store(out + column, filterChromaHorizontal8(source + column, chromaTapsX, shift1))
                        column += 8
                    }

                    if column + 4 <= step
                    {
                        storeLow4(out + column, filterChromaUnsigned4(source + column, 1, chromaTapsX, shift1))
                        column += 4
                    }

                    source += referenceStride
                    out    += step
                }
            }

            return
        }

        if not xFrac
        {
            var source = reference + 1
            if (step & 3) != 0
            {
                filterTailColumns(cast([*] const s16, source), referenceStride, referenceStride, out, step, step, height, false, yFrac, shift1, 0)
            }

            for height
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(out + column, filterChromaUnsigned8(source + column, referenceStride, chromaTapsY, shift1))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(out + column, filterChromaUnsigned4(source + column, referenceStride, chromaTapsY, shift1))
                    column += 4
                }

                source += referenceStride
                out    += step
            }

            return
        }

        // Intra and inter prediction do not overlap on a decoder. The chroma window is at
        // most 64 by 67 samples, including the three filter rows.
        let intermediate = cast([*] s16, ref .predSamples[0])
        var source       = reference
        var middle       = intermediate
        if (step & 3) != 0
        {
            filterTailColumns(cast([*] const s16, source), referenceStride, 1, middle, step, step, height + 3, false, xFrac, shift1, 0)
        }

        if bitDepth == 8
        {
            let b0 = ChromaByteWeights[xFrac, 0]
            let b1 = ChromaByteWeights[xFrac, 1]
            for height + 3
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(middle + column, filterChromaHorizontalBytes8(source + column, b0, b1))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(middle + column, filterChromaHorizontalBytes4(source + column, b0, b1))
                    column += 4
                }

                source += referenceStride
                middle += step
            }
        }
        else
        {
            for height + 3
            {
                var column = 0_u64
                while column + 8 <= step
                {
                    Simd.store(middle + column, filterChromaHorizontal8(source + column, chromaTapsX, shift1))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(middle + column, filterChromaUnsigned4(source + column, 1, chromaTapsX, shift1))
                    column += 4
                }

                source += referenceStride
                middle += step
            }
        }

        middle = intermediate
        if (step & 3) != 0
        {
            filterTailColumns(middle, step, step, out, step, step, height, false, yFrac, shift2, 0)
        }

        for height
        {
            var column = 0_u64
            while column + 8 <= step
            {
                Simd.store(out + column, filterChromaSigned8(middle + column, step, chromaTapsY, shift2))
                column += 8
            }

            if column + 4 <= step
            {
                storeLow4(out + column, filterChromaSigned4(middle + column, step, chromaTapsY, shift2))
                column += 4
            }

            middle += step
            out    += step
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

        let shift1     = Math.max(2_u32, 14 - bitDepth)
        let shift2     = Math.max(3_u32, 15 - bitDepth)
        let offset2    = (1_s32 << (shift2 - 1)) + bias0 + bias1
        let maxima     = Simd.splat(cast(s16, maximum))
        let maximaWide = Simd.splatWide(cast(s16, maximum))

        let step = cast(u64, width)
        var out  = destination
        if usesL0 and usesL1
        {
            let rounding     = Simd.splat(cast(s16, offset2))
            let roundingWide = Simd.splatWide(cast(s16, offset2))
            var first        = cast([*] const s16, ref .predBuffer[0, 0])
            var second       = cast([*] const s16, ref .predBuffer[1, 0])
            if (step & 3) != 0
            {
                combineTailColumns(first, second, out, stride, step, height, offset2, shift2, maximum)
            }

            for height
            {
                var column = 0_u64
                while column + 16 <= step
                {
                    Simd.store(out + column, roundPrediction(Simd.addSaturating(Simd.loadWide(first + column), Simd.loadWide(second + column)), roundingWide, maximaWide, shift2))
                    column += 16
                }

                if column + 8 <= step
                {
                    Simd.store(out + column, roundPrediction(Simd.addSaturating(Simd.load(first + column), Simd.load(second + column)), rounding, maxima, shift2))
                    column += 8
                }

                if column + 4 <= step
                {
                    storeLow4(out + column, roundPrediction(Simd.addSaturating(Simd.load(first + column), Simd.load(second + column)), rounding, maxima, shift2))
                    column += 4
                }

                first  += step
                second += step
                out    += stride
            }

            return
        }

        let offset1      = (1_s32 << (shift1 - 1)) + (usesL0 ? bias0 : bias1)
        let rounding     = Simd.splat(cast(s16, offset1))
        let roundingWide = Simd.splatWide(cast(s16, offset1))
        var pixels       = cast([*] const s16, ref .predBuffer[usesL0 ? 0 : 1, 0])
        if (step & 3) != 0
        {
            combineTailColumns(pixels, null, out, stride, step, height, offset1, shift1, maximum)
        }

        for height
        {
            var column = 0_u64
            while column + 16 <= step
            {
                Simd.store(out + column, roundPrediction(Simd.loadWide(pixels + column), roundingWide, maximaWide, shift1))
                column += 16
            }

            if column + 8 <= step
            {
                Simd.store(out + column, roundPrediction(Simd.load(pixels + column), rounding, maxima, shift1))
                column += 8
            }

            if column + 4 <= step
            {
                storeLow4(out + column, roundPrediction(Simd.load(pixels + column), rounding, maxima, shift1))
                column += 4
            }

            pixels += step
            out    += stride
        }
    }

    // Combines the interpolated lists with the weights the slice header carries, clause 8.5.3.3.4.3.
    private mtd combineWeighted(destination: [*] u16, stride: u64, component, width, height: u32, motion: *const PuMotion, usesL0, usesL1: bool, bitDepth: u32, maximum, bias0, bias1: s32)
    {
        let header      = ref .header
        let shift1      = Math.max(2_u32, 14 - bitDepth)
        let denom       = component == 0 ? header.lumaLog2WeightDenom : header.chromaLog2WeightDenom
        let log2Wd      = denom + shift1
        let offsetShift = .activeSps!.highPrecisionOffsets ? 0_u32 : bitDepth - 8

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
                    Simd.store(out + column, Simd.packUnsigned(Math.clamp(low, zeros, maxima), Math.clamp(high, zeros, maxima)))
                    column += 8
                }

                if column + 4 <= width
                {
                    let first  = Simd.load(ref .predBuffer[0, base + column])
                    let second = Simd.load(ref .predBuffer[1, base + column])
                    let low    = (Simd.widenLow(first) * weight[0] + Simd.widenLow(second) * weight[1] + rounding) >> (log2Wd + 1)
                    storeLow4(out + column, Simd.packUnsigned(Math.clamp(low, zeros, maxima), Math.clamp(low, zeros, maxima)))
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
                Simd.store(out + column, Simd.packUnsigned(Math.clamp(low, zeros, maxima), Math.clamp(high, zeros, maxima)))
                column += 8
            }

            if column + 4 <= width
            {
                let pixels = Simd.load(ref .predBuffer[list, base + column])
                let low    = ((Simd.widenLow(pixels) * weight[list] + rounding) >> log2Wd) + offset[list]
                storeLow4(out + column, Simd.packUnsigned(Math.clamp(low, zeros, maxima), Math.clamp(low, zeros, maxima)))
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
