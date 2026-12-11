// Covers the faces of a shape with their shaded color.
layout(location = 0) flat in vec4 vColor;
layout(location = 1) in vec3 vWorld;
layout(location = 2) flat in float vFade;

layout(location = 0) out vec4 fragment;

void main()
{
    float coverage = distanceFade(1.0, vWorld, vFade);
    if (coverage * vColor.a <= 1.0 / 512.0)
        discard;
    fragment = storedColor(vColor, coverage);
}
