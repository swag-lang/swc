// Microfacet BRDF terms shared by the environment filters and the forward shaders, after the
// Khronos glTF Sample Viewer (source/shaders/brdf.glsl). Angles are given by their cosines,
// roughness by its perceptual value unless the name says alpha.

const float Pi = 3.14159265358979;

float schlickWeight(float vh)
{
    float x = clamp(1.0 - vh, 0.0, 1.0);
    float x2 = x * x;
    return x2 * x2 * x;
}

// Schlick Fresnel between `f0` at normal incidence and `f90` at grazing incidence.
vec3 fresnelSchlick(vec3 f0, vec3 f90, float vh)
{
    return f0 + (f90 - f0) * schlickWeight(vh);
}

float fresnelSchlick(float f0, float f90, float vh)
{
    return f0 + (f90 - f0) * schlickWeight(vh);
}

// A perfect mirror is a delta. Use a finite width for direct lighting only,
// preserving the authored roughness for environment filtering and lookup.
const float DirectMinAlpha = 0.001;

// GGX normal distribution for positive `alpha`, the square of the perceptual roughness.
float distributionGgx(float nh, float alpha)
{
    // Keep the peak at nh = 1 precise even when alpha squared is tiny.
    float a = nh * alpha;
    float f = (1.0 - nh) * (1.0 + nh) + a * a;
    float d = alpha / f;
    return d * d / Pi;
}

// Height-correlated Smith visibility of GGX, the masking term divided by `4 nl nv`.
float visibilityGgx(float nl, float nv, float alpha)
{
    float a2   = alpha * alpha;
    float ggxV = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float ggxL = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    float sum  = ggxV + ggxL;
    return sum > 0.0 ? 0.5 / sum : 0.0;
}

// Anisotropic GGX distribution, with the half vector in the tangent frame.
float distributionGgxAnisotropic(float nh, float th, float bh, float alphaT, float alphaB)
{
    float a2 = alphaT * alphaB;
    vec3  f  = vec3(alphaB * th, alphaT * bh, a2 * nh);
    float f2 = dot(f, f);
    float w2 = f2 > 0.0 ? a2 / f2 : 0.0;
    return a2 * w2 * w2 / Pi;
}

// Height-correlated anisotropic Smith visibility.
float visibilityGgxAnisotropic(float nl, float nv, float bv, float tv, float tl, float bl, float alphaT, float alphaB)
{
    float ggxV = nl * length(vec3(alphaT * tv, alphaB * bv, nv));
    float ggxL = nv * length(vec3(alphaT * tl, alphaB * bl, nl));
    // This is G / (4 nl nv), which can exceed one at grazing angles.
    float sum = ggxV + ggxL;
    return sum > 0.0 ? 0.5 / sum : 0.0;
}

// "Charlie" sheen distribution of Estevez and Kulla, for a perceptual sheen roughness.
float distributionCharlie(float sheenRoughness, float nh)
{
    float alpha   = max(sheenRoughness * sheenRoughness, 1e-6);
    float inverse = 1.0 / alpha;
    float sin2h   = max(1.0 - nh * nh, 0.0);
    return (2.0 + inverse) * pow(sin2h, inverse * 0.5) / (2.0 * Pi);
}

float sheenLambdaHelper(float x, float alpha)
{
    float t = (1.0 - alpha) * (1.0 - alpha);
    float a = mix(21.5473, 25.3245, t);
    float b = mix(3.82987, 3.32435, t);
    float c = mix(0.19823, 0.16801, t);
    float d = mix(-1.97760, -1.27393, t);
    float e = mix(-4.32054, -4.85967, t);
    return a / (1.0 + b * pow(x, c)) + d * x + e;
}

float sheenLambda(float cosTheta, float alpha)
{
    if (abs(cosTheta) < 0.5)
        return exp(sheenLambdaHelper(cosTheta, alpha));
    return exp(2.0 * sheenLambdaHelper(0.5, alpha) - sheenLambdaHelper(1.0 - cosTheta, alpha));
}

// Sheen visibility of Estevez and Kulla, the masking term divided by `4 nl nv`.
float visibilitySheen(float nl, float nv, float sheenRoughness)
{
    float alpha = max(sheenRoughness * sheenRoughness, 1e-6);
    return clamp(1.0 / ((1.0 + sheenLambda(nv, alpha) + sheenLambda(nl, alpha)) * (4.0 * nv * nl)), 0.0, 1.0);
}
