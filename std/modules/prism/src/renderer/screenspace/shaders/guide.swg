#global internal
#global namespace Shading

// The push constants of the shader of the signal guides.
struct GuidePush
{
    view:        ConstElements!{ScreenView}     // Record of the view buffer.
    depth:       Sampled     // Depth of the G-buffer.
    normals:     Sampled     // Normals and roughness of the G-buffer.
    destination: Texels!{.Rgba32F}     // Image of the guide.
    size:        U32x2       // Texels of the guide.
    scale:       u32         // Full-resolution texels per guide texel along each axis: 1 or 2.
}

// Writes the guide of the signals of one resolution, as [[readGuide]] reads it.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func writeGuide(push: GuidePush)
{
    let id = Swag.Gpu.globalInvocationId().xy
    if Swag.vecAny(id >= push.size)
    {
        return
    }

    let cell   = cast(S32x2, id)
    let view   = screenView(push.view)
    let pixel  = view.signalPixel(cell, push.scale, view.signalOffset(push.scale))
    let stored = push.depth.fetch(pixel).x
    let guide  = push.destination.image()
    if stored >= 1
    {
        Swag.Gpu.store(guide, cell, [0, 0.5, 0.5, 0])
        return
    }

    let texel = push.normals.fetch(pixel)
    Swag.Gpu.store(guide, cell, [view.linearDepth(stored), texel.x, texel.y, texel.z])
}
