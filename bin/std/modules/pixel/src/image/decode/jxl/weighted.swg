//! Format: JPEG XL modular weighted prediction and error context.
//! Role: Reconstructs predictor state using the two most recent rows of errors.

#global namespace Jxl
#global private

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

struct PredictionErrors
{
    individual: [4] u32
    combined:   s64
}

internal struct WeightedRows
{
    line:       Array!{PredictionErrors}
    candidates: [4] s64
    combined:   s64
    rowSize, current, previous: u32
}

impl WeightedRows
{
    internal mtd reset(width: u32)
    {
        .rowSize = width + 2
        .line.resize(.rowSize * 2)
        .current = .rowSize
    }

    internal mtd next()
    {
        let completed = .current
        .current  = .previous
        .previous = completed
    }

    internal mtd predict(config: *const Weights, samples: Neighbors, x, width: u32, property: *s32)->s32 fail
    {
        let west      = x ? .line[.current + x - 1].combined : 0_s64
        let north     = ref .line[.previous + x]
        let northWest = ref .line[.previous + (x ? x - 1 : x)]
        let northEast = ref .line[.previous + (x + 1 < width ? x + 1 : x)]
        var extreme   = west
        for candidate in [north.combined, northWest.combined, northEast.combined] where Math.abs(candidate) > Math.abs(extreme)
        {
            extreme = candidate
        }

        deref property = cast(s32, extreme)

        let left       = cast(s64, samples.left) * 8
        let top        = cast(s64, samples.top) * 8
        let ahead      = cast(s64, samples.ahead) * 8
        let diagonal   = cast(s64, samples.diagonal) * 8
        let above      = cast(s64, samples.above) * 8
        let totalError = north.combined + west
        let c          = ref config.coefficients
        .candidates[0] = left + ahead - top
        .candidates[1] = top - (((totalError + northEast.combined) * (deref c)[0]) >> 5)
        .candidates[2] = left - (((totalError + northWest.combined) * (deref c)[1]) >> 5)
        .candidates[3] = top - ((northWest.combined * (deref c)[2] + north.combined * (deref c)[3] +
                                 northEast.combined * (deref c)[4] + (above - top) * (deref c)[5] +
                                 (diagonal - left) * (deref c)[6]) >> 5)

        for candidate in .candidates
        {
            if Math.abs(candidate) > 0x0800_0000
            {
                fail InvalidFormatError{"JPEG XL weighted prediction exceeds the sample range"}
            }
        }

        var scales: [4] u32
        var total:  u32
        for i in 4
        {
            let error     = north.individual[i] + northWest.individual[i] + northEast.individual[i]
            let magnitude = 31 - Math.leadingZeros(error + 1)
            let shift     = magnitude > 5 ? magnitude - 5 : 0_u32
            let scale     = 4 + ((config.balance[i] * Reciprocals[error >> shift]) >> shift)
            scales[i] = scale
            total     += scale
        }

        let reduction = 27 - Math.leadingZeros(total)
        var numerator:   s64
        var denominator: u32
        for i in 4
        {
            let scale = scales[i] >> reduction
            numerator   += .candidates[i] * scale
            denominator += scale
        }

        numerator += cast(s64, denominator >> 1) - 1
        .combined = (numerator * Reciprocals[denominator - 1]) >> 24
        if ((north.combined ^ west) | (north.combined ^ northWest.combined)) <= 0
        {
            let lo = Math.min(left, Math.min(top, ahead))
            let hi = Math.max(left, Math.max(top, ahead))
            .combined = Math.clamp(.combined, lo, hi)
        }

        return cast(s32, (.combined + 3) >> 3)
    }

    internal mtd accept(x: u32, reconstructed: s32)
    {
        let sample = cast(s64, reconstructed) * 8
        let target = ref .line[.current + x]
        let carry  = ref .line[.previous + x + 1]
        target.combined = .combined - sample
        for i in 4
        {
            let error = cast(u32, (Math.abs(.candidates[i] - sample) + 3) >> 3)
            target.individual[i] = error
            carry.individual[i]  += error
        }
    }
}
