// Shares the grid's local visibility among fragments close to the same sampled surface.
// Depth rejection keeps foreground leaves from darkening transparency far behind them.
vec4 transparentVisibility(bool reflected, out float emissiveCoverage)
{
    emissiveCoverage = 0.0;
    if (indirectOcclusion.x == 0u)
        return vec4(0.0, 0.0, 0.0, 1.0);

    ivec2 size = textureSize(prismTexture2D(none, indirectOcclusion.x, indirectOcclusion.y), 0);
    vec2 cell = gl_FragCoord.xy / viewport.xy * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(cell));
    vec2 fraction = fract(cell);
    float depth = 1.0 / gl_FragCoord.w;
    float reach = uintBitsToFloat(indirectOcclusion.z);
    vec4 occluded = vec4(0.0);
    float total = 0.0;
    for (uint corner = 0u; corner < 4u; corner++)
    {
        ivec2 offset = ivec2(corner & 1u, corner >> 1u);
        ivec2 texel = clamp(base + offset, ivec2(0), size - 1);
        vec4 receivers = texelFetch(prismTexture2D(none, indirectOcclusion.x, indirectOcclusion.y), texel, 0);
        float frontDelta = receivers.y > 0.0 && (receivers.x < 0.0) == reflected ? abs(receivers.y - depth) : 1e27;
        float rearDelta = receivers.w > 0.0 && (receivers.z < 0.0) == reflected ? abs(receivers.w - depth) : 1e27;
        vec2 tap = frontDelta <= rearDelta ? receivers.xy : receivers.zw;
        if (tap.y <= 0.0 || (tap.x < 0.0) != reflected)
            continue;

        vec2 weight = mix(1.0 - fraction, fraction, vec2(offset));
        float compatible = clamp(1.0 - min(frontDelta, rearDelta) / reach, 0.0, 1.0);
        float contribution = weight.x * weight.y * compatible;
        uint packed = floatBitsToUint(abs(tap.x));
        float visibility = (float(packed >> 24u) - 1.0) / 125.0;
        vec3 signal;
        if (reflected)
        {
            vec4 emission = unpackTransparentEmission(packed);
            signal = emission.rgb;
            emissiveCoverage += emission.w * contribution;
        }
        else
        {
            signal = unpackSnorm4x8(packed).xyz;
        }
        occluded += vec4(signal, 1.0 - visibility) * contribution;
        total += contribution;
    }
    float normalizer = max(total, 0.25);
    vec4 ambient = occluded / normalizer;
    emissiveCoverage /= normalizer;
    ambient.w = 1.0 - ambient.w;
    return ambient;
}
