#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct DepthCopyPush { depth: Sampled }     // Depth of the G-buffer.

struct FragmentDepth
{
    #[Swag.Shader.Depth]
    depth: f32
}

// Writes the depth of the G-buffer into the depth image of a single-sampled scene color, in place of a depth prepass: the G-buffer
// draws the same opaque and masked draws with the same jittered transform and an invariant position, so the forward pass's test for
// equality keeps exactly the fragments it would keep after a prepass. A stored depth is a 32-bit float on both sides, copied bit
// for bit.
#[Swag.Shader.Fragment]
func copyDepth(push: DepthCopyPush)->FragmentDepth
{
    return {depth: push.depth.fetch(cast(S32x2, Swag.Shader.fragmentPosition().xy)).x}
}
