#version 450
// Samples cube arrays, with a direction and the number of a cube.
layout(set = 0, binding = 0) uniform samplerCubeArray cubes;
layout(set = 0, binding = 1) uniform samplerCubeArrayShadow depths;
layout(location = 0) in vec4 where;
layout(location = 0) out vec4 sampled;
layout(location = 1) out vec4 lod;
layout(location = 2) out vec4 sizes;
layout(location = 3) out vec4 gathered;
void main()
{
    sampled  = texture(cubes, where);
    lod      = textureLod(cubes, where, 1.0);
    sizes    = vec4(textureSize(cubes, 0), textureQueryLevels(cubes));
    gathered = vec4(textureGather(cubes, where, 1).xy, texture(depths, where, 0.5), 0);
}
