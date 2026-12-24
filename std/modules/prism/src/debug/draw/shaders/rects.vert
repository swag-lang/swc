// Expands each rectangle record into a box that faces the screen, placed in pixels from its
// anchor, which lands on a pixel corner so that the edges stay sharp.
layout(location = 0) flat out vec4 vColor;
layout(location = 1) flat out vec3 vWorld;
layout(location = 2) flat out float vFade;
layout(location = 3) out vec2 vLocal;
layout(location = 4) flat out vec3 vBox;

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
    vFade        = uintBitsToFloat(style.x);

    vec4 clip = anchorClip(vWorld, screen);
    if (!screen && clip.w < pc.eye.w)
    {
        gl_Position = Culled;
        return;
    }

    // Corners: top left, top right, bottom right, top left, bottom right, bottom left.
    vec2 box     = uintBitsToFloat(second.xy);
    vec2 size    = vec2(uintBitsToFloat(second.z), uintBitsToFloat(second.w));
    vec2 along   = vec2((corner == 1u || corner == 2u || corner == 4u) ? 1.0 : 0.0,
                        (corner == 2u || corner == 4u || corner == 5u) ? 1.0 : 0.0);
    vLocal       = along * size;
    vBox         = vec3(size, screen ? vWorld.z : 0.0);
    gl_Position  = offsetClip(snapClip(clip), box + vLocal);
}
