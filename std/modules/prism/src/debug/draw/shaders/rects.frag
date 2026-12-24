// Fills a rectangle with its color.
layout(location = 0) flat in vec4 vColor;
layout(location = 1) flat in vec3 vWorld;
layout(location = 2) flat in float vFade;
layout(location = 3) in vec2 vLocal;
layout(location = 4) flat in vec3 vBox;

layout(location = 0) out vec4 fragment;

void main()
{
    float edge = 1.0;
    if (vBox.z > 0.0)
    {
        vec2 halfSize = vBox.xy * 0.5;
        float radius  = min(vBox.z, min(halfSize.x, halfSize.y));
        vec2 delta    = abs(vLocal - halfSize) - (halfSize - radius);
        float distance = length(max(delta, 0.0)) + min(max(delta.x, delta.y), 0.0) - radius;
        edge = clamp(0.5 - distance, 0.0, 1.0);
    }

    float coverage = distanceFade(edge, vWorld, vFade);
    if (coverage * vColor.a <= 1.0 / 512.0)
        discard;
    fragment = storedColor(vColor, coverage);
}
