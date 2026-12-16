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

// What each coefficient of a row adds to the eight samples of that row.
private const IdctRowBasis: [8, 8] s32 = [
    [IdctW4, IdctW4, IdctW4, IdctW4, IdctW4, IdctW4, IdctW4, IdctW4],
    [IdctW1, IdctW3, IdctW5, IdctW7, -IdctW7, -IdctW5, -IdctW3, -IdctW1],
    [IdctW2, IdctW6, -IdctW6, -IdctW2, -IdctW2, -IdctW6, IdctW6, IdctW2],
    [IdctW3, -IdctW7, -IdctW1, -IdctW5, IdctW5, IdctW1, IdctW7, -IdctW3],
    [IdctW4, -IdctW4, -IdctW4, IdctW4, IdctW4, -IdctW4, -IdctW4, IdctW4],
    [IdctW5, -IdctW1, IdctW7, IdctW3, -IdctW3, -IdctW7, IdctW1, -IdctW5],
    [IdctW6, -IdctW2, IdctW2, -IdctW6, -IdctW6, IdctW2, -IdctW2, IdctW6],
    [IdctW7, -IdctW5, IdctW3, -IdctW1, IdctW1, -IdctW3, IdctW5, -IdctW7]]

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
// them. Both are sums of weighted coefficients in wrapping 32-bit arithmetic, so the order of the
// terms is free: a row adds the basis of each coefficient it holds across its eight samples at
// once, and the column pass runs its butterfly on eight columns at once. Zero rows are common,
// and each pass leaves out the terms they would add.
func inverseTransform(block: *const ([64] s32), output: *[64] s16)
{
    let zero     = Simd.splatWide(0_s32)
    let rounding = Simd.splatWide(1_s32 << (IdctRowShift - 1))
    let lowest   = Simd.splatWide(cast(s32, Swag.S16.Min))
    let highest  = Simd.splatWide(cast(s32, Swag.S16.Max))
    let basis    = cast([*] const s32, IdctRowBasis.buffer)

    var rows: [8] Simd.S32x8
    var active = 0_u32
    for y in 8_u64
    {
        let row  = cast([*] const s32, ref (deref block)[y * 8])
        let mask = Simd.bitmask(Simd.loadWide(row) != zero)
        if not mask
        {
            continue
        }

        active |= 1_u32 << cast(u32, y)
        if mask == 1
        {
            rows[y] = Simd.splatWide(dcRowValue(row[0]))
            continue
        }

        var sum = rounding
        sum += Simd.splatWide(row[0]) * Simd.loadWide(basis)
        sum += Simd.splatWide(row[1]) * Simd.loadWide(basis + 8)
        sum += Simd.splatWide(row[2]) * Simd.loadWide(basis + 16)
        sum += Simd.splatWide(row[3]) * Simd.loadWide(basis + 24)
        if mask > 15
        {
            sum += Simd.splatWide(row[4]) * Simd.loadWide(basis + 32)
            sum += Simd.splatWide(row[5]) * Simd.loadWide(basis + 40)
            sum += Simd.splatWide(row[6]) * Simd.loadWide(basis + 48)
            sum += Simd.splatWide(row[7]) * Simd.loadWide(basis + 56)
        }

        rows[y] = Math.clamp(sum >> IdctRowShift, lowest, highest)
    }

    // Without vertical AC, every output row holds the same samples.
    let base = (rows[0] + Simd.splatWide(IdctColumnBias)) * Simd.splatWide(IdctW4)
    if active <= 1
    {
        let samples = Simd.packSigned(base >> IdctColumnShift)
        for y in 8_u64
        {
            Simd.store(ref (deref output)[y * 8], samples)
        }

        return
    }

    let w1 = Simd.splatWide(IdctW1)
    let w2 = Simd.splatWide(IdctW2)
    let w3 = Simd.splatWide(IdctW3)
    let w5 = Simd.splatWide(IdctW5)
    let w6 = Simd.splatWide(IdctW6)
    let w7 = Simd.splatWide(IdctW7)

    var a0 = base + rows[2] * w2
    var a1 = base + rows[2] * w6
    var a2 = base - rows[2] * w6
    var a3 = base - rows[2] * w2
    var b0 = rows[1] * w1 + rows[3] * w3
    var b1 = rows[1] * w3 - rows[3] * w7
    var b2 = rows[1] * w5 - rows[3] * w1
    var b3 = rows[1] * w7 - rows[3] * w5
    if active > 15
    {
        let middle = rows[4] * Simd.splatWide(IdctW4)
        a0 += middle + rows[6] * w6
        a1 -= middle + rows[6] * w2
        a2 += rows[6] * w2 - middle
        a3 += middle - rows[6] * w6
        b0 += rows[5] * w5 + rows[7] * w7
        b1 -= rows[5] * w1 + rows[7] * w5
        b2 += rows[5] * w7 + rows[7] * w3
        b3 += rows[5] * w3 - rows[7] * w1
    }

    Simd.store(ref (deref output)[0], Simd.packSigned((a0 + b0) >> IdctColumnShift))
    Simd.store(ref (deref output)[8], Simd.packSigned((a1 + b1) >> IdctColumnShift))
    Simd.store(ref (deref output)[16], Simd.packSigned((a2 + b2) >> IdctColumnShift))
    Simd.store(ref (deref output)[24], Simd.packSigned((a3 + b3) >> IdctColumnShift))
    Simd.store(ref (deref output)[32], Simd.packSigned((a3 - b3) >> IdctColumnShift))
    Simd.store(ref (deref output)[40], Simd.packSigned((a2 - b2) >> IdctColumnShift))
    Simd.store(ref (deref output)[48], Simd.packSigned((a1 - b1) >> IdctColumnShift))
    Simd.store(ref (deref output)[56], Simd.packSigned((a0 - b0) >> IdctColumnShift))
}
