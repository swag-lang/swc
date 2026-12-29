#global internal
#global namespace Shading

// The fragment stages of the surfaces that let light through, over the opaque ones.

// Shares the visibility of a grid among the fragments near the surface that each cell sampled: the rejection by the depth keeps the leaves
// in front from darkening what is far behind them.
//
// Returns the first moment of what is hidden, or the light of the blended surfaces that shine, then the visibility. `isMirror` asks for
// the reflections. `share` gets the part of the lobe that these surfaces fill.
private func nearVisibility(frame: *const FrameConstants, at: F32x4, isMirror: bool, share: *f32)->F32x4
{
    let map = frame.indirectOcclusion
    if map.x == 0
    {
        return [0, 0, 0, 1]
    }

    let size  = Swag.Shader.extent(textureAt(map.x), 0)
    let cell  = at.xy / frame.viewport.xy * cast(F32x2, size) - 0.5
    let base  = Swag.floor(cell)
    let f     = cell - base
    let depth = frame.viewDepth(at)
    let reach = cast #bit (f32, map.z)
    var sum: F32x4
    var total, filled: f32
    for i in 4_u32
    {
        // Two receivers share a cell. The sign of the first number tells which light it has.
        let offset: U32x2 = [i & 1, i >> 1]
        let texel         = clamp(cast(S32x2, base) + cast(S32x2, offset), [0, 0], size - 1)
        let pair          = fetchTexel(map.x, texel)
        let front         = pair.y > 0 and (pair.x < 0) == isMirror ? Swag.abs(pair.y - depth) : 1e27
        let rear          = pair.w > 0 and (pair.z < 0) == isMirror ? Swag.abs(pair.w - depth) : 1e27
        let tap           = front <= rear ? pair.xy : pair.zw
        if tap.y <= 0 or (tap.x < 0) != isMirror
        {
            continue
        }

        let near    = Swag.vecSelect(offset == 1, f, 1 - f)
        let weight  = near.x * near.y * clamp(1 - Swag.min(front, rear) / reach, 0.0_f32, 1.0_f32)
        let packed  = cast #bit (u32, Swag.abs(tap.x))
        let visible = (cast(f32, packed >> 24) - 1) / 125
        var signal: F32x3
        if isMirror
        {
            let emission = unpackTransparentEmission(packed)
            signal = emission.xyz
            filled += emission.w * weight
        }
        else
        {
            signal = Swag.Shader.unpackSnorm4x8(packed).xyz
        }

        sum   += withAlpha(signal, 1 - visible) * weight
        total += weight
    }

    let scale = 1 / Swag.max(total, 0.25)
    deref share = filled * scale
    return withAlpha(sum.xyz * scale, 1 - sum.w * scale)
}

// The reflections traced for the panes of glass on a grid smaller than the screen, of which the texture has a part.
private struct GlassGrid
{
    map:      u32
    origin:   S32x2
    size:     S32x2     // Of the texture.
    cells:    S32x2     // Of the whole grid.
    cell:     F32x2     // Of the fragment.
    nearness: f32       // Inverse of its depth.
    slope:    F32x2     // Change of the nearness from a cell to the next ones.
}

impl GlassGrid
{
    // Finds the texel of the cell `offset` away from the one of the fragment. Returns whether the texture has it.
    private mtd const find(offset: S32x2, texel: *S32x2)->bool
    {
        let result = clamp(cast(S32x2, Swag.floor(.cell)) + offset, [0, 0], .cells - 1) - .origin
        deref texel = result
        return Swag.vecAll(result >= 0) and Swag.vecAll(result < .size)
    }

    // Returns the light that a sharp reflection finds, and the share of the pixel whose surface was traced.
    private mtd const sharp()->F32x4
    {
        let depth     = 1 / .nearness
        let tolerance = 0.02 * depth
        let f         = fraction(.cell)
        var result: F32x4
        for i in 4_u32
        {
            let offset: U32x2 = [i & 1, i >> 1]
            var texel:  S32x2
            if not .find(cast(S32x2, offset), ref texel)
            {
                continue
            }

            let tap = fetchTexel(.map, texel)
            if tap.w > 0
            {
                let near       = Swag.vecSelect(offset == 1, f, 1 - f)
                let compatible = clamp(1 - Swag.abs(decodeGuideDepth(tap.w) - depth) / tolerance, 0.0_f32, 1.0_f32)
                result += withAlpha(tap.xyz, 1) * (near.x * near.y * compatible)
            }
        }

        return result
    }

    // Returns the light that a wide reflection finds, and the share of its rays that hit.
    //
    // A tent of two cells reuses the samples along the pane, whose nearness is linear on the screen, and rejects those of other layers.
    private mtd const wide(isTemporal: bool)->F32x4
    {
        let f = fraction(.cell)
        var result: F32x4
        for y in -1_s32 to 2
        {
            for x in -1_s32 to 2
            {
                let offset: S32x2 = [x, y]
                var texel:  S32x2
                if not .find(offset, ref texel)
                {
                    continue
                }

                let tap = fetchTexel(.map, texel)
                if tap.w >= 0 or tap.x < 0
                {
                    continue
                }

                let delta      = cast(F32x2, offset) - f
                let weight     = Swag.max(1 - 0.5 * Swag.abs(delta), splat2(0))
                let expected   = .nearness + Swag.vecDot(.slope, delta)
                let guide      = isTemporal ? Swag.Shader.unpackHalf2x16(cast #bit (u32, tap.w)) : cast(F32x2, [-tap.w, -2])
                let compatible = clamp(1 - Swag.abs(decodeGuideDepth(guide.x) * expected - 1) / 0.02, 0.0_f32, 1.0_f32)
                result += withAlpha(tap.xyz, -1 - guide.y) * (0.25 * weight.x * weight.y * compatible)
            }
        }

        return result
    }

    // Finds the light of a wide reflection that was filtered for the nearest pane. Returns false when the fragment is not on it.
    private mtd const findFiltered(frame: *const FrameConstants, result: *F32x4)->bool
    {
        let layers = frame.transparentLayers
        if layers.z == 0 or frame.transmissionDepth.y == 0
        {
            return false
        }

        let uv       = (.cell - cast(F32x2, .origin) + 0.5) / cast(F32x2, .size)
        let depths   = Swag.Shader.gather(textureAt(layers.w), samplerAt(frame.transmissionDepth.y), uv).wzxy
        let slope    = .slope
        let first    = .nearness - Swag.vecDot(slope, fraction(.cell))
        let expected = first + slope.x * cast(F32x4, [0, 1, 0, 1]) + slope.y * cast(F32x4, [0, 0, 1, 1])
        if not Swag.vecAll(Swag.abs(depths - expected) <= 0.0015 * .nearness)
        {
            return false
        }

        deref result = sampleTexture(layers.z, frame.screenTextures.w, uv)
        return true
    }
}

// Returns the light that a pane of a perceptual roughness mirrors from the traced samples of its layer, and the share of the lobe that they
// cover. A sample whose ray hits nothing leaves its share to the probes or to the environment.
private func glassReflection(frame: *const FrameConstants, at: F32x4, roughness: f32)->F32x4
{
    let maps = frame.glassTextures
    if maps.x == 0
    {
        return splat4(0)
    }

    let cells    = cast(S32x2, cast(U32x2, [maps.w & 0xFFFF, maps.w >> 16]))
    let origin   = cast(S32x2, cast(U32x2, [maps.z & 0xFFFF, maps.z >> 16]))
    let scale    = cast(F32x2, cells) / frame.viewport.xy
    let nearness = frame.nearness(at)
    let slope    = cast(F32x2, [Swag.Shader.dFdx(nearness), Swag.Shader.dFdy(nearness)]) / scale
    let grid     = GlassGrid{maps.x, origin, Swag.Shader.extent(textureAt(maps.x), 0), cells, at.xy * scale - 0.5, nearness, slope}
    if roughness <= 0.1
    {
        return grid.sharp()
    }

    let limit = cast #bit (f32, maps.y & 0x7FFFFFFF)
    if roughness >= limit
    {
        return splat4(0)
    }

    var result: F32x4
    if not grid.findFiltered(frame, ref result)
    {
        result = grid.wide((maps.y & 0x80000000) != 0)
    }

    return result * (1 - smoothstep(Swag.max(0.1, limit - 0.05), limit, roughness))
}

// Returns what the passes before found for a blended surface at a pixel. Its bent normal turns away from what the blended surfaces near it
// hide.
func blendedLightAt!{Key: u64, Options: u64}(frame: *const FrameConstants, surface: *LitSurface, at: F32x4)->ScreenLight
{
    let key     = SurfaceKey{Key}
    let options = SurfaceOptions{Options}
    var result  = ScreenLight{needsDiffuse: true}
    if key.has(SurfaceKey.Transmission) and options.pass() == .Transparent
    {
        result.reflection = glassReflection(frame, at, surface.core.roughness)
    }

    if key.alphaMode() != .Blend or not options.has(SurfaceOptions.Probes)
    {
        return result
    }

    let metallic = surface.core.metallic
    if metallic < 1 and surface.layers.transmission < 1 and surface.layers.scatter < 1
    {
        var unused: f32
        let hidden = nearVisibility(frame, at, false, ref unused)

        // The first moment of the open hemisphere, weighted by the cosine, is two thirds of its normal.
        let open = surface.bentNormal * (2.0 / 3) - hidden.xyz
        result.openness = hidden.w
        if hidden.w < 1 and Swag.vecDot(open, surface.bentNormal) > 0
        {
            surface.bentNormal = normalize(open)
        }
    }
    else if metallic >= 1 and result.reflection.w < 1
    {
        let mirrored = nearVisibility(frame, at, true, ref result.emissionShare)
        result.reflected = mirrored.w
        result.emission  = mirrored.xyz
    }

    return result
}

// Returns the light that a surface at `place` sends to the camera, through the fog in front of it. The scene behind already has its own.
func throughFog(frame: *const FrameConstants, color, place: F32x3, at: F32x4)->F32x3
{
    let near = frame.fogView.w
    if near <= 0
    {
        return color
    }

    let volume  = frame.fogVolume
    let far     = cast #bit (f32, volume.w)
    let slices  = cast(f32, volume.z)
    let away    = place - frame.cameraPosition.xyz
    let depth   = Swag.vecDot(away, frame.fogView.xyz)
    let slice   = Swag.min(slices * Swag.log(Swag.max(depth, near) / near) / Swag.log(far / near), slices)
    let uv      = at.xy / frame.viewport.xy
    let texture = Swag.Shader.texture3D(TableSet, TextureTable, volume.x)
    var medium  = Swag.Shader.sampleLevel(texture, samplerAt(volume.y), [uv.x, uv.y, (Swag.max(slice, 1) - 0.5) / slices], 0)
    if slice < 1
    {
        medium = mix(cast(F32x4, [0, 0, 0, 1]), medium, slice)
    }

    medium *= cast(F32x4, [256, 256, 256, 1])
    let tail   = FogTail{frame.fogProfile, frame.fogExtra, frame.fogRadiance, frame.fogAmbient, frame.fogLights}
    let extend = frame.fogExtra.w > far and depth > far
    if extend or tail.hasAuthoredInscattering()
    {
        let delta = frame.isOrthographic() ? frame.fogView.xyz * depth : away
        let whole = Swag.sqrt(Swag.vecDot(delta, delta))
        let ray   = delta * (1 / Swag.max(whole, 1e-6))
        let origin = place - delta
        let start = whole * (far / depth)
        let end = tail.endOfRay(start, whole)
        if extend and end > start
        {
            medium = tail.extend(medium, origin + ray * start, ray, end - start, far)
        }

        if tail.hasAuthoredInscattering()
        {
            medium = tail.scatterAuthored(medium, origin, ray, end)
        }
    }

    return color * medium.w + medium.xyz
}

private func paneDepthDistance(depth, stored: f32)->u32
{
    let a = cast #bit (u32, depth)
    let b = cast #bit (u32, stored)
    return Swag.max(a, b) - Swag.min(a, b)
}

// Reports whether a blended fragment belongs to the part of the scene that the pass draws: in front of the panes of glass, between the
// nearest one and the next, or behind both.
func isInLayer(frame: *const FrameConstants, at: F32x4)->bool
{
    let clip = frame.transmissionDepth
    if clip.z == 0
    {
        return true
    }

    let pixel    = cast(S32x2, at.xy)
    let nearest  = fetchPaneDepth({clip.z}, pixel, frame.paneDepthOrigin)
    let isBehind = nearest < 1 and at.z >= nearest
    if clip.w == 0 or not isBehind
    {
        return (clip.w == 0) != isBehind
    }

    let second = frame.transparentLayers.y
    let rear   = second != 0 ? fetchPaneDepth({second}, pixel, frame.paneDepthOrigin) : 1
    return (rear < 1 and at.z < rear) == (clip.w == 4)
}

// Shades a blended surface. The color has its opacity as a factor, so that the scene keeps its coverage in alpha.
#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func shadeBlended!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push  = ref given
    let frame = frameAt(push.frame)
    let at    = Swag.Shader.fragmentPosition()
    if (SurfaceKey{Key}).has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    if not isInLayer(frame, at)
    {
        Swag.Shader.demoteFragment()
    }

    let shaded = shadeSurface!{Key, Options}(ref input, push, frame, at)
    let color  = throughFog(frame, shaded.xyz, input.place, at)
    return withAlpha(storedLight(color * (frame.exposure.x * shaded.w)), shaded.w)
}

// Shades a pane of glass that no blending mixes. It shows the scene behind it, which has its fog, and keeps its own color.
#[Swag.Shader.Fragment]
func shadePane!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->F32x4
{
    let push  = ref given
    let key   = SurfaceKey{Key}
    let frame = frameAt(push.frame)
    let at    = Swag.Shader.fragmentPosition()
    let clip  = frame.transmissionDepth
    if key.has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    if clip.z != 0
    {
        let origin      = frame.paneDepthOrigin
        let pixel       = cast(S32x2, at.xy)
        let nearest     = fetchPaneDepth({clip.z}, pixel, origin)
        let second      = frame.transparentLayers.y
        let drawRear    = clip.w == 2
        let nearestDiff = paneDepthDistance(at.z, nearest)
        // A smaller projection can round interpolated depth differently from the full-view draw.
        let tolerance = origin != 0 and nearest < 1 ? 4_u32 : 0_u32
        var matches   = nearestDiff <= tolerance
        if second != 0
        {
            let rear     = fetchPaneDepth({second}, pixel, origin)
            let rearDiff = paneDepthDistance(at.z, rear)
            // Assign close samples to a single layer, with ties going to the front.
            matches = drawRear ? rearDiff <= tolerance and rearDiff < nearestDiff : matches and nearestDiff <= rearDiff
        }
        else if drawRear
        {
            matches = at.z > nearest and not matches
        }

        if not matches
        {
            Swag.Shader.demoteFragment()
        }
    }

    // No pass before this one cuts out a masked surface.
    let shaded = shadeSurface!{Key, Options}(ref input, push, frame, at)
    if key.alphaMode() == .Mask and shaded.w < materialReader!{Key, Options}(ref input, push, frame).alphaCutoff()
    {
        Swag.Shader.discardFragment()
    }

    return withAlpha(storedLight(shaded.xyz * frame.exposure.x), 1)
}

// The tail of the samples that the two nearest ones of a pixel leave.
struct CapturedTail
{
    color:        F32x4
    opticalDepth: f32
}

// Packs a sample of the capture: its depth, the square root of its opacity, then its color with a shared exponent. The key with all its
// bits stays for an empty place, even with a sample on the far plane.
private func packAlphaLayer(surface: F32x4, depth: f32)->u64
{
    let color    = clamp(surface.xyz, splat3(0), splat3(65280))
    let peak     = largestOf(color)
    var exponent = clamp(cast(s32, cast #bit (u32, peak) >> 23) - 111, 0_s32, 31_s32)
    var scale    = cast #bit (f32, cast(u32, 150 - exponent) << 23)
    if peak * scale >= 255.5 and exponent < 31
    {
        exponent += 1
        scale    *= 0.5
    }

    let mantissa = cast(U32x3, clamp(Swag.floor(color * scale + 0.5), splat3(0), splat3(255)))
    let bits     = mantissa.x | (mantissa.y << 8) | (mantissa.z << 16) | (cast(u32, exponent) << 24)
    let alpha    = cast(u32, Swag.Shader.roundEven(Swag.sqrt(clamp(surface.w, 0.0_f32, 1.0_f32)) * 2047))
    let place    = cast(u32, Swag.Shader.roundEven(depth * 16777214))
    return (cast(u64, place) << 40) | (cast(u64, alpha) << 29) | cast(u64, bits)
}

// Keeps a blended sample among the two nearest ones of its pixel, or adds it to a weighted tail.
//
// An insertion gives the sample that it replaces to the next place, so the two nearest ones stay in any order of the fragments. Each other
// sample enters the tail exactly once.
#[Swag.Shader.Fragment, Swag.Shader.EarlyDepthTest]
func captureSurface!{Key: u64, Options: u64}(input: SurfaceVertex!{Key, Options}, given: ForwardPush)->CapturedTail
{
    let push  = ref given
    let frame = frameAt(push.frame)
    let at    = Swag.Shader.fragmentPosition()
    if (SurfaceKey{Key}).has(SurfaceKey.LevelFade)
    {
        clipLevelFade(push.levelFade)
    }

    if not isInLayer(frame, at)
    {
        Swag.Shader.demoteFragment()
    }

    let shaded = shadeSurface!{Key, Options}(ref input, push, frame, at)
    let color  = throughFog(frame, shaded.xyz, input.place, at)
    return captureBlended(frame, at, withAlpha(color * frame.exposure.x, shaded.w))
}

// Weigh the tail in view-space meters so the near clip does not flatten distant layers.
private func alphaTailWeight(frame: *const FrameConstants, at: F32x4, depth: f32)->f32
{
    const FalloffDistance = 2.0_f32
    var fade: f32
    if frame.isOrthographic()
    {
        let scaledDepth = (frame.lens.x + depth * frame.lens.y) / FalloffDistance
        fade = 1 / (1 + scaledDepth * scaledDepth)
    }
    else
    {
        // The evicted sample may come from a different fragment. In perspective,
        // reciprocal clip W is affine in device depth, which maps NDC Z to [0, 1].
        let reciprocal       = at.w + (depth - at.z) * (2 * frame.inverseViewProjection[2].w)
        let scaledReciprocal = Swag.max(reciprocal, 0) * FalloffDistance
        fade = 1 - 1 / (1 + scaledReciprocal * scaledReciprocal)
    }

    // Preserve the accumulation range and give distant low-opacity samples a weight.
    return mix(0.05_f32, 8.0_f32, fade) / 1024
}

// Captures pre-exposed straight color and opacity in the shared ordered layers.
func captureBlended(frame: *const FrameConstants, at, shaded: F32x4)->CapturedTail
{
    if shaded.w <= 0
    {
        Swag.Shader.discardFragment()
    }

    let pixel  = cast(U32x2, at.xy)
    let layers = ref writableAt!{AlphaLayers}(frame.transparentLayers.x)[pixel.y * cast(u32, frame.viewport.x) + pixel.x]
    var sample = packAlphaLayer(shaded, at.z)
    sample = Swag.max(Swag.Shader.atomicMin(ref layers.nearest, sample), sample)
    if sample != EmptyAlphaLayer
    {
        sample = Swag.max(Swag.Shader.atomicMin(ref layers.second, sample), sample)
    }

    if sample == EmptyAlphaLayer
    {
        Swag.Shader.discardFragment()
    }

    // Leave room for 64 layers of full brightness, even in a target of half floats.
    let tail   = unpackAlphaLayer(sample)
    let depth  = cast(f32, sample >> 40) / 16777214
    let weight = alphaTailWeight(frame, at, depth)
    return {withAlpha(storedLight(tail.xyz * (tail.w * weight)), tail.w * weight), -Swag.log(Swag.max(1 - tail.w, 1e-6))}
}
