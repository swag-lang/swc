// Reaches the probe volume of probes.glsl from a screen-space compute pass (std.prism.023): the
// diffuse trace samples the probes once per hit so neighboring receivers can reuse its light. The stage sets
// `screenProbeVolume` and `screenProbeData` from its push constants, the buffer table entries of
// the volume constants and of the probe data, before it reads the probes; zero names no volume.
// Inserted after screenspace.glsl and before probes.glsl.

PRISM_BUFFER(ScreenProbeTexels) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(screenProbeBuffers);

uint screenProbeVolume = 0u;
uint screenProbeData   = 0u;

uvec4 probeVolumeTexel(uint index) { return prismBuffer(screenProbeBuffers, screenProbeVolume).texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismBuffer(screenProbeBuffers, screenProbeData).texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return textureLod(prismTexture2D(probeAtlas, textureIndex, samplerIndex), uv, 0.0);
}
