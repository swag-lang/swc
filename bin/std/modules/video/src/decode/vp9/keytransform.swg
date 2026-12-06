//! Format: 8-bit VP9 quantized intra coefficients with 4x4 and 8x8 transforms.
//! Role: Applies the picture quantizers and adds the inverse transform to the predictor.
//
#global namespace Vp9
#global internal

using Core.Math

enum IntraTransform
{
    DctDct
    AdstDct     // Vertical ADST.
    DctAdst     // Horizontal ADST.
    AdstAdst
}

struct KeyQuantizer
{
    dc: s32
    ac: s32
}

func keyTransformType(mode: IntraMode, chroma: bool)->IntraTransform
{
    if chroma
    {
        return .DctDct
    }

    switch mode
    {
    case .Vertical, .D117, .D63:    return .AdstDct
    case .Horizontal, .D153, .D207: return .DctAdst
    case .D135, .TrueMotion:        return .AdstAdst
    default: return .DctDct
    }
}

func keyQuantizer(quantization: const *Quantization, chroma: bool)->KeyQuantizer
{
    const Dc: [256] s32 = [
        4, 8, 8, 9, 10, 11, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19,
        20, 21, 22, 23, 24, 25, 26, 26, 27, 28, 29, 30, 31, 32, 32, 33,
        34, 35, 36, 37, 38, 38, 39, 40, 41, 42, 43, 43, 44, 45, 46, 47,
        48, 48, 49, 50, 51, 52, 53, 53, 54, 55, 56, 57, 57, 58, 59, 60,
        61, 62, 62, 63, 64, 65, 66, 66, 67, 68, 69, 70, 70, 71, 72, 73,
        74, 74, 75, 76, 77, 78, 78, 79, 80, 81, 81, 82, 83, 84, 85, 85,
        87, 88, 90, 92, 93, 95, 96, 98, 99, 101, 102, 104, 105, 107, 108, 110,
        111, 113, 114, 116, 117, 118, 120, 121, 123, 125, 127, 129, 131, 134, 136, 138,
        140, 142, 144, 146, 148, 150, 152, 154, 156, 158, 161, 164, 166, 169, 172, 174,
        177, 180, 182, 185, 187, 190, 192, 195, 199, 202, 205, 208, 211, 214, 217, 220,
        223, 226, 230, 233, 237, 240, 243, 247, 250, 253, 257, 261, 265, 269, 272, 276,
        280, 284, 288, 292, 296, 300, 304, 309, 313, 317, 322, 326, 330, 335, 340, 344,
        349, 354, 359, 364, 369, 374, 379, 384, 389, 395, 400, 406, 411, 417, 423, 429,
        435, 441, 447, 454, 461, 467, 475, 482, 489, 497, 505, 513, 522, 530, 539, 549,
        559, 569, 579, 590, 602, 614, 626, 640, 654, 668, 684, 700, 717, 736, 755, 775,
        796, 819, 843, 869, 896, 925, 955, 988, 1022, 1058, 1098, 1139, 1184, 1232, 1282, 1336]
    const Ac: [256] s32 = [
        4, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
        23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38,
        39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54,
        55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70,
        71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86,
        87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102,
        104, 106, 108, 110, 112, 114, 116, 118, 120, 122, 124, 126, 128, 130, 132, 134,
        136, 138, 140, 142, 144, 146, 148, 150, 152, 155, 158, 161, 164, 167, 170, 173,
        176, 179, 182, 185, 188, 191, 194, 197, 200, 203, 207, 211, 215, 219, 223, 227,
        231, 235, 239, 243, 247, 251, 255, 260, 265, 270, 275, 280, 285, 290, 295, 300,
        305, 311, 317, 323, 329, 335, 341, 347, 353, 359, 366, 373, 380, 387, 394, 401,
        408, 416, 424, 432, 440, 448, 456, 465, 474, 483, 492, 501, 510, 520, 530, 540,
        550, 560, 571, 582, 593, 604, 615, 627, 639, 651, 663, 676, 689, 702, 715, 729,
        743, 757, 771, 786, 801, 816, 832, 848, 864, 881, 898, 915, 933, 951, 969, 988,
        1007, 1026, 1046, 1066, 1087, 1108, 1129, 1151, 1173, 1196, 1219, 1243, 1267, 1292, 1317, 1343,
        1369, 1396, 1423, 1451, 1479, 1508, 1537, 1567, 1597, 1628, 1660, 1692, 1725, 1759, 1793, 1828]
    let index = cast(s32, quantization.baseIndex)
    let dc    = clamp(index + (chroma ? quantization.uvDcDelta : quantization.yDcDelta), 0, 255)
    let ac    = clamp(index + (chroma ? quantization.uvAcDelta : 0_s8), 0, 255)
    return {dc: Dc[dc], ac: Ac[ac]}
}

#[Swag.Inline]
private func roundTransform(value: s64)->s32 => cast(s32, (value + 8192) >> 14)

private func inverseDctLine4(x0, x1, x2, x3: s64)->[4] s32
{
    const Cos8  = 15137_s64
    const Cos16 = 11585_s64
    const Cos24 = 6270_s64
    let evenSum  = roundTransform((x0 + x2) * Cos16)
    let evenDiff = roundTransform((x0 - x2) * Cos16)
    let oddDiff  = roundTransform(x1 * Cos24 - x3 * Cos8)
    let oddSum   = roundTransform(x1 * Cos8 + x3 * Cos24)
    return [evenSum + oddSum, evenDiff + oddDiff, evenDiff - oddDiff, evenSum - oddSum]
}

private func inverseAdstLine4(x0, x1, x2, x3: s64)->[4] s32
{
    const Sin1 = 5283_s64
    const Sin2 = 9929_s64
    const Sin3 = 13377_s64
    const Sin4 = 15212_s64
    let first  = Sin1 * x0 + Sin4 * x2 + Sin2 * x3
    let second = Sin2 * x0 - Sin1 * x2 - Sin4 * x3
    let middle = Sin3 * x1
    let third  = Sin3 * (x0 - x2 + x3)
    return [roundTransform(first + middle), roundTransform(second + middle),
            roundTransform(third), roundTransform(first + second - middle)]
}

func addLossyResidual4(dst: [*] u8, stride: u32, coefficients: const [*] s32, quantizer: KeyQuantizer, transform: IntraTransform)
{
    let horizontalAdst = transform == .DctAdst or transform == .AdstAdst
    let verticalAdst   = transform == .AdstDct or transform == .AdstAdst
    var rows: [16] s32
    for row in 4_u32
    {
        let source = coefficients + row * 4
        let dc     = cast(s64, row ? quantizer.ac : quantizer.dc)
        let ac     = cast(s64, quantizer.ac)
        let x0     = source[0] * dc
        let x1     = source[1] * ac
        let x2     = source[2] * ac
        let x3     = source[3] * ac
        let line   = horizontalAdst ? inverseAdstLine4(x0, x1, x2, x3) : inverseDctLine4(x0, x1, x2, x3)
        for column in 4_u32
        {
            rows[row * 4 + column] = line[column]
        }
    }

    for column in 4_u32
    {
        let x0   = cast(s64, rows[column])
        let x1   = cast(s64, rows[column + 4])
        let x2   = cast(s64, rows[column + 8])
        let x3   = cast(s64, rows[column + 12])
        let line = verticalAdst ? inverseAdstLine4(x0, x1, x2, x3) : inverseDctLine4(x0, x1, x2, x3)
        for row in 4_u32
        {
            let offset = row * stride + column
            dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + ((line[row] + 8) >> 4), 0, 255))
        }
    }
}

private func inverseDctLine8(source: const [*] s64)->[8] s32
{
    const Cos4  = 16069_s64
    const Cos12 = 13623_s64
    const Cos16 = 11585_s64
    const Cos20 = 9102_s64
    const Cos28 = 3196_s64
    let even   = inverseDctLine4(source[0], source[2], source[4], source[6])
    let first  = roundTransform(source[1] * Cos28 - source[7] * Cos4)
    let second = roundTransform(source[5] * Cos12 - source[3] * Cos20)
    let third  = roundTransform(source[5] * Cos20 + source[3] * Cos12)
    let last   = roundTransform(source[1] * Cos4 + source[7] * Cos28)
    let diff0  = first - second
    let diff1  = last - third
    let outer0 = first + second
    let inner0 = roundTransform(cast(s64, diff1 - diff0) * Cos16)
    let inner1 = roundTransform(cast(s64, diff0 + diff1) * Cos16)
    let outer1 = last + third
    return [even[0] + outer1, even[1] + inner1, even[2] + inner0, even[3] + outer0,
            even[3] - outer0, even[2] - inner0, even[1] - inner1, even[0] - outer1]
}

private func adstRotation(value, other, cosine, sine: s64)->[2] s64
{
    return [value * cosine + other * sine, value * sine - other * cosine]
}

private func inverseAdstLine8(source: const [*] s64)->[8] s32
{
    // The asymmetric sine transform rotates four pairs before combining their rounded sums.
    let r0    = adstRotation(source[7], source[0], 16305, 1606)
    let r1    = adstRotation(source[5], source[2], 14449, 7723)
    let r2    = adstRotation(source[3], source[4], 10394, 12665)
    let r3    = adstRotation(source[1], source[6], 4756, 15679)
    let low0  = roundTransform(r0[0] + r2[0])
    let low1  = roundTransform(r0[1] + r2[1])
    let low2  = roundTransform(r1[0] + r3[0])
    let low3  = roundTransform(r1[1] + r3[1])
    let high0 = roundTransform(r0[0] - r2[0])
    let high1 = roundTransform(r0[1] - r2[1])
    let high2 = roundTransform(r1[0] - r3[0])
    let high3 = roundTransform(r1[1] - r3[1])

    let r4        = adstRotation(high0, high1, 15137, 6270)
    let r5        = adstRotation(high3, high2, 6270, 15137)
    let outer0    = low0 + low2
    let outer1    = low1 + low3
    let outer2    = roundTransform(r4[0] + r5[1])
    let outer3    = roundTransform(r4[1] + r5[0])
    let lowDiff0  = low0 - low2
    let lowDiff1  = low1 - low3
    let highDiff0 = roundTransform(r4[0] - r5[1])
    let highDiff1 = roundTransform(r4[1] - r5[0])
    const Cos16 = 11585_s64
    let inner0 = roundTransform(cast(s64, lowDiff0 + lowDiff1) * Cos16)
    let inner1 = roundTransform(cast(s64, lowDiff0 - lowDiff1) * Cos16)
    let inner2 = roundTransform(cast(s64, highDiff0 + highDiff1) * Cos16)
    let inner3 = roundTransform(cast(s64, highDiff0 - highDiff1) * Cos16)
    return [outer0, -outer2, inner2, -inner0, inner1, -inner3, outer3, -outer1]
}

func addLossyResidual8(dst: [*] u8, stride: u32, coefficients: const [*] s32, quantizer: KeyQuantizer, transform: IntraTransform)
{
    let horizontalAdst = transform == .DctAdst or transform == .AdstAdst
    let verticalAdst   = transform == .AdstDct or transform == .AdstAdst
    var rows:   [64] s32
    var source: [8] s64
    let ac = cast(s64, quantizer.ac)
    for row in 8_u32
    {
        let dc = cast(s64, row ? quantizer.ac : quantizer.dc)
        source[0] = coefficients[row * 8] * dc
        for column in 1_u32 until 8
        {
            source[column] = coefficients[row * 8 + column] * ac
        }

        let line = horizontalAdst ? inverseAdstLine8(source.buffer) : inverseDctLine8(source.buffer)
        for column in 8_u32
        {
            rows[row * 8 + column] = line[column]
        }
    }

    for column in 8_u32
    {
        for row in 8_u32
        {
            source[row] = rows[row * 8 + column]
        }

        let line = verticalAdst ? inverseAdstLine8(source.buffer) : inverseDctLine8(source.buffer)
        for row in 8_u32
        {
            let offset = row * stride + column
            dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + ((line[row] + 16) >> 5), 0, 255))
        }
    }
}
