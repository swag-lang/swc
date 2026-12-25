#global internal
#global namespace Shading

// The push constants of the contact shadows.
struct ContactShadowPush
{
    view:        u32
    depth:       u32
    destination: u32
    pad:         u32
    size:        U32x2     // Texels of the mask.
    scale:       u32       // Pixels per texel of the mask along each axis.
    samples:     u32
    directionX:  f32     // Toward the light, in the world.
    directionY:  f32
    directionZ:  f32
    maxDistance: f32
    thickness:   f32
    strength:    f32
}

// Walks short screen-space depth rays, which approximate the near-field shadow that a shadow map can miss.
//
// It writes the visibility, and the positive receiver depth, used for the bilateral upsampling.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func traceContactShadow(push: ContactShadowPush)
{
    let id = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAny(id >= push.size)
    {
        return
    }

    let mask     = imageAt!{.Rg16F}(push.destination)
    let cell     = cast(S32x2, id)
    let view     = screenView(push.view)
    let viewport = view.viewport.xy
    let p        = Swag.min(cell * cast(s32, push.scale), cast(S32x2, viewport) - 1)
    let stored   = fetchTexel(push.depth, p).x
    if stored >= 1
    {
        Swag.Gpu.store(mask, cell, [1, 0, 0, 1])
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
    let footprint  = 2 * view.spread(receiverDepth) / (viewport.y * view.projection.y)
    let tolerance  = Swag.min(push.thickness, footprint)
    let count      = cast(f32, push.samples)
    var visibility = 1.0_f32
    for step in push.samples
    {
        // Concentrate samples near the receiver. The slab covers the depth travelled since the preceding sample, including the
        // longer steps near the ray end.
        let t          = (cast(f32, step) + 1) / count
        let distance   = push.maxDistance * t * t
        let stepLength = push.maxDistance * (2 * t - 1 / count) / count
        let slab       = 2 * tolerance + Swag.abs(towardLight.z) * stepLength
        let rayDepth   = receiverDepth - towardLight.z * distance
        if rayDepth <= 0
        {
            break
        }

        let pixel = center + travel * (distance / view.spread(rayDepth))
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

        let sceneDepth = fetchTexel(push.depth, q).x
        if sceneDepth >= 1
        {
            continue
        }

        // A visible foreground surface further ahead in depth cannot intersect this ray segment. Soften the two slab edges as the
        // projected samples move over a blocker.
        let separation = rayDepth - view.linearDepth(sceneDepth)
        let hit        = smoothstep(tolerance, 2 * tolerance, separation) * (1 - smoothstep(slab, slab + tolerance, separation))
        visibility = Swag.min(visibility, 1 - hit * push.strength)
        if hit >= 1
        {
            break
        }
    }

    Swag.Gpu.store(mask, cell, [visibility, encodeGuideDepth(receiverDepth), 0, 1])
}
