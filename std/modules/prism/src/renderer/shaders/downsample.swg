#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the shader of the levels of the transmission source.
struct DownsamplePush
{
    source:      Texels!{.Rgba16F}     // Image of the level above.
    destination: Texels!{.Rgba16F}     // Image of the level written.
    second:      Texels!{.Rgba16F}     // Images of the two next levels, or zero.
    third:       Texels!{.Rgba16F}
    region:      U32x4     // First texel, then the one after the last.
}

// Texels of the level written, with the precision of the image between two reductions.
private groupshared var ReducedTile: [64] U32x2

private func roundedColor(value: F32x4)->U32x2 => [Swag.Shader.packHalf2x16(value.xy), Swag.Shader.packHalf2x16(value.zw)]

private func tileColor(index: u32)->F32x4
{
    let packed = ReducedTile[index]
    let low    = Swag.Shader.unpackHalf2x16(packed.x)
    let high   = Swag.Shader.unpackHalf2x16(packed.y)
    return [low.x, low.y, high.x, high.y]
}

// Returns the length of the span from `low` to `high` that texel `index` covers.
private func overlap(index: s32, low, high: f32)->f32
{
    return Swag.max(Swag.min(high, cast(f32, index + 1)) - Swag.max(low, cast(f32, index)), 0)
}

// Builds one level of the transmission source from the level above it, through storage images, or three at once.
//
// Each texel is the mean of the area it covers in the level above, every texel there weighted by its share of that area: a box
// filter that stays exact when a level's size is odd, where the linear blits of `generateMipmaps` sample a fixed two by two
// neighborhood and skip texels (five texels down to two read four of them), so the coarse levels the roughest surfaces read
// keep the mean of the whole scene.
#[Swag.Shader.Compute(8, 8)]
func downsampleLevel(push: DownsamplePush)
{
    let source      = push.source.image()
    let destination = push.destination.image()
    let size        = Swag.Shader.extent(destination)
    let id          = Swag.Shader.globalInvocationId().xy + push.region.xy
    let texel       = cast(S32x2, id)
    let isInside    = Swag.vecAll(id < push.region.zw)
    let sourceSize  = Swag.Shader.extent(source)

    // When both axes halve exactly, all four overlaps are one.
    if Swag.vecAll(sourceSize == size * 2)
    {
        // Partial workgroups still participate in both barriers.
        let lane  = Swag.Shader.localInvocationIndex()
        let place = texel.x | texel.y
        if isInside
        {
            let first = texel * 2
            var sum   = Swag.Shader.load(source, first)
            sum += Swag.Shader.load(source, first + cast(S32x2, [1, 0]))
            sum += Swag.Shader.load(source, first + cast(S32x2, [0, 1]))
            sum += Swag.Shader.load(source, first + 1)
            Swag.Shader.store(destination, texel, sum * 0.25)
            if push.second.exists()
            {
                ReducedTile[lane] = roundedColor(sum * 0.25)
            }
        }

        if not push.second.exists()
        {
            return
        }

        Swag.Shader.workgroupBarrier()
        if isInside and (place & 1) == 0
        {
            let sum = tileColor(lane) + tileColor(lane + 1) + tileColor(lane + 8) + tileColor(lane + 9)
            Swag.Shader.store(push.second.image(), texel >> 1, sum * 0.25)
            ReducedTile[lane] = roundedColor(sum * 0.25)
        }

        if not push.third.exists()
        {
            return
        }

        Swag.Shader.workgroupBarrier()
        if isInside and (place & 3) == 0
        {
            let sum = tileColor(lane) + tileColor(lane + 2) + tileColor(lane + 16) + tileColor(lane + 18)
            Swag.Shader.store(push.third.image(), texel >> 2, sum * 0.25)
        }

        return
    }

    if not isInside
    {
        return
    }

    let scale = cast(F32x2, sourceSize) / cast(F32x2, size)
    let low   = cast(F32x2, texel) * scale
    let high  = low + scale
    let first = cast(S32x2, Swag.floor(low))
    let last  = Swag.min(cast(S32x2, Swag.ceil(high)) - 1, sourceSize - 1)
    var sum: F32x4
    for y in first.y to last.y
    {
        let rowWeight = overlap(y, low.y, high.y)
        for x in first.x to last.x
        {
            sum += Swag.Shader.load(source, [x, y]) * (rowWeight * overlap(x, low.x, high.x))
        }
    }

    Swag.Shader.store(destination, texel, sum / (scale.x * scale.y))
}
