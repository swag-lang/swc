//! Format: JPEG XL modular weighted prediction and error context.
//! Role: Reconstructs predictor state using the two most recent rows of errors.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Core.Math.Simd, Core.Math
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
        where ends .combined
        where ends .individual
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
    internal mtd predict(config: *const Weights, samples: *const Neighbors!{s32}, x, width: u32, property: *s32)->s32 fail
    {
        const Limit = 0x0800_0000_s64
        let middle    = .previous + x
        let before    = middle - (x ? 1_u32 : 0_u32)
        let after     = middle + (x + 1 < width ? 1_u32 : 0_u32)
        let west      = cast(s64, x ? .combined[.current + x - 1] : 0_s32)
        let north     = cast(s64, .combined[middle])
        let northWest = cast(s64, .combined[before])
        let northEast = cast(s64, .combined[after])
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
        let first      = left + ahead - top
        let second     = top - (((totalError + northEast) * config.coefficients[0]) >> 5)
        let third      = left - (((totalError + northWest) * config.coefficients[1]) >> 5)
        let fourth     = top - ((northWest * config.coefficients[2] + north * config.coefficients[3] +
                                 northEast * config.coefficients[4] + (above - top) * config.coefficients[5] +
                                 (diagonal - left) * config.coefficients[6]) >> 5)
        if Math.max(Math.max(first, second), Math.max(third, fourth)) > Limit or
           Math.min(Math.min(first, second), Math.min(third, fourth)) < -Limit
        {
            fail InvalidFormatError{"JPEG XL weighted prediction exceeds the sample range"}
        }

        .candidates[0] = cast(s32, first)
        .candidates[1] = cast(s32, second)
        .candidates[2] = cast(s32, third)
        .candidates[3] = cast(s32, fourth)

        let errors      = .individual[middle] + .individual[before] + .individual[after]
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
        let errors = (Math.abs(Slice.loadAt!{S32x4}(.candidates, 0) - Simd.splat(sample)) + Simd.splat(3_s32)) >> 3
        .combined[.current + x]        = .guess - sample
        .individual[.current + x]      = cast #bit(U32x4, errors)
        .individual[.previous + x + 1] += cast #bit(U32x4, errors)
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

// The predictor of samples beyond 20 bits. Its values do not fit in the lanes of [[WeightedRows]].
internal struct WideWeightedRows
{
    individual: Array!{#type [4] u32}     // Rounded error of each predictor, with the errors of its next neighbor added.
    combined:   Array!{s32}
    candidates: [4] s64
    guess:      s64
    rowSize, current, previous: u32
}

impl WideWeightedRows
{
    internal mtd reset(width: u32)
        where ends .combined
        where ends .individual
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

    internal mtd predict(config: *const Weights, samples: *const Neighbors!{s64}, x, width: u32, property: *s32)->s64 fail
    {
        let middle    = .previous + x
        let before    = middle - (x ? 1_u32 : 0_u32)
        let after     = middle + (x + 1 < width ? 1_u32 : 0_u32)
        let west      = cast(s64, x ? .combined[.current + x - 1] : 0_s32)
        let north     = cast(s64, .combined[middle])
        let northWest = cast(s64, .combined[before])
        let northEast = cast(s64, .combined[after])
        var extreme   = west
        for error in [north, northWest, northEast]
        {
            extreme = Math.abs(error) > Math.abs(extreme) ? error : extreme
        }

        deref property = cast(s32, extreme)

        let left       = samples.left * 8
        let top        = samples.top * 8
        let ahead      = samples.ahead * 8
        let totalError = north + west
        .candidates[0] = left + ahead - top
        .candidates[1] = top - (((totalError + northEast) * config.coefficients[0]) >> 5)
        .candidates[2] = left - (((totalError + northWest) * config.coefficients[1]) >> 5)
        .candidates[3] = top - ((northWest * config.coefficients[2] + north * config.coefficients[3] +
                                 northEast * config.coefficients[4] + (samples.above * 8 - top) * config.coefficients[5] +
                                 (samples.diagonal * 8 - left) * config.coefficients[6]) >> 5)

        var scales: [4] u32
        var total:  u32
        for ref scale, i in scales
        {
            let error = .individual[middle][i] + #wrap .individual[before][i] + #wrap .individual[after][i]
            deref scale = weightOf(Math.min(error, Swag.U32.Max - 1), config.balance[i])
            total       += deref scale
        }

        let reduction = 27 - Math.leadingZeros(total)
        var numerator:   s64
        var denominator: u32
        for scale, i in scales
        {
            numerator   += .candidates[i] * (scale >> reduction)
            denominator += scale >> reduction
        }

        numerator += cast(s64, denominator >> 1) - 1
        .guess    = (numerator * Reciprocals[denominator - 1]) >> 24
        if ((north ^ west) | (north ^ northWest)) <= 0
        {
            .guess = Math.clamp(.guess, Math.min(left, Math.min(top, ahead)), Math.max(left, Math.max(top, ahead)))
        }

        return (.guess + 3) >> 3
    }

    internal mtd accept(x: u32, reconstructed: s32)
    {
        let sample = cast(s64, reconstructed) * 8
        .combined[.current + x] = cast #wrap(s32, .guess - sample)
        for candidate, i in .candidates
        {
            let error = cast #wrap(u32, (Math.abs(candidate - sample) + 3) >> 3)
            .individual[.current + x][i]      = error
            .individual[.previous + x + 1][i] = .individual[.previous + x + 1][i] + #wrap error
        }
    }
}
