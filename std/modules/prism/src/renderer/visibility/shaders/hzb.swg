#global internal
#global namespace Shading

// The push constants of the hierarchical depth.
struct HzbPush
{
    view:        ConstElements!{ScreenView}     // Record of the view buffer.
    depth:       u32                 // Depth of the G-buffer, sampled; read by the first level.
    source:      Texels!{.Rg32F}     // Image of the level below; read by the other levels.
    destination: [4] u32             // Images of consecutive output levels.
    linear:      u32                 // Image of the linear depth, written by the first level; for the culling, the 64-bit visibility buffer, zero for none.
    level:       u32                 // First level built.
    levels:      u32                 // Number of levels to write.
    sourceSize:  U32x2               // Texels of what the level reduces.
    size:        U32x2               // Texels of the level built.
    samples:     u32                 // For the culling, samples of each pixel of the depth.
    sampler:     u32                 // Not read.
}

private groupshared var HzbTile: [8] [8] F32x2

// Returns the texel `index` of a square of two by two.
private func cornerOf(index: s32)->S32x2 => [index & 1, index >> 1]

// Returns the range that covers two ranges of depths.
private func covering(a, b: F32x2)->F32x2 => [Swag.min(a.x, b.x), Swag.max(a.y, b.y)]

// Returns the nearest and farthest depth of the samples of a pixel, that a prepass or the software rasterization drew.
private func pixelDepths(push: *const HzbPush, texel: S32x2)->F32x2
{
    if push.samples <= 1
    {
        var depth = fetchTexel(push.depth, texel).x
        if push.linear != 0
        {
            // One texel per pixel: the payload, then the bits of the depth, all ones where nothing was rasterized.
            let bits = bufferAt!{U32x2}(push.linear)[cast(u32, texel.y) * push.sourceSize.x + cast(u32, texel.x)].y
            if bits != 0xFFFFFFFF
            {
                depth = Swag.min(depth, cast #bit (f32, bits))
            }
        }

        return [depth, depth]
    }

    var result: F32x2 = [1, 0]
    let samples       = Swag.Shader.texture2DMultisampled(TableSet, TextureTable, push.depth)
    for i in cast(s32, push.samples)
    {
        result = covering(result, Swag.Shader.fetch(samples, texel, i).xx)
    }

    return result
}

// Builds up to four levels of the hierarchical depth: the nearest and farthest stored depth of the texels of the level
// below. A compact culling mip includes any leftover edge texels in its last texel.
//
// The first level reduces the depth of the G-buffer and also stores the linear view depth of every texel, which the temporal
// passes of the next frame compare with to find what the camera has just uncovered.
//
// `IsCulling` is for the occlusion culling of instances. The first level then reduces the depth a prepass drew, every sample
// of a multisampled one: it reads no view record and writes no linear depth. With a software-rasterized visibility buffer, it
// takes the nearer depth where the software rasterization drew.
#[Swag.Shader.Compute(8, 8)]
func reduceDepth!{IsCulling: bool}(push: HzbPush)
{
    let id             = Swag.Shader.globalInvocationId().xy
    let cell           = cast(S32x2, id)
    let isInside       = Swag.vecAll(id < push.size)
    let extent         = cast(S32x2, push.sourceSize)
    let last           = extent - 1
    var reduced: F32x2 = [1, 0]
    if isInside
    {
        if push.level == 0
        {
            if IsCulling
            {
                // Texels past the depth repeat its edge.
                for i in 4_s32
                {
                    reduced = covering(reduced, pixelDepths(ref push, Swag.min(cell * 2 + cornerOf(i), last)))
                }
            }
            else
            {
                // A gather centered between four texels reads their depths together. The clamped sampler repeats the edge of the viewport
                // in the padded area of the first level.
                let view   = screenView(push.view)
                let first  = cell * 2
                let uv     = cast(F32x2, Swag.min(first + 1, extent)) * view.viewport.zw
                let depths = Swag.Shader.gather(textureAt(push.depth), view.nearest().sampler(), uv).wzxy
                reduced = [Swag.vecReduceMin(depths), Swag.vecReduceMax(depths)]
                for i in 4_s32
                {
                    let texel = first + cornerOf(i)
                    if Swag.vecAll(texel <= last)
                    {
                        Swag.Shader.store(imageAt!{.R32F}(push.linear), texel, splat4(view.linearDepth(depths[i])))
                    }
                }
            }
        }
        else
        {
            for i in 4_s32
            {
                let below = Swag.Shader.load(push.source.image(), Swag.min(cell * 2 + cornerOf(i), last)).xy
                reduced = covering(reduced, below)
            }

            if IsCulling
            {
                // Vulkan mips halve toward zero. At an odd edge the last output cell
                // also covers the source row or column beyond its two usual texels.
                let first = cell * 2
                let extraX = id.x + 1 == push.size.x and first.x + 2 == last.x
                let extraY = id.y + 1 == push.size.y and first.y + 2 == last.y
                if extraX
                {
                    for y in 2_s32
                    {
                        let corner: S32x2 = [last.x, Swag.min(first.y + y, last.y)]
                        reduced = covering(reduced, Swag.Shader.load(push.source.image(), corner).xy)
                    }
                }

                if extraY
                {
                    for x in extraX ? 3_s32 : 2_s32
                    {
                        let corner: S32x2 = [Swag.min(first.x + x, last.x), last.y]
                        reduced = covering(reduced, Swag.Shader.load(push.source.image(), corner).xy)
                    }
                }
            }
        }
    }

    // A uniform zero count means no rays need a pyramid this frame.
    if push.levels == 0
    {
        return
    }

    if isInside
    {
        Swag.Shader.store(imageAt!{.Rg32F}(push.destination[0]), cell, [reduced.x, reduced.y, 0, 0])
    }

    // Each aligned square has a single writer. Lanes beyond a short axis contribute the identity for min and max, equivalent to
    // repeating the edge of a power-of-two level.
    let local = cast(S32x2, Swag.Shader.localInvocationId().xy)
    HzbTile[local.y][local.x] = reduced
    for level in 1_u32 until push.levels
    {
        Swag.Shader.workgroupBarrier()
        let half = 1_s32 << (level - 1)
        if isInside and ((local.x | local.y) & (2 * half - 1)) == 0
        {
            reduced = covering(reduced, HzbTile[local.y][local.x + half])
            reduced = covering(reduced, HzbTile[local.y + half][local.x])
            reduced = covering(reduced, HzbTile[local.y + half][local.x + half])
            HzbTile[local.y][local.x] = reduced
            Swag.Shader.store(imageAt!{.Rg32F}(push.destination[level]), cell >> cast(s32, level), [reduced.x, reduced.y, 0, 0])
        }
    }
}
