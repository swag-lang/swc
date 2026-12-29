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

// The same tables for sixteen lanes, whose operations work within each half of the vector.
const LumaPairWeightsWide:   [4, 4] Simd.S16x16 = repeatHalves!{Simd.S16x16}(LumaPairWeights)
const ChromaPairWeightsWide: [8, 2] Simd.S16x16 = repeatHalves!{Simd.S16x16}(ChromaPairWeights)
const LumaByteWeightsWide:   [4, 4] Simd.S8x32  = repeatHalves!{Simd.S8x32}(LumaByteWeights)
const ChromaByteWeightsWide: [8, 2] Simd.S8x32  = repeatHalves!{Simd.S8x32}(ChromaByteWeights)
const LumaByteOrderWide:     [4] Simd.U8x32     = repeatEntryHalves!{Simd.U8x32}(LumaByteOrder)
const ChromaByteOrderWide:   [2] Simd.U8x32     = repeatEntryHalves!{Simd.U8x32}(ChromaByteOrder)
const RowPairByteOrderWide:  Simd.U8x32         = Simd.join(RowPairByteOrder, RowPairByteOrder)

// Repeats every vector of a table in both halves of a vector twice as wide.
#[Swag.ConstExpr]
private func repeatHalves!{W, V, Rows: u64, Pairs: u64}(table: [Rows, Pairs] V)->[Rows, Pairs] W
{
    var result: #returntype
    for row in Rows
    {
        for pair in Pairs
        {
            result[row, pair] = Simd.join(table[row, pair], table[row, pair])
        }
    }

    return result
}

#[Swag.ConstExpr]
private func repeatEntryHalves!{W, V, Count: u64}(table: [Count] V)->[Count] W
{
    var result: #returntype
    for index in Count
    {
        result[index] = Simd.join(table[index], table[index])
    }

    return result
}

// The taps of one filter, in the pair layout `pmaddwd` sums, read once for a whole block.
//
// The fraction a block is filtered at does not change inside it, and reading the table in the
// loop costs an address computation per pair per group of samples plus the register that holds
// it - which is a register the accumulators then spill to the frame to make room for.
struct LumaTaps!{V}
{
    pair0, pair1, pair2, pair3: V
}

struct ChromaTaps!{V}
{
    pair0, pair1: V
}

#[Swag.Inline]
{
    private func lumaTaps!{V}(table: [4, 4] V, fraction: u32)->LumaTaps!{V} => {table[fraction, 0], table[fraction, 1], table[fraction, 2], table[fraction, 3]}
    private func chromaTaps!{V}(table: [8, 2] V, fraction: u32)->ChromaTaps!{V} => {table[fraction, 0], table[fraction, 1]}

    // Reads as many samples as the vector has lanes. Samples of twelve bits fit signed lanes.
    private func lanesAt!{V}(source: [*] const s16)->V => cast([*] const V, source)[0]
}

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

#[Swag.Inline]
private func roundPrediction(samples, rounding, maxima: Simd.S16x16, shift: u32)->Simd.U16x16
{
    let rounded = Simd.addSaturating(samples, rounding) >> shift
    return cast #bit(Simd.U16x16, Math.clamp(rounded, Simd.splatWide(0_s16), maxima))
}

// A single-axis 8-bit filter has no preliminary shift and fits signed 16 bits.
#[Swag.Inline]
{
    private func roundLumaAxis8(samples: Simd.S16x8)->Simd.S16x8   => cast #bit(Simd.S16x8, roundPrediction(samples, Simd.splat(32_s16), Simd.splat(255_s16), 6))
    private func roundLumaAxis8(samples: Simd.S16x16)->Simd.S16x16 => cast #bit(Simd.S16x16, roundPrediction(samples, Simd.splatWide(32_s16), Simd.splatWide(255_s16), 6))
    private func finishLumaAxis8!{Final: bool, V}(samples: V)->V   => Final ? roundLumaAxis8(samples) : samples
}

// Pairs the samples of two rows column by column, the first or the second half of each eight.
#[Swag.Inline]
{
    private func rowPairLow(first, second: Simd.S16x8)->Simd.S16x8    => cast #bit(Simd.S16x8, Simd.interleaveLow(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
    private func rowPairHigh(first, second: Simd.S16x8)->Simd.S16x8   => cast #bit(Simd.S16x8, Simd.interleaveHigh(cast #bit(Simd.U16x8, first), cast #bit(Simd.U16x8, second)))
    private func rowPairLow(first, second: Simd.S16x16)->Simd.S16x16  => cast #bit(Simd.S16x16, Simd.interleaveLow(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second)))
    private func rowPairHigh(first, second: Simd.S16x16)->Simd.S16x16 => cast #bit(Simd.S16x16, Simd.interleaveHigh(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second)))

    // The same of 8-bit samples, narrowed to the byte pairs one multiply-add sums.
    private func rowPairBytes(first, second: Simd.S16x8)->Simd.U8x16  => Simd.shuffle(Simd.packUnsigned(first, second), RowPairByteOrder)
    private func rowPairBytes(first, second: Simd.S16x16)->Simd.U8x32 => Simd.shuffle(Simd.packUnsigned(first, second), RowPairByteOrderWide)
}

// Filters four outputs into the low lanes, along rows with a `stride` of one or along columns.
#[Swag.Inline]
private func filterLuma4!{Bias: s32}(source: [*] const s16, stride: u64, taps: LumaTaps!{Simd.S16x8}, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(rowPairLow(Simd.load(source), Simd.load(source + stride)), taps.pair0)
    sum += Simd.mulAddPairs(rowPairLow(Simd.load(source + 2 * stride), Simd.load(source + 3 * stride)), taps.pair1)
    sum += Simd.mulAddPairs(rowPairLow(Simd.load(source + 4 * stride), Simd.load(source + 5 * stride)), taps.pair2)
    sum += Simd.mulAddPairs(rowPairLow(Simd.load(source + 6 * stride), Simd.load(source + 7 * stride)), taps.pair3)
    let filtered = (sum >> shift) - Bias
    return Simd.packSigned(filtered, filtered)
}

#[Swag.Inline]
private func filterChroma4(source: [*] const s16, stride: u64, taps: ChromaTaps!{Simd.S16x8}, shift: u32)->Simd.S16x8
{
    var sum = Simd.mulAddPairs(rowPairLow(Simd.load(source), Simd.load(source + stride)), taps.pair0)
    sum += Simd.mulAddPairs(rowPairLow(Simd.load(source + 2 * stride), Simd.load(source + 3 * stride)), taps.pair1)
    return Simd.packSigned(sum >> shift, sum >> shift)
}

// Horizontal tap pairs are adjacent in memory. Compute even and odd outputs separately so
// the filter only interleaves the sums, after multiplying the samples by their weights.
#[Swag.Inline]
private func interleaveHorizontal(even, odd: Simd.S32x4, shift: u32)->Simd.S16x8
{
    let a    = cast #bit(Simd.U32x4, even)
    let b    = cast #bit(Simd.U32x4, odd)
    let low  = cast #bit(Simd.S32x4, Simd.interleaveLow(a, b))
    let high = cast #bit(Simd.S32x4, Simd.interleaveHigh(a, b))
    return Simd.packSigned(low >> shift, high >> shift)
}

#[Swag.Inline]
private func interleaveHorizontal(even, odd: Simd.S32x8, shift: u32)->Simd.S16x16
{
    let a    = cast #bit(Simd.U32x8, even)
    let b    = cast #bit(Simd.U32x8, odd)
    let low  = cast #bit(Simd.S32x8, Simd.interleaveLow(a, b))
    let high = cast #bit(Simd.S32x8, Simd.interleaveHigh(a, b))
    return Simd.packSigned(low >> shift, high >> shift)
}

// Filters one vector of luma outputs of a row, which reads seven samples more than it has lanes.
#[Swag.Inline]
private func filterLumaRow!{V}(source: [*] const s16, taps: LumaTaps!{V}, shift: u32)->V
{
    var even = Simd.mulAddPairs(lanesAt!{V}(source), taps.pair0)
    var odd  = Simd.mulAddPairs(lanesAt!{V}(source + 1), taps.pair0)
    even += Simd.mulAddPairs(lanesAt!{V}(source + 2), taps.pair1)
    odd  += Simd.mulAddPairs(lanesAt!{V}(source + 3), taps.pair1)
    even += Simd.mulAddPairs(lanesAt!{V}(source + 4), taps.pair2)
    odd  += Simd.mulAddPairs(lanesAt!{V}(source + 5), taps.pair2)
    even += Simd.mulAddPairs(lanesAt!{V}(source + 6), taps.pair3)
    odd  += Simd.mulAddPairs(lanesAt!{V}(source + 7), taps.pair3)
    return interleaveHorizontal(even, odd, shift)
}

#[Swag.Inline]
private func filterChromaRow!{V}(source: [*] const s16, taps: ChromaTaps!{V}, shift: u32)->V
{
    let even = Simd.mulAddPairs(lanesAt!{V}(source), taps.pair0) + Simd.mulAddPairs(lanesAt!{V}(source + 2), taps.pair1)
    let odd  = Simd.mulAddPairs(lanesAt!{V}(source + 1), taps.pair0) + Simd.mulAddPairs(lanesAt!{V}(source + 3), taps.pair1)
    return interleaveHorizontal(even, odd, shift)
}

// The same for 8-bit samples. The second load overlaps the first, see [[LumaByteOrder]].
#[Swag.Inline]
private func filterLumaRowBytes!{V, B, O}(source: [*] const s16, taps: LumaTaps!{B}, order: [4] O)->V
{
    let samples = Simd.packUnsigned(lanesAt!{V}(source), lanesAt!{V}(source + 7))
    var sum     = Simd.mulAddPairs(Simd.shuffle(samples, order[0]), taps.pair0)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, order[1]), taps.pair1)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, order[2]), taps.pair2)
    sum += Simd.mulAddPairs(Simd.shuffle(samples, order[3]), taps.pair3)
    return sum
}

#[Swag.Inline]
private func filterChromaRowBytes!{V, B, O}(source: [*] const s16, taps: ChromaTaps!{B}, order: [2] O)->V
{
    let samples = Simd.packUnsigned(lanesAt!{V}(source), lanesAt!{V}(source + 3))
    return Simd.mulAddPairs(Simd.shuffle(samples, order[0]), taps.pair0) + Simd.mulAddPairs(Simd.shuffle(samples, order[1]), taps.pair1)
}

// Filters four chroma outputs of an 8-bit row into the low lanes; `source` holds seven samples
// and the load reads an eighth.
#[Swag.Inline]
private func filterChromaRowBytes4(source: [*] const s16, taps: ChromaTaps!{Simd.S8x16})->Simd.S16x8
{
    let words   = Simd.load(source)
    let samples = Simd.packUnsigned(words, words)
    return Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder4[0]), taps.pair0) + Simd.mulAddPairs(Simd.shuffle(samples, ChromaByteOrder4[1]), taps.pair1)
}

// Filters luma rows horizontally. A shift of zero says that the samples have eight bits, and
// only those can be `Final`, rounded to samples again.
#[Swag.NoInline]
private func filterLumaRows!{Final: bool}(reference: [*] const u16, referenceStride: u64, destination: [*] s16, destinationStride, width: u64, height, fraction, shift: u32)
{
    var source = cast([*] const s16, reference)
    var out    = destination
    if (width & 3) != 0
    {
        filterTailColumns(source, referenceStride, 1, out, destinationStride, width, height, true, fraction, shift, 0)
    }

    let taps = lumaTaps(LumaPairWeights, fraction)
    if not shift
    {
        let bytes     = lumaTaps(LumaByteWeights, fraction)
        let bytesWide = lumaTaps(LumaByteWeightsWide, fraction)
        for _ in height
        {
            var column = 0_u64
            while column + 16 <= width
            {
                Simd.store(out + column, finishLumaAxis8!{Final}(filterLumaRowBytes!{Simd.S16x16}(source + column, bytesWide, LumaByteOrderWide)))
                column += 16
            }

            if column + 8 <= width
            {
                Simd.store(out + column, finishLumaAxis8!{Final}(filterLumaRowBytes!{Simd.S16x8}(source + column, bytes, LumaByteOrder)))
                column += 8
            }

            if column + 4 <= width
            {
                storeLow4(out + column, finishLumaAxis8!{Final}(filterLuma4!{0}(source + column, 1, taps, 0)))
            }

            source += referenceStride
            out    += destinationStride
        }

        return
    }

    let tapsWide = lumaTaps(LumaPairWeightsWide, fraction)
    for _ in height
    {
        var column = 0_u64
        while column + 16 <= width
        {
            Simd.store(out + column, filterLumaRow(source + column, tapsWide, shift))
            column += 16
        }

        if column + 8 <= width
        {
            Simd.store(out + column, filterLumaRow(source + column, taps, shift))
            column += 8
        }

        if column + 4 <= width
        {
            storeLow4(out + column, filterLuma4!{0}(source + column, 1, taps, shift))
        }

        source += referenceStride
        out    += destinationStride
    }
}

// Filters chroma rows horizontally. A shift of zero says that the samples have eight bits.
#[Swag.NoInline]
private func filterChromaRows(reference: [*] const u16, referenceStride: u64, destination: [*] s16, width: u64, height, fraction, shift: u32)
{
    var source = cast([*] const s16, reference)
    var out    = destination
    if (width & 3) != 0
    {
        filterTailColumns(source, referenceStride, 1, out, width, width, height, false, fraction, shift, 0)
    }

    if not shift
    {
        let bytes     = chromaTaps(ChromaByteWeights, fraction)
        let bytesWide = chromaTaps(ChromaByteWeightsWide, fraction)
        for _ in height
        {
            var column = 0_u64
            while column + 16 <= width
            {
                Simd.store(out + column, filterChromaRowBytes!{Simd.S16x16}(source + column, bytesWide, ChromaByteOrderWide))
                column += 16
            }

            if column + 8 <= width
            {
                Simd.store(out + column, filterChromaRowBytes!{Simd.S16x8}(source + column, bytes, ChromaByteOrder))
                column += 8
            }

            if column + 4 <= width
            {
                storeLow4(out + column, filterChromaRowBytes4(source + column, bytes))
            }

            source += referenceStride
            out    += width
        }

        return
    }

    let taps     = chromaTaps(ChromaPairWeights, fraction)
    let tapsWide = chromaTaps(ChromaPairWeightsWide, fraction)
    for _ in height
    {
        var column = 0_u64
        while column + 16 <= width
        {
            Simd.store(out + column, filterChromaRow(source + column, tapsWide, shift))
            column += 16
        }

        if column + 8 <= width
        {
            Simd.store(out + column, filterChromaRow(source + column, taps, shift))
            column += 8
        }

        if column + 4 <= width
        {
            storeLow4(out + column, filterChroma4(source + column, 1, taps, shift))
        }

        source += referenceStride
        out    += width
    }
}

// Filters every other row of a column strip as wide as the vector.
//
// An output row and the one two below it share three of their four row pairs, so walking one row
// parity keeps those pairs interleaved and each output costs two loads, not eight.
#[Swag.Inline]
private func filterLumaParity!{V, Bias: s32}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, count: u32, taps: LumaTaps!{V}, shift: u32)
{
    var cursor = source
    var sink   = out
    let r0     = lanesAt!{V}(cursor)
    let r1     = lanesAt!{V}(cursor + stride)
    let r2     = lanesAt!{V}(cursor + 2 * stride)
    let r3     = lanesAt!{V}(cursor + 3 * stride)
    let r4     = lanesAt!{V}(cursor + 4 * stride)
    let r5     = lanesAt!{V}(cursor + 5 * stride)
    var a0l    = rowPairLow(r0, r1)
    var a0h    = rowPairHigh(r0, r1)
    var a1l    = rowPairLow(r2, r3)
    var a1h    = rowPairHigh(r2, r3)
    var a2l    = rowPairLow(r4, r5)
    var a2h    = rowPairHigh(r4, r5)
    cursor += 6 * stride
    for _ in count
    {
        let r6   = lanesAt!{V}(cursor)
        let r7   = lanesAt!{V}(cursor + stride)
        let a3l  = rowPairLow(r6, r7)
        let a3h  = rowPairHigh(r6, r7)
        let low  = Simd.mulAddPairs(a0l, taps.pair0) + Simd.mulAddPairs(a1l, taps.pair1) + Simd.mulAddPairs(a2l, taps.pair2) + Simd.mulAddPairs(a3l, taps.pair3)
        let high = Simd.mulAddPairs(a0h, taps.pair0) + Simd.mulAddPairs(a1h, taps.pair1) + Simd.mulAddPairs(a2h, taps.pair2) + Simd.mulAddPairs(a3h, taps.pair3)
        if Bias != 0
        {
            Simd.store(sink, Simd.packSigned((low >> shift) - Bias, (high >> shift) - Bias))
        }
        else
        {
            Simd.store(sink, Simd.packSigned(low >> shift, high >> shift))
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

// The same for 8-bit samples, narrowed two rows at a time into the byte pairs one multiply-add sums.
#[Swag.Inline]
private func filterLumaParityBytes!{V, B, Final: bool}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, count: u32, taps: LumaTaps!{B})
{
    var cursor = source
    var sink   = out
    var a0     = rowPairBytes(lanesAt!{V}(cursor), lanesAt!{V}(cursor + stride))
    var a1     = rowPairBytes(lanesAt!{V}(cursor + 2 * stride), lanesAt!{V}(cursor + 3 * stride))
    var a2     = rowPairBytes(lanesAt!{V}(cursor + 4 * stride), lanesAt!{V}(cursor + 5 * stride))
    cursor += 6 * stride
    for _ in count
    {
        let a3      = rowPairBytes(lanesAt!{V}(cursor), lanesAt!{V}(cursor + stride))
        let samples = Simd.mulAddPairs(a0, taps.pair0) + Simd.mulAddPairs(a1, taps.pair1) + Simd.mulAddPairs(a2, taps.pair2) + Simd.mulAddPairs(a3, taps.pair3)
        Simd.store(sink, finishLumaAxis8!{Final}(samples))
        a0     = a1
        a1     = a2
        a2     = a3
        cursor += 2 * stride
        sink   += 2 * outStride
    }
}

// Filters both row parities of a column strip as wide as the vector.
#[Swag.NoInline]
private func filterLumaStrip!{V, Bias: s32}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, height: u32, taps: LumaTaps!{V}, shift: u32)
{
    filterLumaParity!{V, Bias}(source, stride, out, outStride, (height + 1) >> 1, taps, shift)
    filterLumaParity!{V, Bias}(source + stride, stride, out + outStride, outStride, height >> 1, taps, shift)
}

#[Swag.NoInline]
private func filterLumaStripBytes!{V, B, Final: bool}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, height: u32, taps: LumaTaps!{B})
{
    filterLumaParityBytes!{V, B, Final}(source, stride, out, outStride, (height + 1) >> 1, taps)
    filterLumaParityBytes!{V, B, Final}(source + stride, stride, out + outStride, outStride, height >> 1, taps)
}

// Filters luma columns vertically, from samples or from the rows that [[filterLumaRows]] made.
#[Swag.Inline]
private func filterLumaColumns!{Bias: s32}(source: [*] const s16, sourceStride: u64, out: [*] s16, width: u64, height, fraction, shift: u32)
{
    if (width & 3) != 0
    {
        filterTailColumns(source, sourceStride, sourceStride, out, width, width, height, true, fraction, shift, Bias)
    }

    var column = 0_u64
    while column + 16 <= width
    {
        filterLumaStrip!{Simd.S16x16, Bias}(source + column, sourceStride, out + column, width, height, lumaTaps(LumaPairWeightsWide, fraction), shift)
        column += 16
    }

    if column + 8 <= width
    {
        filterLumaStrip!{Simd.S16x8, Bias}(source + column, sourceStride, out + column, width, height, lumaTaps(LumaPairWeights, fraction), shift)
        column += 8
    }

    if column + 4 <= width
    {
        let taps = lumaTaps(LumaPairWeights, fraction)
        var line = source + column
        var sink = out + column
        for _ in height
        {
            storeLow4(sink, filterLuma4!{Bias}(line, sourceStride, taps, shift))
            line += sourceStride
            sink += width
        }
    }
}

// Filters the luma columns of 8-bit samples vertically.
#[Swag.Inline]
private func filterLumaColumnsBytes!{Final: bool}(reference: [*] const u16, referenceStride: u64, destination: [*] s16, destinationStride, width: u64, height, fraction: u32)
{
    let source = cast([*] const s16, reference)
    var column = 0_u64
    while column + 16 <= width
    {
        filterLumaStripBytes!{Simd.S16x16, Simd.S8x32, Final}(source + column, referenceStride, destination + column, destinationStride, height, lumaTaps(LumaByteWeightsWide, fraction))
        column += 16
    }

    if column + 8 <= width
    {
        filterLumaStripBytes!{Simd.S16x8, Simd.S8x16, Final}(source + column, referenceStride, destination + column, destinationStride, height, lumaTaps(LumaByteWeights, fraction))
        column += 8
    }

    if column + 4 <= width
    {
        let taps = lumaTaps(LumaPairWeights, fraction)
        var line = source + column
        var out  = destination + column
        for _ in height
        {
            storeLow4(out, finishLumaAxis8!{Final}(filterLuma4!{0}(line, referenceStride, taps, 0)))
            line += referenceStride
            out  += destinationStride
        }
    }
}

// Filters a chroma column strip as wide as the vector.
//
// Each row pairs with the one above it once, and serves as the first pair of one output and as
// the second pair of the output two rows above.
#[Swag.Inline]
private func filterChromaStrip!{V}(source: [*] const s16, stride: u64, out: [*] s16, outStride: u64, height: u32, taps: ChromaTaps!{V}, shift: u32)
{
    let r0     = lanesAt!{V}(source)
    let r1     = lanesAt!{V}(source + stride)
    var last   = lanesAt!{V}(source + 2 * stride)
    var a0l    = rowPairLow(r0, r1)
    var a0h    = rowPairHigh(r0, r1)
    var a1l    = rowPairLow(r1, last)
    var a1h    = rowPairHigh(r1, last)
    var cursor = source + 3 * stride
    var sink   = out
    for _ in height
    {
        let row  = lanesAt!{V}(cursor)
        let a2l  = rowPairLow(last, row)
        let a2h  = rowPairHigh(last, row)
        let low  = Simd.mulAddPairs(a0l, taps.pair0) + Simd.mulAddPairs(a2l, taps.pair1)
        let high = Simd.mulAddPairs(a0h, taps.pair0) + Simd.mulAddPairs(a2h, taps.pair1)
        Simd.store(sink, Simd.packSigned(low >> shift, high >> shift))
        a0l    = a1l
        a0h    = a1h
        a1l    = a2l
        a1h    = a2h
        last   = row
        cursor += stride
        sink   += outStride
    }
}

// Filters chroma columns vertically, from samples or from the rows that [[filterChromaRows]] made.
#[Swag.NoInline]
private func filterChromaColumns(source: [*] const s16, sourceStride: u64, out: [*] s16, width: u64, height, fraction, shift: u32)
{
    if (width & 3) != 0
    {
        filterTailColumns(source, sourceStride, sourceStride, out, width, width, height, false, fraction, shift, 0)
    }

    let taps   = chromaTaps(ChromaPairWeights, fraction)
    var column = 0_u64
    if width >= 16
    {
        let tapsWide = chromaTaps(ChromaPairWeightsWide, fraction)
        while column + 16 <= width
        {
            filterChromaStrip(source + column, sourceStride, out + column, width, height, tapsWide, shift)
            column += 16
        }
    }

    if column + 8 <= width
    {
        filterChromaStrip(source + column, sourceStride, out + column, width, height, taps, shift)
        column += 8
    }

    if column + 4 <= width
    {
        var line = source + column
        var sink = out + column
        for _ in height
        {
            storeLow4(sink, filterChroma4(line, sourceStride, taps, shift))
            line += sourceStride
            sink += width
        }
    }
}

// Scales whole samples to the precision of the filters.
#[Swag.NoInline]
private func scaleRows(reference: [*] const u16, referenceStride: u64, destination: [*] s16, width: u64, height, shift: u32)
{
    var source = reference
    var out    = destination
    if (width & 3) != 0
    {
        copyTailColumns(source, referenceStride, out, width, width, height, shift)
    }

    for _ in height
    {
        var column = 0_u64
        while column + 16 <= width
        {
            Simd.store(out + column, cast #bit(Simd.S16x16, Simd.loadWide(source + column) << shift))
            column += 16
        }

        if column + 8 <= width
        {
            Simd.store(out + column, cast #bit(Simd.S16x8, Simd.load(source + column) << shift))
            column += 8
        }

        if column + 4 <= width
        {
            storeLow4(out + column, cast #bit(Simd.S16x8, cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, source + column)[0])) << shift))
        }

        source += referenceStride
        out    += width
    }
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

// Asks the cache for the reference samples that lie one coding tree block to the right of a block.
//
// Neighbours tend to move alike, and a 4K reference is long out of the caches: each row of a block
// is then a miss that the filters wait for. A prefetch never faults, so nothing is clamped.
#[Swag.NoInline]
private func prefetchBeside(frame: *Frame, x, y, width, height: s32)
{
    func prefetchRows(plane: [*] const u16, stride: u64, x, y, width, height: s32)
    {
        const LineBytes = 64_u64
        let row   = plane + (cast(s64, y) + FramePadding) * cast(s64, stride) + x + FramePadding
        var first = cast(u64, row)
        let bytes = cast(u64, width) * #sizeof(u16)
        for _ in height
        {
            // A line belongs to the block that holds its first sample, so blocks side by side ask once.
            var line = (first + LineBytes - 1) & ~(LineBytes - 1)
            while line < first + bytes
            {
                Swag.prefetch(cast([*] const u8, line))
                line += LineBytes
            }

            first += stride * #sizeof(u16)
        }
    }

    prefetchRows(frame.luma.storage(), frame.strideLuma, x + PrefetchDistance, y, width, height)
    if frame.chromaWidth
    {
        let cx = (x + PrefetchDistance) / cast(s32, frame.subWidthC)
        let cy = y / cast(s32, frame.subHeightC)
        let cw = width / cast(s32, frame.subWidthC)
        let ch = height / cast(s32, frame.subHeightC)
        prefetchRows(frame.chromaB.storage(), frame.strideChroma, cx, cy, cw, ch)
        prefetchRows(frame.chromaR.storage(), frame.strideChroma, cx, cy, cw, ch)
    }
}

private const PrefetchDistance = 64_s32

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

        for list in ListCount where (cast(u32, motion.predFlags) & (1_u32 << list)) != 0
        {
            let reference = unwrap .refList.frames[list, cast(u32, motion.refIdx[list])]
            prefetchBeside(reference, xPb + (cast(s32, motion.mv[list, 0]) >> 2), yPb + (cast(s32, motion.mv[list, 1]) >> 2), nPbW, nPbH)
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
                while column + 16 <= width
                {
                    Simd.store(out + column, Simd.average(Simd.loadWide(line0 + column), Simd.loadWide(line1 + column)))
                    column += 16
                }

                if column + 8 <= width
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
                for _ in rows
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
            filterLumaRows!{true}(reference + 3 * frame.strideLuma, frame.strideLuma, destination, stride, step, height, xFrac, 0)
        }
        else
        {
            filterLumaColumnsBytes!{true}(reference + 3, frame.strideLuma, destination, stride, step, height, yFrac)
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

        let step = cast(u64, width)
        let out  = cast([*] s16, ref .predBuffer[list, 0])
        if not xFrac and not yFrac
        {
            scaleRows(reference + 3 * referenceStride + 3, referenceStride, out, step, height, shift3)
            return
        }

        if not yFrac
        {
            filterLumaRows!{false}(reference + 3 * referenceStride, referenceStride, out, step, step, height, xFrac, shift1)
            return
        }

        if not xFrac
        {
            if bitDepth == 8 and (step & 3) == 0
            {
                filterLumaColumnsBytes!{false}(reference + 3, referenceStride, out, step, step, height, yFrac)
            }
            else
            {
                filterLumaColumns!{0}(cast([*] const s16, reference + 3), referenceStride, out, step, height, yFrac, shift1)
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
        let step = cast(u64, width)
        filterLumaRows!{false}(reference, referenceStride, intermediate, step, step, height + 7, xFrac, Math.min(4_u32, .activeSps!.bitDepthLuma - 8))
        filterLumaColumns!{Bias}(intermediate, step, cast([*] s16, ref .predBuffer[list, 0]), step, height, yFrac, 6)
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
        let shift3   = Math.max(2_u32, 14 - bitDepth)

        let step = cast(u64, width)
        let out  = cast([*] s16, ref .predBuffer[list, 0])
        if not xFrac and not yFrac
        {
            scaleRows(reference + referenceStride + 1, referenceStride, out, step, height, shift3)
            return
        }

        if not yFrac
        {
            filterChromaRows(reference + referenceStride, referenceStride, out, step, height, xFrac, shift1)
            return
        }

        if not xFrac
        {
            filterChromaColumns(cast([*] const s16, reference + 1), referenceStride, out, step, height, yFrac, shift1)
            return
        }

        // Intra and inter prediction do not overlap on a decoder. The chroma window is at
        // most 64 by 67 samples, including the three filter rows.
        let intermediate = cast([*] s16, ref .predSamples[0])
        filterChromaRows(reference, referenceStride, intermediate, step, height + 3, xFrac, shift1)
        filterChromaColumns(intermediate, step, out, step, height, yFrac, 6)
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

            for _ in height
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

        for _ in height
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
