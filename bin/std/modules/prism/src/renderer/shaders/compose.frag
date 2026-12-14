#version 450

// The push constants of the pass, as Prism.CompositionConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  region;               // Destination rectangle in clip space: corner, then size.
    uvec2 viewColorEntries;     // Texture and sampler table entries of the view output.
};

#define viewColor prismTexture2D(none, viewColorEntries.x, viewColorEntries.y)

in vec2 uv;
out vec4 fragment;

void main()
{
    fragment = texture(viewColor, uv);
}
