#version 450

// Copies the resolved scene behind the glass into the source of transmission, the uncovered samples
// filled with the background radiance.

// The push constants of the pass, as Prism.CopyConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  background;            // Linear, pre-exposed radiance under uncovered samples.
    uvec2 sceneColorEntries;     // Texture and sampler table entries of the resolved scene.
};

#define sceneColor prismTexture2D(none, sceneColorEntries.x, sceneColorEntries.y)

out vec4 fragment;

void main()
{
    vec4 scene = texelFetch(sceneColor, ivec2(gl_FragCoord.xy), 0);
    float coverage = clamp(scene.a, 0.0, 1.0);
    fragment = vec4(scene.rgb + (1.0 - coverage) * background.rgb, coverage);
}
