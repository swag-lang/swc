#version 450
// Gather of each channel and of a channel with a constant offset.
layout(set = 0, binding = 0) uniform sampler2D tex;
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 red;
layout(location = 1) out vec4 green;
layout(location = 2) out vec4 blue;
layout(location = 3) out vec4 alpha;
layout(location = 4) out vec4 offsetBlue;

void main()
{
    red        = textureGather(tex, uv, 0);
    green      = textureGather(tex, uv, 1);
    blue       = textureGather(tex, uv, 2);
    alpha      = textureGather(tex, uv, 3);
    offsetBlue = textureGatherOffset(tex, uv, ivec2(1, 1), 2);
}
