#version 450
#extension GL_EXT_samplerless_texture_functions : require
#extension GL_EXT_nonuniform_qualifier : require
// Texel fetch and size queries through a table of textures indexed by a flat input.
layout(set = 0, binding = 0) uniform texture2D tex[];
layout(location = 0) flat in uvec3 info;
layout(location = 1) out vec4 texel;
layout(location = 2) out ivec4 sizes;

void main()
{
    texel = texelFetch(tex[nonuniformEXT(info.z)], ivec2(info.xy), 0);
    sizes = ivec4(textureSize(tex[nonuniformEXT(info.z)], 0), textureQueryLevels(tex[nonuniformEXT(info.z)]), 7);
}
