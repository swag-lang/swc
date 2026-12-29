#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[composeReflections]].
struct ReflectionComposePush
{
    view:       ConstElements!{ScreenView}     // Record of the view buffer.
    depth:      Sampled     // Depth of the G-buffer.
    normals:    Sampled     // Normals and roughness of the G-buffer.
    parameters: ConstElements!{ReflectionParameters}     // Parameters of the traced reflections.
    signal:     Sampled     // Denoised traced reflection light and confidence.
    composed:   Texels!{.Rgba16F}     // Image of the reflection input of the shading.
}

// Returns the light of a broad lobe, pooled with the one of its neighbors.
//
// On entry the temporal filter has just one estimate. For a broad lobe the neighboring estimates are also observations of the
// same reflection. Pool their conditional radiance without spreading coverage, feeding the blur back into history, or
// filtering the material and its Fresnel.
private func broadReflection(push: *const ReflectionComposePush, view: *const ScreenView, p: S32x2, surface: *const GBufferSample, depth: f32, center: F32x4, cutoff: f32)->F32x3
{
    const Taps: [4] S32x2 = [[3, 1], [-1, 3], [-3, -1], [1, -3]]
    let size = cast(S32x2, view.viewport.xy)
    var sum  = center
    for i in 4_u32
    {
        let q = p + Taps[i]
        if Swag.vecAny(q < 0) or Swag.vecAny(q >= size)
        {
            continue
        }

        let other = readGBuffer(push.normals, q)
        let d     = push.depth.fetch(q).x
        if d >= 1 or other.roughness > cutoff
        {
            continue
        }

        let agreement = smoothstep(0.94, 1, Swag.vecDot(surface.normal, other.normal)) *
                        (1 - smoothstep(0.02, 0.08, Swag.abs(view.linearDepth(d) - depth) / depth)) *
                        (1 - smoothstep(0.02, 0.08, Swag.abs(other.roughness - surface.roughness)))
        sum += push.signal.fetch(q) * agreement
    }

    return sum.xyz * (center.w / sum.w)
}

// Masks the denoiser's output to surfaces that can receive the traced reflection signal.
#[Swag.Shader.Compute(8, 8)]
func composeReflections(push: ReflectionComposePush)
{
    let p    = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let view = screenView(push.view)
    let size = view.viewport.xy
    if Swag.vecAny(p >= cast(S32x2, size))
    {
        return
    }

    let surface    = readGBuffer(push.normals, p)
    let parameters = reflectionParameters(push.parameters)
    let signal     = push.signal.fetch(p)
    let cutoff     = Swag.max(parameters.maxRoughness, parameters.screenRoughness)
    let d          = push.depth.fetch(p).x
    var traced: F32x4
    if d < 1 and surface.roughness <= cutoff and signal.w > 0
    {
        traced = signal
        let radius = surface.roughness * surface.roughness * Swag.abs(view.projection.y) * size.y * 0.5
        let broad  = smoothstep(8, 24, radius)
        if broad > 0
        {
            let light = mix(signal.xyz, broadReflection(ref push, ref view, p, ref surface, view.linearDepth(d), signal, cutoff), broad)
            traced = [light.x, light.y, light.z, signal.w]
        }

        if parameters.roughnessFade > 0
        {
            traced *= clamp((cutoff - surface.roughness) / parameters.roughnessFade, 0.0_f32, 1.0_f32)
        }
    }

    Swag.Shader.store(push.composed.image(), p, traced)
}
