#global internal
#global namespace Shading

struct WaterCapturePush
{
    tables:     U32x4
    background: F32x4
}

struct WaterCaptureOutput
{
    radiance: F32x4
    depth:    f32
}

#[Swag.Shader(.Fragment)]
func captureWaterScene!{Multisampled: bool}(push: WaterCapturePush)->WaterCaptureOutput
{
    let at    = cast(S32x2, Swag.Gpu.fragmentPosition().xy)
    let scene = fetchTexel(push.tables.x, at)
    let color = scene.xyz + push.background.xyz * (1 - clamp(scene.w, 0.0_f32, 1.0_f32))
    var depth = 1.0_f32
    if push.tables.y != 0
    {
        if Multisampled
        {
            let samples = Swag.Gpu.texture2DMultisampled(TableSet, TextureTable, push.tables.y)
            for i in cast(s32, push.tables.w)
            {
                depth = Swag.min(depth, Swag.Gpu.fetch(samples, at, i).x)
            }
        }
        else
        {
            depth = fetchTexel(push.tables.y, at).x
        }
    }

    return {radiance: [color, 1], depth: depth}
}
