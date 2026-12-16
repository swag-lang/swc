#version 450
// Array texture: the layer is a float rounded to nearest even when sampled and an integer when fetched.
layout(set = 0, binding = 0) uniform sampler2DArray tex;
layout(location = 0) in vec3 uvl;
layout(location = 0) out vec4 sampled;
layout(location = 1) out vec4 fetched;
layout(location = 2) out ivec4 sizes;

void main()
{
    sampled = texture(tex, uvl);
    fetched = texelFetch(tex, ivec3(1, 2, int(uvl.z)), 0);
    sizes   = ivec4(textureSize(tex, 0), textureQueryLevels(tex));
}
