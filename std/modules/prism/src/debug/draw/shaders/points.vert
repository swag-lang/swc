// Expands each point record into a square that faces the screen, `size` pixels across.
layout(location = 0) out vec2 vLocal;            // Position from the center of the point, in pixels.
layout(location = 1) flat out vec4 vColor;
layout(location = 2) flat out vec3 vWorld;
layout(location = 3) flat out float vSize;
layout(location = 4) flat out uint vShape;
layout(location = 5) flat out float vFade;

void main()
{
    uint vertex  = uint(gl_VertexIndex);
    uint index   = vertex / RecordVertices;
    uint corner  = vertex - index * RecordVertices;
    uvec4 first  = RECORD(index * 2u);
    uvec4 second = RECORD(index * 2u + 1u);
    uvec4 style  = BLOCK_STYLE(index / BlockRecords);
    bool screen  = isScreen(style);
    vWorld       = placeRecord(uintBitsToFloat(first.xyz), screen);
    vColor       = unpackUnorm4x8(first.w);
    vShape       = uint(uintBitsToFloat(second.x));
    vSize        = max(uintBitsToFloat(second.w), 1.0);
    vFade        = uintBitsToFloat(style.x);

    vec4 clip = anchorClip(vWorld, screen);
    if (!screen && clip.w < pc.eye.w)
    {
        gl_Position = Culled;
        vLocal      = vec2(0.0);
        return;
    }

    // Corners: --, +-, ++, --, ++, -+, with a pixel for the antialiased edge.
    vec2 corner2  = vec2((corner == 1u || corner == 2u || corner == 4u) ? 1.0 : -1.0,
                         (corner == 2u || corner == 4u || corner == 5u) ? 1.0 : -1.0);
    float extent  = vSize * 0.5 + 1.0;
    vLocal        = corner2 * extent;
    clip.xy      += vLocal / (pc.viewport.xy * 0.5) * clip.w;
    gl_Position   = clip;
}
