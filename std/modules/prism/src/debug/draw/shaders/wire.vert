// Expands each edge of a shape into a line, as the line records do: the shape is the instance,
// its edges the six vertices of each of their quads.
layout(location = 0) out vec4 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) noperspective out float vAcross;          // Signed distance from the middle of the line, in pixels.
layout(location = 3) flat out float vWidth;
layout(location = 4) flat out float vFade;

void main()
{
    uint vertex          = uint(gl_VertexIndex);
    uint edge            = vertex / RecordVertices;
    uint corner          = vertex - edge * RecordVertices;
    uint index           = uint(gl_InstanceIndex);
    ShapeInstance shape  = loadShape(index);
    uvec4 style          = BLOCK_STYLE(index / BlockShapes);
    bool screen          = isScreen(style);
    vFade                = uintBitsToFloat(style.x);
    vColor               = shape.color;
    vWidth               = shape.width;

    vec3 a          = placeRecord(placeShape(shape, uintBitsToFloat(SHAPE_EDGE(edge * 2u).xyz)), screen);
    vec3 b          = placeRecord(placeShape(shape, uintBitsToFloat(SHAPE_EDGE(edge * 2u + 1u).xyz)), screen);
    LineCorner line = expandLine(a, b, shape.width, corner, screen);
    gl_Position     = line.position;
    vWorld          = line.world;
    vAcross         = line.across;
}
