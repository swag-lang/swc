// Declarations shared by the forward shaders, inserted right after the `#version` line.
//
// Nothing is bound by name. What a pass reads once, its frame record, sits in a storage buffer of
// the bindless buffer table that the pass writes as it records (Prism.FrameRecord), and its maps
// are table entries; what changes from draw to draw is named by the push constants of the draw:
// its transforms, in the frame's draw table, and its material record and maps, in the renderer's
// material table. A draw binds no descriptor set.
#define VARYING(location_) layout(location = location_)

// The constants of a forward pass, as Prism.FrameRecord packs them.
struct FrameRecord
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;     // Unit direction toward the headlight.
    vec4 lightColor;         // Radiance of the headlight, black for none.
    vec4 exposure;           // Exposure scale in X, applied before the color is stored.
    vec4 viewport;           // Scene color width and height, mean extent of the transmission source, level bias of the material maps.
    uvec4 screenTextures;    // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none (std.prism.023).
    uvec4 contactShadows;    // Contact visibility texture, directional-light slot, traced-shadow flag, then the final gather's temporal state descriptor.
    uvec4 emissiveLighting;  // Entry of the emissive radiance of each pixel, zero for none, then the grid width and height in 16 bits each.
    uvec4 indirectOcclusion; // Transparent visibility texture, sampler and near-field reach in float bits.
    uvec4 glassTextures;     // Reflection texture, roughness limit in float bits, packed origin and full grid size.
    uvec4 glassExit;         // Refraction texture, sampler, packed origin and strength.
    uvec4 transmissionDepth; // Opaque depth texture and sampler, then nearest pane depth and clip mode.
    uvec4 transparentLayers; // Alpha storage buffer and second pane depth descriptors.
    uvec4 fogVolume;         // Integrated volumetric fog texture, linear sampler, slices, far depth in float bits.
    vec4  fogView;           // Unit forward direction of the camera, then the near depth of the fog volume; zero without fog.
    mat4  unjitteredViewProjection; // World to clip of this frame, without jitter (G-buffer pass).
    mat4  previousViewProjection;   // World to clip of the previous frame, without jitter.
    mat4  environmentRotation;      // The Prism.EnvironmentRecord of the environment (ibl.glsl).
    vec4  environmentParams;
    uvec4 environmentMaps;
    uvec4 environmentSamplers;
    uvec4 transmissionSource;       // Transmission texture and sampler, then the linear backdrop RGB in UNORM16.
    uvec4 previousTransforms;       // Previous model transform of each instance slot, for the G-buffer pass.
    vec4 fogProfile;
    vec4 fogExtra;
    vec4 fogRadiance;
    vec4 fogAmbient;
    uvec4 fogLights;
    vec4 lens;                      // Near plane and depth range of an orthographic camera, then those of the previous frame; zero ranges in perspective.
};

PRISM_BUFFER(FrameRecords) { FrameRecord frameRecord; } PRISM_BUFFER_INSTANCE(prismFrameRecords);

// The push constants of a forward draw, as Prism.ForwardConstants packs them. The light data
// index comes first, where the light functions read it. A deformed draw pushes the constants of
// its deformation after them (Prism.DeformedConstants).
PRISM_PUSH_CONSTANTS
{
    uint lightDataIndex;     // Buffer table entry of the light data.
    uint drawTable;          // Buffer table entry of the frame's draw records.
    uint materialTable;      // Buffer table entry of the material records.
    uint drawIndex;          // Record of the draw in the draw table.
    uint materialIndex;      // Record of the draw's material in the material table.
    uint probeVolumeIndex;   // Constants of the probe volume, zero when shading does not read it (probes.glsl).
    uint probeDataIndex;     // Data of its probes.
    float levelFade;         // Crossfade of a level of detail: share of pixels drawn, negative for the complement, zero for all (forward.frag).
    float casterOffset;      // World distance a shadow caster moves away from the light (forward.vert).
    uint drawSlots;          // Instances of an instanced draw, zero for one instance: drawIndex is then the position of the first.
    uint frameRecordIndex;   // Buffer table entry of the pass's frame record.
    uint visibilityDraw;     // Position of the draw in the frame's opaque draws, which the visibility pass stores; unused elsewhere. The constants below start on 16 bytes.
#ifdef PRISM_DEFORMED_PUSH
    ivec4 deformRange;       // Single instance's range, or the primitive's skin flag and morph count when instanced.
    ivec4 morphLayout;       // Vertex count, elements per vertex and target, then the element of the normal and of the tangent offsets, -1 when absent; position offsets come first when present.
    uvec4 deformBuffers;     // Buffer table entries of the frame's joint matrices and morph weights, of the offsets, of the previous frame's joint matrices and weights, and of the further influences.
    ivec4 skinLayout;        // Influence sets past the first, then the elements of the previous frame's array.
#endif
#ifdef PRISM_PAGE_PUSH
    uvec4 clusterPages;      // Storage entry of the chunk of the page pool a cluster draw reads its page from, then three unused words (Prism.PagedConstants).
#endif
#ifdef PRISM_VISIBILITY_PUSH
    uvec4 visibility;        // Buffer table entries of the decoded pixels and of the draws, permutation resolved, then G-buffer texture (Prism.VisibilityResolveConstants).
    uvec4 visibilityTiles;   // Buffer table entry of the tiles of each permutation, tiles a list holds, tiles a row, then an unused word.
    uvec4 visibilitySize;    // Width and height of the view, G-buffer sampler, then an unused word.
#endif
#ifdef PRISM_MESH_PUSH
    uvec4 meshClusters;      // Buffer table entry of the frame's clusters, first record of the run, its length, then the entry of the counters of the task stage (Prism.MeshForwardConstants); for a bucket of the GPU cut, the entry of the cut buffer, the word of its indexed arguments, its capacity and the word of its count.
    uvec4 meshCut;           // For a bucket of the GPU cut, the storage entries of its chunk's vertices, indices and extras, then the floats per vertex of the extras; zero otherwise.
    uvec4 meshOcclusion;     // Texture and sampler table entries of the depth pyramid the task stage tests clusters against, its levels, then the width and height (16 bits each) of the depth it reduces; zero for none.
#endif
} prismPush;
#define PRISM_PUSH_DECLARED 1

// Returns `transform * v`, the same in every pass. Beside stages in Swag, each step rounds once in their order (surface.swg), so that
// a pass in one language finds the depth of a pass in the other one.
vec4 strictTransform(mat4 transform, vec4 v)
{
#ifdef PRISM_BESIDE_SWAG
    precise vec4 last   = transform[3] * v.w;
    precise vec4 first  = fma(transform[2], vec4(v.z), last);
    precise vec4 second = fma(transform[1], vec4(v.y), first);
    precise vec4 result = fma(transform[0], vec4(v.x), second);
#else
    precise vec4 result = transform * v;
#endif
    return result;
}

// The fields of the frame record, read where they are named.
#define prismFrame prismBuffer(prismFrameRecords, prismPush.frameRecordIndex).frameRecord
#define viewProjection prismFrame.viewProjection
#define inverseViewProjection prismFrame.inverseViewProjection
#define cameraPosition prismFrame.cameraPosition
#define cameraLens prismFrame.lens
#define lightDirection prismFrame.lightDirection
#define lightColor prismFrame.lightColor
#define exposure prismFrame.exposure
#define viewport prismFrame.viewport
#define screenTextures prismFrame.screenTextures
#define contactShadows prismFrame.contactShadows
#define emissiveLighting prismFrame.emissiveLighting
#define indirectOcclusion prismFrame.indirectOcclusion
#define glassTextures prismFrame.glassTextures
#define glassExit prismFrame.glassExit
#define transmissionDepth prismFrame.transmissionDepth
#define transparentLayers prismFrame.transparentLayers
#define fogVolume prismFrame.fogVolume
#define fogView prismFrame.fogView
#define unjitteredViewProjection prismFrame.unjitteredViewProjection
#define previousViewProjection prismFrame.previousViewProjection
#define environmentRotation prismFrame.environmentRotation
#define environmentParams prismFrame.environmentParams
#define environmentMaps prismFrame.environmentMaps
#define environmentSamplers prismFrame.environmentSamplers

// The transforms and deformation range of one draw, as Prism.DrawRecord packs them.
struct DrawRecord
{
    mat4 model;
    mat3x4 normalMatrix;   // The first W is one when the model has an inverse.
    uvec4 deformation;
};

vec3 drawNormal(DrawRecord draw, vec3 normal)
{
    vec3 transformed = mat3(draw.normalMatrix) * normal;
    if (draw.normalMatrix[0].w == 0.0 && all(equal(transformed, vec3(0.0))))
    {
        // For a flattened surface an authored normal can vanish. Use the surviving plane.
        vec3 a = draw.normalMatrix[0].xyz;
        vec3 b = draw.normalMatrix[1].xyz;
        vec3 c = draw.normalMatrix[2].xyz;
        vec3 axis = dot(a, a) >= dot(b, b) ? a : b;
        axis = dot(axis, axis) >= dot(c, c) ? axis : c;
        return any(notEqual(axis, vec3(0.0))) ? axis : vec3(0.0, 1.0, 0.0);
    }
    return transformed;
}

PRISM_BUFFER(DrawRecords) { DrawRecord records[]; } PRISM_BUFFER_INSTANCE(prismDrawTables);

// The instance of the draw. An instanced draw reads it from the frame's draw slots, at its first
// position plus the instance index; the forward vertex stage hands it to the fragment stage.
#if defined(PRISM_FORWARD_VERTEX)
PRISM_BUFFER(DrawSlots) { uint slots[]; } PRISM_BUFFER_INSTANCE(prismDrawSlots);
#ifndef PRISM_DEPTH_ONLY
layout(location = 15) flat out uint prismDrawInstance;
#endif

uint drawInstance()
{
    if (prismPush.drawSlots == 0u)
        return prismPush.drawIndex;
    return prismBuffer(prismDrawSlots, prismPush.drawSlots).slots[prismPush.drawIndex + uint(gl_InstanceIndex)];
}
#elif defined(PRISM_FORWARD_MESH)
// A mesh stage reads the instance of each cluster from its record and hands it to each vertex.
#ifndef PRISM_DEPTH_ONLY
layout(location = 15) flat out uint prismDrawInstance[];
#endif

uint drawInstance()
{
    return prismPush.drawIndex;
}
#elif defined(PRISM_FORWARD_FRAGMENT)
layout(location = 15) flat in uint prismDrawInstance;

uint drawInstance()
{
    return prismDrawInstance;
}
#elif defined(PRISM_VISIBILITY_PUSH)
// A visibility-buffer resolve shades every draw at once and names the one of its pixel
// (visibility.glsl).
uint resolveInstance;

uint drawInstance()
{
    return resolveInstance;
}
#else
uint drawInstance()
{
    return prismPush.drawIndex;
}
#endif

// Returns a vector from world point `position` toward the camera, of any length: the direction all
// the points of an orthographic view share, against the growth of its clip depth.
vec3 towardCamera(vec3 position)
{
    return cameraLens.y == 0.0 ? cameraPosition.xyz - position
                               : -vec3(viewProjection[0][2], viewProjection[1][2], viewProjection[2][2]);
}

// The positive view depth of the fragment.
#define fragmentDepth (cameraLens.y == 0.0 ? 1.0 / gl_FragCoord.w : cameraLens.x + gl_FragCoord.z * cameraLens.y)
#define inverseFragmentDepth (cameraLens.y == 0.0 ? gl_FragCoord.w : 1.0 / fragmentDepth)

// Bias only depth. Changing clip w would pull coarse silhouettes away from
// cube-face joins and change the perspective interpolation of cutout UVs.
float shadowCasterDepth(vec4 clip, float offset)
{
    vec3 depth = vec3(viewProjection[0][2], viewProjection[1][2], viewProjection[2][2]);
    vec3 axis = vec3(viewProjection[0][3], viewProjection[1][3], viewProjection[2][3]);
    float scale = length(axis);
    if (scale == 0.0)
        return clip.z + offset * length(depth);
    if (clip.w <= 0.0)
        return clip.z;
    float biased = clip.z + offset * dot(depth, axis) / scale;
    return biased * (clip.w / (clip.w + offset * scale));
}

// Returns the transforms of the draw.
DrawRecord drawRecord()
{
    return prismBuffer(prismDrawTables, prismPush.drawTable).records[drawInstance()];
}
