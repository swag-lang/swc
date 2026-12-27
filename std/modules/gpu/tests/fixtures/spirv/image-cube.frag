#version 450
// Cube map sampled with a direction, with an explicit and an implicit level of detail.
layout(set = 0, binding = 0) uniform samplerCube tex;
layout(location = 0) in vec3 dir;
layout(location = 0) out vec4 base;
layout(location = 1) out vec4 implicitLod;
layout(location = 2) out ivec4 sizes;

void main()
{
    base        = textureLod(tex, dir, 0.0);
    implicitLod = texture(tex, dir);
    sizes       = ivec4(textureSize(tex, 0), textureQueryLevels(tex), 0);
}
