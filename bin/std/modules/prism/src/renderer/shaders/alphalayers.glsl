// Two packed samples per pixel, ordered by unsigned depth followed by color for depth ties.
PRISM_BUFFER(AlphaLayers) { u64vec2 samples[]; } PRISM_BUFFER_INSTANCE(alphaLayerBuffers);

const uint64_t EmptyAlphaLayer = 0xfffffffffffffffful;

vec4 unpackAlphaLayer(uint64_t sampleKey)
{
    uint color = uint(sampleKey);
    vec3 mantissa = vec3(color & 255u, (color >> 8u) & 255u, (color >> 16u) & 255u);
    float scale = uintBitsToFloat(((color >> 24u & 31u) + 104u) << 23u);
    float alpha = float((sampleKey >> 29ul) & 2047ul) / 2047.0;
    return vec4(mantissa * scale, alpha * alpha);
}
