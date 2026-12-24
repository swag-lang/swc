#version 450

// One triangle covers the viewport at the far plane, where the depth was cleared.
void main()
{
    vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
    gl_Position = vec4(corner * 2.0 - 1.0, 1.0, 1.0);
}
