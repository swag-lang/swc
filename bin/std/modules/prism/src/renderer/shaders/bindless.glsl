// Bindless tables of the explicit backends, for GLSL compiled to SPIR-V for Vulkan 1.3.
//
// Every Prism shader that only the explicit backends run (compute passes, screen-space and
// ray-traced lighting, denoisers) includes this header first, right after its `#version 460`
// (`#version 450` is enough without ray queries):
//
//     #version 460
//     #extension GL_GOOGLE_include_directive : require
//     #include "bindless.glsl"
//
// It declares the five tables of Prism.DescriptorKind as unsized arrays of one descriptor set,
// PRISM_BINDLESS_SET (3 by default, after the sets 0 to 2 of prelude.glsl), indexed by the
// Prism.Descriptor.index values the push constants carry. Index zero of every table is a null
// entry. Arrays of different types at one binding alias the same table: a shader reads an entry
// through the array whose type matches the texture the entry names.
//
//     binding 0  sampled images     prismTextures2D, prismTexturesCube, prismTextures3D,
//                                   prismTextures2DArray, prismUTextures2D (R32Uint)
//     binding 1  samplers           prismSamplers, prismShadowSamplers (comparison samplers)
//     binding 2  storage buffers    declared by each shader with PRISM_BUFFER_TABLE;
//                                   prismWords and prismTexels declared here
//     binding 3  storage images     prismImages2D<Format>, prismImages2DArray<Format>,
//                                   prismImages3D<Format>; the faces of a cube and the layers of
//                                   an array are layers of a 2D array image
//     binding 4  top level acceleration structures, prismAccelerationStructures, with
//                PRISM_RAY_QUERY defined before the include
//
// Storage image arrays exist for each format that supports storage, named after the format:
// Rgba8, Rgba16f, Rgba32f, Rg16f, R8, R16f, R32f, Rg32f, R11fG11fB10f, Rgb10A2, and R32ui with
// uimage types. They are declared without memory qualifiers, so shaders load and store them.
//
// Push constants are one block of at most 128 bytes, declared by each shader with
// PRISM_PUSH_CONSTANTS. Every index read from them, or from memory, may differ between
// invocations: the helpers below wrap it in nonuniformEXT.

#ifndef PRISM_BINDLESS_GLSL
#define PRISM_BINDLESS_GLSL

#if __VERSION__ < 450
#error bindless.glsl needs GLSL 4.50 or later compiled to SPIR-V
#endif

#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
#ifdef PRISM_RAY_QUERY
#if __VERSION__ < 460
#error ray queries need GLSL 4.60
#endif
#extension GL_EXT_ray_query : require
#endif

#ifndef PRISM_BINDLESS_SET
#define PRISM_BINDLESS_SET 3
#endif

#define PRISM_BINDING_TEXTURES                0
#define PRISM_BINDING_SAMPLERS                1
#define PRISM_BINDING_BUFFERS                 2
#define PRISM_BINDING_STORAGE_TEXTURES        3
#define PRISM_BINDING_ACCELERATION_STRUCTURES 4

// Layout of a storage buffer array of the buffer table:
//     PRISM_BUFFER_TABLE readonly buffer ProbeRays { vec4 rays[]; } probeRays[];
//     vec4 ray = probeRays[nonuniformEXT(push.rays)].rays[i];
#define PRISM_BUFFER_TABLE layout(std430, set = PRISM_BINDLESS_SET, binding = PRISM_BINDING_BUFFERS)

// The push constant block of the shader:
//     PRISM_PUSH_CONSTANTS { uint depth; uint target; vec4 parameters; } push;
#define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants

#define PRISM_TABLE(binding_) layout(set = PRISM_BINDLESS_SET, binding = binding_)
#define PRISM_IMAGE_TABLE(format_) layout(set = PRISM_BINDLESS_SET, binding = PRISM_BINDING_STORAGE_TEXTURES, format_)

PRISM_TABLE(PRISM_BINDING_TEXTURES) uniform texture2D      prismTextures2D[];
PRISM_TABLE(PRISM_BINDING_TEXTURES) uniform textureCube    prismTexturesCube[];
PRISM_TABLE(PRISM_BINDING_TEXTURES) uniform texture3D      prismTextures3D[];
PRISM_TABLE(PRISM_BINDING_TEXTURES) uniform texture2DArray prismTextures2DArray[];
PRISM_TABLE(PRISM_BINDING_TEXTURES) uniform utexture2D     prismUTextures2D[];

PRISM_TABLE(PRISM_BINDING_SAMPLERS) uniform sampler       prismSamplers[];
PRISM_TABLE(PRISM_BINDING_SAMPLERS) uniform samplerShadow prismShadowSamplers[];

PRISM_BUFFER_TABLE buffer PrismWords  { uint  words[];  } prismWords[];
PRISM_BUFFER_TABLE buffer PrismTexels { uvec4 texels[]; } prismTexels[];

#define PRISM_IMAGES(format_, suffix_)                                                      \
    PRISM_IMAGE_TABLE(format_) uniform image2D      prismImages2D##suffix_[];              \
    PRISM_IMAGE_TABLE(format_) uniform image2DArray prismImages2DArray##suffix_[];         \
    PRISM_IMAGE_TABLE(format_) uniform image3D      prismImages3D##suffix_[];

PRISM_IMAGES(rgba8, Rgba8)
PRISM_IMAGES(rgba16f, Rgba16f)
PRISM_IMAGES(rgba32f, Rgba32f)
PRISM_IMAGES(rg16f, Rg16f)
PRISM_IMAGES(r8, R8)
PRISM_IMAGES(r16f, R16f)
PRISM_IMAGES(r32f, R32f)
PRISM_IMAGES(rg32f, Rg32f)
PRISM_IMAGES(r11f_g11f_b10f, R11fG11fB10f)
PRISM_IMAGES(rgb10_a2, Rgb10A2)

PRISM_IMAGE_TABLE(r32ui) uniform uimage2D      prismImages2DR32ui[];
PRISM_IMAGE_TABLE(r32ui) uniform uimage2DArray prismImages2DArrayR32ui[];
PRISM_IMAGE_TABLE(r32ui) uniform uimage3D      prismImages3DR32ui[];

#ifdef PRISM_RAY_QUERY
PRISM_TABLE(PRISM_BINDING_ACCELERATION_STRUCTURES) uniform accelerationStructureEXT prismAccelerationStructures[];
#endif

// Samples a 2D texture at level `lod`; the explicit level works in every stage.
vec4 prismSampleLod(uint textureIndex, uint samplerIndex, vec2 uv, float lod)
{
    return textureLod(sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]), uv, lod);
}

// Samples a cube texture in `direction` at level `lod`.
vec4 prismSampleCube(uint textureIndex, uint samplerIndex, vec3 direction, float lod)
{
    return textureLod(samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]), direction, lod);
}

// Samples a 3D texture at level `lod`.
vec4 prismSample3D(uint textureIndex, uint samplerIndex, vec3 uvw, float lod)
{
    return textureLod(sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]), uvw, lod);
}

// Samples layer `uvLayer.z` of a 2D array at level `lod`.
vec4 prismSampleArray(uint textureIndex, uint samplerIndex, vec3 uvLayer, float lod)
{
    return textureLod(sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)]), uvLayer, lod);
}

// Compares `uvDepth.z` with a depth texture through a comparison sampler: one when it passes.
float prismSampleShadow(uint textureIndex, uint samplerIndex, vec3 uvDepth)
{
    return texture(sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismShadowSamplers[nonuniformEXT(samplerIndex)]), uvDepth);
}

// Reads one texel of a 2D texture, or of the color or depth image of a target, without a sampler.
vec4 prismFetch(uint textureIndex, ivec2 texel, int level)
{
    return texelFetch(prismTextures2D[nonuniformEXT(textureIndex)], texel, level);
}

// Reads one texel of an R32Uint texture.
uint prismFetchUint(uint textureIndex, ivec2 texel, int level)
{
    return texelFetch(prismUTextures2D[nonuniformEXT(textureIndex)], texel, level).r;
}

// Returns the size of level `level` of a 2D texture.
ivec2 prismTextureSize(uint textureIndex, int level)
{
    return textureSize(prismTextures2D[nonuniformEXT(textureIndex)], level);
}

// Returns the number of levels of a 2D texture.
int prismTextureLevels(uint textureIndex)
{
    return textureQueryLevels(prismTextures2D[nonuniformEXT(textureIndex)]);
}

#ifdef PRISM_RAY_QUERY

// One hit of prismTraceClosest.
struct PrismHit
{
    float distance;       // Distance along the ray, in units of the direction's length.
    uint  customIndex;    // Custom index of the instance hit, Prism.AccelerationInstance.
    uint  instance;       // Index of the instance hit in the top level.
    uint  geometry;       // Geometry of the bottom level hit.
    uint  primitive;      // Triangle of the geometry hit.
    vec2  barycentrics;   // Weights of the second and third vertices of the triangle.
    bool  frontFace;      // Whether the ray hit the front face of the triangle.
};

// Reports whether a ray from `origin` along `direction` hits an opaque triangle of top level
// `structureIndex` between `tMin` and `tMax`, for shadows and ambient occlusion: the query ends at the
// first hit and treats every triangle as opaque.
bool prismTraceAny(uint structureIndex, vec3 origin, vec3 direction, float tMin, float tMax, uint mask)
{
    rayQueryEXT query;
    rayQueryInitializeEXT(query, prismAccelerationStructures[nonuniformEXT(structureIndex)],
                          gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsOpaqueEXT, mask, origin, tMin, direction, tMax);
    rayQueryProceedEXT(query);
    return rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionNoneEXT;
}

// Finds the nearest opaque triangle of top level `structureIndex` a ray hits between `tMin` and
// `tMax`; returns false when it hits none.
bool prismTraceClosest(uint structureIndex, vec3 origin, vec3 direction, float tMin, float tMax, uint mask, out PrismHit hit)
{
    rayQueryEXT query;
    rayQueryInitializeEXT(query, prismAccelerationStructures[nonuniformEXT(structureIndex)], gl_RayFlagsOpaqueEXT, mask, origin, tMin, direction, tMax);
    while (rayQueryProceedEXT(query))
    {
    }

    if (rayQueryGetIntersectionTypeEXT(query, true) != gl_RayQueryCommittedIntersectionTriangleEXT)
    {
        return false;
    }

    hit.distance     = rayQueryGetIntersectionTEXT(query, true);
    hit.customIndex  = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(query, true));
    hit.instance     = uint(rayQueryGetIntersectionInstanceIdEXT(query, true));
    hit.geometry     = uint(rayQueryGetIntersectionGeometryIndexEXT(query, true));
    hit.primitive    = uint(rayQueryGetIntersectionPrimitiveIndexEXT(query, true));
    hit.barycentrics = rayQueryGetIntersectionBarycentricsEXT(query, true);
    hit.frontFace    = rayQueryGetIntersectionFrontFaceEXT(query, true);
    return true;
}

#endif

#endif
