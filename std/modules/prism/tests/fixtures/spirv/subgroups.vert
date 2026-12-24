#version 460
#extension GL_KHR_shader_subgroup_ballot : require
#extension GL_KHR_shader_subgroup_arithmetic : require
// A vertex is alone in its subgroup.
void main()
{
    gl_Position = vec4(subgroupAdd(3.0), gl_SubgroupSize, gl_SubgroupInvocationID, subgroupBallot(true).x);
}
