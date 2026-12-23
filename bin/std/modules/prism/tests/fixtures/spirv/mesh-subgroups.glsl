#version 460
#extension GL_EXT_mesh_shader : require
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_ballot : require
#extension GL_KHR_shader_subgroup_arithmetic : require

// The subgroups of a task or mesh workgroup of six invocations, the second one partial.
layout(local_size_x = 6) in;
#ifdef MESH
layout(triangles, max_vertices = 3, max_primitives = 1) out;
#endif
layout(std430, set = 0, binding = 0) buffer Out { uint r[][8]; } outb;

void main()
{
    uint i = gl_LocalInvocationIndex;
    outb.r[i][0] = gl_SubgroupInvocationID;
    outb.r[i][1] = gl_SubgroupID;
    outb.r[i][2] = gl_NumSubgroups;
    outb.r[i][3] = gl_SubgroupSize;
    outb.r[i][4] = gl_SubgroupLtMask.x;
    outb.r[i][5] = gl_SubgroupGeMask.x;
    outb.r[i][6] = subgroupAdd(i + 1u);
    outb.r[i][7] = i % 2u == 0u ? subgroupBallot(true).x : 0u;
#ifdef MESH
    SetMeshOutputsEXT(0u, 0u);
#else
    EmitMeshTasksEXT(0u, 0u, 0u);
#endif
}
