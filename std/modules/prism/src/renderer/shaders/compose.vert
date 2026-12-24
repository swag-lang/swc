#version 450

// The push constants of the pass, as Prism.CompositionConstants packs them.
PRISM_PUSH_CONSTANTS
{
    vec4  region;               // Destination rectangle in clip space: corner, then size.
    uvec2 viewColorEntries;     // Texture and sampler table entries of the view output.
};

out vec2 uv;

void main()
{
    const vec2 corners[6] = vec2[6](vec2(0, 0), vec2(1, 0), vec2(0, 1),
                                     vec2(0, 1), vec2(1, 0), vec2(1, 1));
    uv = corners[gl_VertexIndex];
    gl_Position = vec4(region.xy + uv * region.zw, 0.0, 1.0);
}
