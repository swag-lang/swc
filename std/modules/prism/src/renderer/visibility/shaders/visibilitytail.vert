// Vertex stage of the hardware tail of a software-rasterized visibility buffer (std.prism.028,
// Prism.VisibilityRaster), inserted after visibilitydraws.glsl: the triangles the software
// rasterization left to the hardware, three vertices each, fetched from the storage entries of
// their primitives, or of the instances and clusters of the buckets the GPU culled or cut, and
// placed as forward.vert places them. With VISIBILITY_TAIL_MASKED, the masked triangles, whose
// first texture coordinates and material go to the alpha test of the fragment stage.

PRISM_PUSH_CONSTANTS
{
    uint frameRecord;   // Buffer table entry of the frame record, whose first member is the view-projection.
    uint drawTable;     // Of the draw records.
    uint draws;         // Of the draws of the visibility pass.
    uint chunks;        // Of the draw position of each chunk.
    uint tail;          // Of the hardware tail: draw arguments, then a triangle per entry.
    uint culledIds;     // CPU draws, after which come the bucket records.
    uint culled;        // Of the culled buffer.
    uint buckets;       // Bucket records.
    uint bucketChunk;   // First chunk of the buckets.
    uint entries;       // Entries of the first lists.
    uint materialTable; // Of the material records, whose alpha the masked triangles test.
    uint capacity;      // Entries of the tail, the masked triangles from the last one down.
} push;

PRISM_BUFFER(VisibilityFrames) { mat4 viewProjection; } PRISM_BUFFER_INSTANCE(prismVisibilityFrames);

struct DrawRecord
{
    mat4 model;
    mat3 normalMatrix;
    uvec4 deformation;
};

PRISM_BUFFER(DrawRecords) { DrawRecord records[]; } PRISM_BUFFER_INSTANCE(prismDrawTables);

invariant gl_Position;

// The draw of the triangle, as its position in the visibility pass or the identifier of an
// instance or cluster of a bucket, the triangle in it, and the flags of its draw.
layout(location = 0) flat out uint tailPosition;
layout(location = 1) flat out uint tailTriangle;
layout(location = 2) flat out uint tailFlags;
#ifdef VISIBILITY_TAIL_MASKED
layout(location = 3) flat out uint tailMaterial;
layout(location = 4) out vec2 tailTexCoord;
#endif

void main()
{
#ifdef VISIBILITY_TAIL_MASKED
    uint slot = push.capacity - 1u - uint(gl_VertexIndex) / 3u;
#else
    uint slot = uint(gl_VertexIndex) / 3u;
#endif
    uint entry = prismBuffer(prismVisibilityWords, push.tail).values[VisibilityTailHeader + slot];
    uint chunk = entry / VisibilityChunkTriangles;
    uint local = entry % VisibilityChunkTriangles;

    VisibilityDraw draw;
    uint           instance;
    uint           firstIndex = 0u;
    if (chunk >= push.bucketChunk)
    {
        uint index;
        uint firstTriangle;
        uint triangles;
        draw = visibilityBucketChunk(chunk, push.draws, push.culledIds, push.buckets, index, firstTriangle);
        visibilityBucketEntry(draw, index, push.culled, instance, firstIndex, triangles);
        tailPosition = push.culledIds + visibilityBucketId(draw, index, push.entries);
        tailTriangle = firstTriangle + local;
    }
    else
    {
        tailPosition = prismBuffer(prismVisibilityWords, push.chunks).values[chunk];
        draw         = prismBuffer(prismVisibilityDraws, push.draws).draws[tailPosition];
        instance     = draw.instance;
        firstIndex   = draw.firstIndex;
        tailTriangle = (chunk - draw.firstChunk) * VisibilityChunkTriangles + local;
    }

    uint corner = tailTriangle * 3u + uint(gl_VertexIndex) % 3u;
    tailFlags = draw.flags;
#ifdef VISIBILITY_TAIL_MASKED
    tailMaterial = draw.material;
    tailTexCoord = visibilityCornerTexCoord(draw, firstIndex, corner);
#endif
    vec3 vertex = visibilityCornerPosition(draw, firstIndex, corner);
    mat4 model  = prismBuffer(prismDrawTables, push.drawTable).records[instance].model;
    vec4 world  = visibilityTransform(model, vec4(vertex, 1.0));
    gl_Position = visibilityTransform(prismBuffer(prismVisibilityFrames, push.frameRecord).viewProjection, world);
}
