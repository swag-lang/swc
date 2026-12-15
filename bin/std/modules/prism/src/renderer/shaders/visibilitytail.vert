// Vertex stage of the hardware tail of a software-rasterized visibility buffer (std.prism.028,
// Prism.VisibilityRaster), inserted after visibilitydraws.glsl: the triangles the software
// rasterization left to the hardware, three vertices each, fetched from the storage entries of
// their primitives and placed as forward.vert places them.

PRISM_PUSH_CONSTANTS
{
    uint frameRecord;   // Buffer table entry of the frame record, whose first member is the view-projection.
    uint drawTable;     // Of the draw records.
    uint draws;         // Of the draws of the visibility pass.
    uint chunks;        // Of the draw position of each chunk.
    uint tail;          // Of the hardware tail: draw arguments, then a triangle per entry.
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

// The draw of the triangle, as its position in the visibility pass, and the triangle in the draw.
layout(location = 0) flat out uint tailPosition;
layout(location = 1) flat out uint tailTriangle;

void main()
{
    uint entry = prismBuffer(prismVisibilityWords, push.tail).values[4u + uint(gl_VertexIndex) / 3u];
    uint chunk = entry / VisibilityChunkTriangles;
    tailPosition = prismBuffer(prismVisibilityWords, push.chunks).values[chunk];

    VisibilityDraw draw = prismBuffer(prismVisibilityDraws, push.draws).draws[tailPosition];
    tailTriangle = (chunk - draw.firstChunk) * VisibilityChunkTriangles + entry % VisibilityChunkTriangles;

    uint corner = prismBuffer(prismVisibilityWords, draw.indices).values[tailTriangle * 3u + uint(gl_VertexIndex) % 3u];
    uint base   = corner * VisibilityVertexFloats;
    vec3 vertex = vec3(prismBuffer(prismVisibilityFloats, draw.vertices).values[base],
                       prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 1u],
                       prismBuffer(prismVisibilityFloats, draw.vertices).values[base + 2u]);
    mat4 model  = prismBuffer(prismDrawTables, push.drawTable).records[draw.instance].model;
    vec4 world  = model * vec4(vertex, 1.0);
    gl_Position = prismBuffer(prismVisibilityFrames, push.frameRecord).viewProjection * world;
}
