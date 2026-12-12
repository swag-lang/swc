// Reaches the probe volume of probes.glsl from a forward pass: the indices of its constants and
// of its probe data are push constants beside the light data (lights.glsl), and its atlases are
// entries of the texture table. Inserted after lights.glsl and before probes.glsl, in a stage that
// defines PRISM_LIGHTS and PRISM_PROBES.

uvec4 probeVolumeTexel(uint index) { return prismBuffer(prismLightBuffers, prismPush.probeVolumeIndex).texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismBuffer(prismLightBuffers, prismPush.probeDataIndex).texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return textureLod(prismTexture2D(probeAtlas, textureIndex, samplerIndex), uv, 0.0);
}
