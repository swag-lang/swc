#version 460
#extension GL_GOOGLE_include_directive : require
// variant:
// variant: PRISM_RAY_QUERY
// variant: PRISM_LIGHTS
#include "prelude.glsl"
#include "bindless.glsl"

// Checks bindless.glsl from a fragment stage beside prelude.glsl, with the ray queries of
// PRISM_RAY_QUERY, and with lights.glsl reading its light data index from the push constants of
// the shader in the PRISM_LIGHTS variant. tools/prism-shaders.py compiles it to SPIR-V for
// Vulkan 1.3; nothing runs it.

PRISM_PUSH_CONSTANTS
{
    uint lights;     // Light data, the storage buffer of Prism.LightGrid.
    uint color;      // Sampled texture.
    uint linear;     // Sampler.
    uint scene;      // Top level acceleration structure.
} push;

#define PRISM_LIGHT_DATA_INDEX push.lights
#include "lights.glsl"

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 color;
layout(location = 1) out vec4 normal;
layout(location = 2) out vec2 motion;

void main()
{
    color  = prismSampleLod(push.color, push.linear, uv, 0.0) * exposure.x;
    normal = vec4(0.5);
    motion = vec2(0.0);
#ifdef PRISM_RAY_QUERY
    color.rgb *= prismTraceAny(push.scene, cameraPosition.xyz, vec3(uv, 1.0), 0.01, 100.0, 0xFFu) ? 0.5 : 1.0;
#endif
#ifdef PRISM_LIGHTS
    color.rgb += lightRecord(0u).intensity;
#endif
}
