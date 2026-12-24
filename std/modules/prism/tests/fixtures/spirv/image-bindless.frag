#version 450
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
// A table of textures indexed per invocation with a non-uniform index.
layout(set = 0, binding = 0) uniform texture2D tex[];
layout(set = 0, binding = 1) uniform sampler samp;
layout(location = 0) flat in uint index;
layout(location = 1) in vec2 uv;
layout(location = 0) out vec4 color;
layout(location = 1) out ivec4 sizes;

void main()
{
    color = textureLod(sampler2D(tex[nonuniformEXT(index)], samp), uv, 0.0);
    sizes = ivec4(textureSize(tex[nonuniformEXT(index)], 0), textureQueryLevels(tex[nonuniformEXT(index)]), 0);
}
