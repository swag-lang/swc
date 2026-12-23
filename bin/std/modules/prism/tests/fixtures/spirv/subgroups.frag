#version 460
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_vote : require
#extension GL_KHR_shader_subgroup_ballot : require
#extension GL_KHR_shader_subgroup_arithmetic : require
#extension GL_KHR_shader_subgroup_quad : require
// A subgroup of a fragment shader is its quad: helpers give their value to quad operations alone.
layout(location = 0) in float v;
layout(location = 0) out vec4 colorA;
layout(location = 1) out vec4 colorB;
void main()
{
    colorA = vec4(subgroupAdd(v), subgroupQuadSwapHorizontal(v), subgroupQuadSwapVertical(v), subgroupQuadBroadcast(v, 3u));
    colorB = vec4(float(subgroupBallot(true).x), subgroupElect() ? 1.0 : 0.0,
                  float(gl_SubgroupInvocationID * 16u + gl_SubgroupSize), subgroupBroadcastFirst(v));
}
