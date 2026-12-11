// Punctual lights and their shadows from a Prism.LightGrid, after the Khronos glTF Sample Viewer
// (source/shaders/punctual.glsl). Inserted after the prelude of a stage that defines
// PRISM_LIGHTS; Prism.LightGrid.bind supplies the data.
//
// Nothing here depends on the pass: the forward pass, the transparent pass and a compute resolve
// of a visibility buffer give each function the world position and the pixel, and light the
// surface with what they read:
//
//     LightList lights = lightList(position, pixel);
//     for (uint i = 0u; i < lightListCount(lights); i++)
//     {
//         PunctualLight light   = lightListLight(lights, i);
//         vec3          toLight = lightPointToLight(light, position);
//         vec3          arrives = lightIntensity(light, toLight) * lightShadow(light, position, normal, lights.viewDepth);
//     }
//
// The light data is one storage buffer of texels of four 32-bit words, read through lightTexel:
// a header, the lights, the shadow views, the cluster ranges and the light index list. Its index
// in the buffer table is the first push constant. GLSL 4.50 indexes the bindless buffer table,
// set PRISM_BINDLESS_SET, binding 2; OpenGL binds the buffer to the block LightData through the
// descriptor slot of the pipeline. The shadow atlas is a depth texture read through a comparison
// sampler. A GLSL 4.50 shader with push constants of its own defines PRISM_LIGHT_DATA_INDEX as the
// field of its block that holds the index, before this file, which then declares no block.

#ifdef PRISM_LIGHTS

#if __VERSION__ >= 450
#ifndef PRISM_BINDLESS_SET
#define PRISM_BINDLESS_SET 3
#endif
#ifndef PRISM_LIGHT_DATA_INDEX
layout(push_constant) uniform PrismPushConstants
{
    uint lightDataIndex;
} prismPush;
#define PRISM_LIGHT_DATA_INDEX prismPush.lightDataIndex
#endif

layout(std430, set = PRISM_BINDLESS_SET, binding = 2) readonly buffer LightData
{
    uvec4 texels[];
} prismBuffers[];

uvec4 lightTexel(uint index)
{
    return prismBuffers[PRISM_LIGHT_DATA_INDEX].texels[index];
}
#else
layout(std140) uniform PrismPushConstants
{
    uint lightDataIndex;
    uint lightUnused0;
    uint lightUnused1;
    uint lightUnused2;
};

layout(std430) readonly buffer LightData
{
    uvec4 lightTexels[];
};

uvec4 lightTexel(uint index)
{
    return lightTexels[index];
}
#endif

SAMPLER(0, 8) uniform sampler2DShadow lightShadowAtlas;

const uint LightDirectional = 0u;
const uint LightPoint       = 1u;
const uint LightSpot        = 2u;
const uint LightNoShadow    = 0xFFFFFFFFu;

// The header: the first thirteen texels.
vec4  lightViewDepthRow()  { return uintBitsToFloat(lightTexel(0u)); }   // dot(vec4(p, 1), row) is the depth of p in front of the camera.
vec4  lightClusterScale()  { return uintBitsToFloat(lightTexel(1u)); }   // Tiles per pixel in X and Y, then the scale and bias of the slice of a log depth.
uvec4 lightClusterCounts() { return lightTexel(2u); }                    // Tiles across, tiles down, slices, directional lights.
uvec4 lightSections()      { return lightTexel(3u); }                    // First texel of the lights, the shadow views, the clusters, the light indices.
uvec4 lightDirectional(uint slot) { return lightTexel(4u + slot); }      // Light index, first shadow view, cascade count.
vec4  lightShadowParams()  { return uintBitsToFloat(lightTexel(12u)); }  // One over the atlas size, the atlas size, the filter radius in texels.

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
    uint  directionalSlot;  // Index of a directional light among the directional lights.
};

// Returns the light of index `index`.
PunctualLight lightRecord(uint index)
{
    uint  base = lightSections().x + index * 4u;
    uvec4 t0   = lightTexel(base);
    uvec4 t1   = lightTexel(base + 1u);
    uvec4 t2   = lightTexel(base + 2u);
    uvec4 t3   = lightTexel(base + 3u);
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
    return dot(vec4(worldPosition, 1.0), lightViewDepthRow());
}

// Returns the cluster of a point at `viewDepth` seen at `pixel`, in pixels from the bottom left
// corner of the viewport.
uint lightCluster(vec2 pixel, float viewDepth)
{
    vec4  scale  = lightClusterScale();
    uvec4 counts = lightClusterCounts();
    vec2  tile   = clamp(floor(pixel * scale.xy), vec2(0.0), vec2(counts.xy) - 1.0);
    float slice  = floor(log(max(viewDepth, 1e-6)) * scale.z + scale.w);
    slice = clamp(slice, 0.0, float(counts.z) - 1.0);
    return uint(tile.x) + uint(tile.y) * counts.x + uint(slice) * counts.x * counts.y;
}

// Returns entry `entry` of the light index list.
uint lightClusterLight(uint entry)
{
    uvec4 texel = lightTexel(lightSections().w + entry / 4u);
    uint  word  = entry & 3u;
    return word == 0u ? texel.x : word == 1u ? texel.y : word == 2u ? texel.z : texel.w;
}

// The lights reaching one point: the directional lights, then the lights of its cluster.
struct LightList
{
    uint  directional;      // Directional lights, listed first.
    uint  first;            // First entry of the cluster in the light index list.
    uint  count;            // Entries of the cluster.
    float viewDepth;        // Depth of the point in front of the camera, which selects cascades.
};

// Returns the lights that may reach `worldPosition`, seen at `pixel`.
LightList lightList(vec3 worldPosition, vec2 pixel)
{
    LightList list;
    list.viewDepth   = lightViewDepth(worldPosition);
    list.directional = lightClusterCounts().w;
    uint  cluster = lightCluster(pixel, list.viewDepth);
    uvec4 texel   = lightTexel(lightSections().z + cluster / 2u);
    uvec2 range   = (cluster & 1u) == 0u ? texel.xy : texel.zw;
    list.first = range.x;
    list.count = range.y;
    return list;
}

// Returns the number of lights of `list`.
uint lightListCount(LightList list)
{
    return list.directional + list.count;
}

// Returns light `i` of `list`.
PunctualLight lightListLight(LightList list, uint i)
{
    if (i < list.directional)
        return lightRecord(lightDirectional(i).x);
    return lightRecord(lightClusterLight(list.first + i - list.directional));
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
    uint base   = lightSections().y + view * 6u;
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

    vec4  shadow = lightShadowParams();
    vec2  texel  = vec2(shadow.x);
    vec2  low    = rect.xy + texel * 0.5;
    vec2  high   = rect.zw - texel * 0.5;
    float result = 0.0;
    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            vec2 uv = clamp(p.xy + vec2(x, y) * texel * shadow.z, low, high);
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
        vec4 splits = uintBitsToFloat(lightTexel(8u + light.directionalSlot));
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

#endif
