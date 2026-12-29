#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct VisibilityDepthPush
{
    texels: ConstElements!{U32x2}     // Buffer table entry of the 64-bit visibility buffer.
    width:  u32
}

// Writes the depth of a software-rasterized visibility buffer into the depth image of a single-sampled scene color, in place of the
// depth copy of the visibility pass: the depth bits of each texel of 64 bits, a 32-bit float, bit for bit. An empty texel keeps the
// far plane.
#[Swag.Shader.Fragment]
func copyVisibilityDepth(push: VisibilityDepthPush)->FragmentDepth
{
    let pixel  = cast(U32x2, cast(S32x2, Swag.Shader.fragmentPosition().xy))
    let stored = push.texels[pixel.y * push.width + pixel.x].y
    return {depth: stored == VisibilityEmpty ? 1 : cast #bit (f32, stored)}
}
