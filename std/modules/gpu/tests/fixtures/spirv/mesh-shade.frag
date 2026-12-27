#version 460
#extension GL_EXT_mesh_shader : require

// Shades with values that a mesh shader gives once per primitive: see spirv.mesh.swg.
layout(location = 0) in vec4 color;
layout(location = 6) perprimitiveEXT flat in uvec2 tag;
layout(location = 7) perprimitiveEXT in Face { vec3 tint; float weight; } face;
layout(location = 0) out vec4 result;

void main()
{
    result = vec4(float(gl_PrimitiveID), float(tag.x), face.tint.y, face.weight);
}
