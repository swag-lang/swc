// Covers the pixels within half the width of a line, with an antialiased edge.
layout(location = 0) in vec4 vColor;
layout(location = 1) in vec3 vWorld;
layout(location = 2) noperspective in float vAcross;
layout(location = 3) flat in float vWidth;
layout(location = 4) flat in float vFade;

layout(location = 0) out vec4 fragment;

void main()
{
    // Lines thinner than a pixel cover one pixel, dimmed by their width.
    float coverage = clamp(max(vWidth, 1.0) * 0.5 + 0.5 - abs(vAcross), 0.0, 1.0) * min(vWidth, 1.0);
    coverage       = distanceFade(coverage, vWorld, vFade);
    if (coverage * vColor.a <= 1.0 / 512.0)
        discard;
    fragment = storedColor(vColor, coverage);
}
