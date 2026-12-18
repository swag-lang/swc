// Fragment stage of the hardware tail of a software-rasterized visibility buffer (std.prism.028),
// inserted after visibilitydraws.glsl: stores the draw and the triangle as the visibility pass
// does (forward.frag). The tail draws both faces; the faces its draws would cull are discarded.
// With VISIBILITY_TAIL_MASKED, so are the pixels of masked triangles that fail the alpha test,
// which samples their maps as the visibility pass does, with the level bias of the frame.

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
    uint materialTable;
    uint capacity;
} push;

#ifdef VISIBILITY_TAIL_MASKED
// The frame record (prelude.glsl), up to the level bias of the material maps in the W of `viewport`.
PRISM_BUFFER(VisibilityFrames)
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    vec4 cameraPosition;
    vec4 lightDirection;
    vec4 lightColor;
    vec4 exposure;
    vec4 viewport;
} PRISM_BUFFER_INSTANCE(prismVisibilityFrames);

layout(location = 3) flat in uint tailMaterial;
layout(location = 4) in vec2 tailTexCoord;
#endif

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

#ifdef VISIBILITY_TAIL_MASKED
    float levelBias = prismBuffer(prismVisibilityFrames, push.frameRecord).viewport.w;
    if (!visibilityMaskCovers(push.materialTable, tailMaterial, tailTexCoord, vec2(0.0), vec2(0.0), levelBias))
        discard;
#endif

    visibility = uvec2(((tailPosition + 1u) << 1) | (front ? 1u : 0u), tailTriangle);
}
