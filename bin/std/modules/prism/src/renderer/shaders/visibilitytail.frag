// Fragment stage of the hardware tail of a software-rasterized visibility buffer (std.prism.028),
// inserted after visibilitydraws.glsl: stores the draw and the triangle as the visibility pass
// does (forward.frag). The tail draws both faces; the faces its draws would cull are discarded.

PRISM_PUSH_CONSTANTS
{
    uint frameRecord;
    uint drawTable;
    uint draws;         // Buffer table entry of the draws of the visibility pass.
    uint chunks;
    uint tail;
    uint culledIds;
    uint culled;
    uint buckets;
    uint bucketChunk;
    uint entries;
} push;

layout(location = 0) flat in uint tailPosition;
layout(location = 1) flat in uint tailTriangle;
layout(location = 2) flat in uint tailFlags;
layout(location = 0) out uvec2 visibility;

void main()
{
    uint flags = tailFlags;
    bool front = gl_FrontFacing != ((flags & VisibilityMirrored) != 0u);
    if (!front && (flags & VisibilityDoubleSided) == 0u)
        discard;

    visibility = uvec2(((tailPosition + 1u) << 1) | (front ? 1u : 0u), tailTriangle);
}
