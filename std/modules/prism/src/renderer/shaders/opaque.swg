#global internal
#global namespace Shading

// The fragment stage of the opaque surfaces, and what they read of the passes in the space of the screen.

private const ShortHistory = 2.0_f32     // Frames of the final gather that can stand alone, from the fewest to the most.
private const LongHistory  = 10.0_f32

// Returns what the passes in the space of the screen found at a pixel.
func screenLightAt(frame: *const FrameConstants, at: F32x4)->ScreenLight
{
    var result = ScreenLight{needsDiffuse: true}
    let maps   = frame.screenTextures
    let uv     = at.xy / frame.viewport.xy
    if maps.w == 0
    {
        return result
    }

    if maps.y != 0
    {
        result.reflection = sampleTexture(maps.y, maps.w, uv)
    }

    if maps.z != 0
    {
        result.indirect   = sampleTexture(maps.z, maps.w, uv)
        result.hasDiffuse = true
        result.isGathered = frame.contactShadows.w != 0
        if result.isGathered
        {
            // A long history can outlive a turn while its directions still settle: a large deficit has more support while it lasts.
            let state  = fetchTexel(frame.contactShadows.w, cast(S32x2, at.xy))
            let recent = smoothstep(0.05, 0.6, state.w)
            let losing = smoothstep(0.1, 0.55, -state.z)
            let short  = 1 - smoothstep(ShortHistory, LongHistory, state.x)
            result.uncertainty  = Swag.max(0.55 * short, recent * mix(0.24_f32, 0.45, losing))
            // A corner clips the gather's support along both screen edges.
            let room = Swag.min(at.xy, frame.viewport.xy - at.xy)
            let corner = 1 - smoothstep(12, 56, Swag.max(room.x, room.y))
            result.cornerUncertainty = corner * short * recent
            result.needsDiffuse = result.uncertainty > 0 or result.indirect.w < 0.998     // A half float rounds a full history below one.
            if frame.gatherMirrored != 0
            {
                result.mirrored = sampleTexture(frame.gatherMirrored, maps.w, uv)
            }
        }
    }

    return result
}

// Returns the occlusion of the screen at a pixel: its bent normal, zero for none, then the visibility.
func screenOcclusion(frame: *const FrameConstants, at: F32x4)->F32x4
{
    let maps = frame.screenTextures
    if maps.x == 0 or maps.w == 0
    {
        return [0, 0, 0, 1]
    }

    let texel = sampleTexture(maps.x, maps.w, at.xy / frame.viewport.xy)
    return withAlpha(Swag.vecDot(texel.xyz, texel.xyz) > 0.25 ? texel.xyz : splat3(0), texel.w)
}

// Returns the light of the emissive triangles that their pass found at a pixel, when the surface that it traced is the one at `distance`
// from the camera: the pass traces the centers of the pixels, so a covered sample of an edge can see another surface.
func emittedLight(frame: *const FrameConstants, at: F32x4, distance: f32)->F32x3
{
    let table = frame.emissiveLighting
    if table.x == 0
    {
        return splat3(0)
    }

    let texels      = bufferAt!{F32x4}(table.x)
    let tolerance   = 0.02 * distance
    let grid: U32x2 = [table.y & 0xFFFF, table.y >> 16]
    if Swag.vecAll(grid == cast(U32x2, frame.viewport.xy))
    {
        let pixel = cast(U32x2, at.xy)
        let texel = texels[pixel.y * grid.x + pixel.x]
        return Swag.abs(texel.w - distance) <= tolerance ? texel.xyz : splat3(0)
    }

    // Rebuild from the plane that supports the pixel, without a mix of other depths.
    let point = at.xy * cast(F32x2, grid) / frame.viewport.xy - 0.5
    let base  = Swag.floor(point)
    let phase = point - base
    var sum: F32x4
    for i in 4_u32
    {
        let delta: U32x2 = [i & 1, i >> 1]
        let tap          = cast(U32x2, clamp(cast(S32x2, base) + cast(S32x2, delta), [0, 0], cast(S32x2, grid) - 1))
        let texel        = texels[tap.y * grid.x + tap.x]
        let weights      = mix(1 - phase, phase, 0) + (2 * phase - 1) * cast(F32x2, delta)
        if Swag.abs(texel.w - distance) <= tolerance
        {
            sum += withAlpha(texel.xyz, 1) * (weights.x * weights.y)
        }
    }

    return sum.xyz / Swag.max(sum.w, 1e-6)
}

// Returns the share of the light of the sun that reaches a pixel past what the contact pass traced. `light` is directional, and it
// applies to the only one whose rays were traced.
func contactVisibility(frame: *const FrameConstants, light: *const LightRecord, at: F32x4, depth: f32)->f32
{
    let traced = frame.contactShadows
    if traced.x == 0 or light.shadows.y != traced.y
    {
        return 1
    }

    let size      = Swag.Shader.extent(textureAt(traced.x), 0)
    let pixel     = cast(S32x2, at.xy)
    let tolerance = Swag.max(0.02, depth * 0.02)
    if Swag.vecAll(size == cast(S32x2, frame.viewport.xy))
    {
        let texel = fetchTexel(traced.x, pixel)
        return Swag.abs(decodeGuideDepth(texel.y) - depth) < tolerance ? texel.x : 1
    }

    // Half the size samples the even pixels. The odd ones are halfway between neighbors, whose weights are all equal.
    let first = pixel / 2
    let last  = Swag.min((pixel + 1) / 2, size - 1)
    var visibility, total: f32
    for y in first.y to last.y
    {
        for x in first.x to last.x
        {
            let texel  = fetchTexel(traced.x, [x, y])
            let weight = Swag.max(1 - Swag.abs(decodeGuideDepth(texel.y) - depth) / tolerance, 0)
            visibility += texel.x * weight
            total      += weight
        }
    }

    // No depth of the smaller mask can match at a silhouette.
    return total > 1e-4 ? visibility / total : 1
}

// Returns the traced shadow of the sun at a pixel, or at the one beside it whose surface is the nearest in depth when the pixel holds
// another surface, as the edge of several samples does.
func tracedVisibility(map: u32, at: F32x4, depth: f32)->f32
{
    let pixel  = cast(S32x2, at.xy)
    var traced = fetchTexel(map, pixel)
    var error  = Swag.abs(decodeGuideDepth(traced.x) - depth)
    if error >= Swag.max(0.02, depth * 0.02)
    {
        let last = Swag.Shader.extent(textureAt(map), 0) - 1
        for y in -1_s32 to 1
        {
            for x in -1_s32 to 1
            {
                let texel    = fetchTexel(map, clamp(pixel + cast(S32x2, [x, y]), [0, 0], last))
                let distance = Swag.abs(decodeGuideDepth(texel.x) - depth)
                if distance < error
                {
                    traced = texel
                    error  = distance
                }
            }
        }
    }

    return traced.w
}

// Returns what the scene stores of an opaque surface at `place`, whose light is `color`.
func opaqueLight(frame: *const FrameConstants, at: F32x4, place, color: F32x3)->F32x4
{
    var light = color
    if frame.exposure.y == 0
    {
        let away = place - frame.cameraPosition.xyz
        light += emittedLight(frame, at, Swag.sqrt(Swag.vecDot(away, away)))
    }

    return withAlpha(storedLight(light * frame.exposure.x), 1)
}

// Shades an opaque surface, over the depth of the passes before it.
#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func shadeOpaque!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push = ref given
    if (SurfaceKey{Key}).has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    let frame = frameAt(push.frame)
    let at    = Swag.Shader.fragmentPosition()
    return opaqueLight(frame, at, input.place, shadeSurface!{Key, Options}(ref input, push, frame, at).xyz)
}
