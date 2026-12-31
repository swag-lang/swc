#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the pass that shows a result of the screen-space lighting.
struct DebugViewPush
{
    source:   Sampled         // Texture shown.
    mode:     u32             // [[Prism.ScreenSpaceDebugView]], less one.
    nearest:  SamplerSlot     // Nearest clamped sampler.
    exposure: f32             // Exposure scale of light shown, for the lighting results.
    size:     F32x2           // Texels of the full-resolution images.
    range:    f32             // Texture units of motion shown at full intensity.
}

// Shows one input or result of the screen-space lighting in place of the frame, as display values written without tone mapping or
// encoding, so that a readback measures them directly.
#[Swag.Shader.Fragment]
func showScreenSignal(push: DebugViewPush)->F32x4
{
    let texel = push.source.sample(push.nearest, Swag.Shader.fragmentPosition().xy / push.size)
    var shown: F32x3
    switch push.mode
    {
    // Bent normals, mapped from -1..1 to 0..1.
    case 1:
        if Swag.vecDot(texel.xyz, texel.xyz) > 0
        {
            shown = normalize(texel.xyz) * 0.5 + 0.5
        }

    // Reflections and indirect diffuse light: the light, tone mapped, where screen rays cover the lobe.
    case 2, 3:
        let light = texel.xyz * (push.exposure / Swag.max(texel.w, 1e-5))
        shown = light / (light + 1) * texel.w

    // Visibility of the ambient occlusion, and coverage of the reflection lobe by screen-space hits.
    case 0, 4:
        shown = splat3(texel.w)

    // Motion: X in red and Y in green around one half.
    case 5:
        let motion = clamp(texel.xy / push.range * 0.5 + 0.5, splat2(0), splat2(1))
        shown = [motion.x, motion.y, 0]

    // G-buffer normals.
    case 6:
        shown = decodeOctahedral(texel.xy) * 0.5 + 0.5

    // Packed clusters retain their signature across frames. Conventional
    // levels are gray and the cleared background stays black.
    case 8:
        if texel.w > 0
        {
            let normal = decodeOctahedral(texel.xy)
            let light = 0.6 + 0.4 * normal.y
            shown = splat3(light * 0.7)
            if texel.z > 0
            {
                let code = cast(u32, texel.z * 1023 + 0.5)
                let tint: F32x3 = [cast(f32, code & 7), cast(f32, (code >> 3) & 7), cast(f32, (code >> 6) & 7)]
                shown = (tint * 0.11 + 0.23) * light
            }
        }

    // Probe diagnostics already encode the three displayed quantities.
    case 9:
        shown = texel.xyz

    // G-buffer roughness.
    default:
        shown = splat3(texel.z)
    }

    return withAlpha(shown, 1)
}
