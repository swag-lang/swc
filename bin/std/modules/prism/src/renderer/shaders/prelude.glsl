// Declarations shared by the forward shaders, inserted right after the `#version` line.
//
// Resource bindings are spelled through macros so that one source serves OpenGL 3.3, where the
// device binds blocks and samplers by name, and GLSL 4.50 for SPIR-V, where each takes the set
// and binding written here: set 0 for what a frame binds once (the frame constants, the
// environment, the transmission source), set 1 for a material (its record and its maps), set 2
// for a draw.
#if __VERSION__ >= 450
#define BLOCK(set_, binding_) layout(std140, set = set_, binding = binding_)
#define SAMPLER(set_, binding_) layout(set = set_, binding = binding_)
#define VARYING(location_) layout(location = location_)
#else
#define BLOCK(set_, binding_) layout(std140)
#define SAMPLER(set_, binding_)
#define VARYING(location_)
#endif

BLOCK(0, 0) uniform Frame
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;     // Unit direction toward the headlight.
    vec4 lightColor;         // Radiance of the headlight, black for none.
    vec4 exposure;           // Exposure scale in X, applied before the color is stored.
    vec4 viewport;           // Scene color width and height, levels of the transmission source.
};

BLOCK(2, 0) uniform Draw
{
    mat4 model;
    mat4 normalMatrix;
};
