// Expands each line record into a quad that faces the screen, `width` pixels wide, from the
// part of the segment in front of the camera.
layout(location = 0) out vec4 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) noperspective out float vAcross;          // Signed distance from the middle of the line, in pixels.
layout(location = 3) flat out float vWidth;
layout(location = 4) flat out float vFade;

void main()
{
    uint vertex  = uint(gl_VertexIndex);
    uint segment = vertex / RecordVertices;
    uint corner  = vertex - segment * RecordVertices;
    uvec4 first  = RECORD(segment * 2u);
    uvec4 second = RECORD(segment * 2u + 1u);
    float width  = max(uintBitsToFloat(second.w), 0.0);
    uvec4 style  = BLOCK_STYLE(segment / BlockRecords);
    vFade        = uintBitsToFloat(style.x);
    vColor       = unpackUnorm4x8(first.w);
    vWidth       = width;

    LineCorner line = expandLine(uintBitsToFloat(first.xyz), uintBitsToFloat(second.xyz), width, corner, isScreen(style));
    gl_Position     = line.position;
    vWorld          = line.world;
    vAcross         = line.across;
}
