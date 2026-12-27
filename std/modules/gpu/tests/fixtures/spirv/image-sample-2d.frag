#version 450
// Sampled 2D image: implicit and explicit levels of detail, gradients, offsets, projection, bias,
// texel fetch and the size and level queries of one texture.
layout(set = 0, binding = 0) uniform sampler2D tex;
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 implicitLod;
layout(location = 1) out vec4 levelZero;
layout(location = 2) out vec4 gradient;
layout(location = 3) out vec4 queried;
layout(location = 4) out vec4 fetched;
layout(location = 5) out ivec4 sizes;
layout(location = 6) out vec4 offsetLod;
layout(location = 7) out vec4 projected;
layout(location = 8) out vec4 biased;
layout(location = 9) out vec4 between;

void main()
{
    implicitLod = texture(tex, uv);
    levelZero   = textureLod(tex, uv, 0.0);
    gradient    = textureGrad(tex, uv, vec2(0.25, 0.0), vec2(0.0, 0.25));
    queried     = vec4(textureQueryLod(tex, uv), float(textureQueryLevels(tex)), 0.0);
    fetched     = texelFetch(tex, ivec2(2, 1), 1);
    sizes       = ivec4(textureSize(tex, 0), textureSize(tex, 1));
    offsetLod   = textureLodOffset(tex, uv, 0.0, ivec2(2, 0));
    projected   = textureProj(tex, vec3(uv * 2.0, 2.0));
    biased      = texture(tex, uv, 1.0);
    between     = textureLod(tex, uv, 1.5);
}
