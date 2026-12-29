#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The shadow of a directional light traced through the scene, in place of its shadow map.

// The push constants of [[traceShadow]].
struct TracedShadowPush
{
    scene:       TraceScene
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    normals:     Sampled
    destination: Texels!{.Rgba16F}
    size:        u32     // Of the image: the width in the low half, the height in the high one.
    rays:        u32     // Rays per texel in the low byte, then the scale.
    reach:       f32     // Length of the rays.
    reserved:    u32
    toward:      F32x4     // Unit direction to the light, and the sine of its angular radius.
}

// Casts a few rays from the surface of each texel to points of the disk of the light, drawn evenly over its solid angle.
//
// A ray that reaches the light, or leaves the scene within its length, sees it. The nearest clear pane lets through the light that
// it transmits, averaged over its color. The image, which the temporal filter accumulates, holds the depth of the surface, so that
// the shading can tell whether a texel is about the surface that it lights, and the share of the light that it sees.
#[Swag.Shader.Compute(8, 8)]
func traceShadow!{Mode: TraceMode}(push: TracedShadowPush)
{
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    if Swag.vecAny(cast(U32x2, cell) >= cast(U32x2, [push.size & 0xFFFF, push.size >> 16]))
    {
        return
    }

    let view        = screenView(push.view)
    let frame       = cast(u32, view.camera.w)
    let sine        = push.toward.w
    let rays        = sine == 0 ? 1_u32 : clamp(push.rays & 0xFF, 1, 16)
    let scale       = Swag.max((push.rays >> 8) & 0xFF, 1)
    let pixel       = view.signalPixel(cell, scale, view.signalOffset(scale))
    let stored      = push.depth.fetch(pixel).x
    let destination = push.destination.image()
    if stored >= 1
    {
        Swag.Shader.store(destination, cell, [0, 0, 0, 1])
        return
    }

    let normal = readGBuffer(push.normals, pixel).normal
    let depth  = view.linearDepth(stored)
    let start  = view.rayStart(texelCenter(pixel, view.viewport.xy), stored)

    // Even over the cap of the disk: the cosine to its center goes evenly from one to the cosine of its radius. Each frame draws new
    // points of the sequence.
    let cosine     = Swag.sqrt(Swag.max(1 - sine * sine, 0))
    let height     = sine * sine / (1 + cosine)
    let disk       = TangentFrame.of(push.toward.xyz)
    var tracer     = Tracer!{Mode}{scene: push.scene, guard: [normal.x, normal.y, normal.z, 1]}
    var visibility = 0.0_f32
    for i in rays
    {
        let u         = sampleNoise(cell, frame * #wrap rays, 29 + #wrap i)
        let h         = u.x * height
        let radius    = Swag.sqrt(h * (2 - h))
        let angle     = 2 * Pi * u.y
        let direction = disk.toWorld([radius * Swag.cos(angle), radius * Swag.sin(angle), 1 - h])
        tracer.beginPanes(push.reach)
        if not tracer.isBlocked(traceOffset(start, normal, direction), direction, push.reach)
        {
            let pane = tracer.panesTransmission(push.reach, direction)
            visibility += (pane.x + pane.y + pane.z) / 3
        }
    }

    Swag.Shader.store(destination, cell, [encodeGuideDepth(depth), 0, 0, visibility / cast(f32, rays)])
}
