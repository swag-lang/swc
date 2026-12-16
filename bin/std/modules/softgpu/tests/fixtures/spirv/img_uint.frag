#version 450
// Unsigned integer image: fetch of integers (zeros out of range), and a level read through sampling.
layout(set = 0, binding = 0) uniform usampler2D tex;
layout(location = 0) flat in ivec2 texel;
layout(location = 1) in vec2 uv;
layout(location = 0) out uvec4 fetched;
layout(location = 1) out uvec4 sampled;
layout(location = 2) out ivec4 sizes;

void main()
{
    fetched = texelFetch(tex, texel, 0);
    sampled = textureLod(tex, uv, 0.0);
    sizes   = ivec4(textureSize(tex, 0), textureQueryLevels(tex), 0);
}
