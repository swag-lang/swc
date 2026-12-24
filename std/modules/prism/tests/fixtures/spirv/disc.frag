#version 450
// A lane that discards keeps feeding the derivatives of its neighbors.
layout(location = 0) in float v;
layout(location = 0) out vec4 color;

void main()
{
    if (v < 0.0) discard;
    color = vec4(dFdx(v), dFdy(v), v * 2.0, 1.0);
}
