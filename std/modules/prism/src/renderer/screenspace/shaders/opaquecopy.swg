#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the copy of the opaque color.
struct OpaqueCopyPush
{
    color:       Sampled     // Resolved scene color.
    destination: Texels!{.Rgba16F}     // Image of the copy.
    size:        U32x2       // Texels of the frame.
}

// Copies the resolved scene color before the transparent pass, so that the temporal anti-aliasing can tell the pixels that
// transparent surfaces change (its reactive mask).
//
// The G-buffer holds the motion of the opaque surfaces alone, and the history of a moving transparent surface would otherwise
// follow the surface behind it.
#[Swag.Shader.Compute(8, 8)]
func copyOpaque(push: OpaqueCopyPush)
{
    let id = Swag.Shader.globalInvocationId().xy
    if Swag.vecAny(id >= push.size)
    {
        return
    }

    let at = cast(S32x2, id)
    Swag.Shader.store(push.destination.image(), at, push.color.fetch(at))
}
