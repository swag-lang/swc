//! Format: VP9 intra 4x4 and 8x8 residuals.
//! Role: Decodes coefficient tokens in default scan order and reconstructs their signed residuals.
//
#global namespace Vp9
#global internal

using Core.Math

struct KeyCoefficientProbs
{
    values: [2, 2, 6, 6, 3] u8
}

func keyCoefficientProbs(updates: const *KeyProbabilityUpdates)->KeyCoefficientProbs
{
    var result: KeyCoefficientProbs
    for size in (updates.transformMode ? 2_u32 : 1_u32)
    {
        for plane in 2_u64
        {
            for band in 6_u64
            {
                for context in band ? 6_u64 : 3_u64
                {
                    for node in 3_u64
                    {
                        let probability = size ? KeyCoefficientDefaults8[plane, band, context, node] : KeyCoefficientDefaults4[plane, band, context, node]
                        result.values[size, plane, band, context, node] = applyProbabilityUpdate(probability,
                                                                                                 updates.coefficient[size, plane, 0, band, context, node])
                    }
                }
            }
        }
    }

    return result
}

private func readCoefficientMagnitude(reader: *RangeReader, pivot: u8, energy: [*] u8)->s32 fail
{
    let model = cast(u32, pivot) - 1
    if not (try reader.read(CoefficientParetoProbs[model, 0]))
    {
        if not (try reader.read(CoefficientParetoProbs[model, 1]))
        {
            energy[0] = 2
            return 2
        }

        energy[0] = 3
        return 3 + cast(s32, try reader.read(CoefficientParetoProbs[model, 2]))
    }

    var category: u32
    if not (try reader.read(CoefficientParetoProbs[model, 3]))
    {
        energy[0] = 4
        category  = cast(u32, try reader.read(CoefficientParetoProbs[model, 4]))
    }
    else
    {
        energy[0] = 5
        if try reader.read(CoefficientParetoProbs[model, 5])
        {
            category = 4 + cast(u32, try reader.read(CoefficientParetoProbs[model, 7]))
        }
        else
        {
            category = 2 + cast(u32, try reader.read(CoefficientParetoProbs[model, 6]))
        }
    }

    const Minimum = [5_s32, 7, 11, 19, 35, 67]
    const Bits    = [1_u32, 2, 3, 4, 5, 14]
    const Extra: [6, 14] u8 = [[159, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [165, 145, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [173, 148, 140, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [176, 155, 140, 135, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [180, 157, 141, 134, 130, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                               [254, 254, 254, 252, 249, 243, 230, 196, 177, 153, 140, 133, 130, 129]]
    var value: s32
    for bit in Bits[category]
    {
        value = (value << 1) | cast(s32, try reader.read(Extra[category, bit]))
    }

    return Minimum[category] + value
}

func(Size: u32) readKeyCoefficients(reader: *RangeReader, probabilities: const *KeyCoefficientProbs, chroma: bool, scan: u32, initialContext: u32, coefficients: [*] s32)->u32 fail
{
    const Band4 = [0_u32, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 5, 5, 5]

    // Each entry contains the raster position followed by the two energy neighbors.
    const Scan4: [3, 16, 3] u8 = [
        [[0, 0, 0], [4, 0, 0], [1, 0, 0], [5, 1, 4],
         [8, 4, 4], [2, 1, 1], [12, 8, 8], [9, 5, 8],
         [3, 2, 2], [6, 2, 5], [13, 9, 12], [10, 6, 9],
         [7, 3, 6], [14, 10, 13], [11, 7, 10], [15, 11, 14]],
        [[0, 0, 0], [1, 0, 0], [4, 0, 0], [2, 1, 1],
         [5, 4, 4], [3, 2, 2], [6, 5, 5], [8, 4, 4],
         [9, 8, 8], [7, 6, 6], [12, 8, 8], [10, 9, 9],
         [13, 12, 12], [11, 10, 10], [14, 13, 13], [15, 14, 14]],
        [[0, 0, 0], [4, 0, 0], [8, 4, 4], [1, 0, 0],
         [12, 8, 8], [5, 1, 1], [9, 5, 5], [2, 1, 1],
         [13, 9, 9], [6, 2, 2], [10, 6, 6], [3, 2, 2],
         [7, 3, 3], [14, 10, 10], [11, 7, 7], [15, 11, 11]]]
    const Scan8: [3, 64, 3] u8 = [
        [[0, 0, 0], [8, 0, 0], [1, 0, 0], [16, 8, 8],
         [9, 1, 8], [2, 1, 1], [17, 9, 16], [24, 16, 16],
         [10, 2, 9], [3, 2, 2], [18, 10, 17], [25, 17, 24],
         [32, 24, 24], [11, 3, 10], [4, 3, 3], [26, 18, 25],
         [33, 25, 32], [19, 11, 18], [40, 32, 32], [12, 4, 11],
         [34, 26, 33], [27, 19, 26], [5, 4, 4], [41, 33, 40],
         [20, 12, 19], [48, 40, 40], [13, 5, 12], [35, 27, 34],
         [42, 34, 41], [28, 20, 27], [21, 13, 20], [6, 5, 5],
         [49, 41, 48], [56, 48, 48], [36, 28, 35], [43, 35, 42],
         [29, 21, 28], [7, 6, 6], [14, 6, 13], [50, 42, 49],
         [57, 49, 56], [44, 36, 43], [22, 14, 21], [37, 29, 36],
         [15, 7, 14], [51, 43, 50], [58, 50, 57], [30, 22, 29],
         [45, 37, 44], [23, 15, 22], [52, 44, 51], [59, 51, 58],
         [38, 30, 37], [31, 23, 30], [60, 52, 59], [53, 45, 52],
         [46, 38, 45], [39, 31, 38], [61, 53, 60], [54, 46, 53],
         [47, 39, 46], [62, 54, 61], [55, 47, 54], [63, 55, 62]],
        [[0, 0, 0], [1, 0, 0], [2, 1, 1], [8, 0, 0],
         [9, 8, 8], [3, 2, 2], [16, 8, 8], [10, 9, 9],
         [4, 3, 3], [17, 16, 16], [11, 10, 10], [24, 16, 16],
         [5, 4, 4], [18, 17, 17], [25, 24, 24], [12, 11, 11],
         [19, 18, 18], [26, 25, 25], [32, 24, 24], [6, 5, 5],
         [13, 12, 12], [20, 19, 19], [33, 32, 32], [27, 26, 26],
         [7, 6, 6], [34, 33, 33], [40, 32, 32], [21, 20, 20],
         [28, 27, 27], [41, 40, 40], [14, 13, 13], [35, 34, 34],
         [48, 40, 40], [42, 41, 41], [29, 28, 28], [36, 35, 35],
         [49, 48, 48], [22, 21, 21], [43, 42, 42], [15, 14, 14],
         [56, 48, 48], [37, 36, 36], [50, 49, 49], [44, 43, 43],
         [30, 29, 29], [57, 56, 56], [23, 22, 22], [51, 50, 50],
         [58, 57, 57], [45, 44, 44], [38, 37, 37], [52, 51, 51],
         [31, 30, 30], [59, 58, 58], [53, 52, 52], [46, 45, 45],
         [60, 59, 59], [39, 38, 38], [61, 60, 60], [47, 46, 46],
         [54, 53, 53], [55, 54, 54], [62, 61, 61], [63, 62, 62]],
        [[0, 0, 0], [8, 0, 0], [16, 8, 8], [1, 0, 0],
         [24, 16, 16], [9, 1, 1], [32, 24, 24], [17, 9, 9],
         [2, 1, 1], [40, 32, 32], [25, 17, 17], [10, 2, 2],
         [33, 25, 25], [18, 10, 10], [48, 40, 40], [3, 2, 2],
         [26, 18, 18], [41, 33, 33], [11, 3, 3], [56, 48, 48],
         [19, 11, 11], [34, 26, 26], [4, 3, 3], [49, 41, 41],
         [27, 19, 19], [42, 34, 34], [12, 4, 4], [35, 27, 27],
         [20, 12, 12], [57, 49, 49], [50, 42, 42], [28, 20, 20],
         [5, 4, 4], [43, 35, 35], [13, 5, 5], [36, 28, 28],
         [58, 50, 50], [51, 43, 43], [21, 13, 13], [44, 36, 36],
         [6, 5, 5], [29, 21, 21], [59, 51, 51], [37, 29, 29],
         [14, 6, 6], [52, 44, 44], [22, 14, 14], [7, 6, 6],
         [45, 37, 37], [60, 52, 52], [30, 22, 22], [15, 7, 7],
         [38, 30, 30], [53, 45, 45], [23, 15, 15], [46, 38, 38],
         [31, 23, 23], [61, 53, 53], [39, 31, 31], [54, 46, 46],
         [47, 39, 39], [62, 54, 54], [55, 47, 47], [63, 55, 55]]]
    const Band8 = [0_u32, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
                   5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
                   5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5]
    const Count     = Size * Size
    const SizeIndex = Size == 4 ? 0_u32 : 1_u32
    let scanTable = (Size == 4 ? cast(const [*] u8, Scan4.buffer) : cast(const [*] u8, Scan8.buffer)) + scan * Count * 3
    let bands     = Size == 4 ? Band4.buffer : Band8.buffer
    Swag.assert(initialContext <= 2)
    let plane        = cast(u32, chroma)
    var energy: [Count] u8
    var afterNonzero = true
    for index in Count
    {
        let entry    = scanTable + 3 * index
        let position = entry[0]
        let context  = index ? (1 + cast(u32, energy[entry[1]]) + energy[entry[2]]) / 2 : initialContext
        let band     = bands[index]
        if afterNonzero and not (try reader.read(probabilities.values[SizeIndex, plane, band, context, 0]))
        {
            return cast(u32, index)
        }

        if not (try reader.read(probabilities.values[SizeIndex, plane, band, context, 1]))
        {
            // VP9 omits EOB decisions between consecutive ZERO tokens.
            afterNonzero = false
            continue
        }

        afterNonzero     = true
        energy[position] = 1
        var magnitude = 1_s32
        let pivot     = probabilities.values[SizeIndex, plane, band, context, 2]
        if try reader.read(pivot)
        {
            magnitude = try readCoefficientMagnitude(reader, pivot, &energy[position])
        }

        coefficients[position] = (try reader.read(128)) ? -magnitude : magnitude
    }

    return Count
}

// Every lane holds one independent transform along the four input vectors.
#[Swag.Inline]
private func inverseWalshPass4(rows: *[4] Simd.U32x4)
{
    let a          = cast #bit(Simd.S32x4, rows[][0])
    let b          = cast #bit(Simd.S32x4, rows[][1])
    let c          = cast #bit(Simd.S32x4, rows[][2])
    let d          = cast #bit(Simd.S32x4, rows[][3])
    let sum        = a + b
    let difference = c - d
    let middle     = (sum - difference) >> 1
    let low        = middle - d
    let high       = middle - b
    rows[][0] = cast #bit(Simd.U32x4, sum - low)
    rows[][1] = cast #bit(Simd.U32x4, low)
    rows[][2] = cast #bit(Simd.U32x4, high)
    rows[][3] = cast #bit(Simd.U32x4, difference + high)
}

#[Swag.Inline]
private func addPrediction4(residual: Simd.U32x4, pixels: const [*] u8)->Simd.S32x4
{
    let bytes = cast #bit(Simd.U8x16, Simd.splat(cast(const [*] u32, pixels)[0]))
    let wide  = Simd.widenLow(Simd.widenLow(bytes))
    return cast #bit(Simd.S32x4, residual) + cast #bit(Simd.S32x4, wide)
}

func addLosslessResidual4(dst: [*] u8, stride: u32, coefficients: const [*] s32, endOfBlock: u32)
{
    // At quantizer zero the dequantization factor cancels the inverse transform's prescale.
    if endOfBlock == 1
    {
        let half = coefficients[0] >> 1
        let dc   = [coefficients[0] - half, half, half, half]
        for column in 4_u32
        {
            let bottom = dc[column] >> 1
            dst[column] = cast(u8, clamp(cast(s32, dst[column]) + dc[column] - bottom, 0, 255))
            for row in 1_u32 until 4
            {
                let offset = row * stride + column
                dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + bottom, 0, 255))
            }
        }

        return
    }

    var rows = [cast #bit(Simd.U32x4, Simd.load(coefficients)), cast #bit(Simd.U32x4, Simd.load(coefficients + 4)),
                cast #bit(Simd.U32x4, Simd.load(coefficients + 8)), cast #bit(Simd.U32x4, Simd.load(coefficients + 12))]

    // The integer rounding makes the horizontal and vertical pass order significant.
    Simd.transpose4x4(&rows)
    inverseWalshPass4(&rows)
    Simd.transpose4x4(&rows)
    inverseWalshPass4(&rows)

    let line0 = addPrediction4(rows[0], dst)
    let line1 = addPrediction4(rows[1], dst + stride)
    let line2 = addPrediction4(rows[2], dst + stride * 2)
    let line3 = addPrediction4(rows[3], dst + stride * 3)
    let packed = cast #bit(Simd.U32x4, Simd.packUnsigned(Simd.packSigned(line0, line1), Simd.packSigned(line2, line3)))
    cast([*] u32, dst)[0]              = packed[0]
    cast([*] u32, dst + stride)[0]     = packed[1]
    cast([*] u32, dst + stride * 2)[0] = packed[2]
    cast([*] u32, dst + stride * 3)[0] = packed[3]
}
