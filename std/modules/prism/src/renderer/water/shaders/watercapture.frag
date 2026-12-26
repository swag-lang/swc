PRISM_PUSH_CONSTANTS
{
    uvec4 tables;  // Scene color, scene depth, sampler, depth samples.
    vec4 background;
} waterCapture;
layout(location = 0) out vec4 opaqueRadiance;
layout(location = 1) out float opaqueDepth;

void main()
{
    ivec2 at = ivec2(gl_FragCoord.xy);
    vec4 scene = texelFetch(prismTextures2D[nonuniformEXT(waterCapture.tables.x)], at, 0);
    opaqueRadiance = vec4(scene.rgb + waterCapture.background.rgb * (1.0 - clamp(scene.a, 0.0, 1.0)), 1.0);
    opaqueDepth = 1.0;
    if (waterCapture.tables.y == 0u)
        return;

#ifdef WATER_MULTISAMPLED_DEPTH
    for (uint sampleIndex = 0u; sampleIndex < waterCapture.tables.w; ++sampleIndex)
        opaqueDepth = min(opaqueDepth, texelFetch(prismTexture2DMS(waterCapture.tables.y), at, int(sampleIndex)).x);
#else
    opaqueDepth = texelFetch(prismTextures2D[nonuniformEXT(waterCapture.tables.y)], at, 0).x;
#endif
}
