#version 450

// Covers a mark, with an antialiased edge for the lines and the blended marks. A line is drawn
// twice: its core, which stores its depth, then its edge, blended over what lies behind.
layout(push_constant) uniform MarkPush
{
    mat4  toClip;
    vec4  baseColor;
    vec4  emission;
    vec4  view;
    float size;
    uint  vertices;
    uint  flags;
    uint  instance;
} pc;

const uint LinesFlag   = 1u;
const uint OpaqueFlag  = 4u;
const uint EdgeFlag    = 8u;       // Only the edge of an opaque line.
const uint PickingFlag = 16u;

layout(location = 0) in vec4 vColor;
layout(location = 1) noperspective in vec2 vOffset;
layout(location = 2) noperspective in float vSize;

layout(location = 0) out vec4 fragment;

void main()
{
    // Marks thinner than a pixel cover one pixel; lines are also dimmed by their width.
    float coverage = max(vSize, 1.0) * 0.5 + 0.5 - length(vOffset);
    if (vColor.a <= 1.0 / 512.0 || vColor.a < pc.emission.w)
        discard;

    if ((pc.flags & PickingFlag) != 0u)
    {
        if (coverage < 0.5)
            discard;

        // Two exact 16-bit halves preserve the instance slot through float attachments.
        fragment = vec4(gl_FragCoord.z, float(pc.instance & 0xFFFFu), float(pc.instance >> 16), 1.0);
        return;
    }

    coverage    = clamp(coverage, 0.0, 1.0);
    float alpha = vColor.a;
    if ((pc.flags & OpaqueFlag) != 0u)
    {
        if ((pc.flags & LinesFlag) == 0u)
        {
            // The square of a pixel-sized point has no round edge to soften.
            if (coverage < 0.5)
                discard;
            fragment = vec4(vColor.rgb, 1.0);
            return;
        }

        coverage *= min(vSize, 1.0);
        bool edge = coverage < 1.0;
        if (edge != ((pc.flags & EdgeFlag) != 0u))
            discard;
        alpha = 1.0;
    }

    alpha *= coverage;
    if (alpha <= 1.0 / 512.0)
        discard;
    fragment = vec4(vColor.rgb * alpha, alpha);
}
