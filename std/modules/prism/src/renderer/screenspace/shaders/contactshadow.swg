#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the contact shadows.
struct ContactShadowPush
{
    view:         ConstElements!{ScreenView}
    depth:        Sampled
    destination:  Texels!{.Rg16F}
    viewFraction: f32       // Maximum share of the view height at the receiver, or zero for an unscaled ray.
    size:         U32x2     // Texels of the mask.
    scale:        u32       // Pixels per texel of the mask along each axis.
    samples:      u32
    directionX:   f32     // Toward the light, in the world.
    directionY:   f32
    directionZ:   f32
    maxDistance:  f32
    thickness:    f32
    strength:     f32
}

// Walks short screen-space depth rays, which approximate the near-field shadow that a shadow map can miss.
//
// It writes the visibility, and the positive receiver depth, used for the bilateral upsampling.
#[Swag.Shader.Compute(8, 8)]
func traceContactShadow!{Refined: bool}(push: ContactShadowPush)
{
    let id = Swag.Shader.globalInvocationId().xy
    if Swag.vecAny(id >= push.size)
    {
        return
    }

    let mask     = push.destination.image()
    let cell     = cast(S32x2, id)
    let view     = screenView(push.view)
    let viewport = view.viewport.xy
    let p        = Swag.min(cell * cast(s32, push.scale), cast(S32x2, viewport) - 1)
    let stored   = push.depth.fetch(p).x
    if stored >= 1
    {
        Swag.Shader.store(mask, cell, [1, 0, 0, 1])
        return
    }

    let receiverDepth = view.linearDepth(stored)
    let towardLight   = normalize(turn(view.view, [push.directionX, push.directionY, push.directionZ]))

    // Project the ray relative to its starting pixel. The numerator is constant along the ray and the perspective divide uses
    // its new depth. An orthographic view has no divide, and the depth of the ray does not displace it.
    let center = cast(F32x2, p) + 0.5
    let ndc    = center * (2 / viewport) - 1 - view.jitter.xy
    let drift  = view.isOrthographic() ? splat2(0) : ndc * towardLight.z
    let travel = (towardLight.xy * view.projection.xy + drift) * (0.5 * viewport)

    // Rounding the ray to a depth texel costs about one pixel of precision. Limit both edges of the hit interval to that
    // scale: a fixed world-space back edge would turn a thin foreground leaf into a thick blocker in close views.
    let receiverSpread = view.spread(receiverDepth)
    let viewHeight     = 2 * receiverSpread / view.projection.y
    let footprint      = Refined ? viewHeight / viewport.y : 2 * receiverSpread / (viewport.y * view.projection.y)
    let tolerance      = Swag.min(push.thickness, footprint)
    let range          = push.viewFraction > 0 ? Swag.min(push.maxDistance, push.viewFraction * viewHeight) : push.maxDistance
    let depthSlope     = Swag.abs(towardLight.z)
    let inverseSlope   = depthSlope > 1e-5 ? 1 / towardLight.z : 0
    let screenTravel   = Swag.max(Swag.abs(travel.x), Swag.abs(travel.y)) * receiverSpread
    let inverseTravel  = 1 / Swag.max(screenTravel, 1e-6)
    let count          = cast(f32, push.samples)
    let stepScale      = range / (count * count)
    var visibility     = 1.0_f32
    for step in push.samples
    {
        // Concentrate samples near the receiver. The march interval bounds the search for a nearer intersection.
        let sample     = cast(f32, step) + 1
        let t          = sample / count
        let distance   = Refined ? stepScale * sample * sample : range * t * t
        let stepLength = Refined ? stepScale * (2 * sample - 1) : range * (2 * t - 1 / count) / count
        let rayDepth   = receiverDepth - towardLight.z * distance
        if rayDepth <= 0
        {
            break
        }

        let spread = view.spread(rayDepth)
        let pixel  = center + travel * (distance / spread)
        if Swag.vecAny(pixel < 0) or Swag.vecAny(pixel >= viewport)
        {
            break
        }

        // A ray receding from the eye can otherwise count its own texel.
        let q = cast(S32x2, pixel)
        if Swag.vecAll(q == p)
        {
            continue
        }

        let sceneDepth = push.depth.fetch(q).x
        if sceneDepth >= 1
        {
            continue
        }

        let surfaceDepth = view.linearDepth(sceneDepth)
        let separation   = rayDepth - surfaceDepth
        let depthSpan    = depthSlope * stepLength
        var gap          = separation
        var slab         = 2 * tolerance + depthSpan
        if Refined
        {
            if separation <= -depthSpan or separation > 3 * tolerance + depthSpan
            {
                continue
            }

            // For an ambiguous hit, project the nearby depth crossing onto the screen and read its depth.
            // Limit the depth allowance from the march to one texel along the ray's dominant screen axis.
            let texel = spread * spread / Swag.max(screenTravel, 1e-6)
            slab = 2 * tolerance + depthSlope * Swag.min(stepLength, texel)
            if gap <= tolerance or gap > slab
            {
                if inverseSlope == 0 or Swag.abs(surfaceDepth - receiverDepth) <= tolerance
                {
                    continue
                }

                let offset = (gap - 2.0 * tolerance) * inverseSlope
                let refinedDistance = distance + offset
                if Swag.abs(offset) > stepLength + texel or
                   refinedDistance <= 0 or
                   refinedDistance > range
                {
                    continue
                }

                let refinedDepth = receiverDepth - towardLight.z * refinedDistance
                if refinedDepth <= 0
                {
                    continue
                }

                let refinedPixel = center + travel * (refinedDistance / view.spread(refinedDepth))
                if Swag.vecAny(refinedPixel < 0) or Swag.vecAny(refinedPixel >= viewport)
                {
                    continue
                }

                let refinedTexel = cast(S32x2, refinedPixel)
                if Swag.vecAll(refinedTexel == p)
                {
                    continue
                }

                if Swag.vecAll(refinedTexel == q)
                {
                    gap = refinedDepth - surfaceDepth
                }
                else
                {
                    let refinedBlocker = push.depth.fetch(refinedTexel).x
                    if refinedBlocker >= 1
                    {
                        continue
                    }

                    gap = refinedDepth - view.linearDepth(refinedBlocker)
                }
            }
        }
        else
        {
            if gap <= tolerance or gap > slab + tolerance
            {
                continue
            }

            // Keep the accepted thickness local even when a step covers several texels.
            let texel = spread * spread * inverseTravel
            slab = 2 * tolerance + depthSlope * Swag.min(stepLength, texel)
        }

        let hit = smoothstep(tolerance, 2 * tolerance, gap) * (1 - smoothstep(slab, slab + tolerance, gap))
        visibility = Swag.min(visibility, 1 - hit * push.strength)
        if hit >= 1
        {
            break
        }
    }

    Swag.Shader.store(mask, cell, [visibility, encodeGuideDepth(receiverDepth), 0, 1])
}
