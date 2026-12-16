//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P and B video object planes, half-sample motion, four motion vectors a macroblock, unrestricted vectors, intra AC/DC prediction, and both the H.263 and MPEG quantisers.
//! Not supported: Quarter-sample motion, global motion compensation, interlacing, data partitioning, reversible codes, sprites, and arbitrary object shapes.
//! Role: This file owns inverse quantisation and the inverse transform.
//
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

// Turns the quantised levels of one block back into transform coefficients.
//
// The layer chooses between the two methods the format defines. The H.263 one scales every
// coefficient by the same step; the MPEG one weights each by its own position, and then repairs
// the parity of the block so that the transform cannot drift, clause 7.4.4.5.
//
// An `intra` block keeps its direct-current coefficient as it is: that value was read through its
// own code and already reconstructed, so it must not be scaled again.
func dequantise(block: *[64] s32, layer: *const Layer, quant: u32, intra: bool)
{
    if not layer.quantType
    {
        // The H.263 method, clause 7.4.4.2. Preserve the intra DC outside the AC scaling.
        let dc    = (deref block)[0]
        let step  = Simd.splatWide(cast(s32, quant) * 2)
        let bias  = Simd.splatWide(cast(s32, quant) - (quant & 1 ? 0 : 1))
        let zero  = Simd.splatWide(0_s32)
        let lower = Simd.splatWide(CoefficientFloor)
        let upper = Simd.splatWide(CoefficientCeil)
        for row in 8_u64
        {
            let levels    = Simd.loadWide(ref (deref block)[row * 8])
            let sign      = levels >> 31_u32
            let magnitude = Math.abs(levels) * step + bias
            let scaled    = ((magnitude ^ sign) - sign) & cast #bit(Simd.S32x8, levels != zero)
            Simd.store(ref (deref block)[row * 8], Math.clamp(scaled, lower, upper))
        }

        if intra
        {
            (deref block)[0] = dc
        }

        return
    }

    // For the ordinary five-bit quantizer the weighted intermediate fits in signed 32 bits.
    if quant <= 31
    {
        dequantiseWeighted(block, layer, quant, intra)
        return
    }

    // The MPEG method, clause 7.4.4.1: every position carries its own weight.
    let weights: [..] const u8 = intra ? layer.intraMatrix : layer.interMatrix
    var sum = 0_s32
    for index in 64_u64
    {
        var value = 0_s32
        if intra and not index
        {
            value = (deref block)[0]
        }
        else
        {
            let level = (deref block)[index]
            if level
            {
                let weight = cast(s32, weights[index])
                if intra
                {
                    value = (level * weight * cast(s32, quant) * 2) / 16
                }
                else
                {
                    value = ((2 * level + (level < 0 ? -1 : 1)) * weight * cast(s32, quant)) / 16
                }
            }
        }

        value = Math.clamp(value, CoefficientFloor, CoefficientCeil)
        (deref block)[index] = value
        sum   += value
    }

    // Clause 7.4.4.5 repairs the parity of the block. Every decoder in the field applies it to
    // predicted blocks only, and a stream encoded against one of those reconstructs wrongly if
    // an intra block is repaired as well.
    if not intra and not (sum & 1)
    {
        (deref block)[63] ^= 1
    }
}

// Divide the weighted magnitude before restoring its sign to round toward zero.
private func dequantiseWeighted(block: *[64] s32, layer: *const Layer, quant: u32, intra: bool)
{
    let weights: [..] const u8 = intra ? layer.intraMatrix : layer.interMatrix
    let dc    = (deref block)[0]
    let step  = Simd.splatWide(cast(s32, quant))
    let bias  = Simd.splatWide(intra ? 0_s32 : 1_s32)
    let zero  = Simd.splatWide(0_s32)
    let lower = Simd.splatWide(CoefficientFloor)
    let upper = Simd.splatWide(CoefficientCeil)
    var parity:  Simd.U32x8
    for row in 8_u64
    {
        let offset  = row * 8
        let bytes   = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, weights.buffer + offset)[0]))
        let weight  = cast #bit(Simd.S32x8, Simd.widen(Simd.widenLow(bytes)))
        let levels  = Simd.loadWide(ref (deref block)[offset])
        let sign    = levels >> 31_u32
        let product = ((Math.abs(levels) * 2 + bias) * weight * step) >> 4_u32
        let scaled  = ((product ^ sign) - sign) & cast #bit(Simd.S32x8, levels != zero)
        let result  = Math.clamp(scaled, lower, upper)

        // The low bit of an XOR matches the low bit of the sum.
        parity ^= cast #bit(Simd.U32x8, result)
        Simd.store(ref (deref block)[offset], result)
    }

    if intra
    {
        (deref block)[0] = Math.clamp(dc, CoefficientFloor, CoefficientCeil)
    }
    else if not (Simd.bitwiseXor(parity) & 1)
    {
        (deref block)[63] ^= 1
    }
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
        let levels    = Simd.loadWide(ref (deref block)[part * 16])
        let sign      = levels >> 15_u32
        let magnitude = Math.min(Math.abs(levels), limit) * Simd.splatWide(step) + bias
        let scaled    = ((magnitude ^ sign) - sign) & cast #bit(Simd.S16x16, levels != zero)
        Simd.store(ref (deref block)[part * 16], Math.clamp(scaled, lower, upper))
    }

    (deref block)[0] = dc
}

// Spreads a block stored in pairs into rows of 32-bit coefficients, the form the weighted
// quantiser takes.
func unpair(block: *const ([64] s16), rows: *[64] s32)
{
    var columns: [8] Simd.S32x8
    for k in 4_u64
    {
        let pair = cast #bit(Simd.S32x8, Simd.loadWide(ref (deref block)[k * 16]))
        columns[k]     = (pair << 16_u32) >> 16_u32
        columns[k + 4] = pair >> 16_u32
    }

    // Each half of a 256-bit vector shuffles on its own, so the first two steps transpose four
    // columns at a time inside each half, and the last one brings the halves of a row together.
    var quads: [8] Simd.U64x4
    for half in 2_u64
    {
        let at       = half * 4
        let lowEven  = cast #bit(Simd.U64x4, Simd.interleaveLow(cast #bit(Simd.U32x8, columns[at]), cast #bit(Simd.U32x8, columns[at + 1])))
        let highEven = cast #bit(Simd.U64x4, Simd.interleaveHigh(cast #bit(Simd.U32x8, columns[at]), cast #bit(Simd.U32x8, columns[at + 1])))
        let lowOdd   = cast #bit(Simd.U64x4, Simd.interleaveLow(cast #bit(Simd.U32x8, columns[at + 2]), cast #bit(Simd.U32x8, columns[at + 3])))
        let highOdd  = cast #bit(Simd.U64x4, Simd.interleaveHigh(cast #bit(Simd.U32x8, columns[at + 2]), cast #bit(Simd.U32x8, columns[at + 3])))
        quads[at]     = Simd.interleaveLow(lowEven, lowOdd)
        quads[at + 1] = Simd.interleaveHigh(lowEven, lowOdd)
        quads[at + 2] = Simd.interleaveLow(highEven, highOdd)
        quads[at + 3] = Simd.interleaveHigh(highEven, highOdd)
    }

    for y in 4_u64
    {
        Simd.store(ref (deref rows)[y * 8], cast #bit(Simd.S32x8, Simd.join(Simd.lowHalf(quads[y]), Simd.lowHalf(quads[y + 4]))))
        Simd.store(ref (deref rows)[(y + 4) * 8], cast #bit(Simd.S32x8, Simd.join(Simd.highHalf(quads[y]), Simd.highHalf(quads[y + 4]))))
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
// A coefficient outside sixteen bits saturates on the way in. No valid stream states one.
func inverseTransform(block: *const ([64] s32), output: *[64] s16)
{
    var pairs: [4] Simd.S16x16
    pairUp(cast([*] const Simd.S32x8, block), pairs.buffer)
    transformPairs(pairs.buffer, output)
}

// The inverse transform of a block a reader placed through `ScanZigzagPaired`, already in the
// pairs the first pass takes.
func inverseTransformPaired(block: *const ([64] s16), output: *[64] s16)
{
    transformPairs(cast([*] const Simd.S16x16, block), output)
}

// Where a paired block keeps the coefficient of column `x` and row `y`.
#[Swag.ConstExpr]
func pairedPosition(x, y: u64)->u64 => (x & 3) * 16 + y * 2 + (x >> 2)

// Pairs value `k` of each vector with its value `k + 4`, saturated to sixteen bits.
//
// `pairs[k]` then holds, in lane `i`, values `k` and `k + 4` of `vectors[i]`: eight rows of a
// block give the pairs of its columns for every row, which is what a pass takes.
#[Swag.Inline]
private func pairUp(vectors: [*] const Simd.S32x8, pairs: [*] Simd.S16x16)
{
    // Each of these holds the four pairs of two vectors, `i` in its low half and `i + 4` in
    // its high half.
    var joined: [4] Simd.U32x8
    for i in 4_u64
    {
        let low       = Simd.packSigned(vectors[i], vectors[i])
        let high      = Simd.packSigned(vectors[i + 4], vectors[i + 4])
        let lowPairs  = Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.lowHalf(low)), cast #bit(Simd.U16x8, Simd.highHalf(low)))
        let highPairs = Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.lowHalf(high)), cast #bit(Simd.U16x8, Simd.highHalf(high)))
        joined[i] = cast #bit(Simd.U32x8, Simd.join(lowPairs, highPairs))
    }

    // A four by four transposition inside each half gathers pair `k` of the eight vectors.
    let lowEven  = cast #bit(Simd.U64x4, Simd.interleaveLow(joined[0], joined[1]))
    let highEven = cast #bit(Simd.U64x4, Simd.interleaveHigh(joined[0], joined[1]))
    let lowOdd   = cast #bit(Simd.U64x4, Simd.interleaveLow(joined[2], joined[3]))
    let highOdd  = cast #bit(Simd.U64x4, Simd.interleaveHigh(joined[2], joined[3]))
    pairs[0] = cast #bit(Simd.S16x16, Simd.interleaveLow(lowEven, lowOdd))
    pairs[1] = cast #bit(Simd.S16x16, Simd.interleaveHigh(lowEven, lowOdd))
    pairs[2] = cast #bit(Simd.S16x16, Simd.interleaveLow(highEven, highOdd))
    pairs[3] = cast #bit(Simd.S16x16, Simd.interleaveHigh(highEven, highOdd))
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
private func butterfly(even, odd: Simd.S32x8, pairs: [*] const Simd.S16x16, results: [*] Simd.S32x8)
{
    let outer = Simd.mulAddPairs(pairs[2], weights(IdctW2, IdctW6))
    let inner = Simd.mulAddPairs(pairs[2], weights(IdctW6, -IdctW2))
    let a0    = even + outer
    let a1    = odd + inner
    let a2    = odd - inner
    let a3    = even - outer
    let b0    = Simd.mulAddPairs(pairs[1], weights(IdctW1, IdctW5)) + Simd.mulAddPairs(pairs[3], weights(IdctW3, IdctW7))
    let b1    = Simd.mulAddPairs(pairs[1], weights(IdctW3, -IdctW1)) + Simd.mulAddPairs(pairs[3], weights(-IdctW7, -IdctW5))
    let b2    = Simd.mulAddPairs(pairs[1], weights(IdctW5, IdctW7)) + Simd.mulAddPairs(pairs[3], weights(-IdctW1, IdctW3))
    let b3    = Simd.mulAddPairs(pairs[1], weights(IdctW7, IdctW3)) + Simd.mulAddPairs(pairs[3], weights(-IdctW5, -IdctW1))

    results[0] = a0 + b0
    results[1] = a1 + b1
    results[2] = a2 + b2
    results[3] = a3 + b3
    results[4] = a3 - b3
    results[5] = a2 - b2
    results[6] = a1 - b1
    results[7] = a0 - b0
}

// Both passes over a block in pairs: `pairs[k]` holds, for every row, the coefficients of
// columns `k` and `k + 4`.
private func transformPairs(pairs: [*] const Simd.S16x16, output: *[64] s16)
{
    let zero     = Simd.splatWide(0_s32)
    let sum      = weights(IdctW4, IdctW4)
    let diff     = weights(IdctW4, -IdctW4)
    let rounding = Simd.splatWide(1_s32 << (IdctRowShift - 1))

    // A row that holds its first coefficient alone scales it by a shift, not by the first
    // weight. The shift below leaves that value once the row shift has been taken.
    let firstPair = cast #bit(Simd.S32x8, pairs[0])
    let first     = (firstPair << 16_u32) >> 16_u32
    let rest      = (firstPair ^ (first & Simd.splatWide(0xFFFF_s32))) | cast #bit(Simd.S32x8, pairs[1] | pairs[2] | pairs[3])
    let alone     = cast #bit(Simd.U32x8, rest == zero)
    let scaled    = first << (IdctRowShift + IdctDcShift)
    let rowEven   = Simd.select(alone, scaled, Simd.mulAddPairs(pairs[0], sum) + rounding)
    let rowOdd    = Simd.select(alone, scaled, Simd.mulAddPairs(pairs[0], diff) + rounding)

    var middle: [8] Simd.S32x8
    butterfly(rowEven, rowOdd, pairs, middle.buffer)
    for index in 8_u64
    {
        middle[index] = middle[index] >> IdctRowShift
    }

    // Each vector is a column of the intermediate block, and pairing them gives the second pass
    // the rows of every column. A row result is a sixteen-bit value: the pairing saturates one
    // outside that range.
    var columns: [4] Simd.S16x16
    pairUp(middle.buffer, columns.buffer)

    let bias = Simd.splatWide(IdctW4 * IdctColumnBias)
    var samples: [8] Simd.S32x8
    butterfly(Simd.mulAddPairs(columns[0], sum) + bias, Simd.mulAddPairs(columns[0], diff) + bias, columns.buffer, samples.buffer)

    // Two rows a store: the pack leaves the halves of each row apart, and the permutation
    // brings them together.
    for pair in 4_u64
    {
        let packed = Simd.packSigned(samples[pair * 2] >> IdctColumnShift, samples[pair * 2 + 1] >> IdctColumnShift)
        let rows   = Simd.permute(cast #bit(Simd.U64x4, packed), RowHalves)
        Simd.store(cast([*] u64, ref (deref output)[pair * 16]), rows)
    }
}

// Where the four halves of two packed rows go.
private const RowHalves = cast(Simd.U64x4, [0_u64, 2, 1, 3])
