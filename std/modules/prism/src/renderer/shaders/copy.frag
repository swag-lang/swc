#version 450

// Copies the resolved scene behind the glass into the source of transmission, the uncovered samples
// filled with the background radiance.

// The push constants of the pass, as Prism.CopyConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  background;            // Linear, pre-exposed radiance under uncovered samples.
    uvec2 sceneColorEntries;     // Texture and sampler table entries of the resolved scene.
    uint motionEntry;
};

#define sceneColor prismTexture2D(none, sceneColorEntries.x, sceneColorEntries.y)

out vec4 fragment;

void main()
{
    vec4 scene = texelFetch(sceneColor, ivec2(gl_FragCoord.xy), 0);
    float coverage = clamp(scene.a, 0.0, 1.0);
    fragment = vec4(scene.rgb + (1.0 - coverage) * background.rgb, coverage);
    // Lit history does not need coverage. Average the light from view textures
    // through the same mip and bilinear footprints as the total radiance.
    if (motionEntry != 0u)
    {
        float reactive = texelFetch(prismTexture2D(none, motionEntry, sceneColorEntries.y), ivec2(gl_FragCoord.xy), 0).w;
        fragment.a = dot(fragment.rgb, vec3(0.2126, 0.7152, 0.0722)) * reactive;
    }
}
