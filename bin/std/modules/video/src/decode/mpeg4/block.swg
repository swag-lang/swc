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
// them, and both run the same butterfly on eight lanes at once: the first on the eight rows,
// which needs the coefficients a column at a time, and the second on the eight columns.
func inverseTransform(block: *const ([64] s32), output: *[64] s16)
{
    var columns: [8] Simd.S32x8
    transpose(cast([*] const Simd.S32x8, block), columns.buffer)
    transformColumns(columns.buffer, output)
}

// Turns the eight rows of a block of 32-bit values into its eight columns.
//
// Each half of a 256-bit vector shuffles on its own, so the first two steps transpose four rows
// at a time inside each half, and the last one brings the halves of a column together.
#[Swag.Inline]
private func transpose(rows: [*] const Simd.S32x8, columns: [*] Simd.S32x8)
{
    var quads: [8] Simd.U64x4
    for half in 2_u64
    {
        let at       = half * 4
        let lowEven  = cast #bit(Simd.U64x4, Simd.interleaveLow(cast #bit(Simd.U32x8, rows[at]), cast #bit(Simd.U32x8, rows[at + 1])))
        let highEven = cast #bit(Simd.U64x4, Simd.interleaveHigh(cast #bit(Simd.U32x8, rows[at]), cast #bit(Simd.U32x8, rows[at + 1])))
        let lowOdd   = cast #bit(Simd.U64x4, Simd.interleaveLow(cast #bit(Simd.U32x8, rows[at + 2]), cast #bit(Simd.U32x8, rows[at + 3])))
        let highOdd  = cast #bit(Simd.U64x4, Simd.interleaveHigh(cast #bit(Simd.U32x8, rows[at + 2]), cast #bit(Simd.U32x8, rows[at + 3])))
        quads[at]     = Simd.interleaveLow(lowEven, lowOdd)
        quads[at + 1] = Simd.interleaveHigh(lowEven, lowOdd)
        quads[at + 2] = Simd.interleaveLow(highEven, highOdd)
        quads[at + 3] = Simd.interleaveHigh(highEven, highOdd)
    }

    // Vector `k` holds column `k` in its low half and column `k + 4` in its high half, for
    // rows 0 to 3 in the first four vectors and rows 4 to 7 in the last four.
    for k in 4_u64
    {
        columns[k]     = cast #bit(Simd.S32x8, Simd.join(Simd.lowHalf(quads[k]), Simd.lowHalf(quads[k + 4])))
        columns[k + 4] = cast #bit(Simd.S32x8, Simd.join(Simd.highHalf(quads[k]), Simd.highHalf(quads[k + 4])))
    }
}

// The inverse transform of a block stored a column at a time: coefficient `(x, y)` at
// `x * 8 + y`. A reader that places its coefficients this way spares the transform a gather.
func inverseTransformTransposed(block: *const ([64] s32), output: *[64] s16)
{
    transformColumns(cast([*] const Simd.S32x8, block), output)
}

// The butterfly both passes share, on eight lanes. `v` holds the eight values of each lane and
// `base` their first value already weighted and biased; `upper` says whether any of the last four
// holds something, and zero terms are left out otherwise. `results` takes the eight results of
// each lane, not yet shifted.
#[Swag.Inline]
private func butterfly(base: Simd.S32x8, v: [*] const Simd.S32x8, upper: bool, results: [*] Simd.S32x8)
{
    let w1 = Simd.splatWide(IdctW1)
    let w2 = Simd.splatWide(IdctW2)
    let w3 = Simd.splatWide(IdctW3)
    let w5 = Simd.splatWide(IdctW5)
    let w6 = Simd.splatWide(IdctW6)
    let w7 = Simd.splatWide(IdctW7)

    var a0 = base + v[2] * w2
    var a1 = base + v[2] * w6
    var a2 = base - v[2] * w6
    var a3 = base - v[2] * w2
    var b0 = v[1] * w1 + v[3] * w3
    var b1 = v[1] * w3 - v[3] * w7
    var b2 = v[1] * w5 - v[3] * w1
    var b3 = v[1] * w7 - v[3] * w5
    if upper
    {
        let middle = v[4] * Simd.splatWide(IdctW4)
        a0 += middle + v[6] * w6
        a1 -= middle + v[6] * w2
        a2 += v[6] * w2 - middle
        a3 += middle - v[6] * w6
        b0 += v[5] * w5 + v[7] * w7
        b1 -= v[5] * w1 + v[7] * w5
        b2 += v[5] * w7 + v[7] * w3
        b3 += v[5] * w3 - v[7] * w1
    }

    results[0] = a0 + b0
    results[1] = a1 + b1
    results[2] = a2 + b2
    results[3] = a3 + b3
    results[4] = a3 - b3
    results[5] = a2 - b2
    results[6] = a1 - b1
    results[7] = a0 - b0
}

// Both passes over the columns of a block, each vector holding one coefficient of every row.
private func transformColumns(columns: [*] const Simd.S32x8, output: *[64] s16)
{
    let zero  = Simd.splatWide(0_s32)
    let c     = columns
    let upper = c[4] | c[5] | c[6] | c[7]
    let rest  = c[1] | c[2] | c[3] | upper

    // A row that holds its first coefficient alone scales it by a shift, not by the first
    // weight. The shift below leaves that value once the row shift has been taken.
    let alone = cast #bit(Simd.U32x8, rest == zero)
    let whole = c[0] * Simd.splatWide(IdctW4) + Simd.splatWide(1_s32 << (IdctRowShift - 1))
    let first = Simd.select(alone, c[0] << (IdctRowShift + IdctDcShift), whole)
    var middle: [8] Simd.S32x8
    butterfly(first, c, Simd.anyTrue(cast #bit(Simd.U32x8, upper != zero)), middle.buffer)

    // A row result is a sixteen-bit value: one outside that range saturates. Each vector is a
    // column of the intermediate block; turn them into its rows.
    let lowest  = Simd.splatWide(cast(s32, Swag.S16.Min))
    let highest = Simd.splatWide(cast(s32, Swag.S16.Max))
    for index in 8_u64
    {
        middle[index] = Math.clamp(middle[index] >> IdctRowShift, lowest, highest)
    }

    var rows: [8] Simd.S32x8
    transpose(middle.buffer, rows.buffer)

    // A lane of the first pass is a row: the rows that hold nothing stay zero.
    let active = Simd.bitmask(cast #bit(Simd.U32x8, (c[0] | rest) != zero))
    let base   = (rows[0] + Simd.splatWide(IdctColumnBias)) * Simd.splatWide(IdctW4)

    // Without vertical AC, every output row holds the same samples.
    if active <= 1
    {
        let samples = Simd.packSigned(base >> IdctColumnShift)
        for y in 8_u64
        {
            Simd.store(ref (deref output)[y * 8], samples)
        }

        return
    }

    var samples: [8] Simd.S32x8
    butterfly(base, rows.buffer, active > 15, samples.buffer)
    for y in 8_u64
    {
        Simd.store(ref (deref output)[y * 8], Simd.packSigned(samples[y] >> IdctColumnShift))
    }
}
