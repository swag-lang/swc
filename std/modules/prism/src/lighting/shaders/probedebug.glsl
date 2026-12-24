// What the debug views of the probe volume share (Prism.ProbeDebugPass): their push constants and
// the accessors probes.glsl reads the volume through. Each stage is built from the device
// prelude, this file, probes.glsl, then the stage's own file.

#ifndef PRISM_PROBEDEBUG_GLSL
#define PRISM_PROBEDEBUG_GLSL

PRISM_PUSH_CONSTANTS
{
    mat4  viewProjection;   // World to clip space.
    uint  volume;           // Volume constants (buffer).
    uint  view;             // Prism.ProbeDebugView.
    float exposure;         // Scale the scene color is stored with.
    float radius;           // Radius of a probe's sphere, as a fraction of its cascade's spacing.
    uint  bounds;           // Buffer of world-space BVH nodes.
} push;

const uint ProbeDebugIrradiance = 1u;
const uint ProbeDebugIrradianceAtlas = 2u;
const uint ProbeDebugState = 4u;
const uint ProbeDebugInstanceBvh = 5u;

PRISM_BUFFER(ProbeDebugTexels) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(probeDebugBuffers);

uvec4 probeVolumeTexel(uint index) { return prismBuffer(probeDebugBuffers, push.volume).texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismBuffer(probeDebugBuffers, prismBuffer(probeDebugBuffers, push.volume).texels[2].w).texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return textureLod(prismTexture2D(probeAtlas, textureIndex, samplerIndex), uv, 0.0);
}

// A probe's sphere is a band of ProbeDebugSlices around Y by ProbeDebugStacks along it, two
// triangles per cell.
const uint ProbeDebugSlices   = 8u;
const uint ProbeDebugStacks   = 6u;
const uint ProbeDebugVertices = ProbeDebugSlices * ProbeDebugStacks * 6u;

#endif
