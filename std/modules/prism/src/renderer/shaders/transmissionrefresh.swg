#global internal
#global namespace Shading

// The push constants of the refresh of the transmission image.
struct TransmissionRefreshPush
{
    source:      u32     // Texture of the scene color.
    destination: u32     // Image written.
    sampler:     u32     // Not read.
    pad:         u32
    region:      U32x4     // First texel, then the one after the last.
    background:  F32x4     // Light behind what the scene does not cover.
}

// Refreshes only the part of the existing transmission image that a rear layer can change.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func refreshTransmission(push: TransmissionRefreshPush)
{
    let pixel = Swag.Gpu.globalInvocationId().xy + push.region.xy
    if Swag.vecAny(pixel >= push.region.zw)
    {
        return
    }

    let at       = cast(S32x2, pixel)
    let scene    = fetchTexel(push.source, at)
    let coverage = clamp(scene.w, 0.0_f32, 1.0_f32)
    var light    = scene + push.background * (1 - coverage)
    light.w = coverage
    Swag.Gpu.store(imageAt!{.Rgba16F}(push.destination), at, light)
}
