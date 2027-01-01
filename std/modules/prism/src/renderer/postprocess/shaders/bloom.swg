#global internal
#global namespace Shading

// The push constants of the bloom shader.
struct BloomPush
{
    tables:  U32x4     // Chain buffer, source texture, float bits of the coarser weight, and the output selector.
                      // Zero downsamples, one upsamples into the chain, and a separate output encodes its entry plus one.
    sizes:   S32x4     // Width and height of the level read, then of the level written.
    offsets: U32x4     // First texel of the level read, written and added, then float bits of the added level's weight.
    local:   U32x2     // Exposure state, zero to leave the source as it is, then the local contrast of its shadows and highlights as two half floats.
}

// Offset that names the source texture instead of a level of the chain.
const SourceTexture = 0xFFFFFFFF_u32

private const BloomGroup = 8_s32

// Eight pairs, one odd texel and two guards per side.
private const Span = 21_s32

// Eight consecutive output centers span at most 3.5 coarse texels. Their bases cover at most five texels, plus one tap at
// each end of the tent.
private const TentSize = 7_s32

// Each source row is reduced once, then read by every vertical footprint in the group. No group reads another group's
// result.
private groupshared var WideRows:   [Span] [BloomGroup] F32x3
private groupshared var NarrowRows: [Span] [BloomGroup] F32x3
private groupshared var Tent:       [TentSize] [TentSize] F32x3

private func fetchLevel(push: *const BloomPush, offset: u32, size, texel: S32x2)->F32x3
{
    let at = clamp(texel, cast(S32x2, [0, 0]), size - 1)
    if offset == SourceTexture
    {
        let color = fetchTexel(push.tables.y, at).xyz
        if push.local.x == 0
        {
            return color
        }

        // The glow spreads the light that the output shows, which the local exposure has already compressed. A blur needs no more
        // than the exposure of each texel by its own luminance.
        let exposed = Swag.log2(Swag.max(Swag.vecDot(color, Luminance), 1e-6)) + bufferAt!{F32x4}(push.local.x)[0].w
        let base    = exposed - Swag.log2(0.18_f32)
        let slopes  = Swag.Shader.unpackHalf2x16(push.local.y)
        return color * Swag.exp2(base * ((base < 0 ? slopes.x : slopes.y) - 1))
    }

    return bufferAt!{F32x4}(push.tables.x)[offset + cast(u32, at.y * size.x + at.x)].xyz
}

// Returns the weights of three texels in the box after a filter at 2 texels with (1, 2, 1) / 4, and at one with (1, 0, 1) / 2.
//
// They are the two separable halves of the 13-tap kernel. On an odd axis the box covers two whole texels plus a fraction,
// split between its ends. Every input texel contributes equally.
private func boxWeights(index, source, destination: s32)->F32x3
{
    let tail  = cast(f32, source - 2 * destination)
    let whole = cast(f32, destination)
    let first = whole - cast(f32, index) * tail
    return cast(F32x3, [first, whole, cast(f32, source - destination) - first]) / cast(f32, source)
}

// Returns a texel moved inside by reflection at the boundary.
//
// Clamping a two-texel lobe repeats the edge instead of giving the adjacent texel its share.
private func reflectTexel(p, size: S32x2)->S32x2 => Swag.min(Swag.max(p, -p - 1), 2 * size - 1 - p)

private func downsample(push: *const BloomPush, texel: S32x2)->F32x3
{
    let local  = cast(S32x2, Swag.Shader.localInvocationId().xy)
    let origin = 2 * (texel - local) - 2
    let x      = 2 * local.x
    let wx     = boxWeights(texel.x, push.sizes.x, push.sizes.z)
    var y      = local.y
    while y < Span
    {
        var taps: [7] F32x3
        for i in 7_s32
        {
            taps[i] = fetchLevel(push, push.offsets.x, push.sizes.xy, reflectTexel(origin + cast(S32x2, [x + i, y]), push.sizes.xy))
        }

        let ac = taps[0] + taps[2]
        let bd = taps[1] + taps[3]
        let ce = taps[2] + taps[4]
        let df = taps[3] + taps[5]
        let eg = taps[4] + taps[6]
        WideRows[y][local.x]   = ((ac + ce) * wx.x + (bd + df) * wx.y + (ce + eg) * wx.z) * 0.25
        NarrowRows[y][local.x] = (bd * wx.x + ce * wx.y + df * wx.z) * 0.5
        y += BloomGroup
    }

    Swag.Shader.workgroupBarrier()

    let row = 2 * local.y
    let wy  = boxWeights(texel.y, push.sizes.y, push.sizes.w)
    var sum: F32x3
    for i in 3_s32
    {
        let wide   = WideRows[row + i][local.x] + 2 * WideRows[row + i + 2][local.x] + WideRows[row + i + 4][local.x]
        let narrow = NarrowRows[row + i + 1][local.x] + NarrowRows[row + i + 3][local.x]
        sum += (wide + 2 * narrow) * (0.125 * wy[i])
    }

    return sum
}

// Integrates a linear tent across two fine pixels.
//
// Adjacent footprints overlap by one pixel, so every source interval contributes twice even on odd levels. The resulting
// quadratic weights join continuously as the footprint moves across a texel center, without changing the nine taps or the
// gain.
private func tentWeights(delta, stepSize: f32)->F32x3
{
    const Zero: F32x2 = [0, 0]
    let d: F32x2 = [-delta, delta]
    let width    = Swag.min(Swag.max(d + stepSize, Zero), 2 * stepSize)
    let sides    = Swag.max(d - stepSize, Zero) + width * width * (0.25 / stepSize)
    return [sides.x, 1 - sides.x - sides.y, sides.y]
}

private func upsample!{Weighted: bool}(push: *const BloomPush, texel: S32x2, scale: F32x2, firstBase: S32x2)->F32x3
{
    let center = (cast(F32x2, texel) + 0.5) * scale
    let base   = Swag.floor(center)
    let delta  = center - base - 0.5
    let wx     = tentWeights(delta.x, scale.x)
    let wy     = tentWeights(delta.y, scale.y)
    let first  = cast(S32x2, base) - firstBase
    var tent: F32x3
    for y in 3_s32
    {
        var row: F32x3
        for x in 3_s32
        {
            row += Tent[first.y + y][first.x + x] * wx[x]
        }

        tent += row * wy[y]
    }

    if Weighted
    {
        let coarser = tent * cast #bit (f32, push.tables.z)
        let weight  = cast #bit (f32, push.offsets.w)
        if weight == 0
        {
            return coarser
        }

        return coarser + fetchLevel(push, push.offsets.z, push.sizes.zw, texel) * weight
    }

    return tent + fetchLevel(push, push.offsets.z, push.sizes.zw, texel)
}

// Runs one step of the bloom chain of Jimenez 2014, on levels stored one after the other in a storage buffer of float
// texels.
//
// A downsample halves a level with the 13-tap filter; an upsample adds the next coarser upsampled level, widened by a 3x3
// tent, to a level. Both filters keep the average of what they read, so the sum of the upsampled levels divided by their
// total weight keeps the energy of the frame. Level zero is the half-resolution source texture, read through the tables.
private func spread!{Weighted: bool}(push: BloomPush)
{
    let texel = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    var result: F32x3
    if push.tables.w == 0
    {
        result = downsample(ref push, texel)
        if Swag.vecAny(texel >= push.sizes.zw)
        {
            return
        }
    }
    else
    {
        let scale     = cast(F32x2, push.sizes.xy) / cast(F32x2, push.sizes.zw)
        let local     = cast(S32x2, Swag.Shader.localInvocationId().xy)
        let firstBase = cast(S32x2, Swag.floor((cast(F32x2, texel - local) + 0.5) * scale))
        if Swag.vecAll(local < TentSize)
        {
            Tent[local.y][local.x] = fetchLevel(ref push, push.offsets.x, push.sizes.xy, firstBase + local - 1)
        }

        Swag.Shader.workgroupBarrier()
        if Swag.vecAny(texel >= push.sizes.zw)
        {
            return
        }

        result = upsample!{Weighted}(ref push, texel, scale, firstBase)
    }

    let output = push.tables.w > 1 ? push.tables.w - 1 : push.tables.x
    writableAt!{F32x4}(output)[push.offsets.y + cast(u32, texel.y * push.sizes.z + texel.x)] = [result.x, result.y, result.z, 1]
}

#[Swag.Shader.Compute(8, 8)]
func spreadBloom(push: BloomPush)
{
    spread!{false}(push)
}

#[Swag.Shader.Compute(8, 8)]
func spreadBloomWeighted(push: BloomPush)
{
    spread!{true}(push)
}
