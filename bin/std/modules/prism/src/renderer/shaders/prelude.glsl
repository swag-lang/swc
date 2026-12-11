// Declarations shared by the forward shaders, inserted right after the `#version` line.
//
// Resource bindings are spelled through macros that name the set and binding of each resource:
// set 0 for what a frame binds once (the frame constants, the environment, the transmission
// source), set 1 for a material (its record and its maps), set 2 for a draw. The device gives the
// blocks and samplers a pipeline lists the bindings of its own layout, by name; the numbers here
// keep the stages of one pipeline in agreement until the forward pass moves to push constants and
// the bindless tables (std.prism.029).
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
    vec4 viewport;           // Scene color width and height, levels of the transmission source.
    uvec4 screenTextures;    // Screen-space occlusion, reflections and diffuse light, then a clamped sampler, in the tables; zero for none (std.prism.023).
    uvec4 emissiveLighting;  // Entry of the emissive radiance of each pixel, zero for none, then the width of a row.
};

BLOCK(2, 0) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};
