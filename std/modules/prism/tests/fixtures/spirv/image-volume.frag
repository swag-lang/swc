#version 450
// 3D texture: trilinear taps, texel fetch of a deeper level and the sizes of two levels.
layout(set = 0, binding = 0) uniform sampler3D tex;
layout(location = 0) in vec3 uvw;
layout(location = 0) out vec4 levelZero;
layout(location = 1) out vec4 implicitLod;
layout(location = 2) out ivec4 sizes;
layout(location = 3) out ivec4 deeper;
layout(location = 4) out vec4 fetched;

void main()
{
    levelZero   = textureLod(tex, uvw, 0.0);
    implicitLod = texture(tex, uvw);
    sizes       = ivec4(textureSize(tex, 0), textureQueryLevels(tex));
    deeper      = ivec4(textureSize(tex, 1), 0);
    fetched     = texelFetch(tex, ivec3(1, 0, 1), 1);
}
