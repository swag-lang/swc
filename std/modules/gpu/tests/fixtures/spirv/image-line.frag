#version 450
// Samples and fetches images of one dimension and arrays of them.
layout(set = 0, binding = 0) uniform sampler1D line;
layout(set = 0, binding = 1) uniform sampler1DArray lines;
layout(set = 0, binding = 2) uniform sampler1DShadow depths;
layout(location = 0) in vec4 where;
layout(location = 0) out vec4 sampled;
layout(location = 1) out vec4 lod;
layout(location = 2) out vec4 fetched;
layout(location = 3) out vec4 sizes;
void main()
{
    sampled = vec4(texture(line, where.x).x, texture(lines, vec2(where.x, 1.0)).x, textureOffset(line, where.x, 1).x, textureProj(line, vec2(where.x * 2.0, 2.0)).x);
    lod     = vec4(textureLod(line, where.x, 1.0).x, textureGrad(line, where.x, 0.5, 0.0).x, texture(depths, vec3(where.x, 0, 0.5)), textureQueryLod(line, where.x).x);
    fetched = vec4(texelFetch(line, 2, 0).x, texelFetch(lines, ivec2(3, 1), 0).x, texelFetch(line, 1, 1).x, texelFetch(line, 4, 0).x);
    sizes   = vec4(textureSize(line, 0), textureSize(lines, 0), textureQueryLevels(line));
}
