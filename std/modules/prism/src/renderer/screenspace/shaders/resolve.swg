#global internal
#global namespace Shading

// The push constants of [[resolveScreenRays]].
struct ScreenResolvePush
{
    view:           ConstElements!{ScreenView}     // Record of the view buffer.
    guide:          Sampled     // Guide of the rays' resolution.
    motion:         Sampled     // Motion of the G-buffer.
    rays:           Sampled     // Rays of the trace pass, sampled.
    lit:            Sampled     // Lit scene of the previous frame, pre-exposed, with its mips.
    destination:    Texels!{.Rgba16F}     // Image of the result, at the resolution of the rays.
    scale:          u32         // Full-resolution texels per ray texel along each axis: 1 or 2.
    samples:        u32         // Rays reused per texel, at most 8.
    raySize:        U32x2       // Texels of the rays.
    spread:         f32         // Ray texels between the reused rays.
    previousDepth:  Sampled     // Depth of the previous image of the lit scene.
    depthTolerance: f32
    hitLight:       Sampled            // Reflected irradiance and coverage stored with each diffuse hit, zero without probes.
    hitDistance:    Texels!{.R32F}     // Image of the weighted mean distance to the accepted hits.
    cut:            Sampled            // Camera cut flag of this frame.
}

private const LobeMinAlpha = 0.005_f32

// What the previous frame showed at a hit.
private struct HitHistory
{
    light:    F32x4     // Premultiplied by its support, in W.
    changing: f32       // Luminance of the view textures in it.
}

// Returns the light of the previous frame at `uv`, where its surface lies at the depth `expected`.
//
// The base level's bilinear footprint can straddle two unrelated depth layers. Keep its compatible color premultiplied by
// support. Rougher mips intentionally integrate across a cone and retain the nearest receiver's depth test.
private func hitHistory(push: *const ScreenResolvePush, view: *const ScreenView, uv: F32x2, expected, level: f32)->HitHistory
{
    if expected <= 0 or Swag.vecAny(uv < 0) or Swag.vecAny(uv >= 1)
    {
        return {}
    }

    let tolerance = push.depthTolerance * expected
    if level >= 1
    {
        if Swag.abs(push.previousDepth.sample(view.nearest(), uv).x - expected) > tolerance
        {
            return {}
        }

        let lit = push.lit.sample(view.linear(), uv, level)
        return {[lit.x, lit.y, lit.z, 1], lit.w}
    }

    let errors = Swag.abs(Swag.Shader.gather(push.previousDepth.texture(), view.nearest().sampler(), uv).wzxy - expected)
    if Swag.vecAll(errors <= tolerance)
    {
        let lit = push.lit.sample(view.linear(), uv, level)
        return {[lit.x, lit.y, lit.z, 1], lit.w}
    }

    if not Swag.vecAny(errors <= tolerance)
    {
        return {}
    }

    let size  = push.previousDepth.extent()
    let pixel = uv * cast(F32x2, size) - 0.5
    let base  = cast(S32x2, Swag.floor(pixel))
    let f     = fraction(pixel)
    var result: HitHistory
    for i in 4_s32
    {
        if errors[i] > tolerance
        {
            continue
        }

        let offset: S32x2 = [i & 1, i >> 1]
        let weights       = Swag.vecSelect(offset == 1, f, 1 - f)
        let share         = weights.x * weights.y
        let tap           = Swag.min(Swag.max(base + offset, 0), size - 1)
        let lit           = push.lit.fetch(tap)
        result.changing += lit.w * share
        result.light    += cast(F32x4, [lit.x, lit.y, lit.z, 1]) * share
    }

    // The nearest texel of the four answers for the first coarser level.
    let column  = f.x >= 0.5 ? errors.yw : errors.xz
    let nearest = f.y >= 0.5 ? column.y : column.x
    var coarse: F32x4
    if nearest <= tolerance
    {
        coarse = push.lit.sample(view.linear(), uv, 1)
    }

    return {mix(result.light, [coarse.x, coarse.y, coarse.z, nearest <= tolerance ? 1.0_f32 : 0.0_f32], level), mix(result.changing, coarse.w, level)}
}

// Turns the screen-space rays of the trace pass into light at every ray texel, with the ratio estimator of stochastic
// screen-space reflections (Stachowiak 2015).
//
// The resolve runs at the resolution of the rays, at the pixel each ray texel stands for this frame; the temporal pass
// upsamples its result. Each texel reuses the rays of a few neighboring ray texels: a ray counts by this texel's BRDF in the
// ray's direction (from this texel to the hit) over the density its own texel drew it with, times the closeness in depth and
// normal of the two texels, which the guide of the rays' resolution holds. A hit brings the light the previous frame showed
// there, reprojected by the motion at the hit and read from a level of the lit scene that follows the cone of the BRDF; rays
// that missed or left the screen bring nothing. The output is the mean light of the hits, which estimates the light the BRDF
// lobe gathers (the prefiltered radiance a split-sum shading multiplies), in RGB, and the share of the lobe the hits cover in
// A: shading mixes the fallback toward this light by that share, so that screen-space light replaces the fallback where it is
// valid and the fallback lights the rest. A is -1 on a surface too rough for a reflection ray. With `IsDiffuse` the lobe is
// the cosine of a Lambertian surface.
//
// With a probe volume, a diffuse hit brings the light the probes give at the hit, looking from the ray's origin toward it,
// wherever they cover the hit: over probes the rays reach only the near field, and the screen measures which directions nearby
// geometry blocks, not how bright that geometry is. The previous frame's light at such a hit carries the deficit of the
// frame's own composition (the occlusion, the reflections, these hits) and feeds it back each frame; in enclosed spaces it
// reads darker than the probes' estimate there.
#[Swag.Shader.Compute(8, 8)]
func resolveScreenRays!{IsDiffuse: bool}(push: ScreenResolvePush)
{
    let at   = Swag.Shader.globalInvocationId().xy
    let cell = cast(S32x2, at)
    if Swag.vecAny(at >= push.raySize)
    {
        return
    }

    // A cut invalidates previous lighting even on coincident depths. Current probe irradiance can still resolve the diffuse part
    // of a hit.
    //
    // The trace marks ineligible materials separately from rays that left the screen. A rough panel next to polished trim must not
    // acquire the trim's reflection whenever a rotating reuse tap happens to land on it.
    let destination = push.destination.image()
    let distances   = push.hitDistance.image()
    let isCut       = push.cut.fetch([0, 0]).x > 0.5
    let surface     = readGuide(push.guide, cell)
    let centerRay   = push.rays.fetch(cell)
    let isEligible  = surface.depth > 0 and (not isCut or push.hitLight.exists()) and (IsDiffuse or centerRay.w >= 0)
    if not isEligible
    {
        Swag.Shader.store(destination, cell, [0, 0, 0, not IsDiffuse and surface.depth > 0 and centerRay.w < 0 ? -1.0_f32 : 0.0_f32])
        Swag.Shader.store(distances, cell, splat4(0))
        return
    }

    let view     = screenView(push.view)
    let size     = view.viewport.xy
    let offset   = view.signalOffset(push.scale)
    let last     = cast(S32x2, size) - 1
    let depth    = surface.depth
    let position = view.worldFromLinearDepth(texelCenter(view.signalPixel(cell, push.scale, offset), size), depth)
    let v        = normalize(view.towardCamera(position))
    let n        = surface.normal
    let nv       = Swag.max(Swag.vecDot(n, v), 1e-4)
    let alpha    = Swag.max(surface.roughness * surface.roughness, LobeMinAlpha)
    let coneTan  = IsDiffuse ? 0.5_f32 : alpha

    // The lit color was drawn with the focal length of the previous frame.
    let past         = view.previousViewProjection
    let focal        = Swag.vecLength(cast(F32x3, [past[0].y, past[1].y, past[2].y]))
    let pastSize     = cast(F32x2, push.lit.extent())
    let focalPixels  = focal * pastSize.y * 0.5
    let angle        = push.samples > 1 ? interleavedGradientNoise(cast(F32x2, cell), cast(u32, view.camera.w)) * 2 * Pi : 0.0_f32
    let turnX: F32x2 = [Swag.cos(angle), Swag.sin(angle)]
    let turnY: F32x2 = [-turnX.y, turnX.x]
    let rayLast      = cast(S32x2, push.raySize) - 1

    var radiance: F32x3
    var reactiveWeight = 0.0_f32
    var reactiveLight  = 0.0_f32
    var hitWeight      = 0.0_f32     // Weights of the hits, tamed.
    var hitDistance    = 0.0_f32     // Weighted distances of the accepted hits.
    var covered        = 0.0_f32     // Weights of the hits.
    var total          = 0.0_f32     // Weights of every ray.
    for k in push.samples
    {
        // The first ray belongs to this surface. Reject off-screen neighbors instead of counting clamped border rays multiple times.
        let place = ReuseDisk[k] * push.spread
        let other = cell + cast(S32x2, Swag.Shader.roundEven(turnX * place.x + turnY * place.y))
        if Swag.vecAny(other < 0) or Swag.vecAny(other > rayLast)
        {
            continue
        }

        let isCenter = k == 0
        var ray      = centerRay
        if not isCenter
        {
            ray = push.rays.fetch(other)
        }

        if ray.w < 0
        {
            continue
        }

        // The texel that drew the ray, and how alike it is to this one.
        var source = surface
        if not isCenter
        {
            source = readGuide(push.guide, other)
        }

        if source.depth <= 0
        {
            continue
        }

        let similarity = isCenter ? 1.0_f32 : geometricSimilarity(depth, n, source.depth, source.normal, 0.05)
        if similarity < 1e-3
        {
            continue
        }

        let isHit          = ray.w > 0.5
        let sourcePosition = isCenter ? position : view.worldFromLinearDepth(texelCenter(view.signalPixel(other, push.scale, offset), size), source.depth)
        let hitPosition    = isHit ? view.worldPosition(ray.xy, ray.z) : splat3(0)
        let sourceL        = isHit ? normalize(hitPosition - sourcePosition) : decodeOctahedral(ray.xy)
        let l              = isHit and not isCenter ? normalize(hitPosition - position) : sourceL
        let nl             = Swag.vecDot(n, l)
        if nl <= 0
        {
            continue
        }

        // This texel's BRDF times the cosine, over the density of the ray where it was drawn.
        var density: f32
        var value:   f32
        if IsDiffuse
        {
            // The Lambertian cosine and its sampling density share the same 1/pi.
            density = Swag.max(Swag.vecDot(source.normal, sourceL), 1e-3)
            value   = nl
        }
        else
        {
            let sourceV     = normalize(view.towardCamera(sourcePosition))
            let sourceAlpha = Swag.max(source.roughness * source.roughness, LobeMinAlpha)
            let sourceNv    = Swag.max(Swag.vecDot(source.normal, sourceV), 1e-4)
            let sourceNh    = Swag.max(Swag.vecDot(source.normal, normalize(sourceV + sourceL)), 0)
            let nh          = Swag.max(Swag.vecDot(n, normalize(v + l)), 0)
            value = ggxDistribution(nh, alpha) * smithVisibility(nl, nv, alpha) * nl

            // A ray borrowed from a differently tilted lobe can have arbitrarily small source density. Limit its weight to two local GGX
            // samples.
            density = Swag.max(Swag.max(visibleNormalDensity(sourceNv, sourceNh, sourceAlpha), 1e-4), 0.5 * value)
        }

        let weight = similarity * value / density
        total += weight
        if not isHit
        {
            continue
        }

        // The probe portion comes from the current hit. Only the part the probes cannot supply needs a matching surface and lit color
        // in the previous view.
        let currentFade = borderFade(ray.xy, 0.05) * (ray.w - 1)
        if currentFade <= 0
        {
            continue
        }

        var probes: F32x4
        if IsDiffuse and push.hitLight.exists()
        {
            probes = push.hitLight.fetch(other)
        }

        var reactive      = 0.0_f32
        var changingLight = 0.0_f32
        var support       = probes.w
        var light         = probes.xyz * (support / Pi)
        let distanceToHit = Swag.vecLength(hitPosition - position)
        if not isCut and support < 1
        {
            let hitTexel  = Swag.min(Swag.max(cast(S32x2, ray.xy * size), 0), last)
            let hitMotion = push.motion.fetch(hitTexel)
            let previous  = view.previousRasterCoordinates(ray.xy, hitMotion.xy, push.previousDepth)
            let expected  = Swag.exp2(hitMotion.z)
            let share     = (1 - support) * borderFade(previous, 0.05)
            let footprint = distanceToHit * coneTan * focalPixels / view.spread(Swag.max(expected, 1e-4))
            let prior     = hitHistory(ref push, ref view, previous, expected, Swag.log2(Swag.max(footprint, 1)))
            let gain      = share / Swag.max(view.exposure.y, 1e-8)
            light   += prior.light.xyz * gain
            support += prior.light.w * share
            if not IsDiffuse
            {
                // A moving hit changes a polished reflection even on a stationary receiver. Keep its history when the motion
                // stays inside the projected lobe in the previous raster.
                let stillClip        = view.previousClip(hitPosition)
                let stillUv          = stillClip.xy / Swag.max(stillClip.w, 1e-5) * 0.5 + 0.5
                let hitUv            = ray.xy - 0.5 * view.jitter.xy - hitMotion.xy
                let travel           = (stillUv - hitUv) * pastSize
                let footprintSquared = Swag.max(footprint * footprint, 1)
                let moved            = smoothstep(0.25, 4, Swag.vecDot(travel, travel) / footprintSquared)
                reactive      = Swag.max(hitMotion.w, moved)
                changingLight = prior.changing * gain
            }
        }

        if support <= 0
        {
            continue
        }

        // Bright samples weigh less in the mean (Karis), so one firefly does not dominate it.
        light /= support
        let tame         = 1 / (1 + Swag.vecDot(light, Luminance) * view.exposure.x)
        let share        = weight * (currentFade * support)
        let contribution = share * tame
        radiance       += light * contribution
        hitWeight      += contribution
        hitDistance    += distanceToHit * contribution
        reactiveWeight += reactive * share
        reactiveLight  += changingLight * (weight * currentFade * tame)
        covered        += share
    }

    var result: F32x4
    if total > 0 and hitWeight > 0
    {
        // Undoing pre-exposure can exceed the range of the half-float signal. An infinity here would invalidate the whole denoising
        // neighborhood.
        let light = clamp(radiance / hitWeight, splat3(0), splat3(65504))
        result = [light.x, light.y, light.z, clamp(covered / total, 0.0_f32, 1.0_f32)]
    }

    // Distances are nonnegative. Use the sign to mark a reflection whose accepted footprint moves or changes its light.
    let distance   = hitWeight > 0 ? hitDistance / hitWeight : 0.0_f32
    let isChanging = reactiveWeight > 0.2 * covered or reactiveLight > 0.2 * Swag.vecDot(radiance, Luminance)
    Swag.Shader.store(destination, cell, result)
    Swag.Shader.store(distances, cell, splat4(isChanging ? -distance : distance))
}
