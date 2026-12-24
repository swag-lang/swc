// Copies the depths each page slot drew into its tile of the staging texture to the tile of its
// physical page in the pool (Prism.VirtualShadowMaps): two triangles, six vertices, per slot,
// placed by the slot table the allocation wrote, and none for an empty slot. `select` picks the
// slots and the way: every slot, staging to pool; the full slots alone, staging to pool, which
// saves the static depths of their pages; or the moving slots alone, pool to staging, which
// starts their tiles from those static depths. The vertex stage
// defines VIRTUAL_COPY_VERTEX, the fragment stage VIRTUAL_COPY_FRAGMENT. With
// VIRTUAL_COPY_FILTERS, the copy takes the tints of the staging filters to a filter pool, whose
// tiles are VSM_FILTER_TEXELS across.

PRISM_PUSH_CONSTANTS
{
    uvec4 copy;       // State buffer, source texture, pages across the pool, slots across the staging texture.
    uvec4 select;     // Slots and way (VSM_COPY_*), then the texels across and down the target.
} prismPush;

const uint VSM_COPY_ALL    = 0u;
const uint VSM_COPY_FULL   = 1u;
const uint VSM_COPY_MOVING = 2u;

#ifdef VIRTUAL_COPY_FILTERS
#define VSM_COPY_TEXELS VSM_FILTER_TEXELS
#else
#define VSM_COPY_TEXELS VSM_PAGE_TEXELS
#endif

#ifdef VIRTUAL_COPY_VERTEX
PRISM_BUFFER(VirtualWords) { uint words[]; } PRISM_BUFFER_INSTANCE(virtualWords);

layout(location = 0) flat out ivec2 offset;     // From a texel of the pool to its texel of the staging texture.

void main()
{
    uint slot     = uint(gl_VertexIndex) / 6u;
    uint physical = prismBuffer(virtualWords, prismPush.copy.x).words[VSM_SLOTS + slot * 4u];
    bool moving   = (prismBuffer(virtualWords, prismPush.copy.x).words[VSM_SLOTS + slot * 4u + 1u] & VSM_MOVING_SLOT) != 0u;
    uint select   = prismPush.select.x;
    offset = ivec2(0);
    if (physical == 0u || (select == VSM_COPY_MOVING && !moving) || (select == VSM_COPY_FULL && moving))
    {
        gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
        return;
    }

    physical -= 1u;
    uint  across  = prismPush.copy.z;
    ivec2 tile    = ivec2(int(physical % across), int(physical / across)) * VSM_COPY_TEXELS;
    ivec2 staging = ivec2(int(slot % prismPush.copy.w), int(slot / prismPush.copy.w)) * VSM_COPY_TEXELS;
    int   corner  = gl_VertexIndex % 6;
    vec2  unit    = vec2(corner == 1 || corner == 2 || corner == 4 ? 1.0 : 0.0, corner == 2 || corner == 4 || corner == 5 ? 1.0 : 0.0);
    ivec2 target  = select == VSM_COPY_MOVING ? staging : tile;
    ivec2 source  = select == VSM_COPY_MOVING ? tile : staging;
    vec2  texels  = vec2(target) + unit * float(VSM_COPY_TEXELS);
    offset      = source - target;
    gl_Position = vec4(texels / vec2(prismPush.select.yz) * 2.0 - 1.0, 0.0, 1.0);
}
#endif

#ifdef VIRTUAL_COPY_FRAGMENT
layout(location = 0) flat in ivec2 offset;

#ifdef VIRTUAL_COPY_FILTERS
layout(location = 0) out vec4 fragment;

void main()
{
    fragment = texelFetch(prismTextures2D[nonuniformEXT(prismPush.copy.y)], ivec2(gl_FragCoord.xy) + offset, 0);
}
#else
void main()
{
    gl_FragDepth = texelFetch(prismTextures2D[nonuniformEXT(prismPush.copy.y)], ivec2(gl_FragCoord.xy) + offset, 0).x;
}
#endif
#endif
