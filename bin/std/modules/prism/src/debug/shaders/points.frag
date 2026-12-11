// Covers the shape of a point, with an antialiased edge.
layout(location = 0) in vec2 vLocal;
layout(location = 1) flat in vec4 vColor;
layout(location = 2) flat in vec3 vWorld;
layout(location = 3) flat in float vSize;
layout(location = 4) flat in uint vShape;
layout(location = 5) flat in float vFade;

layout(location = 0) out vec4 fragment;

void main()
{
    // Signed distance to the edge of the shape, in pixels, negative inside.
    float radius = vSize * 0.5;
    float edge;
    if (vShape == 1u)
        edge = length(vLocal) - radius;
    else if (vShape == 2u)
        edge = abs(length(vLocal) - radius * 0.75) - max(radius * 0.25, 0.75);
    else if (vShape == 3u)
        edge = (abs(vLocal.x) + abs(vLocal.y) - radius) * 0.70710678;
    else
        edge = max(abs(vLocal.x), abs(vLocal.y)) - radius;

    float coverage = distanceFade(clamp(0.5 - edge, 0.0, 1.0), vWorld, vFade);
    if (coverage * vColor.a <= 1.0 / 512.0)
        discard;
    fragment = storedColor(vColor, coverage);
}
