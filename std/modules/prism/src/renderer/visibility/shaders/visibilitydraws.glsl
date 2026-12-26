// What the passes of the visibility buffer read of the draws of the visibility pass
// (std.prism.028), inserted before the shaders that read them: the resolve permutations, and the
// software rasterization, its hardware tail and its merge (shaders/visibilityraster.comp).

// What the passes read of one draw of the visibility pass, then of each bucket of the instances
// culled on the GPU, as Prism.VisibilityDraw packs it.
struct VisibilityDraw
{
    uint instance;      // Draw record of its instance; for a bucket, the word of the culled buffer where its slots start.
    uint material;      // Material record.
    uint vertices;      // Buffer table entries of the first vertex stream, of the indices and of the second stream; for a bucket of clusters, of the words of its chunk of the page pool.
    uint indices;
    uint extras;
    uint extraStride;   // Floats per vertex of the second stream.
    uint group;         // Resolve permutation that shades it, zero when the forward pass does.
    uint firstChunk;    // First chunk of its triangles in a software-rasterized frame; for a bucket, of the triangles of its first instance or cluster.
    uint triangles;     // Triangles of its primitive; for a bucket of clusters, the most of a cluster.
    uint flags;         // VisibilityMirrored, VisibilityDoubleSided, VisibilitySoftware, VisibilitySecond, VisibilityMasked.
    uint firstEntry;    // Of a bucket, the first identifier of its instances or clusters past the CPU draws.
    uint commands;      // Of a bucket of clusters, the word of the culled buffer where the arguments of its draws start; zero otherwise.
    uint live;          // Of a bucket, the word of the culled buffer that counts its instances or clusters.
    uint capacity;      // Of a bucket, the most instances or clusters a list of it holds.
    uint secondLive;    // Of a bucket with occlusion, the word that counts its second list,
    uint secondList;    // and the word where the slots of its instances, or the arguments of its clusters' draws, start.
    uint firstIndex;    // First index of its triangles: that of the level of detail it draws, zero for the buffers of its primitive.
    uint meshTail;      // Of a bucket of clusters whose large clusters the mesh stages draw, its list in the mesh tail, past the first word; zero for none.
    uint unused0;
    uint unused1;
};

// Identifiers past the CPU draws of one block of the lookup of their bucket (Prism.VisibilityPass.LookupBlock).
const uint VisibilityLookupBlock = 64u;

const uint VisibilityMirrored    = 1u;     // Front faces wind clockwise on screen.
const uint VisibilityDoubleSided = 2u;     // Back faces are drawn.
const uint VisibilitySoftware    = 4u;     // A bucket whose first list the software rasterization draws,
const uint VisibilitySecond      = 8u;     // and whose second list it draws too.
const uint VisibilityMasked      = 16u;    // Its material tests its alpha against a cutoff.

PRISM_BUFFER(VisibilityDraws) { VisibilityDraw draws[]; } PRISM_BUFFER_INSTANCE(prismVisibilityDraws);
PRISM_BUFFER(VisibilityFloats) { float values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityFloats);
PRISM_BUFFER(VisibilityWords) { uint values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityWords);

// The 64-bit visibility buffer of a software-rasterized frame, one texel per pixel, read as two
// words: the payload in X, the depth bits in Y. The smallest texel is the nearest surface.
PRISM_BUFFER(VisibilityTexels) { uvec2 texels[]; } PRISM_BUFFER_INSTANCE(prismVisibilityTexels);

// The surface of each pixel as the classification decodes it (Prism.VisibilityTiles): the
// position of its draw or bucket record, the draw record of its instance, the first index of its
// triangle, then its resolve permutation above the bit of the face seen, zero for none.
PRISM_BUFFER(VisibilityDecoded) { uvec4 pixels[]; } PRISM_BUFFER_INSTANCE(prismVisibilityDecoded);

// Floats of one vertex of the first stream: position, normal, first coordinates, tangent.
const uint VisibilityVertexFloats = 12u;

// Triangles of one chunk, and the payload of a texel: the chunk, the triangle in the chunk, then
// the face seen, in 25, 6 and 1 bits. An empty texel holds all ones. The payload of the last
// chunk's last triangle seen from the back, which no chunk takes, names the surface the
// visibility texture holds at the pixel: an instance culled on the GPU, which keeps the hardware.
const uint VisibilityChunkTriangles = 64u;
const uint VisibilityEmpty          = 0xFFFFFFFFu;
const uint VisibilityCulled         = 0xFFFFFFFEu;

// The hardware tail of a software-rasterized frame, in words: the arguments of the indirect draw
// of its opaque triangles, then of its masked ones, then a triangle per entry of its capacity, the
// opaque ones from the first entry up and the masked ones from the last entry down; then the
// first group of each bucket in the dispatch of the opaque buckets, and in that of the masked ones,
// then the lists of the mesh tail.
const uint VisibilityTailHeader = 8u;

uint visibilityPayload(uint chunk, uint triangle, bool front)
{
    return (chunk << 7) | (triangle << 1) | (front ? 1u : 0u);
}

// Returns the chunks of each instance or cluster of the bucket `draw`.
uint visibilityEntryChunks(VisibilityDraw draw)
{
    return (draw.triangles + VisibilityChunkTriangles - 1u) / VisibilityChunkTriangles;
}

// Returns the groups of the software rasterization of each instance or cluster of the bucket
// `draw`: one per chunk of an instance, one per cluster, which one raster draws whole.
uint visibilityEntryGroups(VisibilityDraw draw)
{
    return draw.commands != 0u ? 1u : visibilityEntryChunks(draw);
}

// The list of the mesh tail of a bucket of clusters (Prism.VisibilityRaster): the arguments of its
// task draw, the count of its clusters, then their indexed arguments, five words each, and their
// instance slots, as many as the bucket holds. Each task workgroup takes 32 of its clusters.
const uint VisibilityMeshTailCount    = 3u;
const uint VisibilityMeshTailHeader   = 4u;
const uint VisibilityMeshTaskClusters = 32u;

// Returns the word of the list of the mesh tail of bucket `draw` in a tail of `capacity`
// triangles and `buckets` bucket records: the lists follow the first group of each bucket.
uint visibilityMeshTailList(uint capacity, uint buckets, VisibilityDraw draw)
{
    return VisibilityTailHeader + capacity + 2u * (buckets + 1u) + draw.meshTail - 1u;
}

// Returns the draw record, the first index and the triangles of entry `index` of the chunks of
// bucket `draw`, whose lists lie in the culled buffer `culled`. A cluster's entry is its place in
// the first list, where the second phase also appends it, and its first index the corner address
// of its page, the vertex offset of its draw; an instance's entries past the capacity name its
// second list. An instance of a bucket of a classic level starts at the level's first index.
void visibilityBucketEntry(VisibilityDraw draw, uint index, uint culled, out uint instance, out uint firstIndex, out uint triangles)
{
    firstIndex = draw.firstIndex;
    triangles  = draw.triangles;
    if (draw.commands != 0u)
    {
        uint command = draw.commands + index * 5u;
        instance   = prismBuffer(prismVisibilityWords, culled).values[draw.instance + index];
        triangles  = prismBuffer(prismVisibilityWords, culled).values[command] / 3u;
        firstIndex = prismBuffer(prismVisibilityWords, culled).values[command + 3u];
    }
    else if (index >= draw.capacity)
    {
        instance = prismBuffer(prismVisibilityWords, culled).values[draw.secondList + index - draw.capacity];
    }
    else
    {
        instance = prismBuffer(prismVisibilityWords, culled).values[draw.instance + index];
    }
}

// Returns `transform * v`, as the vertex stage of the forward passes rounds it (strictTransform in prelude.glsl).
vec4 visibilityTransform(mat4 transform, vec4 v)
{
#ifdef PRISM_BESIDE_SWAG
    precise vec4 last   = transform[3] * v.w;
    precise vec4 first  = fma(transform[2], vec4(v.z), last);
    precise vec4 second = fma(transform[1], vec4(v.y), first);
    precise vec4 result = fma(transform[0], vec4(v.x), second);
#else
    precise vec4 result = transform * v;
#endif
    return result;
}

// Returns the local position of corner `corner` past the first index `firstIndex` of draw `draw`:
// of its vertex stream, or for a bucket of clusters of the packed page whose corner address
// `firstIndex` is (clusterpage.glsl).
vec3 visibilityCornerPosition(VisibilityDraw draw, uint firstIndex, uint corner)
{
    if (draw.commands != 0u)
        return clusterPageCornerPosition(draw.vertices, firstIndex, corner);

    uint base = prismBuffer(prismVisibilityWords, draw.indices).values[firstIndex + corner] * VisibilityVertexFloats;
    return vec3(prismBuffer(prismVisibilityFloats, draw.vertices).values[base],
                prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 1u],
                prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 2u]);
}

// Returns the first texture coordinates of corner `corner` past the first index `firstIndex` of
// draw `draw`, as visibilityCornerPosition finds the corner.
vec2 visibilityCornerTexCoord(VisibilityDraw draw, uint firstIndex, uint corner)
{
    if (draw.commands != 0u)
    {
        uint page = firstIndex >> ClusterPageCornerBits;
        uint vertex = clusterPageIndex(draw.vertices, page, (firstIndex & ClusterPageCornerMask) + corner);
        return clusterPageVertex(draw.vertices, page, vertex).texCoord;
    }

    uint base = prismBuffer(prismVisibilityWords, draw.indices).values[firstIndex + corner] * VisibilityVertexFloats + 6u;
    return vec2(prismBuffer(prismVisibilityFloats, draw.vertices).values[base],
                prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 1u]);
}

// A triangle with no finite geometric normal cannot supply a resolved surface.
bool visibilityFiniteArea(vec3 normal)
{
    return any(notEqual(normal, vec3(0.0))) && !any(isnan(normal)) && !any(isinf(normal));
}

// The barycentrics of a pixel in its triangle and their even-to-odd quad derivatives.
struct VisibilityBarycentrics
{
    vec3 lambda;
    vec3 ddx;
    vec3 ddy;
    bool valid;
};

// Returns the perspective-correct barycentrics at `ndc` of the triangle of clip positions `c0`,
// `c1` and `c2`, and their change over one pixel of a `size` view: the analytic derivatives of
// Schied and Dachsbacher, "Deferred Attribute Interpolation for Memory-Efficient Deferred
// Shading" (2015), as the visibility buffer of The Forge evaluates them.
VisibilityBarycentrics visibilityBarycentrics(vec4 c0, vec4 c1, vec4 c2, vec2 ndc, vec2 size, vec2 quadStep)
{
    // The weights annihilate both rows of (clip.xy - ndc * clip.w).
    // Their cross product stays finite even for an original vertex on
    // the eye plane. The rasterizer clipped the triangle before shading.
    vec3 w = vec3(c0.w, c1.w, c2.w);
    vec3 x = vec3(c0.x, c1.x, c2.x) - ndc.x * w;
    vec3 y = vec3(c0.y, c1.y, c2.y) - ndc.y * w;
    vec3 area = cross(x, y);
    float total = dot(area, vec3(1.0));
    // Evaluate the opposite lane before perspective division. Report both derivatives
    // in even-to-odd order, as the forward pass does.
    vec3 dx = cross(y, w) * (2.0 * quadStep.x / size.x);
    vec3 dy = cross(w, x) * (2.0 * quadStep.y / size.y);
    float sumX = total + dot(dx, vec3(1.0));
    float sumY = total + dot(dy, vec3(1.0));

    VisibilityBarycentrics result;
    result.valid  = total != 0.0 && !isnan(total) && !isinf(total);
    result.lambda = result.valid ? area / total : vec3(1.0, 0.0, 0.0);
    // A neighbor on the projective horizon has no finite difference.
    result.ddx = sumX != 0.0 ? ((area + dx) / sumX - result.lambda) * quadStep.x : vec3(0.0);
    result.ddy = sumY != 0.0 ? ((area + dy) / sumY - result.lambda) * quadStep.y : vec3(0.0);
    return result;
}

#ifdef VISIBILITY_MASK_SAMPLE
// What the alpha test of a masked draw reads of its material record (material.glsl,
// Prism.MaterialRecord): the base color, the cutoff, and the maps of the base color and opacity.
struct VisibilityMaskMaterial
{
    vec4  baseColor;
    vec4  emissive;
    vec4  surface;
    vec4  dielectric;     // Index of refraction, specular factor, alpha cutoff, transmission.
    vec4  unused[8];
    vec4  textures[40];   // Two rows per texture slot: transform rows, coordinate set in the first W.
    uvec2 maps[20];       // Texture and sampler table entries of each texture slot.
};

PRISM_BUFFER(VisibilityMaskMaterials) { VisibilityMaskMaterial records[]; } PRISM_BUFFER_INSTANCE(prismVisibilityMaskMaterials);

#define VISIBILITY_MASK_RECORD prismBuffer(prismVisibilityMaskMaterials, table).records[material]

// Samples map `slot` of the record at the first coordinates `uv`, through the transform of the
// slot, as material.glsl reads it: VISIBILITY_MASK_SAMPLE(map, uv, dx, dy, bias) takes the
// transformed coordinates, their derivatives `dx` and `dy` one pixel right and down, and the
// level bias of the frame.
vec4 visibilityMaskMap(uint table, uint material, int slot, vec2 uv, vec2 dx, vec2 dy, float bias)
{
    vec4  row0 = VISIBILITY_MASK_RECORD.textures[slot * 2];
    vec4  row1 = VISIBILITY_MASK_RECORD.textures[slot * 2 + 1];
    uvec2 map  = VISIBILITY_MASK_RECORD.maps[slot];
    vec2  at   = vec2(dot(row0.xy, uv) + row0.z, dot(row1.xy, uv) + row1.z);
    vec2  atDx = vec2(dot(row0.xy, dx), dot(row1.xy, dx));
    vec2  atDy = vec2(dot(row0.xy, dy), dot(row1.xy, dy));
    return VISIBILITY_MASK_SAMPLE(prismTexture2D(none, map.x, map.y), at, atDx, atDy, bias);
}

// Reports whether material `material` of the material table `table`, masked, covers the surface
// of the first coordinates `uv`: whether its base color alpha, times its opacity map, is not below
// its cutoff, as the visibility pass tests it (forward.frag). The draws it rasterizes read one
// coordinate set and no vertex color (Prism.VisibilityRaster).
bool visibilityMaskCovers(uint table, uint material, vec2 uv, vec2 dx, vec2 dy, float bias)
{
    const int SlotBaseColor = 0;
    const int SlotOpacity   = 19;
    vec4 color = VISIBILITY_MASK_RECORD.baseColor;
    if (VISIBILITY_MASK_RECORD.maps[SlotBaseColor].x != 0u)
        color *= visibilityMaskMap(table, material, SlotBaseColor, uv, dx, dy, bias);
    if (VISIBILITY_MASK_RECORD.maps[SlotOpacity].x != 0u)
        color.a *= visibilityMaskMap(table, material, SlotOpacity, uv, dx, dy, bias).r;
    return !(color.a < VISIBILITY_MASK_RECORD.dielectric.z);
}
#endif

// Returns the identifier past the CPU draws of entry `index` of the chunks of bucket `draw`,
// whose first lists hold `entries` entries (Prism.VisibilityPass).
uint visibilityBucketId(VisibilityDraw draw, uint index, uint entries)
{
    if (draw.commands == 0u && index >= draw.capacity)
        return entries + draw.firstEntry + index - draw.capacity;

    return draw.firstEntry + index;
}

// Returns the bucket record, among the `buckets` that follow the `cpuDraws` draws of `draws`,
// of chunk `chunk` past the chunks of the CPU draws, with the entry of its instance or cluster in
// the bucket's chunks and the first triangle of the chunk in it. The chunks of the buckets follow
// each other, in the order of the buckets, those of each entry together.
VisibilityDraw visibilityBucketChunk(uint chunk, uint draws, uint cpuDraws, uint buckets, out uint index, out uint firstTriangle)
{
    uint low  = 0u;
    uint high = buckets - 1u;
    while (low < high)
    {
        uint middle = (low + high + 1u) / 2u;
        if (prismBuffer(prismVisibilityDraws, draws).draws[cpuDraws + middle].firstChunk <= chunk)
            low = middle;
        else
            high = middle - 1u;
    }

    VisibilityDraw draw     = prismBuffer(prismVisibilityDraws, draws).draws[cpuDraws + low];
    uint           per      = visibilityEntryChunks(draw);
    uint           relative = chunk - draw.firstChunk;
    index         = relative / per;
    firstTriangle = (relative % per) * VisibilityChunkTriangles;
    return draw;
}

// What a texel of the 64-bit visibility buffer names.
struct VisibilityTexel
{
    uint position;     // The draw, as its position in the visibility pass, or the identifier of an instance or cluster of a bucket.
    uint triangle;     // The triangle in the draw, or in the instance or cluster.
    bool front;
};

// Decodes the payload `payload` with the chunk table `chunks` and the draws `draws`. The chunks
// from `bucketChunk` on name the instances and clusters of the `buckets` buckets past the
// `cpuDraws` CPU draws, by their identifiers, the first lists holding `entries` entries
// (Prism.VisibilityPass).
VisibilityTexel visibilityTexel(uint payload, uint chunks, uint draws, uint cpuDraws, uint bucketChunk, uint buckets, uint entries)
{
    uint chunk = payload >> 7;
    uint local = (payload >> 1) & 63u;
    VisibilityTexel result;
    result.front = (payload & 1u) != 0u;
    if (chunk >= bucketChunk)
    {
        uint           index;
        uint           firstTriangle;
        VisibilityDraw draw = visibilityBucketChunk(chunk, draws, cpuDraws, buckets, index, firstTriangle);
        result.position = cpuDraws + visibilityBucketId(draw, index, entries);
        result.triangle = firstTriangle + local;
        return result;
    }

    result.position = prismBuffer(prismVisibilityWords, chunks).values[chunk];
    uint first      = prismBuffer(prismVisibilityDraws, draws).draws[result.position].firstChunk;
    result.triangle = (chunk - first) * VisibilityChunkTriangles + local;
    return result;
}
