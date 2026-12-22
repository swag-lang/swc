// Image-based lighting from a Prism.Environment, after the Khronos glTF Sample Viewer
// (source/shaders/ibl.glsl and pbr.frag). Insert after the #version line and the Prism prelude
// of a GLSL 4.50 stage that declares, as values or macros, the fields of a
// Prism.EnvironmentRecord that Prism.EnvironmentBaker.record returns: `environmentRotation`,
// `environmentParams`, `environmentMaps` and `environmentSamplers`. The maps are read through
// the bindless tables at those entries. A stage that defines PRISM_IBL_REFLECTANCE_ONLY gets only
// the reflectance and the spherical-harmonic basis, and declares nothing.

// Fdez-Aguera multiple scattering with a shared table sample.
vec3 iblGgxReflectance(float nv, float perceptualRoughness, vec2 fab, vec3 f0, float specularWeight)
{
    // brdf.frag already integrates Schlick's (1 - V.H)^5 at this view
    // angle and roughness. Feeding another grazing Fresnel into the scale
    // term amplifies both the reflection and the loss of diffuse light.
    vec3 fssEss = specularWeight * (f0 * fab.x + fab.y);

    // Energy lost to single scattering, returned by multiple scattering.
    float ems    = 1.0 - (fab.x + fab.y);
    vec3  fAvg   = specularWeight * (f0 + (1.0 - f0) / 21.0);
    vec3  fmsEms = ems * fssEss * fAvg / (1.0 - fAvg * ems);
    return fssEss + fmsEms;
}

// Returns real spherical harmonic `index`, in band order, at unit direction `d`.
float iblShBasis(int index, vec3 d)
{
    if (index == 0)
        return 0.282095;
    if (index == 1)
        return 0.488603 * d.y;
    if (index == 2)
        return 0.488603 * d.z;
    if (index == 3)
        return 0.488603 * d.x;
    if (index == 4)
        return 1.092548 * d.x * d.y;
    if (index == 5)
        return 1.092548 * d.y * d.z;
    if (index == 6)
        return 0.315392 * (3.0 * d.z * d.z - 1.0);
    if (index == 7)
        return 1.092548 * d.x * d.z;
    return 0.546274 * (d.x * d.x - d.y * d.y);
}

#ifndef PRISM_IBL_REFLECTANCE_ONLY
#define environmentSpecularMap   prismTextureCube(none, environmentMaps.x, environmentSamplers.x)   // GGX-prefiltered radiance, roughness growing with the level.
#define environmentIrradianceMap prismTexture2D(none, environmentMaps.y, environmentSamplers.y)     // Nine spherical-harmonic coefficients in one row.
#define environmentBrdfTable     prismTexture2D(none, environmentMaps.z, environmentSamplers.y)     // Split-sum scale and bias of F0 in red and green, sheen albedo in alpha.
#define environmentSheenMap      prismTextureCube(none, environmentMaps.w, environmentSamplers.x)   // Charlie-prefiltered radiance, sheen roughness growing with the level.

// Only scene lights contribute when the environment has zero intensity.
#ifdef PRISM_PUNCTUAL_ONLY
#define iblIntensity 0.0
#else
#define iblIntensity environmentParams.x
#endif

vec3 iblEnvironmentDirection(vec3 direction)
{
    return (environmentRotation * vec4(direction, 0.0)).xyz;
}

// Returns the radiance a white Lambertian surface of normal `n` reflects: the glTF Sample
// Viewer's `getDiffuseLight`.
vec3 iblDiffuseLight(vec3 n)
{
    if (iblIntensity == 0.0)
        return vec3(0.0);
    vec3 d      = iblEnvironmentDirection(n);
    vec3 result = vec3(0.0);
    for (int i = 0; i < 9; ++i)
        result += texelFetch(environmentIrradianceMap, ivec2(i, 0), 0).rgb * iblShBasis(i, d);
    return max(result, vec3(0.0)) * iblIntensity;
}

// Returns the prefiltered environment along `direction`, for a perceptual roughness.
vec3 iblSpecularDirection(vec3 direction, float perceptualRoughness)
{
    if (iblIntensity == 0.0)
        return vec3(0.0);
    float lod = perceptualRoughness * (environmentParams.y - 1.0);
    return textureLod(environmentSpecularMap, iblEnvironmentDirection(normalize(direction)), lod).rgb * iblIntensity;
}

// Returns the prefiltered radiance reflected around normal `n` toward `v`.
vec3 iblSpecularLight(vec3 n, vec3 v, float perceptualRoughness)
{
    return iblSpecularDirection(reflect(-v, n), perceptualRoughness);
}

// The prefiltered cube assumes a view along the normal. On rough metals the
// dominant GGX direction moves from the mirror ray towards the normal as the
// lobe widens (Frostbite). Blend by metalness to keep the dielectric Fresnel
// reflection, including clear coat, on its original ray.
vec3 iblReflectionDirection(vec3 n, vec3 v, float perceptualRoughness, float metallic)
{
    vec3 mirror = reflect(-v, n);
    // A mapped normal can face away from the view. Opposite directions
    // would cancel halfway through the blend.
    if (metallic == 0.0 || dot(n, v) < 0.0)
        return mirror;

    float alpha      = perceptualRoughness * perceptualRoughness;
    float smoothness = max(1.0 - alpha, 0.0);
    float weight     = smoothness * (sqrt(smoothness) + alpha);
    return normalize(mix(mirror, n, metallic * (1.0 - weight)));
}

// Returns the directional albedo of a white sheen lobe seen at cosine `nv`: the share of light
// the lobe reflects, and the share the layers under it lose (the glTF Sample Viewer's
// `albedoSheenScalingLUT`).
float iblSheenAlbedo(float nv, float sheenRoughness)
{
    return textureLod(environmentBrdfTable, clamp(vec2(nv, sheenRoughness), 0.0, 1.0), 0.0).a;
}

// Returns the prefiltered radiance a white sheen layer reflects around `n` toward `v`: the glTF
// Sample Viewer's `getIBLRadianceCharlie` without the sheen color. The prefiltered light is
// scaled by the directional albedo of the same lobe the punctual lights evaluate, Charlie with the
// visibility of Estevez and Kulla, and the layers under the sheen lose that albedo: under a
// uniform environment the sheen and the layers under it reflect exactly what one layer would.
// The Sample Viewer scales by the albedo of a Charlie lobe with Ashikhmin's visibility instead,
// which differs from the share it removes by a quarter of the light at grazing angles.
vec3 iblSheenLight(vec3 n, vec3 v, float sheenRoughness, float albedo)
{
    if (iblIntensity == 0.0)
        return vec3(0.0);
    float lod        = sheenRoughness * (environmentParams.z - 1.0);
    vec3  reflection = normalize(reflect(-v, n));
    return textureLod(environmentSheenMap, iblEnvironmentDirection(reflection), lod).rgb * iblIntensity * albedo;
}

vec3 iblSheenLight(vec3 n, vec3 v, float sheenRoughness)
{
    float nv = clamp(dot(n, v), 0.0, 1.0);
    return iblSheenLight(n, v, sheenRoughness, iblSheenAlbedo(nv, sheenRoughness));
}

// The split-sum scale and bias depend only on the view and roughness.
vec2 iblGgxAlbedo(float nv, float roughness)
{
    return textureLod(environmentBrdfTable, clamp(vec2(nv, roughness), 0.0, 1.0), 0.0).rg;
}

// Returns the split-sum reflectance of the GGX lobe with multiple-scattering energy compensation.
vec3 iblGgxFresnel(vec3 n, vec3 v, float perceptualRoughness, vec3 f0, float specularWeight)
{
    float nv = clamp(dot(n, v), 0.0, 1.0);
    return iblGgxReflectance(nv, perceptualRoughness, iblGgxAlbedo(nv, perceptualRoughness), f0, specularWeight);
}

// Returns the image-based lighting of a metallic-roughness surface, before occlusion, as the
// glTF Sample Viewer composes it: the dielectric blends diffuse and specular by its Fresnel term,
// the metal tints the specular by its base color, and metalness mixes the two.
vec3 iblMetallicRoughness(vec3 n, vec3 v, vec3 baseColor, float metallic, float perceptualRoughness, vec3 f0Dielectric, float specularWeight)
{
    float nv = clamp(dot(n, v), 0.0, 1.0);
    vec2 fab = iblGgxAlbedo(nv, perceptualRoughness);
    vec3 diffuse    = iblDiffuseLight(n) * baseColor;
    vec3 direction  = iblReflectionDirection(n, v, perceptualRoughness, metallic);
    vec3 specular   = iblSpecularDirection(direction, perceptualRoughness);
    vec3 metal      = iblGgxReflectance(nv, perceptualRoughness, fab, baseColor, 1.0) * specular;
    vec3 dielectric = mix(diffuse, specular, iblGgxReflectance(nv, perceptualRoughness, fab, f0Dielectric, specularWeight));
    return mix(dielectric, metal, metallic);
}
#endif
