// Reserve the all-ones key for empty storage, including when a sample is on the far plane.
uint64_t packAlphaLayer(vec4 surface)
{
    vec3 rgb = clamp(surface.rgb, vec3(0.0), vec3(65280.0));
    float peak = max(rgb.r, max(rgb.g, rgb.b));
    int exponent = clamp(int(floatBitsToUint(peak) >> 23u) - 111, 0, 31);
    float scale = uintBitsToFloat(uint(150 - exponent) << 23u);
    if (peak * scale >= 255.5 && exponent < 31)
    {
        ++exponent;
        scale *= 0.5;
    }
    uvec3 mantissa = uvec3(clamp(floor(rgb * scale + 0.5), 0.0, 255.0));
    uint color = mantissa.x | (mantissa.y << 8u) | (mantissa.z << 16u) | (uint(exponent) << 24u);
    uint alpha = uint(round(sqrt(clamp(surface.a, 0.0, 1.0)) * 2047.0));
    uint depth = uint(round(gl_FragCoord.z * 16777214.0));
    return (uint64_t(depth) << 40ul) | (uint64_t(alpha) << 29ul) | uint64_t(color);
}

// An insertion passes the displaced sample to the next slot, so the two nearest survive
// any interleaving. Every other sample enters the weighted tail exactly once.
uint64_t captureAlphaLayer(uint index, uint64_t sampleKey)
{
    uint table = transparentLayers.x;
    uint64_t previous = atomicMin(prismBuffer(alphaLayerBuffers, table).samples[index].x, sampleKey);
    sampleKey = max(previous, sampleKey);
    if (sampleKey == EmptyAlphaLayer)
        return sampleKey;

    previous = atomicMin(prismBuffer(alphaLayerBuffers, table).samples[index].y, sampleKey);
    return max(previous, sampleKey);
}
