#version 450
#extension GL_ARB_sparse_texture_clamp : require
// Samples with a smallest level of detail, and gathers with an offset for each texel.
layout(set = 0, binding = 0) uniform sampler2D image;
layout(push_constant) uniform Push { float smallest; };
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 clamped;
layout(location = 1) out vec4 gathered;
void main()
{
    clamped  = vec4(textureClampARB(image, uv, smallest).x,
                    textureClampARB(image, uv, smallest, 1.0).x,
                    textureGradClampARB(image, uv, vec2(0.25, 0), vec2(0), smallest).x,
                    textureGradClampARB(image, uv, vec2(1.0, 0), vec2(0), smallest).x);
    const ivec2 offsets[4] = ivec2[4](ivec2(0, 0), ivec2(1, 0), ivec2(0, 1), ivec2(-1, -1));
    gathered = textureGatherOffsets(image, uv, offsets, 0);
}
