#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Draws the environment where no surface covers the scene color: the mirror level of the prefiltered specular cube, seen through each
// pixel, pre-exposed.
#[Swag.Shader.Fragment]
func paintBackground(push: ForwardPush)->F32x4
{
    let frame = frameAt(push.frame)
    let ndc   = Swag.Shader.fragmentPosition().xy / frame.viewport.xy * 2 - 1
    let far   = transform(frame.inverseViewProjection, [ndc.x, ndc.y, 1, 1])

    // A direction in homogeneous coordinates stays finite even when `far.w` rounds to zero. The parallel rays of an orthographic
    // camera all see the same one.
    let direction = frame.isOrthographic() ? -normalize(frame.towardCamera(splat3(0))) : normalize(far.xyz - frame.cameraPosition.xyz * far.w)
    let radiance  = frame.environment.specular(frame.environment.toLocal(direction), 0)
    let rg        = Swag.Shader.unpackHalf2x16(frame.environment.samplers.z)
    let blue      = Swag.Shader.unpackHalf2x16(frame.environment.samplers.w).x
    let tint: F32x3 = [rg.x, rg.y, blue]
    return withAlpha(Swag.min(radiance * tint * (frame.environment.params.w * frame.exposure.x), splat3(65504)), 1)
}
