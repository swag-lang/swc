// The ray tracing scene of Prism.RayTracingScene, traced with ray queries: hits, their surface
// and its simplified material, and the direct light reaching a point. It follows the device
// prelude of a stage compiled with rayQuery, which defines PRISM_RAY_QUERY.
//
// The top level holds one instance per primitive placed by an instance of the render world. The
// custom index of an instance names its record in the instance table, two texels:
//
//     0   vertex buffer, index buffer (buffer descriptors), material record, flags
//     1   unused
//
// Vertices are the forward pass's: position, normal, first texture coordinates and tangent, 12
// floats. Indices are 32-bit, three per triangle. A material record of the material table is four
// texels:
//
//     0   base color factor, linear
//     1   emissive color times strength, alpha cutoff
//     2   metallic, roughness, emissive sampler (descriptor), unused
//     3   base color texture, base color sampler, emissive texture (descriptors), flags
//
// The flags are RtMaterialMasked, RtMaterialBlend, RtMaterialDoubleSided and RtMaterialUnlit.
// Lights are the records of a Prism.LightGrid: its header gives the first texel of the lights,
// each six texels (lights.glsl). A sized light is traced as a point at its center: a sphere or a
// tube as a point light, a rectangle or a disk as a point that emits along its normal in
// proportion to its area. That is the far field of the shape, which a diffuse bounce tolerates.

#ifndef PRISM_RAYTRACING_GLSL
#define PRISM_RAYTRACING_GLSL

const uint RtMaterialMasked      = 1u;
const uint RtMaterialBlend       = 2u;
const uint RtMaterialDoubleSided = 4u;
const uint RtMaterialUnlit       = 8u;

const uint RtLightDirectional = 0u;
const uint RtLightPoint       = 1u;
const uint RtLightSpot        = 2u;
const uint RtLightTube        = 3u;
const uint RtLightRect        = 4u;
const uint RtLightDisk        = 5u;
const uint RtLightTexels      = 6u;

PRISM_BUFFER(RtTexels) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(rtTexelBuffers);
PRISM_BUFFER(RtWords) { uint words[]; } PRISM_BUFFER_INSTANCE(rtWordBuffers);
PRISM_ACCELERATION_STRUCTURES(rtStructures);

// What a ray tracing pass knows of the scene.
struct RtScene
{
    uint  structure;          // Top level acceleration structure, dynamically uniform.
    uint  instances;          // Instance table.
    uint  materials;          // Material table.
    uint  lights;             // Light data of a light grid, zero for none.
    uint  lightCount;         // Lights of the light data.
    uint  environment;        // Prefiltered radiance cube of the environment, zero for none.
    uint  environmentSampler; // Its sampler.
    float environmentIntensity;
    float environmentLod;     // Level of the cube a miss reads.
    float textureLod;         // Level of the material textures a hit reads.
    float environmentDiffuseLod; // Level of the cube that stands for the diffuse light of the environment.
    mat3  environmentRotation;
};

// A surface found by a ray.
struct RtSurface
{
    vec3  position;
    vec3  normal;          // Shading normal, facing the ray.
    vec3  baseColor;
    vec3  emissive;        // Emitted radiance.
    float metallic;
    float roughness;
    float distance;        // Along the ray.
    bool  backface;        // Whether the ray hit the back of a one-sided surface.
    uint  flags;
};

uvec4 rtTexel(uint table, uint index)
{
    return prismBuffer(rtTexelBuffers, table).texels[index];
}

uint rtWord(uint table, uint index)
{
    return prismBuffer(rtWordBuffers, table).words[index];
}

// Returns the texture coordinates of the hit of `triangle` of the primitive of instance record
// `record` at `barycentrics`, and its three vertex indices.
vec2 rtTexCoord(uvec4 record, uint triangle, vec2 barycentrics, out uvec3 vertices)
{
    vertices = uvec3(rtWord(record.y, triangle * 3u), rtWord(record.y, triangle * 3u + 1u), rtWord(record.y, triangle * 3u + 2u));
    vec3 weights = vec3(1.0 - barycentrics.x - barycentrics.y, barycentrics);
    vec2 result  = vec2(0.0);
    for (int i = 0; i < 3; i++)
    {
        uint base = vertices[i] * 12u + 6u;
        result += uintBitsToFloat(uvec2(rtWord(record.x, base), rtWord(record.x, base + 1u))) * weights[i];
    }

    return result;
}

// Returns the alpha of material `material` at `uv`, its base color alpha.
float rtAlpha(RtScene scene, uint material, vec2 uv)
{
    uint  base  = material * 4u;
    float alpha = uintBitsToFloat(rtTexel(scene.materials, base).w);
    uvec4 maps  = rtTexel(scene.materials, base + 3u);
    if (maps.x != 0u)
        alpha *= textureLod(prismTexture2D(rtMap, maps.x, maps.y), uv, scene.textureLod).a;
    return alpha;
}

// Reports whether a candidate triangle of the ray query blocks rays: an opaque one does, a
// masked one where its alpha reaches the cutoff, a blended one never.
bool rtCandidateBlocks(RtScene scene, rayQueryEXT query)
{
    uint  custom = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, false));
    uvec4 record = rtTexel(scene.instances, custom * 2u);
    uint  flags  = rtTexel(scene.materials, record.z * 4u + 3u).w;
    if ((flags & RtMaterialBlend) != 0u)
        return false;

    uvec3 vertices;
    vec2  uv     = rtTexCoord(record, uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, false)),
                              rayQueryGetIntersectionBarycentricsEXT(query, false), vertices);
    float cutoff = uintBitsToFloat(rtTexel(scene.materials, record.z * 4u + 1u).w);
    return rtAlpha(scene, record.z, uv) >= cutoff;
}

// Reports whether something blocks a ray from `origin` along the unit `direction` before `tMax`.
bool rtOccluded(RtScene scene, vec3 origin, vec3 direction, float tMax)
{
    rayQueryEXT query;
    rayQueryInitializeEXT(query, rtStructures[scene.structure],
                          gl_RayFlagsTerminateOnFirstHitEXT, 0xFFu, origin, 0.0, direction, tMax);
    while (rayQueryProceedEXT(query))
    {
        if (rtCandidateBlocks(scene, query))
            rayQueryConfirmIntersectionEXT(query);
    }

    return rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionNoneEXT;
}

// Finds the nearest surface a ray from `origin` along the unit `direction` hits between `tMin`
// and `tMax`, and fills `surface` with it; returns false when it hits none.
bool rtTraceSurface(RtScene scene, vec3 origin, vec3 direction, float tMin, float tMax, out RtSurface surface)
{
    rayQueryEXT query;
    rayQueryInitializeEXT(query, rtStructures[scene.structure], gl_RayFlagsNoneEXT, 0xFFu, origin, tMin, direction, tMax);
    while (rayQueryProceedEXT(query))
    {
        if (rtCandidateBlocks(scene, query))
            rayQueryConfirmIntersectionEXT(query);
    }

    if (rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionTriangleEXT)
        return false;

    uint  custom   = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, true));
    uint  triangle = uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, true));
    vec2  bary     = rayQueryGetIntersectionBarycentricsEXT(query, true);
    bool  front    = rayQueryGetIntersectionFrontFaceEXT(query, true);
    mat3  toObject = mat3(rayQueryGetIntersectionWorldToObjectEXT(query, true));
    uvec4 record   = rtTexel(scene.instances, custom * 2u);

    uvec3 vertices;
    vec2  uv      = rtTexCoord(record, triangle, bary, vertices);
    vec3  weights = vec3(1.0 - bary.x - bary.y, bary);
    vec3  normal  = vec3(0.0);
    for (int i = 0; i < 3; i++)
    {
        uint base = vertices[i] * 12u + 3u;
        normal += uintBitsToFloat(uvec3(rtWord(record.x, base), rtWord(record.x, base + 1u), rtWord(record.x, base + 2u))) * weights[i];
    }

    // Normals transform by the inverse transpose: a row vector times the world to object matrix.
    normal = normalize(normal * toObject);
    if (dot(normal, direction) > 0.0)
        normal = -normal;

    uint  base    = record.z * 4u;
    vec4  factor  = uintBitsToFloat(rtTexel(scene.materials, base));
    vec4  glow    = uintBitsToFloat(rtTexel(scene.materials, base + 1u));
    uvec4 shading = rtTexel(scene.materials, base + 2u);
    uvec4 maps    = rtTexel(scene.materials, base + 3u);
    vec3  color   = factor.rgb;
    if (maps.x != 0u)
        color *= textureLod(prismTexture2D(rtMap, maps.x, maps.y), uv, scene.textureLod).rgb;
    vec3 emissive = glow.rgb;
    if (maps.z != 0u)
        emissive *= textureLod(prismTexture2D(rtMap, maps.z, shading.z), uv, scene.textureLod).rgb;

    surface.distance  = rayQueryGetIntersectionTEXT(query, true);
    surface.position  = origin + direction * surface.distance;
    surface.normal    = normal;
    surface.baseColor = color;
    surface.emissive  = emissive;
    surface.metallic  = uintBitsToFloat(shading.x);
    surface.roughness = uintBitsToFloat(shading.y);
    surface.flags     = maps.w;
    surface.backface  = !front && (maps.w & RtMaterialDoubleSided) == 0u;
    return true;
}

// Returns the radiance of the environment along `direction`.
vec3 rtEnvironment(RtScene scene, vec3 direction)
{
    if (scene.environment == 0u)
        return vec3(0.0);
    vec3 d = scene.environmentRotation * direction;
    return textureLod(prismTextureCube(rtEnvironmentMap, scene.environment, scene.environmentSampler), d, scene.environmentLod).rgb * scene.environmentIntensity;
}

// Returns an estimate of the irradiance the environment gives a surface of normal `normal`: pi
// times the radiance of its blurriest level around the normal.
vec3 rtEnvironmentDiffuse(RtScene scene, vec3 normal)
{
    if (scene.environment == 0u)
        return vec3(0.0);
    vec3 d = scene.environmentRotation * normal;
    return textureLod(prismTextureCube(rtEnvironmentMap, scene.environment, scene.environmentSampler), d, scene.environmentDiffuseLod).rgb * (scene.environmentIntensity * 3.14159265358979);
}

// Returns the irradiance the lights of `scene` give a surface at `position` of normal `normal`,
// each light's shadow traced.
vec3 rtDirectIrradiance(RtScene scene, vec3 position, vec3 normal)
{
    if (scene.lights == 0u)
        return vec3(0.0);

    // Shadow rays start off the surface by a distance that grows with its distance from the
    // origin, so that their precision does not make them hit the surface they leave.
    vec3  origin = position + normal * (1e-3 + 1e-4 * length(position));
    uint  first  = rtTexel(scene.lights, 3u).x;
    vec3  result = vec3(0.0);
    for (uint i = 0u; i < scene.lightCount; i++)
    {
        uint  base      = first + i * RtLightTexels;
        uvec4 t0        = rtTexel(scene.lights, base);
        uvec4 t1        = rtTexel(scene.lights, base + 1u);
        vec3  intensity = uintBitsToFloat(rtTexel(scene.lights, base + 2u).xyz);
        vec2  spot      = uintBitsToFloat(rtTexel(scene.lights, base + 3u).xy);
        vec4  axisX     = uintBitsToFloat(rtTexel(scene.lights, base + 4u));
        vec4  axisY     = uintBitsToFloat(rtTexel(scene.lights, base + 5u));
        vec3  lightDir  = uintBitsToFloat(t1.xyz);
        uint  kind      = t1.w & 0xFFu;
        bool  twoSided  = (t1.w & 0x100u) != 0u;

        vec3  toLight;
        float reach;
        vec3  arriving = intensity;
        if (kind == RtLightDirectional)
        {
            toLight = -lightDir;
            reach   = 1e6;
        }
        else
        {
            vec3  delta    = uintBitsToFloat(t0.xyz) - position;
            float distance = length(delta);
            float range    = uintBitsToFloat(t0.w);
            toLight = delta / max(distance, 1e-6);
            reach   = distance;

            // KHR_lights_punctual: the inverse square law windowed to zero at the range.
            float window      = range <= 0.0 ? 1.0 : clamp(1.0 - pow(distance / range, 4.0), 0.0, 1.0);
            float attenuation = window / max(distance * distance, 1e-8);
            if (kind == RtLightSpot)
            {
                float cone = clamp(dot(lightDir, -toLight) * spot.x + spot.y, 0.0, 1.0);
                attenuation *= cone * cone;
            }
            else if (kind == RtLightRect || kind == RtLightDisk)
            {
                // The luminance of the shape times its area, seen from the side it faces.
                float facing = dot(lightDir, -toLight);
                float area   = kind == RtLightRect ? 4.0 * axisX.w * axisY.w : 3.14159265358979 * axisX.w * axisX.w;
                attenuation *= area * (twoSided ? abs(facing) : max(facing, 0.0));
            }

            arriving *= attenuation;
        }

        float cosine = dot(normal, toLight);
        if (cosine <= 0.0 || all(equal(arriving, vec3(0.0))))
            continue;
        if (rtOccluded(scene, origin, toLight, reach))
            continue;
        result += arriving * cosine;
    }

    return result;
}

// Returns the radiance a surface sends back along a ray, from its emission and from the
// irradiance `irradiance` arriving at it: the material is reduced to a diffuse surface of its base
// color, metals included, darkened as they get smoother, which is what a diffuse bounce sees.
vec3 rtOutgoingRadiance(RtSurface surface, vec3 irradiance)
{
    if ((surface.flags & RtMaterialUnlit) != 0u)
        return surface.baseColor;
    vec3 albedo = surface.baseColor * mix(1.0, surface.roughness, surface.metallic);
    return surface.emissive + albedo * irradiance / 3.14159265358979;
}

#endif
