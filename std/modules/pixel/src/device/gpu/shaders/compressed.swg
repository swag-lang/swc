#global internal
#global namespace DeviceShaders
#global #[Swag.StrictSafety]

using Swag, Core.Math.Simd

struct UnpackBlocksPush
{
    source: u32
    gray:   u32
}

func swizzleBc4(value: F32x4, gray: bool)->F32x4
{
    return gray ? [value.r, value.r, value.r, value.a] : value
}

#[Swag.Shader.Fragment]
func unpackBlocksFragment(push: UnpackBlocksPush)->F32x4
{
    let at = cast(S32x2, Swag.Shader.fragmentPosition().xy)
    return swizzleBc4(Swag.Shader.fetch(textureAt(push.source), at), push.gray != 0)
}
