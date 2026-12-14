// Declarations shared by the forward shaders, inserted right after the `#version` line.
//
// What a pass binds once is spelled through macros that name a set and a binding: the frame
// constants, the environment, the transmission source and the light textures. The device gives
// the blocks and samplers a pipeline lists the bindings of its own layout, by name; the numbers
// here keep the stages of one pipeline in agreement.
//
// What changes from draw to draw reaches the shaders through the bindless tables, named by the
// push constants of the draw: its transforms, in the frame's draw table, and its material record
// and maps, in the renderer's material table (std.prism.029). A draw binds no descriptor set.
#define BLOCK(set_, binding_) layout(std140, set = set_, binding = binding_)
#define SAMPLER(set_, binding_) layout(set = set_, binding = binding_)
#define VARYING(location_) layout(location = location_)

BLOCK(0, 0) uniform Frame
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;     // Unit direction toward the headlight.
    vec4 lightColor;         // Radiance of the headlight, black for none.
    vec4 exposure;           // Exposure scale in X, applied before the color is stored.
    vec4 viewport;           // Scene color width and height, mean extent of the transmission source, level bias of the material maps.
    uvec4 screenTextures;    // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none (std.prism.023).
    uvec4 contactShadows;    // Contact visibility texture and the directional-light slot it shadows.
    uvec4 emissiveLighting;  // Entry of the emissive radiance of each pixel, zero for none, then the width of a row.
    uvec4 indirectOcclusion; // Transparent visibility texture, sampler and near-field reach in float bits.
    uvec4 glassTextures;     // Reflection texture, roughness limit in float bits, packed origin and full grid size.
    uvec4 glassExit;         // Refraction texture, sampler, packed origin and strength.
    uvec4 transmissionDepth; // Opaque depth texture and sampler, then nearest pane depth and clip mode.
    uvec4 transparentLayers; // Alpha storage buffer and second pane depth descriptors.
    uvec4 fogVolume;         // Integrated volumetric fog texture, linear sampler, slices, far depth in float bits.
    vec4  fogView;           // Unit forward direction of the camera, then the near depth of the fog volume; zero without fog.
};

// The push constants of a forward draw, as Prism.ForwardConstants packs them. The light data
// index comes first, where the light functions read it.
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
} prismPush;
#define PRISM_PUSH_DECLARED 1

// The transforms and deformation range of one draw, as Prism.DrawRecord packs them.
struct DrawRecord
{
    mat4 model;
    mat3 normalMatrix;
    uvec4 deformation;
};

PRISM_BUFFER(DrawRecords) { DrawRecord records[]; } PRISM_BUFFER_INSTANCE(prismDrawTables);

// The instance of the draw. An instanced draw reads it from the frame's draw slots, at its first
// position plus the instance index; the forward vertex stage hands it to the fragment stage.
#if defined(PRISM_FORWARD_VERTEX)
PRISM_BUFFER(DrawSlots) { uint slots[]; } PRISM_BUFFER_INSTANCE(prismDrawSlots);
layout(location = 15) flat out uint prismDrawInstance;

uint drawInstance()
{
    if (prismPush.drawSlots == 0u)
        return prismPush.drawIndex;
    return prismBuffer(prismDrawSlots, prismPush.drawSlots).slots[prismPush.drawIndex + uint(gl_InstanceIndex)];
}
#elif defined(PRISM_FORWARD_FRAGMENT)
layout(location = 15) flat in uint prismDrawInstance;

uint drawInstance()
{
    return prismDrawInstance;
}
#else
uint drawInstance()
{
    return prismPush.drawIndex;
}
#endif

// Returns the transforms of the draw.
DrawRecord drawRecord()
{
    return prismBuffer(prismDrawTables, prismPush.drawTable).records[drawInstance()];
}
