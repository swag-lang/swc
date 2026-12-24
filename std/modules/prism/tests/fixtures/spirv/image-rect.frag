#version 450
// Samples and fetches a rectangle image, whose coordinates count texels.
layout(binding = 0) uniform sampler2DRect image;
layout(location = 0) in vec2 where;
layout(location = 0) out vec4 sampled;
layout(location = 1) out vec4 fetched;
void main()
{
    sampled = vec4(texture(image, where).x, texture(image, where + vec2(0.5, 0)).x, textureProj(image, vec3(where * 2.0, 2.0)).x, textureOffset(image, where, ivec2(1, 1)).x);
    fetched = vec4(texelFetch(image, ivec2(2, 1)).x, textureSize(image), 0);
}
