#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Evaluates the terrestrial sky for the light directions and radiance in the current pose.
private func atmosphericRadiance(sky: *const AtmosphereConstants, direction: F32x3)->F32x3
{
    let up = Swag.max(direction.y, 0)
    let tangent: F32x3 = [direction.x, up, direction.z]
    let ray = tangent / Swag.sqrt(Swag.max(Swag.vecDot(tangent, tangent), 1e-8))
    let horizon = 1 + sky.distribution[0].xyz * Swag.exp(sky.distribution[1].xyz / Swag.max(up, 0.01))
    let ground = 0.15 + 0.85 * smoothstep(-0.12, 0, direction.y)
    var result = splat3(0)
    for slot in 2_u32 where sky.toward[slot].w != 0
    {
        let cosine = clamp(Swag.vecDot(ray, sky.toward[slot].xyz), -1.0_f32, 1.0_f32)
        let angle = Swag.acos(cosine)
        let scattering = 1 + sky.distribution[2].xyz * Swag.exp(sky.distribution[3].xyz * angle) +
                         sky.distribution[4].xyz * (cosine * cosine)
        let xyY = sky.zenith[slot].xyz * horizon * scattering
        let ratio = xyY.z / Swag.max(xyY.y, 0.001)
        let cie: F32x3 = [ratio * xyY.x, xyY.z, ratio * (1 - xyY.x - xyY.y)]
        let r: F32x3 = [3.2406, -1.5372, -0.4986]
        let g: F32x3 = [-0.9689, 1.8758, 0.0415]
        let b: F32x3 = [0.0557, -0.2040, 1.0570]
        let rgb: F32x3 = [Swag.vecDot(r, cie), Swag.vecDot(g, cie), Swag.vecDot(b, cie)]
        result += Swag.max(rgb, splat3(0)) * sky.radiance[slot].xyz
    }

    return result * ground
}

// Draws the environment where no surface covers the scene color: the mirror level of the prefiltered specular cube, seen through each
// pixel, pre-exposed.
#[Swag.Shader.Fragment]
func paintBackground(push: BackgroundPush)->F32x4
{
    let frame = frameAt(push.frame)
    let ndc   = Swag.Shader.fragmentPosition().xy / frame.viewport.xy * 2 - 1
    let far   = transform(frame.inverseViewProjection, [ndc.x, ndc.y, 1, 1])

    // A direction in homogeneous coordinates stays finite even when `far.w` rounds to zero. The parallel rays of an orthographic
    // camera all see the same one.
    let direction = frame.isOrthographic() ? -normalize(frame.towardCamera(splat3(0))) : normalize(far.xyz - frame.cameraPosition.xyz * far.w)
    let radiance = push.atmosphere != 0 ? atmosphericRadiance(bufferAt!{AtmosphereConstants}(push.atmosphere), direction) :
                                        frame.environment.specular(frame.environment.toLocal(direction), 0)
    let rg        = Swag.Shader.unpackHalf2x16(frame.environment.samplers.z)
    let blue      = Swag.Shader.unpackHalf2x16(frame.environment.samplers.w).x
    let tint: F32x3 = [rg.x, rg.y, blue]
    return withAlpha(Swag.min(radiance * tint * (frame.environment.params.w * frame.exposure.x), splat3(65504)), 1)
}
