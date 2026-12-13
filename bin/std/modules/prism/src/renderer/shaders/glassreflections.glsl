// Resolves the low-resolution mirror samples at the depth of this layer of glass.
// A sample with no traced hit leaves its share to the forward probe or environment fallback.
vec4 glassReflection()
{
    if (glassTextures.x == 0u)
        return vec4(0.0);

    ivec2 size = textureSize(prismTexture2D(none, glassTextures.x, glassTextures.y), 0);
    ivec2 origin = ivec2(glassTextures.z & 0xffffu, glassTextures.z >> 16u);
    ivec2 gridSize = ivec2(glassTextures.w & 0xffffu, glassTextures.w >> 16u);
    vec2 cell = gl_FragCoord.xy / viewport.xy * vec2(gridSize) - 0.5;
    ivec2 base = ivec2(floor(cell));
    vec2 fraction = fract(cell);
    float depth = 1.0 / gl_FragCoord.w;
    float tolerance = 0.02 * depth;
    vec4 result = vec4(0.0);
    for (uint corner = 0u; corner < 4u; corner++)
    {
        ivec2 offset = ivec2(corner & 1u, corner >> 1u);
        ivec2 texel = clamp(base + offset, ivec2(0), gridSize - 1) - origin;
        if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, size)))
            continue;

        vec4 tap = texelFetch(prismTexture2D(none, glassTextures.x, glassTextures.y), texel, 0);
        if (tap.w <= 0.0)
            continue;

        vec2 weight = mix(1.0 - fraction, fraction, vec2(offset));
        float compatible = clamp(1.0 - abs(tap.w - depth) / tolerance, 0.0, 1.0);
        result += vec4(tap.rgb, 1.0) * (weight.x * weight.y * compatible);
    }

    return result;
}
