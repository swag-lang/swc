#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The Fresnel weight and the sheen lobe, which the filters of the environments and the forward shaders share, after the Khronos glTF
// Sample Viewer (source/shaders/brdf.glsl). Angles are given by their cosines.

// Returns how much of the grazing reflectance the Fresnel term of Schlick takes.
func schlickWeight(vh: f32)->f32
{
    let x  = clamp(1 - vh, 0.0_f32, 1.0_f32)
    let x2 = x * x
    return x2 * x2 * x
}

// "Charlie" sheen distribution of Estevez and Kulla, for a perceptual sheen roughness.
func charlieDistribution(sheenRoughness, nh: f32)->f32
{
    let inverse = 1 / Swag.max(sheenRoughness * sheenRoughness, 1e-6)
    return (2 + inverse) * Swag.pow(Swag.max(1 - nh * nh, 0), inverse * 0.5) / (2 * Pi)
}

private func sheenLambdaFit(x, alpha: f32)->f32
{
    let t = (1 - alpha) * (1 - alpha)
    let a = mix(21.5473_f32, 25.3245, t)
    let b = mix(3.82987_f32, 3.32435, t)
    let c = mix(0.19823_f32, 0.16801, t)
    let d = mix(-1.97760_f32, -1.27393, t)
    let e = mix(-4.32054_f32, -4.85967, t)
    return a / (1 + b * Swag.pow(x, c)) + d * x + e
}

private func sheenLambda(cosTheta, alpha: f32)->f32
{
    if Swag.abs(cosTheta) < 0.5
    {
        return Swag.exp(sheenLambdaFit(cosTheta, alpha))
    }

    return Swag.exp(2 * sheenLambdaFit(0.5, alpha) - sheenLambdaFit(1 - cosTheta, alpha))
}

// Sheen visibility of Estevez and Kulla, the masking term divided by `4 nl nv`.
func sheenVisibility(nl, nv, sheenRoughness: f32)->f32
{
    let alpha = Swag.max(sheenRoughness * sheenRoughness, 1e-6)
    return clamp(1 / ((1 + sheenLambda(nv, alpha) + sheenLambda(nl, alpha)) * (4 * nv * nl)), 0.0_f32, 1.0_f32)
}
