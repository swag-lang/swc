#version 450
#extension GL_ARB_shader_viewport_layer_array : require

// The numbers of the primitive that the rasterizer gives a fragment.
layout(location = 0) out uvec4 ids;

void main()
{
    ids = uvec4(gl_PrimitiveID, gl_Layer, gl_ViewportIndex, gl_FrontFacing ? 1u : 0u);
}
