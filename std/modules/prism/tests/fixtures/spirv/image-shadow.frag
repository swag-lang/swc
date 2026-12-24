#version 450
// Depth comparison: filtered comparison, explicit level and gather of the comparison results.
layout(set = 0, binding = 0) uniform sampler2DShadow shadow;
layout(location = 0) in vec3 uvr;
layout(location = 0) out vec4 implicitLod;
layout(location = 1) out vec4 levelZero;
layout(location = 2) out vec4 gathered;

void main()
{
    implicitLod = vec4(texture(shadow, uvr));
    levelZero   = vec4(textureLod(shadow, uvr, 0.0));
    gathered    = textureGather(shadow, uvr.xy, uvr.z);
}
