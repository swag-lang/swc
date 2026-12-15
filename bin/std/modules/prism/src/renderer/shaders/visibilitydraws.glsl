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
    uint firstChunk;    // First chunk of its triangles in a software-rasterized frame.
    uint triangles;     // Triangles of its primitive.
    uint flags;         // VisibilityMirrored, VisibilityDoubleSided.
    uint firstEntry;    // Of a bucket, the first identifier of its instances or clusters past the CPU draws.
    uint commands;      // Of a bucket of clusters, the word of the culled buffer where the arguments of its draws start; zero otherwise.
};

// Identifiers past the CPU draws of one block of the lookup of their bucket (Prism.VisibilityPass.LookupBlock).
const uint VisibilityLookupBlock = 64u;

const uint VisibilityMirrored    = 1u;     // Front faces wind clockwise on screen.
const uint VisibilityDoubleSided = 2u;     // Back faces are drawn.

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
    uint position;     // The draw, as its position in the visibility pass.
    uint triangle;     // The triangle in the draw.
    bool front;
};

// Decodes the payload `payload` with the chunk table `chunks` and the draws `draws`.
VisibilityTexel visibilityTexel(uint payload, uint chunks, uint draws)
{
    uint chunk = payload >> 7;
    VisibilityTexel result;
    result.position = prismBuffer(prismVisibilityWords, chunks).values[chunk];
    uint first      = prismBuffer(prismVisibilityDraws, draws).draws[result.position].firstChunk;
    result.triangle = (chunk - first) * VisibilityChunkTriangles + ((payload >> 1) & 63u);
    result.front    = (payload & 1u) != 0u;
    return result;
}
