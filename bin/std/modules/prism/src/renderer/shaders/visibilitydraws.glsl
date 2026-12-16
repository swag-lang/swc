// What the passes of the visibility buffer read of the draws of the visibility pass
// (std.prism.028), inserted before the shaders that read them: the resolve permutations, and the
// software rasterization, its hardware tail and its merge (shaders/visibilityraster.comp).

// What the passes read of one draw of the visibility pass, then of each bucket of the instances
// culled on the GPU, as Prism.VisibilityDraw packs it.
struct VisibilityDraw
{
    uint instance;      // Draw record of its instance; for a bucket, the word of the culled buffer where its slots start.
    uint material;      // Material record.
    uint vertices;      // Buffer table entries of the first vertex stream, of the indices and of the second stream.
    uint indices;
    uint extras;
    uint extraStride;   // Floats per vertex of the second stream.
    uint group;         // Resolve permutation that shades it, zero when the forward pass does.
    uint firstChunk;    // First chunk of its triangles in a software-rasterized frame; for a bucket, of the triangles of its first instance or cluster.
    uint triangles;     // Triangles of its primitive; for a bucket of clusters, the most of a cluster.
    uint flags;         // VisibilityMirrored, VisibilityDoubleSided, VisibilitySoftware.
    uint firstEntry;    // Of a bucket, the first identifier of its instances or clusters past the CPU draws.
    uint commands;      // Of a bucket of clusters, the word of the culled buffer where the arguments of its draws start; zero otherwise.
    uint live;          // Of a bucket, the word of the culled buffer that counts its instances or clusters.
    uint unused0;
    uint unused1;
    uint unused2;
};

// Identifiers past the CPU draws of one block of the lookup of their bucket (Prism.VisibilityPass.LookupBlock).
const uint VisibilityLookupBlock = 64u;

const uint VisibilityMirrored    = 1u;     // Front faces wind clockwise on screen.
const uint VisibilityDoubleSided = 2u;     // Back faces are drawn.
const uint VisibilitySoftware    = 4u;     // A bucket whose first lists the software rasterization draws.

PRISM_BUFFER(VisibilityDraws) { VisibilityDraw draws[]; } PRISM_BUFFER_INSTANCE(prismVisibilityDraws);
PRISM_BUFFER(VisibilityFloats) { float values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityFloats);
PRISM_BUFFER(VisibilityWords) { uint values[]; } PRISM_BUFFER_INSTANCE(prismVisibilityWords);

// The 64-bit visibility buffer of a software-rasterized frame, one texel per pixel, read as two
// words: the payload in X, the depth bits in Y. The smallest texel is the nearest surface.
PRISM_BUFFER(VisibilityTexels) { uvec2 texels[]; } PRISM_BUFFER_INSTANCE(prismVisibilityTexels);

// Floats of one vertex of the first stream: position, normal, first coordinates, tangent.
const uint VisibilityVertexFloats = 12u;

// Triangles of one chunk, and the payload of a texel: the chunk, the triangle in the chunk, then
// the face seen, in 25, 6 and 1 bits. An empty texel holds all ones. The payload of the last
// chunk's last triangle seen from the back, which no chunk takes, names the surface the
// visibility texture holds at the pixel: an instance culled on the GPU, which keeps the hardware.
const uint VisibilityChunkTriangles = 64u;
const uint VisibilityEmpty          = 0xFFFFFFFFu;
const uint VisibilityCulled         = 0xFFFFFFFEu;

uint visibilityPayload(uint chunk, uint triangle, bool front)
{
    return (chunk << 7) | (triangle << 1) | (front ? 1u : 0u);
}

// What a texel of the 64-bit visibility buffer names.
struct VisibilityTexel
{
    uint position;     // The draw, as its position in the visibility pass, or the identifier of an instance or cluster of a bucket.
    uint triangle;     // The triangle in the draw, or in the instance or cluster.
    bool front;
};

// Returns the chunks of each instance or cluster of the bucket `draw`.
uint visibilityEntryChunks(VisibilityDraw draw)
{
    return (draw.triangles + VisibilityChunkTriangles - 1u) / VisibilityChunkTriangles;
}

// Returns the bucket record, among the `buckets` that follow the `cpuDraws` draws of `draws`,
// of chunk `chunk` past the chunks of the CPU draws, with the position of its instance or cluster
// in the bucket and the first triangle of the chunk in it. The chunks of the buckets follow each
// other, in the order of the buckets, those of each instance or cluster together.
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

// Decodes the payload `payload` with the chunk table `chunks` and the draws `draws`. The chunks
// from `bucketChunk` on name the instances and clusters of the `buckets` buckets past the
// `cpuDraws` CPU draws, by their identifiers (Prism.VisibilityPass).
VisibilityTexel visibilityTexel(uint payload, uint chunks, uint draws, uint cpuDraws, uint bucketChunk, uint buckets)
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
        result.position = cpuDraws + draw.firstEntry + index;
        result.triangle = firstTriangle + local;
        return result;
    }

    result.position = prismBuffer(prismVisibilityWords, chunks).values[chunk];
    uint first      = prismBuffer(prismVisibilityDraws, draws).draws[result.position].firstChunk;
    result.triangle = (chunk - first) * VisibilityChunkTriangles + local;
    return result;
}
