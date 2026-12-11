// Punctual lights and their shadows from a Prism.LightGrid, after the Khronos glTF Sample Viewer
// (source/shaders/punctual.glsl, brdf.glsl and pbr.frag). Insert after the #version line of a
// GLSL 3.30 or later stage, list the `Lights` block and the two samplers in the pipeline, and
// bind them with Prism.LightGrid.bind.
//
// Nothing here depends on the pass: the forward pass, the transparent pass and a compute resolve
// of a visibility buffer give each function the world position, the pixel and the surface.
//
// The light data is a flat array of texels of four 32-bit words, read through lightTexel. OpenGL
// 3.3 binds it as a buffer texture; a stage that defines PRISM_STORAGE_BUFFERS reads a storage
// buffer instead. PRISM_LAYOUT(set, binding) and PRISM_SAMPLER_LAYOUT(set, binding) give the
// blocks and the samplers explicit bindings on backends that need them.

#ifndef PRISM_LAYOUT
#define PRISM_LAYOUT(set, binding)
#endif
#ifndef PRISM_SAMPLER_LAYOUT
#define PRISM_SAMPLER_LAYOUT(set, binding)
#endif

layout(std140 PRISM_LAYOUT(2, 0)) uniform Lights
{
    vec4  lightViewDepthRow;        // dot(vec4(p, 1), lightViewDepthRow) is the depth of p in front of the camera.
    vec4  lightClusterScale;        // Tiles per pixel in X and Y, then the scale and bias of the slice of a log depth.
    uvec4 lightClusterCounts;       // Tiles across, tiles down, slices, directional lights.
    uvec4 lightSections;            // First texel of the shadow views, the clusters, the light indices; light count.
    uvec4 lightDirectional[4];      // Light index, first shadow view, cascade count of each directional light.
    vec4  lightCascadeSplits[4];    // Far view depth of each cascade of each directional light.
    vec4  lightShadowParams;        // One over the atlas size, the atlas size, the filter radius in texels.
};

#ifdef PRISM_STORAGE_BUFFERS
layout(std430 PRISM_LAYOUT(2, 1)) readonly buffer LightData
{
    uvec4 lightTexels[];
};

uvec4 lightTexel(uint index)
{
    return lightTexels[index];
}
#else
uniform usamplerBuffer lightData;

uvec4 lightTexel(uint index)
{
    return texelFetch(lightData, int(index));
}
#endif

PRISM_SAMPLER_LAYOUT(2, 2) uniform sampler2DShadow lightShadowAtlas;

const uint  LightDirectional = 0u;
const uint  LightPoint       = 1u;
const uint  LightSpot        = 2u;
const uint  LightNoShadow    = 0xFFFFFFFFu;
const float LightPi          = 3.14159265;

// One punctual light: four texels of the light data.
struct PunctualLight
{
    vec3  position;         // Origin of a point or spot light.
    float range;            // Distance where the light ends, zero for none.
    vec3  direction;        // Unit direction the light travels.
    uint  kind;             // LightDirectional, LightPoint or LightSpot.
    vec3  intensity;        // Color times intensity, in lux or candela.
    uint  shadowView;       // First shadow view, LightNoShadow without a shadow.
    float spotScale;        // The spot falloff is clamp(cos * spotScale + spotOffset, 0, 1) squared.
    float spotOffset;
    uint  shadowViewCount;  // Shadow views: one for a spot, six for a point, the cascades of a directional light.
    uint  directionalSlot;  // Index of a directional light in lightDirectional.
};

// Returns the light of index `index`.
PunctualLight lightRecord(uint index)
{
    uvec4 t0 = lightTexel(index * 4u);
    uvec4 t1 = lightTexel(index * 4u + 1u);
    uvec4 t2 = lightTexel(index * 4u + 2u);
    uvec4 t3 = lightTexel(index * 4u + 3u);
    PunctualLight light;
    light.position        = uintBitsToFloat(t0.xyz);
    light.range           = uintBitsToFloat(t0.w);
    light.direction       = uintBitsToFloat(t1.xyz);
    light.kind            = t1.w;
    light.intensity       = uintBitsToFloat(t2.xyz);
    light.shadowView      = t2.w;
    light.spotScale       = uintBitsToFloat(t3.x);
    light.spotOffset      = uintBitsToFloat(t3.y);
    light.shadowViewCount = t3.z;
    light.directionalSlot = t3.w;
    return light;
}

// Returns the depth of `worldPosition` in front of the camera of the grid.
float lightViewDepth(vec3 worldPosition)
{
    return dot(vec4(worldPosition, 1.0), lightViewDepthRow);
}

// Returns the cluster of a point at `viewDepth` seen at `pixel`, in pixels from the bottom left
// corner of the viewport.
uint lightCluster(vec2 pixel, float viewDepth)
{
    vec2  tile  = clamp(floor(pixel * lightClusterScale.xy), vec2(0.0), vec2(lightClusterCounts.xy) - 1.0);
    float slice = floor(log(max(viewDepth, 1e-6)) * lightClusterScale.z + lightClusterScale.w);
    slice = clamp(slice, 0.0, float(lightClusterCounts.z) - 1.0);
    return uint(tile.x) + uint(tile.y) * lightClusterCounts.x + uint(slice) * lightClusterCounts.x * lightClusterCounts.y;
}

// Returns the first entry and the number of entries of `cluster` in the light index list.
uvec2 lightClusterRange(uint cluster)
{
    uvec4 texel = lightTexel(lightSections.y + cluster / 2u);
    return (cluster & 1u) == 0u ? texel.xy : texel.zw;
}

// Returns entry `entry` of the light index list.
uint lightClusterLight(uint entry)
{
    uvec4 texel = lightTexel(lightSections.z + entry / 4u);
    uint  word  = entry & 3u;
    return word == 0u ? texel.x : word == 1u ? texel.y : word == 2u ? texel.z : texel.w;
}

// KHR_lights_punctual: the inverse square law, windowed smoothly to zero at the range.
float lightRangeAttenuation(float range, float distance)
{
    float d2 = max(distance * distance, 1e-8);
    if (range <= 0.0)
        return 1.0 / d2;
    return clamp(1.0 - pow(distance / range, 4.0), 0.0, 1.0) / d2;
}

// Returns the illuminance of `light` at the point `pointToLight` away from it.
vec3 lightIntensity(PunctualLight light, vec3 pointToLight)
{
    if (light.kind == LightDirectional)
        return light.intensity;
    float attenuation = lightRangeAttenuation(light.range, length(pointToLight));
    if (light.kind == LightSpot)
    {
        float cone = clamp(dot(light.direction, normalize(-pointToLight)) * light.spotScale + light.spotOffset, 0.0, 1.0);
        attenuation *= cone * cone;
    }
    return attenuation * light.intensity;
}

// Returns the vector from `worldPosition` to `light`.
vec3 lightPointToLight(PunctualLight light, vec3 worldPosition)
{
    return light.kind == LightDirectional ? -light.direction : light.position - worldPosition;
}

// Returns the fraction of shadow view `view` lit at `worldPosition`, filtered over three by three
// bilinear comparisons, or -1 when the point falls outside the view.
float lightShadowView(uint view, vec3 worldPosition, vec3 normal, float distanceToLight)
{
    uint base   = lightSections.x + view * 6u;
    mat4 toView = mat4(uintBitsToFloat(lightTexel(base)),
                       uintBitsToFloat(lightTexel(base + 1u)),
                       uintBitsToFloat(lightTexel(base + 2u)),
                       uintBitsToFloat(lightTexel(base + 3u)));
    vec4 rect   = uintBitsToFloat(lightTexel(base + 4u));
    vec4 params = uintBitsToFloat(lightTexel(base + 5u));

    // Normal offset: a texel of the view covers more surface farther from a perspective view.
    float texelSize = params.y > 0.5 ? params.x * distanceToLight : params.x;
    vec4  clip      = toView * vec4(worldPosition + normal * texelSize * params.z, 1.0);
    vec3  p         = clip.xyz / clip.w;
    if (p.x < rect.x || p.y < rect.y || p.x > rect.z || p.y > rect.w || p.z > 1.0)
        return -1.0;

    vec2  texel  = vec2(lightShadowParams.x);
    vec2  low    = rect.xy + texel * 0.5;
    vec2  high   = rect.zw - texel * 0.5;
    float result = 0.0;
    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            vec2 uv = clamp(p.xy + vec2(x, y) * texel * lightShadowParams.z, low, high);
            result += texture(lightShadowAtlas, vec3(uv, p.z));
        }
    }

    return result / 9.0;
}

// Returns the fraction of `light` that reaches `worldPosition` past the shadow casters, one
// without a shadow. `normal` is the geometric normal of the surface, and `viewDepth` the depth of
// the point in front of the camera, which selects a cascade of a directional light.
float lightShadow(PunctualLight light, vec3 worldPosition, vec3 normal, float viewDepth)
{
    if (light.shadowView == LightNoShadow)
        return 1.0;

    if (light.kind == LightDirectional)
    {
        // The first cascade whose far depth is beyond the point; none past the last one.
        vec4 splits = lightCascadeSplits[light.directionalSlot];
        for (uint cascade = 0u; cascade < light.shadowViewCount; cascade++)
        {
            if (viewDepth <= splits[cascade])
            {
                float lit = lightShadowView(light.shadowView + cascade, worldPosition, normal, 1.0);
                return lit < 0.0 ? 1.0 : lit;
            }
        }

        return 1.0;
    }

    vec3  fromLight = worldPosition - light.position;
    float distance  = length(fromLight);
    uint  view      = light.shadowView;
    if (light.kind == LightPoint)
    {
        // The cube face of the major axis, in the order +X, -X, +Y, -Y, +Z, -Z.
        vec3 a = abs(fromLight);
        if (a.x >= a.y && a.x >= a.z)
            view += fromLight.x > 0.0 ? 0u : 1u;
        else if (a.y >= a.z)
            view += fromLight.y > 0.0 ? 2u : 3u;
        else
            view += fromLight.z > 0.0 ? 4u : 5u;
    }

    float lit = lightShadowView(view, worldPosition, normal, distance);
    return lit < 0.0 ? 1.0 : lit;
}

// Returns the radiance `light` reflects toward `v` from a metallic-roughness surface, without
// shadow: the glTF Sample Viewer's punctual light term. The dielectric blends diffuse and specular
// by its Fresnel term, the metal tints the specular by its base color, metalness mixes the two.
vec3 lightMetallicRoughness(PunctualLight light, vec3 pointToLight, vec3 n, vec3 v, vec3 baseColor, float metallic, float perceptualRoughness, vec3 f0Dielectric, float specularWeight)
{
    vec3  l  = normalize(pointToLight);
    vec3  h  = normalize(l + v);
    float nl = clamp(dot(n, l), 0.0, 1.0);
    float nv = clamp(dot(n, v), 0.0, 1.0);
    float nh = clamp(dot(n, h), 0.0, 1.0);
    float vh = clamp(dot(v, h), 0.0, 1.0);
    if (nl <= 0.0)
        return vec3(0.0);

    // GGX distribution and height-correlated Smith visibility.
    float a  = perceptualRoughness * perceptualRoughness;
    float a2 = a * a;
    float f  = nh * nh * (a2 - 1.0) + 1.0;
    float d  = a2 / (LightPi * f * f);
    float gv = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    float gl = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    float vis = gv + gl > 0.0 ? 0.5 / (gv + gl) : 0.0;

    float schlick     = pow(1.0 - vh, 5.0);
    vec3  f0          = f0Dielectric * specularWeight;
    vec3  dielectricF = f0 + (vec3(specularWeight) - f0) * schlick;
    vec3  metalF      = baseColor + (vec3(1.0) - baseColor) * schlick;

    vec3 irradiance = lightIntensity(light, pointToLight) * nl;
    vec3 diffuse    = irradiance * baseColor / LightPi;
    vec3 specular   = irradiance * vec3(vis * d);
    vec3 dielectric = mix(diffuse, specular, dielectricF);
    return mix(dielectric, metalF * specular, metallic);
}

// Returns the radiance every light reaching `worldPosition` reflects toward `v`, shadows included:
// the lights of the cluster seen at `pixel`, then every directional light. `n` is the shading
// normal; the geometric normal `geometric` offsets shadow lookups.
vec3 lightsMetallicRoughness(vec3 worldPosition, vec2 pixel, vec3 n, vec3 geometric, vec3 v, vec3 baseColor, float metallic, float perceptualRoughness, vec3 f0Dielectric, float specularWeight)
{
    float viewDepth = lightViewDepth(worldPosition);
    vec3  result    = vec3(0.0);
    for (uint i = 0u; i < lightClusterCounts.w; i++)
    {
        PunctualLight light = lightRecord(lightDirectional[i].x);
        float shadow = lightShadow(light, worldPosition, geometric, viewDepth);
        if (shadow > 0.0)
            result += shadow * lightMetallicRoughness(light, -light.direction, n, v, baseColor, metallic, perceptualRoughness, f0Dielectric, specularWeight);
    }

    uvec2 range = lightClusterRange(lightCluster(pixel, viewDepth));
    for (uint entry = range.x; entry < range.x + range.y; entry++)
    {
        PunctualLight light        = lightRecord(lightClusterLight(entry));
        vec3          pointToLight = light.position - worldPosition;
        vec3          lit          = lightMetallicRoughness(light, pointToLight, n, v, baseColor, metallic, perceptualRoughness, f0Dielectric, specularWeight);
        if (lit != vec3(0.0))
            result += lit * lightShadow(light, worldPosition, geometric, viewDepth);
    }

    return result;
}
