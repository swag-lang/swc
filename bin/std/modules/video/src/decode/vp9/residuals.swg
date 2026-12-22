//! Format: 8-bit VP9 quantized intra coefficients with transforms through 32x32.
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

struct BlockQuantizer
{
    dc: s32
    ac: s32
}

func intraTransformType(mode: IntraMode, chroma: bool)->IntraTransform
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

func blockQuantizer(quantization: *const Quantization, chroma: bool)->BlockQuantizer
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

// A DCT with only the DC coefficient contributes the same residual to every pixel.
func addLossyDcResidual!{Size: u32}(dst: [*] u8, stride: u32, coefficient: s32, quantizer: BlockQuantizer)
{
    const Cos16 = 11585_s64
    const Shift = Size == 4 ? 4_u32 : (Size == 8 ? 5_u32 : 6_u32)
    let dc     = cast(s64, coefficient) * quantizer.dc / (Size == 32 ? 2 : 1)
    let first  = roundTransform(dc * Cos16)
    let second = roundTransform(first * Cos16)
    let delta  = (second + (1_s32 << (Shift - 1))) >> Shift
    let add    = Simd.splat(cast(u8, clamp(delta, 0, 255)))
    let sub    = Simd.splat(cast(u8, clamp(-delta, 0, 255)))
    for row in Size
    {
        let line = dst + row * stride
        if Size == 4
        {
            let pixels = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, line)[0]))
            Simd.storeLow4(line, Simd.subSaturating(Simd.addSaturating(pixels, add), sub))
        }
        else if Size == 8
        {
            let pixels = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, line)[0]))
            Simd.storeLow8(line, Simd.subSaturating(Simd.addSaturating(pixels, add), sub))
        }
        else
        {
            for chunk in Size / 16
            {
                let pixels  = line + 16 * chunk
                let samples = Simd.load(pixels)
                Simd.store(pixels, Simd.subSaturating(Simd.addSaturating(samples, add), sub))
            }
        }
    }
}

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

private func addLossyResidualWide4(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform)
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

#[Swag.Inline]
private func roundTransform4(value: Simd.S32x4)->Simd.S32x4 => (value + 8192) >> 14

#[Swag.Inline]
private func inverseDctParallel4(x0, x1, x2, x3: Simd.S32x4)->[4] Simd.U32x4
{
    const Cos8  = 15137_s32
    const Cos16 = 11585_s32
    const Cos24 = 6270_s32
    let evenSum  = roundTransform4((x0 + x2) * Cos16)
    let evenDiff = roundTransform4((x0 - x2) * Cos16)
    let oddDiff  = roundTransform4(x1 * Cos24 - x3 * Cos8)
    let oddSum   = roundTransform4(x1 * Cos8 + x3 * Cos24)
    return [cast #bit(Simd.U32x4, evenSum + oddSum), cast #bit(Simd.U32x4, evenDiff + oddDiff),
            cast #bit(Simd.U32x4, evenDiff - oddDiff), cast #bit(Simd.U32x4, evenSum - oddSum)]
}

#[Swag.Inline]
private func inverseAdstParallel4(x0, x1, x2, x3: Simd.S32x4)->[4] Simd.U32x4
{
    const Sin1 = 5283_s32
    const Sin2 = 9929_s32
    const Sin3 = 13377_s32
    const Sin4 = 15212_s32
    let first  = Sin1 * x0 + Sin4 * x2 + Sin2 * x3
    let second = Sin2 * x0 - Sin1 * x2 - Sin4 * x3
    let middle = Sin3 * x1
    let third  = Sin3 * (x0 - x2 + x3)
    return [cast #bit(Simd.U32x4, roundTransform4(first + middle)), cast #bit(Simd.U32x4, roundTransform4(second + middle)),
            cast #bit(Simd.U32x4, roundTransform4(third)), cast #bit(Simd.U32x4, roundTransform4(first + second - middle))]
}

#[Swag.Inline]
private func inverseParallel4(rows: *[4] Simd.U32x4, adst: bool)
{
    let x0 = cast #bit(Simd.S32x4, (deref rows)[0])
    let x1 = cast #bit(Simd.S32x4, (deref rows)[1])
    let x2 = cast #bit(Simd.S32x4, (deref rows)[2])
    let x3 = cast #bit(Simd.S32x4, (deref rows)[3])
    deref rows = adst ? inverseAdstParallel4(x0, x1, x2, x3) : inverseDctParallel4(x0, x1, x2, x3)
}

#[Swag.Inline]
private func addLossyPrediction4(residual: Simd.U32x4, pixels: [*] const u8)->Simd.S32x4
{
    let bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, pixels)[0]))
    let wide  = Simd.widenLow(Simd.widenLow(bytes))
    return ((cast #bit(Simd.S32x4, residual) + 8) >> 4) + cast #bit(Simd.S32x4, wide)
}

func addLossyResidual4(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform)
{
    const DcLane: Simd.S32x4 = [1, 0, 0, 0]
    let ac    = Simd.splat(quantizer.ac)
    let first = Simd.load(coefficients) * (ac + DcLane * (quantizer.dc - quantizer.ac))
    let row1  = Simd.load(coefficients + 4) * ac
    let row2  = Simd.load(coefficients + 8) * ac
    let row3  = Simd.load(coefficients + 12) * ac
    let bits  = abs(first) | abs(row1) | abs(row2) | abs(row3)

    // At most 44577 times the largest input magnitude is accumulated in one pass.
    // Below 2^14 both passes including rounding fit signed 32 bits.
    if Simd.anyTrue(bits > Simd.splat(16383_s32))
    {
        addLossyResidualWide4(dst, stride, coefficients, quantizer, transform)
        return
    }

    var rows = [cast #bit(Simd.U32x4, first), cast #bit(Simd.U32x4, row1),
                cast #bit(Simd.U32x4, row2), cast #bit(Simd.U32x4, row3)]
    let horizontalAdst = transform == .DctAdst or transform == .AdstAdst
    let verticalAdst   = transform == .AdstDct or transform == .AdstAdst
    Simd.transpose4x4(ref rows)
    inverseParallel4(ref rows, horizontalAdst)
    Simd.transpose4x4(ref rows)
    inverseParallel4(ref rows, verticalAdst)

    let line0  = addLossyPrediction4(rows[0], dst)
    let line1  = addLossyPrediction4(rows[1], dst + stride)
    let line2  = addLossyPrediction4(rows[2], dst + stride * 2)
    let line3  = addLossyPrediction4(rows[3], dst + stride * 3)
    let packed = cast #bit(Simd.U32x4, Simd.packUnsigned(Simd.packSigned(line0, line1), Simd.packSigned(line2, line3)))
    cast([*] u32, dst)[0] = packed[0]
    cast([*] u32, dst + stride)[0]     = packed[1]
    cast([*] u32, dst + stride * 2)[0] = packed[2]
    cast([*] u32, dst + stride * 3)[0] = packed[3]
}

private func inverseDctLine8!{Step: u32}(source: [*] const s64)->[8] s32
{
    const Cos4  = 16069_s64
    const Cos12 = 13623_s64
    const Cos16 = 11585_s64
    const Cos20 = 9102_s64
    const Cos28 = 3196_s64
    let even   = inverseDctLine4(source[0], source[2 * Step], source[4 * Step], source[6 * Step])
    let first  = roundTransform(source[Step] * Cos28 - source[7 * Step] * Cos4)
    let second = roundTransform(source[5 * Step] * Cos12 - source[3 * Step] * Cos20)
    let third  = roundTransform(source[5 * Step] * Cos20 + source[3 * Step] * Cos12)
    let last   = roundTransform(source[Step] * Cos4 + source[7 * Step] * Cos28)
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

private func inverseAdstLine8(source: [*] const s64)->[8] s32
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

#[Swag.Inline]
private func rotateDctPair4!{High: bool, A: s16, B: s16, C: s16, D: s16}(first, second: Simd.S16x8)->[2] Simd.S32x4
{
    const First:  Simd.S16x8 = [A, B, A, B, A, B, A, B]
    const Second: Simd.S16x8 = [C, D, C, D, C, D, C, D]
    let left  = cast #bit(Simd.U16x8, first)
    let right = cast #bit(Simd.U16x8, second)
    var interleaved: Simd.U16x8
    #static if High
    {
        interleaved = Simd.interleaveHigh(left, right)
    }
    else
    {
        interleaved = Simd.interleaveLow(left, right)
    }

    let pairs = cast #bit(Simd.S16x8, interleaved)
    return [roundTransform4(Simd.mulAddPairs(pairs, First)), roundTransform4(Simd.mulAddPairs(pairs, Second))]
}

#[Swag.Inline]
private func rotateDctPair8!{A: s16, B: s16, C: s16, D: s16}(first, second: Simd.S16x8)->[2] Simd.S16x8
{
    let low  = rotateDctPair4!{false, A, B, C, D}(first, second)
    let high = rotateDctPair4!{true, A, B, C, D}(first, second)
    return [Simd.packSigned(low[0], high[0]), Simd.packSigned(low[1], high[1])]
}

#[Swag.Inline]
private func inverseHorizontalDct8(rows: *[8] Simd.U16x8)
{
    const Cos4  = 16069_s16
    const Cos8  = 15137_s16
    const Cos12 = 13623_s16
    const Cos16Q15: Simd.S16x8 = [23170, 23170, 23170, 23170, 23170, 23170, 23170, 23170]
    const Cos20 = 9102_s16
    const Cos24 = 6270_s16
    const Cos28 = 3196_s16

    // The input guard bounds both sums before each Q15 product to signed words.
    let x0       = cast #bit(Simd.S16x8, (deref rows)[0])
    let x4       = cast #bit(Simd.S16x8, (deref rows)[4])
    let evenSum  = Swag.vecMulRoundQ15(x0 + x4, Cos16Q15)
    let evenDiff = Swag.vecMulRoundQ15(x0 - x4, Cos16Q15)
    let odd      = rotateDctPair8!{Cos24, -Cos8, Cos8, Cos24}(cast #bit(Simd.S16x8, (deref rows)[2]), cast #bit(Simd.S16x8, (deref rows)[6]))
    let first    = rotateDctPair8!{Cos28, -Cos4, Cos4, Cos28}(cast #bit(Simd.S16x8, (deref rows)[1]), cast #bit(Simd.S16x8, (deref rows)[7]))
    let second   = rotateDctPair8!{Cos12, -Cos20, Cos20, Cos12}(cast #bit(Simd.S16x8, (deref rows)[5]), cast #bit(Simd.S16x8, (deref rows)[3]))
    let e0       = evenSum + odd[1]
    let e1       = evenDiff + odd[0]
    let e2       = evenDiff - odd[0]
    let e3       = evenSum - odd[1]
    let diff0    = first[0] - second[0]
    let diff1    = first[1] - second[1]
    let outer0   = first[0] + second[0]
    let outer1   = first[1] + second[1]
    let inner0   = Swag.vecMulRoundQ15(diff1 - diff0, Cos16Q15)
    let inner1   = Swag.vecMulRoundQ15(diff1 + diff0, Cos16Q15)

    deref rows = [cast #bit(Simd.U16x8, e0 + outer1), cast #bit(Simd.U16x8, e1 + inner1),
                  cast #bit(Simd.U16x8, e2 + inner0), cast #bit(Simd.U16x8, e3 + outer0),
                  cast #bit(Simd.U16x8, e3 - outer0), cast #bit(Simd.U16x8, e2 - inner0),
                  cast #bit(Simd.U16x8, e1 - inner1), cast #bit(Simd.U16x8, e0 - outer1)]
}

#[Swag.Inline]
private func inverseVerticalDct8!{High: bool}(rows: *const ([8] Simd.U16x8))->[8] Simd.U32x4
{
    const Cos4  = 16069_s16
    const Cos8  = 15137_s16
    const Cos12 = 13623_s16
    const Cos16 = 11585_s16
    const Cos20 = 9102_s16
    const Cos24 = 6270_s16
    const Cos28 = 3196_s16
    let even   = rotateDctPair4!{High, Cos16, Cos16, Cos16, -Cos16}(cast #bit(Simd.S16x8, (deref rows)[0]), cast #bit(Simd.S16x8, (deref rows)[4]))
    let odd    = rotateDctPair4!{High, Cos24, -Cos8, Cos8, Cos24}(cast #bit(Simd.S16x8, (deref rows)[2]), cast #bit(Simd.S16x8, (deref rows)[6]))
    let first  = rotateDctPair4!{High, Cos28, -Cos4, Cos4, Cos28}(cast #bit(Simd.S16x8, (deref rows)[1]), cast #bit(Simd.S16x8, (deref rows)[7]))
    let second = rotateDctPair4!{High, Cos12, -Cos20, Cos20, Cos12}(cast #bit(Simd.S16x8, (deref rows)[5]), cast #bit(Simd.S16x8, (deref rows)[3]))
    let e0     = even[0] + odd[1]
    let e1     = even[1] + odd[0]
    let e2     = even[1] - odd[0]
    let e3     = even[0] - odd[1]
    let diff0  = first[0] - second[0]
    let diff1  = first[1] - second[1]
    let outer0 = first[0] + second[0]
    let outer1 = first[1] + second[1]
    let inner0 = roundTransform4((diff1 - diff0) * cast(s32, Cos16))
    let inner1 = roundTransform4((diff1 + diff0) * cast(s32, Cos16))

    return [cast #bit(Simd.U32x4, e0 + outer1), cast #bit(Simd.U32x4, e1 + inner1),
            cast #bit(Simd.U32x4, e2 + inner0), cast #bit(Simd.U32x4, e3 + outer0),
            cast #bit(Simd.U32x4, e3 - outer0), cast #bit(Simd.U32x4, e2 - inner0),
            cast #bit(Simd.U32x4, e1 - inner1), cast #bit(Simd.U32x4, e0 - outer1)]
}

#[Swag.Inline]
private func addDctPrediction8(residual0, residual1: Simd.U32x4, pixels: [*] u8)
{
    let bytes      = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, pixels)[0]))
    let prediction = cast #bit(Simd.S16x8, Simd.widenLow(bytes))
    let low        = (cast #bit(Simd.S32x4, residual0) + 16) >> 5
    let high       = (cast #bit(Simd.S32x4, residual1) + 16) >> 5

    // Any narrowed residual beyond signed-word range already clips for every byte predictor.
    let words = Simd.addSaturating(Simd.packSigned(low, high), prediction)
    Simd.storeLow8(pixels, Simd.packUnsigned(words, words))
}

private func tryAddDctResidual8(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer)->bool
{
    const DcLane: Simd.S32x4 = [1, 0, 0, 0]
    let ac = Simd.splat(quantizer.ac)
    var rows:      [8] Simd.U16x8
    var magnitude: Simd.S32x4
    for row in 8_u32
    {
        let source = coefficients + row * 8
        let dc     = ac + DcLane * (row == 0 ? quantizer.dc - quantizer.ac : 0_s32)
        let low    = Simd.load(source) * dc
        let high   = Simd.load(source + 4) * ac
        magnitude |= abs(low) | abs(high)
        rows[row] = cast #bit(Simd.U16x8, Simd.packSigned(low, high))
    }

    // The 4095 input bound keeps every horizontal result within signed words.
    if Simd.anyTrue(magnitude > Simd.splat(4095_s32))
    {
        return false
    }

    Simd.transpose8x8(ref rows)
    inverseHorizontalDct8(ref rows)
    Simd.transpose8x8(ref rows)

    // Horizontal results fit words, and both vertical rotations return double words.
    let low  = inverseVerticalDct8!{false}(ref rows)
    let high = inverseVerticalDct8!{true}(ref rows)
    for row in 8_u32
    {
        addDctPrediction8(low[row], high[row], dst + row * stride)
    }

    return true
}

private func addLossyResidualWide8(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform)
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

        let line = horizontalAdst ? inverseAdstLine8(source.buffer) : inverseDctLine8!{1}(source.buffer)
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

        let line = verticalAdst ? inverseAdstLine8(source.buffer) : inverseDctLine8!{1}(source.buffer)
        for row in 8_u32
        {
            let offset = row * stride + column
            dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + ((line[row] + 16) >> 5), 0, 255))
        }
    }
}

private func inverseDctLine16!{Step: u32}(source: [*] const s64)->[16] s32
{
    const Cos8  = 15137_s64
    const Cos16 = 11585_s64
    const Cos24 = 6270_s64
    let even = inverseDctLine8!{2 * Step}(source)

    // Rotate the odd frequencies in pairs, keeping the rounding points of the VP9 transform.
    let rotated = [roundTransform(source[Step] * 1606 - source[15 * Step] * 16305),
                   roundTransform(source[9 * Step] * 12665 - source[7 * Step] * 10394),
                   roundTransform(source[5 * Step] * 7723 - source[11 * Step] * 14449),
                   roundTransform(source[13 * Step] * 15679 - source[3 * Step] * 4756),
                   roundTransform(source[13 * Step] * 4756 + source[3 * Step] * 15679),
                   roundTransform(source[5 * Step] * 14449 + source[11 * Step] * 7723),
                   roundTransform(source[9 * Step] * 10394 + source[7 * Step] * 12665),
                   roundTransform(source[Step] * 16305 + source[15 * Step] * 1606)]
    let pairs = [rotated[0] + rotated[1], rotated[0] - rotated[1],
                 rotated[3] - rotated[2], rotated[3] + rotated[2],
                 rotated[4] + rotated[5], rotated[4] - rotated[5],
                 rotated[7] - rotated[6], rotated[7] + rotated[6]]
    let low0  = roundTransform(pairs[6] * Cos24 - pairs[1] * Cos8)
    let low1  = roundTransform(-pairs[5] * Cos8 - pairs[2] * Cos24)
    let high0 = roundTransform(pairs[6] * Cos8 + pairs[1] * Cos24)
    let high1 = roundTransform(pairs[5] * Cos24 - pairs[2] * Cos8)
    let blend = [pairs[0] + pairs[3], low0 + low1, low0 - low1, pairs[0] - pairs[3],
                 pairs[7] - pairs[4], high0 - high1, high0 + high1, pairs[7] + pairs[4]]
    let odd = [blend[0], blend[1],
               roundTransform(cast(s64, blend[5] - blend[2]) * Cos16),
               roundTransform(cast(s64, blend[4] - blend[3]) * Cos16),
               roundTransform(cast(s64, blend[4] + blend[3]) * Cos16),
               roundTransform(cast(s64, blend[5] + blend[2]) * Cos16),
               blend[6], blend[7]]

    var result: [16] s32
    for column in 8_u32
    {
        result[column]      = even[column] + odd[7 - column]
        result[15 - column] = even[column] - odd[7 - column]
    }

    return result
}

#[Swag.Inline]
private func finishAdstLine16(group: [*] const s64, cosine: s64)->[8] s32
{
    let r0    = adstRotation(group[4], group[5], 15137, 6270)
    let r1    = adstRotation(group[7], group[6], 6270, 15137)
    let diff0 = group[0] - group[2]
    let diff1 = group[1] - group[3]
    let diff2 = cast(s64, roundTransform(r0[0] - r1[1]))
    let diff3 = cast(s64, roundTransform(r0[1] - r1[0]))
    return [cast(s32, group[0] + group[2]), cast(s32, group[1] + group[3]),
            roundTransform(-(diff0 + diff1) * cosine), roundTransform((diff0 - diff1) * cosine),
            roundTransform(r0[0] + r1[1]), roundTransform(r0[1] + r1[0]),
            roundTransform((diff2 + diff3) * cosine), roundTransform((diff3 - diff2) * cosine)]
}

private func inverseAdstLine16(source: [*] const s64)->[16] s32
{
    // Initial rotations pair the descending odd positions with the ascending even positions.
    const Cosines = [16364_s64, 15893, 14811, 13160, 11003, 8423, 5520, 2404]
    const Sines   = [804_s64, 3981, 7005, 9760, 12140, 14053, 15426, 16207]
    var rotated: [16] s64
    for index in 8_u32
    {
        let at   = index * 2
        let pair = adstRotation(source[15 - at], source[at], Cosines[index], Sines[index])
        rotated[at]     = pair[0]
        rotated[at + 1] = pair[1]
    }

    var low, high: [8] s64
    for index in 8_u32
    {
        low[index]  = roundTransform(rotated[index] + rotated[index + 8])
        high[index] = roundTransform(rotated[index] - rotated[index + 8])
    }

    let r0  = adstRotation(high[0], high[1], 16069, 3196)
    let r1  = adstRotation(high[2], high[3], 9102, 13623)
    let r2  = adstRotation(high[5], high[4], 3196, 16069)
    let r3  = adstRotation(high[7], high[6], 13623, 9102)
    let sum = [low[0] + low[4], low[1] + low[5], low[2] + low[6], low[3] + low[7],
               low[0] - low[4], low[1] - low[5], low[2] - low[6], low[3] - low[7]]
    let difference = [cast(s64, roundTransform(r0[0] + r2[1])), cast(s64, roundTransform(r0[1] + r2[0])),
                      cast(s64, roundTransform(r1[0] + r3[1])), cast(s64, roundTransform(r1[1] + r3[0])),
                      cast(s64, roundTransform(r0[0] - r2[1])), cast(s64, roundTransform(r0[1] - r2[0])),
                      cast(s64, roundTransform(r1[0] - r3[1])), cast(s64, roundTransform(r1[1] - r3[0]))]
    const Cos16 = 11585_s64
    let first  = finishAdstLine16(sum.buffer, Cos16)
    let second = finishAdstLine16(difference.buffer, -Cos16)
    return [first[0], -second[0], second[4], -first[4], first[6], second[6], second[2], first[2],
            first[3], second[3], second[7], first[7], first[5], -second[5], second[1], -first[1]]
}

#[Swag.Inline]
private func inverseDctParallel8(first, second: *[4] Simd.U32x4)
{
    const Cos4  = 16069_s32
    const Cos12 = 13623_s32
    const Cos16 = 11585_s32
    const Cos20 = 9102_s32
    const Cos28 = 3196_s32
    let x0     = cast #bit(Simd.S32x4, (deref first)[0])
    let x1     = cast #bit(Simd.S32x4, (deref first)[1])
    let x2     = cast #bit(Simd.S32x4, (deref first)[2])
    let x3     = cast #bit(Simd.S32x4, (deref first)[3])
    let x4     = cast #bit(Simd.S32x4, (deref second)[0])
    let x5     = cast #bit(Simd.S32x4, (deref second)[1])
    let x6     = cast #bit(Simd.S32x4, (deref second)[2])
    let x7     = cast #bit(Simd.S32x4, (deref second)[3])
    let even   = inverseDctParallel4(x0, x2, x4, x6)
    let e0     = cast #bit(Simd.S32x4, even[0])
    let e1     = cast #bit(Simd.S32x4, even[1])
    let e2     = cast #bit(Simd.S32x4, even[2])
    let e3     = cast #bit(Simd.S32x4, even[3])
    let p0     = roundTransform4(x1 * Cos28 - x7 * Cos4)
    let p1     = roundTransform4(x5 * Cos12 - x3 * Cos20)
    let p2     = roundTransform4(x5 * Cos20 + x3 * Cos12)
    let p3     = roundTransform4(x1 * Cos4 + x7 * Cos28)
    let diff0  = p0 - p1
    let diff1  = p3 - p2
    let outer0 = p0 + p1
    let inner0 = roundTransform4((diff1 - diff0) * Cos16)
    let inner1 = roundTransform4((diff0 + diff1) * Cos16)
    let outer1 = p3 + p2
    deref first = [cast #bit(Simd.U32x4, e0 + outer1), cast #bit(Simd.U32x4, e1 + inner1),
                   cast #bit(Simd.U32x4, e2 + inner0), cast #bit(Simd.U32x4, e3 + outer0)]
    deref second = [cast #bit(Simd.U32x4, e3 - outer0), cast #bit(Simd.U32x4, e2 - inner0),
                    cast #bit(Simd.U32x4, e1 - inner1), cast #bit(Simd.U32x4, e0 - outer1)]
}

// Each lane is a separate column. The even frequencies are one 8-point DCT.
private func inverseDctColumns16(columns: [*] const s32)->[16] Simd.S32x4
{
    const Cos8  = 15137_s32
    const Cos16 = 11585_s32
    const Cos24 = 6270_s32
    var evenLow, evenHigh: [4] Simd.U32x4
    for index in 4_u32
    {
        evenLow[index]  = cast #bit(Simd.U32x4, Simd.load(columns + 32 * index))
        evenHigh[index] = cast #bit(Simd.U32x4, Simd.load(columns + 128 + 32 * index))
    }

    inverseDctParallel8(ref evenLow, ref evenHigh)

    let x1  = Simd.load(columns + 16)
    let x3  = Simd.load(columns + 48)
    let x5  = Simd.load(columns + 80)
    let x7  = Simd.load(columns + 112)
    let x9  = Simd.load(columns + 144)
    let x11 = Simd.load(columns + 176)
    let x13 = Simd.load(columns + 208)
    let x15 = Simd.load(columns + 240)
    let p0  = roundTransform4(x1 * 1606 - x15 * 16305)
    let p1  = roundTransform4(x9 * 12665 - x7 * 10394)
    let p2  = roundTransform4(x5 * 7723 - x11 * 14449)
    let p3  = roundTransform4(x13 * 15679 - x3 * 4756)
    let p4  = roundTransform4(x13 * 4756 + x3 * 15679)
    let p5  = roundTransform4(x5 * 14449 + x11 * 7723)
    let p6  = roundTransform4(x9 * 10394 + x7 * 12665)
    let p7  = roundTransform4(x1 * 16305 + x15 * 1606)

    let a      = p7 - p6
    let b      = p0 - p1
    let c      = p4 - p5
    let d      = p3 - p2
    let low0   = roundTransform4(a * Cos24 - b * Cos8)
    let low1   = roundTransform4(-c * Cos8 - d * Cos24)
    let high0  = roundTransform4(a * Cos8 + b * Cos24)
    let high1  = roundTransform4(c * Cos24 - d * Cos8)
    let first  = p0 + p1 - p3 - p2
    let second = p7 + p6 - p4 - p5
    let third  = low0 - low1
    let fourth = high0 - high1
    let odd    = [p0 + p1 + p3 + p2, low0 + low1,
                  roundTransform4((fourth - third) * Cos16),
                  roundTransform4((second - first) * Cos16),
                  roundTransform4((second + first) * Cos16),
                  roundTransform4((fourth + third) * Cos16),
                  high0 + high1, p7 + p6 + p4 + p5]

    var result: [16] Simd.S32x4
    for index in 4_u32
    {
        let low  = cast #bit(Simd.S32x4, evenLow[index])
        let high = cast #bit(Simd.S32x4, evenHigh[index])
        result[index]      = low + odd[7 - index]
        result[4 + index]  = high + odd[3 - index]
        result[11 - index] = high - odd[3 - index]
        result[15 - index] = low - odd[7 - index]
    }

    return result
}

private func tryAddDctColumns16(dst: [*] u8, stride: u32, rows: [*] const s32)->bool
{
    var magnitude: Simd.U32x4
    for vector in 64_u32
    {
        let samples = Simd.load(rows + vector * 4)
        magnitude |= cast #bit(Simd.U32x4, samples ^ (samples >> 31))
    }

    // Inputs in [-16384, 16383] keep every unrounded rotation inside signed 32 bits.
    if Simd.anyTrue(magnitude > Simd.splat(16383_u32))
    {
        return false
    }

    for group in 4_u32
    {
        let column = group * 4
        let lines  = inverseDctColumns16(rows + column)
        for row in 16_u32
        {
            let pixels = dst + row * stride + column
            let bytes  = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, pixels)[0]))
            let pred   = cast #bit(Simd.S32x4, Simd.widenLow(Simd.widenLow(bytes)))
            let sum    = pred + ((lines[row] + 32) >> 6)
            let packed = Simd.packSigned(sum, sum)
            Simd.storeLow4(pixels, Simd.packUnsigned(packed, packed))
        }
    }

    return true
}

func addLossyResidual16(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform, scan, endOfBlock: u32)
{
    if endOfBlock == 1 and transform == .DctDct
    {
        addLossyDcResidual!{16}(dst, stride, coefficients[0], quantizer)
        return
    }

    let activeRows     = coefficientRows16(scan, endOfBlock)
    let horizontalAdst = transform == .DctAdst or transform == .AdstAdst
    let verticalAdst   = transform == .AdstDct or transform == .AdstAdst
    var rows:   [256] s32
    var source: [16] s64
    let ac             = cast(s64, quantizer.ac)
    for row in activeRows
    {
        let dc = cast(s64, row ? quantizer.ac : quantizer.dc)
        source[0] = coefficients[row * 16] * dc
        for column in 1_u32 until 16
        {
            source[column] = coefficients[row * 16 + column] * ac
        }

        let line = horizontalAdst ? inverseAdstLine16(source.buffer) : inverseDctLine16!{1}(source.buffer)
        for column in 16_u32
        {
            rows[row * 16 + column] = line[column]
        }
    }

    for row in activeRows until 16
    {
        source[row] = 0
    }

    if not verticalAdst and tryAddDctColumns16(dst, stride, rows.buffer)
    {
        return
    }

    for column in 16_u32
    {
        for row in activeRows
        {
            source[row] = rows[row * 16 + column]
        }

        let line = verticalAdst ? inverseAdstLine16(source.buffer) : inverseDctLine16!{1}(source.buffer)
        for row in 16_u32
        {
            let offset = row * stride + column
            dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + ((line[row] + 32) >> 6), 0, 255))
        }
    }
}

// Each lane carries the same sample position from an independent transform.
#[Swag.Inline]
private func adstRotation4(value, other: Simd.S32x4, cosine, sine: s32)->[2] Simd.S32x4
{
    return [value * cosine + other * sine, value * sine - other * cosine]
}

#[Swag.Inline]
private func inverseAdstParallel8(first, second: *[4] Simd.U32x4)
{
    let x0 = cast #bit(Simd.S32x4, (deref first)[0])
    let x1 = cast #bit(Simd.S32x4, (deref first)[1])
    let x2 = cast #bit(Simd.S32x4, (deref first)[2])
    let x3 = cast #bit(Simd.S32x4, (deref first)[3])
    let x4 = cast #bit(Simd.S32x4, (deref second)[0])
    let x5 = cast #bit(Simd.S32x4, (deref second)[1])
    let x6 = cast #bit(Simd.S32x4, (deref second)[2])
    let x7 = cast #bit(Simd.S32x4, (deref second)[3])

    let r0    = adstRotation4(x7, x0, 16305, 1606)
    let r1    = adstRotation4(x5, x2, 14449, 7723)
    let r2    = adstRotation4(x3, x4, 10394, 12665)
    let r3    = adstRotation4(x1, x6, 4756, 15679)
    let low0  = roundTransform4(r0[0] + r2[0])
    let low1  = roundTransform4(r0[1] + r2[1])
    let low2  = roundTransform4(r1[0] + r3[0])
    let low3  = roundTransform4(r1[1] + r3[1])
    let high0 = roundTransform4(r0[0] - r2[0])
    let high1 = roundTransform4(r0[1] - r2[1])
    let high2 = roundTransform4(r1[0] - r3[0])
    let high3 = roundTransform4(r1[1] - r3[1])

    let r4        = adstRotation4(high0, high1, 15137, 6270)
    let r5        = adstRotation4(high3, high2, 6270, 15137)
    let outer0    = low0 + low2
    let outer1    = low1 + low3
    let outer2    = roundTransform4(r4[0] + r5[1])
    let outer3    = roundTransform4(r4[1] + r5[0])
    let lowDiff0  = low0 - low2
    let lowDiff1  = low1 - low3
    let highDiff0 = roundTransform4(r4[0] - r5[1])
    let highDiff1 = roundTransform4(r4[1] - r5[0])
    const Cos16 = 11585_s32
    let inner0 = roundTransform4((lowDiff0 + lowDiff1) * Cos16)
    let inner1 = roundTransform4((lowDiff0 - lowDiff1) * Cos16)
    let inner2 = roundTransform4((highDiff0 + highDiff1) * Cos16)
    let inner3 = roundTransform4((highDiff0 - highDiff1) * Cos16)
    deref first = [cast #bit(Simd.U32x4, outer0), cast #bit(Simd.U32x4, -outer2),
                   cast #bit(Simd.U32x4, inner2), cast #bit(Simd.U32x4, -inner0)]
    deref second = [cast #bit(Simd.U32x4, inner1), cast #bit(Simd.U32x4, -inner3),
                    cast #bit(Simd.U32x4, outer3), cast #bit(Simd.U32x4, -outer1)]
}

#[Swag.Inline]
private func inverseHybridParallel8(first, second: *[4] Simd.U32x4, adst: bool)
{
    if adst
    {
        inverseAdstParallel8(first, second)
    }
    else
    {
        inverseDctParallel8(first, second)
    }
}

private func tryAddHybridResidual8(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform)->bool
{
    const DcLane: Simd.S32x4 = [1, 0, 0, 0]
    let ac = Simd.splat(quantizer.ac)
    var blocks:    [4, 4] Simd.U32x4
    var magnitude: Simd.S32x4
    for row in 4_u32
    {
        let source      = coefficients + row * 8
        let dc          = ac + DcLane * (row == 0 ? quantizer.dc - quantizer.ac : 0_s32)
        let topLeft     = Simd.load(source) * dc
        let topRight    = Simd.load(source + 4) * ac
        let bottomLeft  = Simd.load(source + 32) * ac
        let bottomRight = Simd.load(source + 36) * ac
        magnitude      |= abs(topLeft) | abs(topRight) | abs(bottomLeft) | abs(bottomRight)
        blocks[0, row] = cast #bit(Simd.U32x4, topLeft)
        blocks[1, row] = cast #bit(Simd.U32x4, topRight)
        blocks[2, row] = cast #bit(Simd.U32x4, bottomLeft)
        blocks[3, row] = cast #bit(Simd.U32x4, bottomRight)
    }

    // Below 4096 the rounded sums in both transform passes fit signed double words.
    if Simd.anyTrue(magnitude > Simd.splat(4095_s32))
    {
        return false
    }

    let horizontal = transform == .DctAdst or transform == .AdstAdst
    let vertical   = transform == .AdstDct or transform == .AdstAdst
    Simd.transpose4x4(ref blocks[0])
    Simd.transpose4x4(ref blocks[1])
    Simd.transpose4x4(ref blocks[2])
    Simd.transpose4x4(ref blocks[3])
    inverseHybridParallel8(ref blocks[0], ref blocks[1], horizontal)
    inverseHybridParallel8(ref blocks[2], ref blocks[3], horizontal)
    Simd.transpose4x4(ref blocks[0])
    Simd.transpose4x4(ref blocks[1])
    Simd.transpose4x4(ref blocks[2])
    Simd.transpose4x4(ref blocks[3])
    inverseHybridParallel8(ref blocks[0], ref blocks[2], vertical)
    inverseHybridParallel8(ref blocks[1], ref blocks[3], vertical)
    for row in 4_u32
    {
        let pixels = dst + row * stride
        addDctPrediction8(blocks[0, row], blocks[1, row], pixels)
        addDctPrediction8(blocks[2, row], blocks[3, row], pixels + 4 * stride)
    }

    return true
}

func addLossyResidual8(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, transform: IntraTransform)
{
    let packed = transform == .DctDct ? tryAddDctResidual8(dst, stride, coefficients, quantizer) :
                 tryAddHybridResidual8(dst, stride, coefficients, quantizer, transform)
    if packed
    {
        return
    }

    addLossyResidualWide8(dst, stride, coefficients, quantizer, transform)
}

private func inverseDctLine32(source: [*] const s64)->[32] s32
{
    const Cosines = [16384_s64, 16364, 16305, 16207, 16069, 15893, 15679, 15426,
                     15137, 14811, 14449, 14053, 13623, 13160, 12665, 12140,
                     11585, 11003, 10394, 9760, 9102, 8423, 7723, 7005,
                     6270, 5520, 4756, 3981, 3196, 2404, 1606, 804]
    const Frequencies = [1_u32, 17, 9, 25, 5, 21, 13, 29]
    let even = inverseDctLine16!{2}(source)

    var odd: [16] s32
    for index in 8_u32
    {
        let frequency = Frequencies[index]
        let cosine    = Cosines[frequency]
        let sine      = Cosines[32 - frequency]
        let low       = source[frequency]
        let high      = source[32 - frequency]
        odd[index]      = roundTransform(low * sine - high * cosine)
        odd[15 - index] = roundTransform(low * cosine + high * sine)
    }

    var pairs: [16] s32
    for group in 4_u32
    {
        let at = group * 4
        pairs[at]     = odd[at] + odd[at + 1]
        pairs[at + 1] = odd[at] - odd[at + 1]
        pairs[at + 2] = odd[at + 3] - odd[at + 2]
        pairs[at + 3] = odd[at + 3] + odd[at + 2]
    }

    // Rotate the internal pairs and combine the two eight-entry groups separately.
    const Cos4  = 16069_s64
    const Cos12 = 13623_s64
    const Cos20 = 9102_s64
    const Cos28 = 3196_s64
    var rotated = pairs
    rotated[1]  = roundTransform(pairs[14] * Cos28 - pairs[1] * Cos4)
    rotated[14] = roundTransform(pairs[14] * Cos4 + pairs[1] * Cos28)
    rotated[2]  = roundTransform(-pairs[2] * Cos28 - pairs[13] * Cos4)
    rotated[13] = roundTransform(pairs[13] * Cos28 - pairs[2] * Cos4)
    rotated[5]  = roundTransform(pairs[10] * Cos12 - pairs[5] * Cos20)
    rotated[10] = roundTransform(pairs[10] * Cos20 + pairs[5] * Cos12)
    rotated[6]  = roundTransform(-pairs[6] * Cos12 - pairs[9] * Cos20)
    rotated[9]  = roundTransform(pairs[9] * Cos12 - pairs[6] * Cos20)
    for group in 2_u32
    {
        let at = group * 8
        for index in 2_u32
        {
            let front = at + index
            let back  = at + 3 - index
            pairs[front]     = rotated[front] + rotated[back]
            pairs[back]      = rotated[front] - rotated[back]
            pairs[front + 4] = rotated[back + 4] - rotated[front + 4]
            pairs[back + 4]  = rotated[back + 4] + rotated[front + 4]
        }
    }

    const Cos8  = 15137_s64
    const Cos24 = 6270_s64
    rotated = pairs
    for index in 2_u32 until 4
    {
        let back  = 15 - index
        let front = index + 2
        rotated[index]    = roundTransform(pairs[back] * Cos24 - pairs[index] * Cos8)
        rotated[back]     = roundTransform(pairs[back] * Cos8 + pairs[index] * Cos24)
        rotated[front]    = roundTransform(-pairs[front] * Cos24 - pairs[back - 2] * Cos8)
        rotated[back - 2] = roundTransform(pairs[back - 2] * Cos24 - pairs[front] * Cos8)
    }

    for index in 4_u32
    {
        let back = 7 - index
        pairs[index]     = rotated[index] + rotated[back]
        pairs[back]      = rotated[index] - rotated[back]
        pairs[index + 8] = rotated[back + 8] - rotated[index + 8]
        pairs[back + 8]  = rotated[back + 8] + rotated[index + 8]
    }

    const Cos16 = 11585_s64
    for index in 4_u32 until 8
    {
        let back = 15 - index
        let low  = pairs[index]
        let high = pairs[back]
        pairs[index] = roundTransform(cast(s64, high - low) * Cos16)
        pairs[back]  = roundTransform(cast(s64, high + low) * Cos16)
    }

    var result: [32] s32
    for index in 16_u32
    {
        let other = 15 - index
        result[other]      = even[other] + pairs[index]
        result[31 - other] = even[other] - pairs[index]
    }

    return result
}

func addLossyResidual32(dst: [*] u8, stride: u32, coefficients: [*] const s32, quantizer: BlockQuantizer, endOfBlock: u32)
{
    if endOfBlock == 1
    {
        addLossyDcResidual!{32}(dst, stride, coefficients[0], quantizer)
        return
    }

    var rows:   [1024] s32
    var source: [32] s64
    let ac         = cast(s64, quantizer.ac)
    let activeRows = coefficientRows32(endOfBlock)
    for row in activeRows
    {
        let dc = cast(s64, row ? quantizer.ac : quantizer.dc)
        source[0] = coefficients[row * 32] * dc / 2
        for column in 1_u32 until 32
        {
            source[column] = coefficients[row * 32 + column] * ac / 2
        }

        let line = inverseDctLine32(source.buffer)
        for column in 32_u32
        {
            rows[row * 32 + column] = line[column]
        }
    }

    for row in activeRows until 32
    {
        source[row] = 0
    }

    for column in 32_u32
    {
        for row in activeRows
        {
            source[row] = rows[row * 32 + column]
        }

        let line = inverseDctLine32(source.buffer)
        for row in 32_u32
        {
            let offset = row * stride + column
            dst[offset] = cast(u8, clamp(cast(s32, dst[offset]) + ((line[row] + 32) >> 6), 0, 255))
        }
    }
}
