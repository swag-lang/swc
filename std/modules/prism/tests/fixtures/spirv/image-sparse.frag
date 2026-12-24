#version 450
#extension GL_ARB_sparse_texture2 : require
#extension GL_ARB_sparse_texture_clamp : require
// Reads texels with their residency code.
layout(set = 0, binding = 0) uniform sampler2D image;
layout(set = 0, binding = 1) uniform sampler2DShadow depths;
layout(set = 0, binding = 2, r32ui) uniform uimage2D stored;
layout(set = 0, binding = 3) uniform usampler2D whole;
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 first;
layout(location = 1) out vec4 second;
layout(location = 2) out uvec4 third;
layout(location = 3) out vec4 resident;
void main()
{
    vec4 a, b, c, d, e;
    float f;
    uvec4 g, h;
    int codes[8];
    codes[0] = sparseTextureARB(image, uv, a);
    codes[1] = sparseTextureLodARB(image, uv, 1.0, b);
    codes[2] = sparseTexelFetchARB(image, ivec2(3, 2), 0, c);
    codes[3] = sparseTextureGatherARB(image, uv, d);
    codes[4] = sparseTextureARB(depths, vec3(uv, 0.5), f);
    codes[5] = sparseImageLoadARB(stored, ivec2(1, 1), g);
    codes[6] = sparseTexelFetchARB(whole, ivec2(1, 0), 0, h);
    codes[7] = sparseTextureClampARB(image, uv, 1.0, e);
    first    = vec4(a.x, b.x, c.x, e.x);
    second   = d;
    third    = uvec4(g.x, h.x, uint(f), 9);
    int all  = 0;
    for (int i = 0; i < 8; i++) all += sparseTexelsResidentARB(codes[i]) ? 1 : 0;
    resident = vec4(all, sparseTexelsResidentARB(codes[0]), 0, 1);
}
