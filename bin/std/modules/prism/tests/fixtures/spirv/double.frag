#version 460
// Three components of 64 bits take two locations.
layout(location = 0) flat in dvec3 a;
layout(location = 0) out vec4 color;
void main() { color = vec4(a, float(a.x * a.z)); }
