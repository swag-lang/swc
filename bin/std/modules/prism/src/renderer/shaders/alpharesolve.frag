PRISM_PUSH_CONSTANTS { uint layerBuffer; uint weightTexture; uint opticalTexture; uint samplerIndex; uint width; };

out vec4 fragment;

vec4 overAlphaLayer(uint64_t key, vec4 under)
{
    vec4 sampleColor = unpackAlphaLayer(key);
    return vec4(sampleColor.rgb * sampleColor.a, sampleColor.a) + under * (1.0 - sampleColor.a);
}

void main()
{
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    uint index = uint(pixel.y) * width + uint(pixel.x);
    u64vec2 layers = prismBuffer(alphaLayerBuffers, layerBuffer).samples[index];
    if (layers.x == EmptyAlphaLayer)
        discard;

    vec4 under = vec4(0.0);
    if (layers.y != EmptyAlphaLayer)
    {
        float opticalDepth = texelFetch(prismTexture2D(none, opticalTexture, samplerIndex), pixel, 0).r;
        if (opticalDepth > 0.0)
        {
            vec4 weights = min(texelFetch(prismTexture2D(none, weightTexture, samplerIndex), pixel, 0), vec4(65504.0));
            float alpha = 1.0 - exp(-opticalDepth);
            vec3 color = min(weights.rgb / max(weights.a, 1e-8), vec3(65504.0));
            under = vec4(color * alpha, alpha);
        }
        under = overAlphaLayer(layers.y, under);
    }
    fragment = overAlphaLayer(layers.x, under);
}
