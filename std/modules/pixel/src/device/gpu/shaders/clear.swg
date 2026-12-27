#global internal
#global namespace DeviceShaders

using Swag, Core.Math.Simd

struct ClearPush
{
    color: F32x4
}

#[Swag.Shader(.Fragment)]
func clearFragment(push: ClearPush)->F32x4 => push.color
