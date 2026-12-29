#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct PostSourcePush { source, sampler: u32 }     // Table entries of the scene color.

// Four samples along an axis, and the weight of each.
private struct TapKernel
{
    positions: F32x4
    weights:   F32x4
}

// A linear sample at a texel corner averages the surrounding four texels. Reflect before clamping so the outer lobes preserve the
// mean at the border.
func postSourceBox(push: PostSourcePush, corner, size: F32x2)->F32x3
{
    let uv = clamp(Swag.min(Swag.abs(corner), size * 2 - corner), splat2(0.5), size - 0.5) / size
    return sampleTexture(push.source, push.sampler, uv).xyz
}

// For odd extents split the footprint between three source texels, as in bloom.swg. Fold adjacent weights into linear texture samples.
private func axisKernel(index, size: f32, isWide: bool)->TapKernel
{
    if size == 1
    {
        return {[0.5, 0.5, 0.5, 0.5], [1, 0, 0, 0]}
    }

    let count        = Swag.floor(size * 0.5)
    let odd          = size - 2 * count
    let a            = (count - index * odd) / size
    let b            = count / size
    let c            = 1 - a - b
    let even:  F32x4 = isWide ? cast(F32x4, [a, 2 * a + c, a + 2 * c, c]) : cast(F32x4, [a, a + c, c, 0])
    let other: F32x4 = isWide ? cast(F32x4, [b, 2 * b, b, 0]) : cast(F32x4, [b, b, 0, 0])
    let steps: F32x4 = [0, 2, 4, 6]
    let sum          = even + other
    return {steps + (2 * index + (isWide ? -1.5_f32 : -0.5)) + other / Swag.max(sum, splat4(1e-8)), sum * (isWide ? 0.25_f32 : 0.5)}
}

private func filteredAt!{Columns: s32, Rows: s32}(push: PostSourcePush, index, size: F32x2, isWide: bool)->F32x3
{
    let x    = axisKernel(index.x, size.x, isWide)
    let y    = axisKernel(index.y, size.y, isWide)
    let full = cast(S32x2, size)
    let taps = Columns == 0 ? Swag.min((full & 1) + (isWide ? 3_s32 : 2), full) : cast(S32x2, [Columns, Rows])
    var result: F32x3
    for j in taps.y
    {
        for i in taps.x
        {
            result += postSourceBox(push, [x.positions[i], y.positions[j]], size) * (x.weights[i] * y.weights[j])
        }
    }

    return result
}

// Fixes the number of taps for each odd footprint so the shader can unroll the filter.
private func filterOdd!{OddX: s32, OddY: s32}(push: PostSourcePush, index, size: F32x2)->F32x3
{
    const WideX   = 3_s32 + OddX
    const WideY   = 3_s32 + OddY
    const NarrowX = 2_s32 + OddX
    const NarrowY = 2_s32 + OddY
    let wide      = filteredAt!{WideX, WideY}(push, index, size, true)
    let narrow    = filteredAt!{NarrowX, NarrowY}(push, index, size, false)
    return (wide + narrow) * 0.5
}

// Halves the resolved scene color into the source of bloom and exposure metering, with the 13-tap filter of Jimenez 2014: five
// overlapping 2x2 boxes in the pattern of a 4x4 block, whose weights add up to one, so the average of the frame is kept and a single
// bright pixel does not flicker as the frame moves.
private func halfScene!{FixedOdd: bool}(push: PostSourcePush)->F32x4
{
    // The outer corners, then the sides, then the inner box.
    const Taps:    [12] F32x2 = [[-2, -2], [2, -2], [-2, 2], [2, 2], [0, -2], [-2, 0], [2, 0], [0, 2], [-1, -1], [1, -1], [-1, 1], [1, 1]]
    const Weights: [3] f32    = [0.03125, 0.0625, 0.125]
    let place  = Swag.Shader.fragmentPosition().xy
    let extent = Swag.Shader.extent(textureAt(push.source))
    let size   = cast(F32x2, extent)
    if Swag.vecAny((extent & 1) != 0)
    {
        let index = Swag.floor(place)
        #static if FixedOdd
        {
            if Swag.vecAll(extent > 1)
            {
                let odd = extent & 1
                var color: F32x3
                if odd.x != 0 and odd.y != 0
                {
                    color = filterOdd!{1_s32, 1_s32}(push, index, size)
                }
                else if odd.x != 0
                {
                    color = filterOdd!{1_s32, 0_s32}(push, index, size)
                }
                else
                {
                    color = filterOdd!{0_s32, 1_s32}(push, index, size)
                }

                return withAlpha(Swag.max(color, splat3(0)), 1)
            }
        }

        let wide   = filteredAt!{0_s32, 0_s32}(push, index, size, true)
        let narrow = filteredAt!{0_s32, 0_s32}(push, index, size, false)
        return withAlpha(Swag.max((wide + narrow) * 0.5, splat3(0)), 1)
    }

    let center = place * (size / Swag.max(Swag.floor(size * 0.5), splat2(1)))
    var result = postSourceBox(push, center, size) * 0.125
    for group in 3
    {
        var sum: F32x3
        for i in 4
        {
            sum += postSourceBox(push, center + Taps[group * 4 + i], size)
        }

        result += sum * Weights[group]
    }

    return withAlpha(Swag.max(result, splat3(0)), 1)
}

#[Swag.Shader.Fragment]
func halveScene(push: PostSourcePush)->F32x4
{
    return halfScene!{false}(push)
}

#[Swag.Shader.Fragment]
func halveOddScene(push: PostSourcePush)->F32x4
{
    return halfScene!{true}(push)
}
