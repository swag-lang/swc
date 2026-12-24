bool filteredGlassReflection(vec2 cell, ivec2 origin, ivec2 size, vec2 slope, out vec4 result)
{
    if (transparentLayers.z == 0u || transmissionDepth.y == 0u)
        return false;

    vec2 uv = (cell - vec2(origin) + 0.5) / vec2(size);
    vec4 inverseDepth = textureGather(prismTexture2D(none, transparentLayers.w, transmissionDepth.y), uv).wzxy;
    vec2 fraction = fract(cell);
    float nearness = inverseFragmentDepth;
    vec4 expected = vec4(nearness - dot(slope, fraction)) +
                    slope.x * vec4(0.0, 1.0, 0.0, 1.0) + slope.y * vec4(0.0, 0.0, 1.0, 1.0);
    if (!all(lessThanEqual(abs(inverseDepth - expected), vec4(0.0015 * nearness))))
        return false;

    result = textureLod(prismTexture2D(none, transparentLayers.z, screenTextures.w), uv, 0.0);
    return true;
}

// Resolves the low-resolution samples at the depth of this layer of glass.
// A sample with no traced hit leaves its share to the forward probe or environment fallback.
vec4 glassReflection(float roughness)
{
    if (glassTextures.x == 0u)
        return vec4(0.0);

    bool temporal = (glassTextures.y & 0x80000000u) != 0u;
    float limit = uintBitsToFloat(glassTextures.y & 0x7fffffffu);
    ivec2 size = textureSize(prismTextures2D[nonuniformEXT(glassTextures.x)], 0);
    ivec2 origin = ivec2(glassTextures.z & 0xffffu, glassTextures.z >> 16u);
    ivec2 gridSize = ivec2(glassTextures.w & 0xffffu, glassTextures.w >> 16u);
    vec2 cell = gl_FragCoord.xy / viewport.xy * vec2(gridSize) - 0.5;
    ivec2 base = ivec2(floor(cell));
    vec2 fraction = fract(cell);
    float nearness = inverseFragmentDepth;
    float depth = 1.0 / nearness;
    float tolerance = 0.02 * depth;
    vec4 result = vec4(0.0);
    vec2 gridStep = viewport.xy / vec2(gridSize);
    vec2 inverseDepthSlope = vec2(dFdx(nearness), dFdy(nearness)) * gridStep;
    if (roughness > 0.1)
    {
        if (roughness >= limit)
            return vec4(0.0);

        float tracedShare = 1.0 - smoothstep(max(0.1, limit - 0.05), limit, roughness);
        vec4 filtered;
        if (filteredGlassReflection(cell, origin, size, inverseDepthSlope, filtered))
            return filtered * tracedShare;

        // A two-cell tent reuses nearby samples along the current pane, preserving the share
        // of rays that miss. Predict inverse depth along the pane before rejecting other layers.
        for (int y = -1; y <= 2; y++)
        {
            for (int x = -1; x <= 2; x++)
            {
                ivec2 offset = ivec2(x, y);
                ivec2 texel = clamp(base + offset, ivec2(0), gridSize - 1) - origin;
                if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, size)))
                    continue;

                vec4 tap = texelFetch(prismTextures2D[nonuniformEXT(glassTextures.x)], texel, 0);
                if (tap.w >= 0.0 || tap.r < 0.0)
                    continue;

                vec2 delta = vec2(offset) - fraction;
                vec2 weight = max(vec2(1.0) - 0.5 * abs(delta), vec2(0.0));
                float inverseDepth = nearness + dot(inverseDepthSlope, delta);
                vec2 guide = temporal ? unpackHalf2x16(floatBitsToUint(tap.w)) : vec2(-tap.w, -2.0);
                float compatible = clamp(1.0 - abs(decodeGuideDepth(guide.x) * inverseDepth - 1.0) / 0.02, 0.0, 1.0);
                result += vec4(tap.rgb, -1.0 - guide.y) * (0.25 * weight.x * weight.y * compatible);
            }
        }
        return result * tracedShare;
    }

    for (uint corner = 0u; corner < 4u; corner++)
    {
        ivec2 offset = ivec2(corner & 1u, corner >> 1u);
        ivec2 texel = clamp(base + offset, ivec2(0), gridSize - 1) - origin;
        if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, size)))
            continue;

        vec4 tap = texelFetch(prismTextures2D[nonuniformEXT(glassTextures.x)], texel, 0);
        if (tap.w <= 0.0)
            continue;

        vec2 weight = mix(1.0 - fraction, fraction, vec2(offset));
        float compatible = clamp(1.0 - abs(decodeGuideDepth(tap.w) - depth) / tolerance, 0.0, 1.0);
        result += vec4(tap.rgb, 1.0) * (weight.x * weight.y * compatible);
    }

    return result;
}
