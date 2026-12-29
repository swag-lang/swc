//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns inverse quantisation and the inverse transform.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg4
#global internal

using Core, Core.Math

// What a reconstructed coefficient may reach for eight-bit samples, clause 7.4.4.4.
const CoefficientFloor = -2048_s32
const CoefficientCeil  = 2047_s32

// The step the direct-current coefficient of an intra block is quantised with, Table 7-1.
//
// It is a formula rather than a table, and it differs between the two components.
func dcScaler(isLuma: bool, quant: u32)->u32
{
    if isLuma
    {
        if quant < 5
        {
            return 8
        }

        if quant < 9
        {
            return 2 * quant
        }

        if quant < 25
        {
            return quant + 8
        }

        return 2 * quant - 16
    }

    if quant < 5
    {
        return 8
    }

    if quant < 25
    {
        return (quant + 13) / 2
    }

    return quant - 6
}

// The H.263 method of clause 7.4.4.2 for an intra block stored in pairs, which keeps its
// direct-current coefficient as it is.
//
// Sixteen bits hold every level but not every product. A magnitude is first bounded where its
// product already passes the coefficient range, which the final bound then cuts to the same
// value the full product would take.
func dequantisePaired(block: *[64] s16, quant: u32)
{
    let dc    = (deref block)[0]
    let step  = cast(s16, quant * 2)
    let limit = Simd.splatWide(cast(s16, (-CoefficientFloor / cast(s32, step)) + 1))
    let bias  = Simd.splatWide(cast(s16, quant - (quant & 1 ? 0 : 1)))
    let zero  = Simd.splatWide(0_s16)
    let lower = Simd.splatWide(cast(s16, CoefficientFloor))
    let upper = Simd.splatWide(cast(s16, CoefficientCeil))
    for part in 4_u64
    {
        let levels    = Slice.loadAt!{Simd.S16x16}(deref block, part * 16)
        let sign      = levels >> 15_u32
        let magnitude = Math.min(Math.abs(levels), limit) * Simd.splatWide(step) + bias
        let scaled    = ((magnitude ^ sign) - sign) & cast #bit(Simd.S16x16, levels != zero)
        Slice.storeAt(deref block, part * 16, Math.clamp(scaled, lower, upper))
    }

    (deref block)[0] = dc
}

// The MPEG method of clause 7.4.4.1 for a block stored in pairs, with `weights` laid out the
// same way. An `intra` block keeps its direct-current coefficient as it is; a predicted one has
// its parity repaired, clause 7.4.4.5, which every decoder in the field leaves out of intra
// blocks, so a stream encoded against one of those reconstructs wrongly if they are repaired too.
//
// The weight times a five-bit quantiser fits sixteen bits, and the product with a magnitude is
// taken in two halves: any bit in the high one already passes the coefficient range.
func dequantiseWeightedPaired(block: *[64] s16, weights: *const ([64] u16), quant: u32, intra: bool)
{
    let dc    = (deref block)[0]
    let step  = Simd.splatWide(cast(u16, quant))
    let odd   = Simd.splatWide(intra ? 0_u16 : 1_u16)
    let twice = intra ? 0_u32 : 1_u32
    let shift = intra ? 3_u32 : 4_u32
    let bound = Simd.splatWide(cast(u16, -CoefficientFloor))
    let upper = Simd.splatWide(cast(s16, CoefficientCeil))
    let none  = Simd.splatWide(0_u16)
    let zero  = Simd.splatWide(0_s16)
    var parity: Simd.U16x16
    for part in 4_u64
    {
        let levels    = Slice.loadAt!{Simd.S16x16}(deref block, part * 16)
        let sign      = levels >> 15_u32
        let magnitude = (cast #bit(Simd.U16x16, Math.abs(levels)) << twice) + odd
        let scale     = Slice.loadAt!{Simd.U16x16}(deref weights, part * 16) * step
        let passed    = cast #bit(Simd.U16x16, Simd.mulHigh(magnitude, scale) != none)
        let value     = cast #bit(Simd.S16x16, Math.min(((magnitude * scale) >> shift) | passed, bound))
        let scaled    = ((value ^ sign) - sign) & cast #bit(Simd.S16x16, levels != zero)
        let result    = Math.min(scaled, upper)

        // The low bit of an XOR matches the low bit of the sum.
        parity ^= cast #bit(Simd.U16x16, result)
        Slice.storeAt(deref block, part * 16, result)
    }

    if intra
    {
        (deref block)[0] = dc
    }
    else if not (Simd.bitwiseXor(parity) & 1)
    {
        (deref block)[63] ^= 1
    }
}

// The weights of the eight-point transform, `cos(k * pi / 16) * sqrt(2)` in fourteen fractional
// bits, with the rounding and the shifts of its two passes.
//
// These are the constants of FFmpeg's `simple_idct`, the transform its MPEG-4 encoder and decoder
// both run, so a stream from that encoder reconstructs without the drift two different
// transforms accumulate along a chain of predicted pictures. Clause A.1 asks only for the
// IEEE 1180 accuracy, which this transform has.
const IdctW1 = 22725_s32
const IdctW2 = 21407_s32
const IdctW3 = 19266_s32
const IdctW4 = 16383_s32
const IdctW5 = 12873_s32
const IdctW6 = 8867_s32
const IdctW7 = 4520_s32

const IdctRowShift    = 11_u32
const IdctColumnShift = 20_u32
const IdctDcShift     = 3_u32

// Half a level of the column shift, expressed in row units so it rides on the first weight.
const IdctColumnBias = (1_s32 << (IdctColumnShift - 1)) / IdctW4

// The row value of a row that holds a direct-current coefficient alone.
//
// The transform scales it by a shift rather than by the first weight, and a row result is a
// sixteen-bit value: one outside that range saturates.
#[Swag.Inline]
private func dcRowValue(coefficient: s32)->s32
{
    return Math.clamp(coefficient << IdctDcShift, cast(s32, Swag.S16.Min), cast(s32, Swag.S16.Max))
}

// The sample every position of a block takes when it holds a direct-current coefficient alone.
func dcSample(coefficient: s32)->u8
{
    let sample = (IdctW4 * (dcRowValue(coefficient) + IdctColumnBias)) >> IdctColumnShift
    return cast(u8, Math.clamp(sample, 0_s32, 255_s32))
}

// The inverse transform of one block, clause 7.4.5.
//
// The first pass works along each row and the second down the columns, as `simple_idct` orders
// them, and both run the same butterfly on eight lanes at once: the first on the eight rows, the
// second on the eight columns. Every value a pass takes fits sixteen bits, so the pass takes its
// eight values of a lane as four pairs, `k` with `k + 4`, and one multiply-add of a pair by two
// weights gives the exact 32-bit sum the scalar transform forms.
//
// The block is one a reader placed through `ScanZigzagPaired` or its siblings, already in the
// pairs the first pass takes.
func inverseTransformPaired(block: *const ([64] s16), output: *[64] s16)
{
    var pairs: [4] Simd.S16x16
    for index in 4_u64
    {
        pairs[index] = Slice.loadAt!{Simd.S16x16}(deref block, index * 16)
    }

    transformPairs(ref pairs, output)
}

// Where a paired block keeps the coefficient of column `x` and row `y`.
#[Swag.ConstExpr]
func pairedPosition(x, y: u64)->u64 => (x & 3) * 16 + y * 2 + (x >> 2)

// Pairs value `k` of each vector with its value `k + 4`, saturated to sixteen bits.
//
// `pairs[k]` then holds, in lane `i`, values `k` and `k + 4` of `vectors[i]`: eight rows of a
// block give the pairs of its columns for every row, which is what a pass takes.
#[Swag.Inline]
private func pairUp(vectors: *const ([8] Simd.S32x8), pairs: *[4] Simd.S16x16)
{
    // Each of these holds the four pairs of two vectors, `i` in its low half and `i + 4` in
    // its high half.
    var joined: [4] Simd.U32x8
    for i in 4_u64
    {
        let low       = Simd.packSigned((deref vectors)[i], (deref vectors)[i])
        let high      = Simd.packSigned((deref vectors)[i + 4], (deref vectors)[i + 4])
        let lowPairs  = Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.lowHalf(low)), cast #bit(Simd.U16x8, Simd.highHalf(low)))
        let highPairs = Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.lowHalf(high)), cast #bit(Simd.U16x8, Simd.highHalf(high)))
        joined[i] = cast #bit(Simd.U32x8, Simd.join(lowPairs, highPairs))
    }

    // A four by four transposition inside each half gathers pair `k` of the eight vectors.
    let lowEven  = cast #bit(Simd.U64x4, Simd.interleaveLow(joined[0], joined[1]))
    let highEven = cast #bit(Simd.U64x4, Simd.interleaveHigh(joined[0], joined[1]))
    let lowOdd   = cast #bit(Simd.U64x4, Simd.interleaveLow(joined[2], joined[3]))
    let highOdd  = cast #bit(Simd.U64x4, Simd.interleaveHigh(joined[2], joined[3]))
    (deref pairs)[0] = cast #bit(Simd.S16x16, Simd.interleaveLow(lowEven, lowOdd))
    (deref pairs)[1] = cast #bit(Simd.S16x16, Simd.interleaveHigh(lowEven, lowOdd))
    (deref pairs)[2] = cast #bit(Simd.S16x16, Simd.interleaveLow(highEven, highOdd))
    (deref pairs)[3] = cast #bit(Simd.S16x16, Simd.interleaveHigh(highEven, highOdd))
}

// The two weights one multiply-add applies to the values of a pair.
#[Swag.Inline]
private func weights(first, second: s32)->Simd.S16x16
{
    return cast #bit(Simd.S16x16, Simd.splatWide((second << 16) | (first & 0xFFFF)))
}

// The butterfly both passes share, on eight lanes. `pairs` holds the eight values of each lane,
// and `even` and `odd` their first and fifth values already weighted, summed and biased, and
// subtracted and biased. `results` takes the eight results of each lane, not yet shifted.
#[Swag.Inline]
private func butterfly(even, odd: Simd.S32x8, pairs: *const ([4] Simd.S16x16), results: *[8] Simd.S32x8)
{
    let outer = Simd.mulAddPairs((deref pairs)[2], weights(IdctW2, IdctW6))
    let inner = Simd.mulAddPairs((deref pairs)[2], weights(IdctW6, -IdctW2))
    let a0    = even + outer
    let a1    = odd + inner
    let a2    = odd - inner
    let a3    = even - outer
    let b0    = Simd.mulAddPairs((deref pairs)[1], weights(IdctW1, IdctW5)) + Simd.mulAddPairs((deref pairs)[3], weights(IdctW3, IdctW7))
    let b1    = Simd.mulAddPairs((deref pairs)[1], weights(IdctW3, -IdctW1)) + Simd.mulAddPairs((deref pairs)[3], weights(-IdctW7, -IdctW5))
    let b2    = Simd.mulAddPairs((deref pairs)[1], weights(IdctW5, IdctW7)) + Simd.mulAddPairs((deref pairs)[3], weights(-IdctW1, IdctW3))
    let b3    = Simd.mulAddPairs((deref pairs)[1], weights(IdctW7, IdctW3)) + Simd.mulAddPairs((deref pairs)[3], weights(-IdctW5, -IdctW1))

    (deref results)[0] = a0 + b0
    (deref results)[1] = a1 + b1
    (deref results)[2] = a2 + b2
    (deref results)[3] = a3 + b3
    (deref results)[4] = a3 - b3
    (deref results)[5] = a2 - b2
    (deref results)[6] = a1 - b1
    (deref results)[7] = a0 - b0
}

// Both passes over a block in pairs: `pairs[k]` holds, for every row, the coefficients of
// columns `k` and `k + 4`.
private func transformPairs(pairs: *const ([4] Simd.S16x16), output: *[64] s16)
{
    let zero     = Simd.splatWide(0_s32)
    let sum      = weights(IdctW4, IdctW4)
    let diff     = weights(IdctW4, -IdctW4)
    let rounding = Simd.splatWide(1_s32 << (IdctRowShift - 1))

    // A row that holds its first coefficient alone scales it by a shift, not by the first
    // weight. The shift below leaves that value once the row shift has been taken.
    let firstPair = cast #bit(Simd.S32x8, (deref pairs)[0])
    let first     = (firstPair << 16_u32) >> 16_u32
    let rest      = (firstPair ^ (first & Simd.splatWide(0xFFFF_s32))) | cast #bit(Simd.S32x8, (deref pairs)[1] | (deref pairs)[2] | (deref pairs)[3])
    let alone     = cast #bit(Simd.U32x8, rest == zero)
    let scaled    = first << (IdctRowShift + IdctDcShift)
    let rowEven   = Simd.select(alone, scaled, Simd.mulAddPairs((deref pairs)[0], sum) + rounding)
    let rowOdd    = Simd.select(alone, scaled, Simd.mulAddPairs((deref pairs)[0], diff) + rounding)

    var middle: [8] Simd.S32x8
    butterfly(rowEven, rowOdd, pairs, ref middle)
    for index in 8_u64
    {
        middle[index] = middle[index] >> IdctRowShift
    }

    // Each vector is a column of the intermediate block, and pairing them gives the second pass
    // the rows of every column. A row result is a sixteen-bit value: the pairing saturates one
    // outside that range.
    var columns: [4] Simd.S16x16
    pairUp(ref middle, ref columns)

    let bias = Simd.splatWide(IdctW4 * IdctColumnBias)
    var samples: [8] Simd.S32x8
    butterfly(Simd.mulAddPairs(columns[0], sum) + bias, Simd.mulAddPairs(columns[0], diff) + bias, ref columns, ref samples)

    // Two rows a store: the pack leaves the halves of each row apart, and the permutation
    // brings them together.
    for pair in 4_u64
    {
        let packed = Simd.packSigned(samples[pair * 2] >> IdctColumnShift, samples[pair * 2 + 1] >> IdctColumnShift)
        let rows   = Simd.permute(cast #bit(Simd.U64x4, packed), RowHalves)
        Slice.storeAt(deref output, pair * 16, rows)
    }
}

// Where the four halves of two packed rows go.
private const RowHalves = cast(Simd.U64x4, [0_u64, 2, 1, 3])
