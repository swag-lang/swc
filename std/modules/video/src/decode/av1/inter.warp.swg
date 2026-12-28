//! Format: AV1 warp models.
//! Role: Fits an affine motion to the neighbours of a block and splits it into two shears.
//
#global #[Swag.StrictSafety]
#global namespace Av1
#global internal

using Core, Core.Math

// An affine motion in units of 1 / 65536, in the order of the format, and the shears that apply it.
struct WarpModel
{
    values: [6] s32 = [0, 0, 65536, 0, 0, 65536]
    alpha:  s32
    beta:   s32
    gamma:  s32
    delta:  s32
    valid:  bool     // Whether the shears are known and small enough to predict with.
}

private struct Reciprocal
{
    factor: s64
    shift:  u32
}

// The division by a value that is not zero, as a product then a shift.
private func reciprocal(value: s64)->Reciprocal
{
    let magnitude = cast(u64, abs(value))
    let log       = 63 - cast(u32, Swag.leadingZeros(magnitude))
    let rest      = magnitude - (1_u64 << log)
    let index     = log > 8 ? (rest + (1_u64 << (log - 9))) >> (log - 8) : rest << (8 - log)
    let factor    = cast(s64, Reciprocals[index])
    return {factor: value < 0 ? -factor : factor, shift: log + 14}
}

// Derives the shears of a model from its `values`, and whether they make it `valid`.
func deriveShears(model: *WarpModel)
{
    #[Swag.Inline]
    func reduce(value: s64)->s32 => cast(s32, roundShiftSymmetric(clamp(value, -32768, 32767), 6)) * 64

    const Unit = 65536_s64
    model.valid = false
    if model.values[2] <= 0
    {
        return
    }

    let divisor = reciprocal(model.values[2])
    let across  = cast(s64, model.values[3])
    let down    = cast(s64, model.values[4])
    model.alpha = reduce(model.values[2] - Unit)
    model.beta  = reduce(across)
    model.gamma = reduce(roundShiftSymmetric(down * Unit * divisor.factor, divisor.shift))
    model.delta = reduce(model.values[5] - roundShiftSymmetric(across * down * divisor.factor, divisor.shift) - Unit)
    model.valid = 4 * abs(model.alpha) + 7 * abs(model.beta) < Unit and 4 * abs(model.gamma) + 4 * abs(model.delta) < Unit
}

// Fits a model to the motion of up to 8 neighbours of a luma block.
//
// `samples` holds the row and column of the middle of each neighbour, then those it moves to, in eighths
// of a sample. `column` and `row` place the block, whose own vector is in eighths too.
func fitWarpModel(samples: *const ([8, 4] s32), count, column, row, width, height: u32, vectorRow, vectorColumn: s32)->WarpModel
{
    var result: WarpModel
    let middleX = cast(s32, column + width / 2) - 1
    let middleY = cast(s32, row + height / 2) - 1

    #[Swag.Inline]
    func product(a, b: s32)->s64 => ((cast(s64, a) * b) >> 2) + a + b

    var squareX, squareY, cross: s64
    var towardsX, towardsY:      [2] s64
    for index in count
    {
        let sourceY = (deref samples)[index, 0] - middleY * 8
        let sourceX = (deref samples)[index, 1] - middleX * 8
        let targetY = (deref samples)[index, 2] - middleY * 8 - vectorRow
        let targetX = (deref samples)[index, 3] - middleX * 8 - vectorColumn
        if abs(sourceX - targetX) >= 256 or abs(sourceY - targetY) >= 256
        {
            continue
        }

        squareX     += product(sourceX, sourceX) + 8
        cross       += product(sourceX, sourceY) + 4
        squareY     += product(sourceY, sourceY) + 8
        towardsX[0] += product(sourceX, targetX) + 8
        towardsX[1] += product(sourceY, targetX) + 4
        towardsY[0] += product(sourceX, targetY) + 4
        towardsY[1] += product(sourceY, targetY) + 8
    }

    let determinant = squareX * squareY - cross * cross
    if not determinant
    {
        return result
    }

    var divisor = reciprocal(determinant)
    var shift   = cast(s32, divisor.shift) - 16
    if shift < 0
    {
        divisor.factor *= 1_s64 << cast(u8, -shift)
        shift = 0
    }

    #[Swag.Inline]
    func divide(value: s64, divisor: Reciprocal, shift, center: s32)->s32
    {
        return cast(s32, clamp(roundShiftSymmetric(value * divisor.factor, cast(u32, shift)), center - 8191, center + 8191))
    }

    result.values[2] = divide(squareY * towardsX[0] - cross * towardsX[1], divisor, shift, 65536)
    result.values[3] = divide(squareX * towardsX[1] - cross * towardsX[0], divisor, shift, 0)
    result.values[4] = divide(squareY * towardsY[0] - cross * towardsY[1], divisor, shift, 0)
    result.values[5] = divide(squareX * towardsY[1] - cross * towardsY[0], divisor, shift, 65536)

    const Reach = 1_s64 << 23
    let x     = cast(s64, middleX)
    let y     = cast(s64, middleY)
    let moveX = cast(s64, vectorColumn) * 8192 - x * (result.values[2] - 65536) - y * result.values[3]
    let moveY = cast(s64, vectorRow) * 8192 - x * result.values[4] - y * (result.values[5] - 65536)
    result.values[0] = cast(s32, clamp(moveX, -Reach, Reach - 1))
    result.values[1] = cast(s32, clamp(moveY, -Reach, Reach - 1))
    deriveShears(ref result)
    return result
}
