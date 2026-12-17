// Copies the depths each page slot drew into its tile of the staging texture to the tile of its
// physical page in the pool (Prism.VirtualShadowMaps): two triangles, six vertices, per slot,
// placed by the slot table the allocation wrote, and none for an empty slot. The vertex stage
// defines VIRTUAL_COPY_VERTEX, the fragment stage VIRTUAL_COPY_FRAGMENT. With
// VIRTUAL_COPY_FILTERS, the copy takes the tints of the staging filters to a filter pool, whose
// tiles are VSM_FILTER_TEXELS across.

PRISM_PUSH_CONSTANTS
{
    uvec4 copy;     // State buffer, staging texture, pages across the pool, slots across the staging texture.
} prismPush;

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
    offset = ivec2(0);
    if (physical == 0u)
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
    vec2  texels  = vec2(tile) + unit * float(VSM_COPY_TEXELS);
    offset      = staging - tile;
    gl_Position = vec4(texels / float(across * uint(VSM_COPY_TEXELS)) * 2.0 - 1.0, 0.0, 1.0);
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
