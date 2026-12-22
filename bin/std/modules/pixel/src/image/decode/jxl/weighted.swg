//! Format: JPEG XL modular weighted prediction and error context.
//! Role: Reconstructs predictor state using the two most recent rows of errors.

#global namespace Jxl
#global private

using Core.Math.Simd
using Swag, Core, Core.Errors

internal struct Weights
{
    coefficients: [7] s64 = [16, 10, 7, 7, 7, 0, 0]
    balance:      [4] u32 = [13, 12, 12, 12]
}

internal func readWeights(input: *BitInput)->Weights fail
{
    var result: Weights
    if not try input.read(1)
    {
        for ref coefficient in result.coefficients
        {
            deref coefficient = try input.read(5)
        }

        for ref balance in result.balance
        {
            deref balance = try input.read(4)
        }
    }

    return result
}

// Fixed-point reciprocals floor(2^24 / (index + 1)).
const Reciprocals: [64] u32 = [
    16777216, 8388608, 5592405, 4194304, 3355443, 2796202, 2396745, 2097152,
    1864135, 1677721, 1525201, 1398101, 1290555, 1198372, 1118481, 1048576,
    986895, 932067, 883011, 838860, 798915, 762600, 729444, 699050,
    671088, 645277, 621378, 599186, 578524, 559240, 541200, 524288,
    508400, 493447, 479349, 466033, 453438, 441505, 430185, 419430,
    409200, 399457, 390167, 381300, 372827, 364722, 356962, 349525,
    342392, 335544, 328965, 322638, 316551, 310689, 305040, 299593,
    294337, 289262, 284359, 279620, 275036, 270600, 266305, 262144]

internal struct WeightedRows
{
    individual: Array!{U32x4}     // Rounded error of each predictor, with the errors of its next neighbor added.
    combined:   Array!{s32}
    candidates: [4] s32
    guess:      s32
    rowSize, current, previous: u32
}

impl WeightedRows
{
    internal mtd reset(width: u32)
    {
        .rowSize = width + 2
        .individual.resize(.rowSize * 2)
        .combined.resize(.rowSize * 2)
        .current = .rowSize
    }

    internal mtd next()
    {
        let completed = .current
        .current  = .previous
        .previous = completed
    }

    #[Swag.Inline]
    internal mtd predict(config: *const Weights, samples: *const Neighbors, x, width: u32, property: *s32)->s32 fail
    {
        const Limit = 0x0800_0000_s64
        let earlier   = .combined.storage() + .previous + x
        let before    = x ? 1_u32 : 0_u32
        let after     = x + 1 < width ? 1_u32 : 0_u32
        let west      = cast(s64, x ? .combined.storage()[.current + x - 1] : 0_s32)
        let north     = cast(s64, earlier[0])
        let northWest = cast(s64, (earlier - before)[0])
        let northEast = cast(s64, earlier[after])
        var extreme   = west
        extreme        = Math.abs(north) > Math.abs(extreme) ? north : extreme
        extreme        = Math.abs(northWest) > Math.abs(extreme) ? northWest : extreme
        extreme        = Math.abs(northEast) > Math.abs(extreme) ? northEast : extreme
        deref property = cast(s32, extreme)

        let left       = cast(s64, samples.left) * 8
        let top        = cast(s64, samples.top) * 8
        let ahead      = cast(s64, samples.ahead) * 8
        let diagonal   = cast(s64, samples.diagonal) * 8
        let above      = cast(s64, samples.above) * 8
        let totalError = north + west
        let c          = ref config.coefficients
        let first      = left + ahead - top
        let second     = top - (((totalError + northEast) * (deref c)[0]) >> 5)
        let third      = left - (((totalError + northWest) * (deref c)[1]) >> 5)
        let fourth     = top - ((northWest * (deref c)[2] + north * (deref c)[3] +
                                 northEast * (deref c)[4] + (above - top) * (deref c)[5] +
                                 (diagonal - left) * (deref c)[6]) >> 5)
        if Math.max(Math.max(first, second), Math.max(third, fourth)) > Limit or
           Math.min(Math.min(first, second), Math.min(third, fourth)) < -Limit
        {
            fail InvalidFormatError{"JPEG XL weighted prediction exceeds the sample range"}
        }

        .candidates[0] = cast(s32, first)
        .candidates[1] = cast(s32, second)
        .candidates[2] = cast(s32, third)
        .candidates[3] = cast(s32, fourth)

        var errors: [4] u32
        let recent = .individual.storage() + .previous + x
        Simd.store(errors.buffer, recent[0] + (recent - before)[0] + recent[after])
        let scale0      = weightOf(errors[0], config.balance[0])
        let scale1      = weightOf(errors[1], config.balance[1])
        let scale2      = weightOf(errors[2], config.balance[2])
        let scale3      = weightOf(errors[3], config.balance[3])
        let reduction   = 27 - Math.leadingZeros(scale0 + scale1 + scale2 + scale3)
        let share0      = scale0 >> reduction
        let share1      = scale1 >> reduction
        let share2      = scale2 >> reduction
        let share3      = scale3 >> reduction
        let denominator = share0 + share1 + share2 + share3
        let numerator   = first * share0 + second * share1 + third * share2 + fourth * share3 + cast(s64, denominator >> 1) - 1
        var guess       = (numerator * Reciprocals[denominator - 1]) >> 24
        if ((north ^ west) | (north ^ northWest)) <= 0
        {
            let lo = Math.min(left, Math.min(top, ahead))
            let hi = Math.max(left, Math.max(top, ahead))
            guess = Math.clamp(guess, lo, hi)
        }

        .guess = cast(s32, guess)
        return cast(s32, (guess + 3) >> 3)
    }

    #[Swag.Inline]
    internal mtd accept(x: u32, reconstructed: s32)
    {
        let sample = reconstructed * 8
        let errors = (Math.abs(Simd.load(.candidates.buffer) - Simd.splat(sample)) + Simd.splat(3_s32)) >> 3
        let target = .individual.storage() + x
        .combined.storage()[.current + x] = .guess - sample
        target[.current]      = cast #bit(U32x4, errors)
        target[.previous + 1] += cast #bit(U32x4, errors)
    }
}

// Gives a predictor more influence the smaller its recent errors.
#[Swag.Inline]
func weightOf(error, balance: u32)->u32
{
    let magnitude = 31 - Math.leadingZeros(error + 1)
    let shift     = Math.max(magnitude, 5_u32) - 5
    return 4 + ((balance * Reciprocals[error >> shift]) >> shift)
}
