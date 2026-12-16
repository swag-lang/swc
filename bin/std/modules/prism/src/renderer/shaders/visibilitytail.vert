// Vertex stage of the hardware tail of a software-rasterized visibility buffer (std.prism.028,
// Prism.VisibilityRaster), inserted after visibilitydraws.glsl: the triangles the software
// rasterization left to the hardware, three vertices each, fetched from the storage entries of
// their primitives, or of the instances and clusters of the buckets the GPU culled or cut, and
// placed as forward.vert places them.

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

void main()
{
    uint entry = prismBuffer(prismVisibilityWords, push.tail).values[4u + uint(gl_VertexIndex) / 3u];
    uint chunk = entry / VisibilityChunkTriangles;
    uint local = entry % VisibilityChunkTriangles;

    VisibilityDraw draw;
    uint           instance;
    uint           firstIndex = 0u;
    if (chunk >= push.bucketChunk)
    {
        uint index;
        uint firstTriangle;
        draw     = visibilityBucketChunk(chunk, push.draws, push.culledIds, push.buckets, index, firstTriangle);
        instance = prismBuffer(prismVisibilityWords, push.culled).values[draw.instance + index];
        if (draw.commands != 0u)
            firstIndex = prismBuffer(prismVisibilityWords, push.culled).values[draw.commands + index * 5u + 2u];

        tailPosition = push.culledIds + draw.firstEntry + index;
        tailTriangle = firstTriangle + local;
    }
    else
    {
        tailPosition = prismBuffer(prismVisibilityWords, push.chunks).values[chunk];
        draw         = prismBuffer(prismVisibilityDraws, push.draws).draws[tailPosition];
        instance     = draw.instance;
        tailTriangle = (chunk - draw.firstChunk) * VisibilityChunkTriangles + local;
    }

    tailFlags = draw.flags;
    uint corner = prismBuffer(prismVisibilityWords, draw.indices).values[firstIndex + tailTriangle * 3u + uint(gl_VertexIndex) % 3u];
    uint base   = corner * VisibilityVertexFloats;
    vec3 vertex = vec3(prismBuffer(prismVisibilityFloats, draw.vertices).values[base],
                       prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 1u],
                       prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 2u]);
    mat4 model  = prismBuffer(prismDrawTables, push.drawTable).records[instance].model;
    vec4 world  = model * vec4(vertex, 1.0);
    gl_Position = prismBuffer(prismVisibilityFrames, push.frameRecord).viewProjection * world;
}
