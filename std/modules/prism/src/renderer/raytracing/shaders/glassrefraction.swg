#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[traceGlassRefraction]].
struct GlassRefractionPush
{
    scene:       TraceScene
    destination: Texels!{.Rgba16F}
    depth:       Sampled     // Of the opaque surfaces, zero for none.
    pane:        Sampled     // Depth of the foremost glass, zero for none.
    sampler:     u32
    size:        U32x2     // Of the image of the camera.
    origin:      u32       // First pixel of the destination, X in the low half.
    nearest:     f32       // Nearest depth of the glass of the view.
    paneOrigin:  u32       // Packed origin of the pane depth crop plus one, zero for a full image.
}

// A glass as rough as this, or more, keeps the image of the screen.
const RefractionRoughness = 0.08_f32

// Returns the share of the light that leaves a glass, for a ray that meets its inside at this cosine.
private func exitShare(cosine, ior: f32)->f32
{
    let outside = Swag.sqrt(Swag.max(1 - ior * ior * (1 - cosine * cosine), 0))
    let rs      = (ior * cosine - outside) / (ior * cosine + outside)
    let rp      = (cosine - ior * outside) / (cosine + ior * outside)
    return 1 - 0.5 * (rs * rs + rp * rp)
}

// Returns the light of the surroundings through the closed glass that a pixel sees, then the depth of the glass, or zeros when the
// path is not a clear one.
private func traceExit!{Mode: TraceMode}(push: *const GlassRefractionPush, pixel: U32x2, paneDepth: f32)->F32x4
{
    const Far = 1e27_f32
    let frame     = push.scene.frame()
    let size      = cast(F32x2, push.size)
    let at        = cast(F32x2, pixel) + 0.5
    var origin    = frame.unproject(at, size, -1)
    let direction = frame.rayDirection(at, size, origin)
    var reach     = Far
    if paneDepth < 1
    {
        // Start just before the pane of the image.
        let distance = Swag.vecDot(frame.unproject(at, size, paneDepth * 2 - 1) - origin, direction)
        let margin   = Swag.max(0.001, distance * 0.0002)
        origin += direction * Swag.max(distance - margin, 0)
        reach  = margin * 2
    }

    // A simplified geometry has no exact way out.
    var tracer = Tracer!{Mode}{scene: push.scene}
    let entry  = tracer.closest(origin, direction, reach)
    if not entry.isFound()
    {
        return splat4(0)
    }

    let info     = push.scene.instance(entry.instance).info
    let mediumId = push.scene.primitive(info.x).z
    if (push.scene.materialFlags(mediumId) & MaterialClosedGlass) == 0 or cast #bit (f32, info.z) > 0
    {
        return splat4(0)
    }

    let surface  = push.scene.surface!{.None}(entry, direction)
    let material = push.scene.material(surface.material)
    let ior      = material.coverage.w
    if not surface.isFront or surface.roughness >= RefractionRoughness or ior <= 1
    {
        return splat4(0)
    }

    var inside = refract(direction, surface.normal, 1 / ior)
    if Swag.vecDot(inside, surface.geometric) >= 0
    {
        return splat4(0)
    }

    var position = surface.position
    var normal   = surface.geometric
    var distance = 0.0_f32
    for _ in 2
    {
        let hit = tracer.closest(traceOffset(position, normal, inside), inside, Far)
        if hit.instance != entry.instance
        {
            if not hit.isFound() or info.y == 0
            {
                return splat4(0)
            }

            // Closed glass uses the coverage-seed word for its placement. Require the same
            // material and exact geometry at the next wall of that shell.
            let exit = push.scene.instance(hit.instance).info
            if exit.y != info.y or cast #bit (f32, exit.z) > 0 or push.scene.primitive(exit.x).z != mediumId
            {
                return splat4(0)
            }
        }

        let wall = push.scene.surface!{.None}(hit, inside)
        if wall.isFront
        {
            return splat4(0)
        }

        distance += Swag.vecLength(wall.position - position)
        let outside = refract(inside, wall.normal, ior)
        if Swag.vecDot(outside, wall.geometric) < 0
        {
            if tracer.isBlocked(traceOffset(wall.position, wall.geometric, outside), outside, Far)
            {
                return splat4(0)
            }

            let medium = material.absorption
            let kept   = medium.w > 0 ? Swag.exp2(Swag.log2(medium.xyz) * (distance / medium.w)) : splat3(1)
            let share  = exitShare(clamp(-Swag.vecDot(inside, wall.normal), 0.0_f32, 1.0_f32), ior)
            let light  = Swag.min(push.scene.surroundings(outside) * kept * share, 60000)
            return [light.x, light.y, light.z, encodeGuideDepth(frame.viewDepth(surface.position))]
        }

        // A total reflection stays in the glass for one more wall.
        if Swag.vecDot(outside, outside) != 0
        {
            return splat4(0)
        }

        inside   = reflect(inside, wall.normal)
        position = wall.position
        normal   = wall.geometric
    }

    return splat4(0)
}

// Follows the ray of each pixel into a closed glass, up to two walls inside, and out to the surroundings.
#[Swag.Shader.Compute(8, 8)]
func traceGlassRefraction!{Mode: TraceMode}(push: GlassRefractionPush)
{
    let local       = Swag.Shader.globalInvocationId().xy
    let destination = push.destination.image()
    if Swag.vecAny(local >= cast(U32x2, Swag.Shader.extent(destination)))
    {
        return
    }

    // Without the depth of the pane, the bounds of the glass still give a depth before which none can be visible.
    let start:  U32x2 = [push.origin & 0xFFFF, push.origin >> 16]
    let pixel         = start + local
    let at            = cast(S32x2, pixel)
    let paneDepth     = not push.pane.exists() ? 1.0_f32 : fetchPaneDepth(push.pane, at, push.paneOrigin)
    let candidate     = not push.pane.exists() ? push.nearest : paneDepth
    let opaque        = not push.depth.exists() ? 1.0_f32 : push.depth.fetch(at).x
    var result: F32x4
    if candidate < 1 and candidate <= opaque + 1e-6
    {
        result = traceExit!{Mode}(ref push, pixel, paneDepth)
    }

    Swag.Shader.store(destination, cast(S32x2, local), result)
}
