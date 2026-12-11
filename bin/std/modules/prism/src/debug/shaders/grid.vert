#version 450

// One triangle covers the viewport; the fragment shader finds the ground plane behind each pixel.
out vec2 ndc;

void main()
{
    vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2) * 2.0 - 1.0;
    ndc         = corner;
    gl_Position = vec4(corner, 0.0, 1.0);
}
