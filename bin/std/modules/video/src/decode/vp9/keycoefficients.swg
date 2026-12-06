//! Format: VP9 lossless intra 4x4 residuals.
//! Role: Decodes coefficient tokens in default scan order and reconstructs their signed residuals.
//
#global namespace Vp9
#global internal

using Core.Math

struct KeyCoefficientProbs4
{
    values: [2, 6, 6, 3] u8
}

func keyCoefficientProbs4(updates: const *KeyProbabilityUpdates)->KeyCoefficientProbs4
{
    var result: KeyCoefficientProbs4
    for plane in 2_u64
    {
        for band in 6_u64
        {
            for context in band ? 6_u64 : 3_u64
            {
                for node in 3_u64
                {
                    result.values[plane, band, context, node] = applyProbabilityUpdate(KeyCoefficientDefaults4[plane, band, context, node],
                                                                                       updates.coefficient[0, plane, 0, band, context, node])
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

func readKeyCoefficients4(reader: *RangeReader, probabilities: const *KeyCoefficientProbs4, chroma: bool, scan: u32, initialContext: u32, coefficients: [*] s32)->u32 fail
{
    const Band = [0_u32, 1, 1, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 5, 5, 5]

    // Each entry contains the raster position followed by the two energy neighbors.
    const Scan: [3, 16, 3] u8 = [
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
    Swag.assert(initialContext <= 2)
    let plane        = cast(u32, chroma)
    var energy: [16] u8
    var afterNonzero = true
    for index in 16_u32
    {
        let position = Scan[scan, index, 0]
        let context  = index ? (1 + cast(u32, energy[Scan[scan, index, 1]]) + energy[Scan[scan, index, 2]]) / 2 : initialContext
        let band     = Band[index]
        if afterNonzero and not (try reader.read(probabilities.values[plane, band, context, 0]))
        {
            return cast(u32, index)
        }

        if not (try reader.read(probabilities.values[plane, band, context, 1]))
        {
            // VP9 omits EOB decisions between consecutive ZERO tokens.
            afterNonzero = false
            continue
        }

        afterNonzero     = true
        energy[position] = 1
        var magnitude = 1_s32
        let pivot     = probabilities.values[plane, band, context, 2]
        if try reader.read(pivot)
        {
            magnitude = try readCoefficientMagnitude(reader, pivot, &energy[position])
        }

        coefficients[position] = (try reader.read(128)) ? -magnitude : magnitude
    }

    return 16
}

private func inverseWalshLine4(source: const [*] s32, step: u32)->[4] s32
{
    let sum        = source[0] + source[step]
    let difference = source[step * 2] - source[step * 3]
    let middle     = (sum - difference) >> 1
    let low        = middle - source[step * 3]
    let high       = middle - source[step]
    return [sum - low, low, high, difference + high]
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

    var rows: [16] s32
    for row in 4_u32
    {
        let line = inverseWalshLine4(coefficients + row * 4, 1)
        for column in 4_u32
        {
            rows[row * 4 + column] = line[column]
        }
    }

    for column in 4_u32
    {
        let line = inverseWalshLine4(rows.buffer + column, 4)
        for row in 4_u32
        {
            let pixel = dst + row * stride + column
            pixel[0] = cast(u8, clamp(cast(s32, pixel[0]) + line[row], 0, 255))
        }
    }
}
