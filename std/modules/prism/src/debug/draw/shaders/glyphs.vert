// Expands each glyph record into the box of its glyph in the font atlas, scaled to its size and
// placed from its pen position in pixels from its anchor.
layout(location = 0) out vec2 vUv;
layout(location = 1) flat out vec4 vColor;
layout(location = 2) flat out vec3 vWorld;
layout(location = 3) flat out float vFade;
layout(location = 4) flat out float vScale;     // Pixels on the view per texel of the atlas.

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
    vScale       = uintBitsToFloat(second.w) / AtlasEm;

    vec4 clip = anchorClip(vWorld, screen);
    if (!screen && clip.w < pc.eye.w)
    {
        gl_Position = Culled;
        vUv         = vec2(0.0);
        return;
    }

    // The glyph: its texels in the atlas, and its edges from the pen in atlas pixels.
    uvec4 glyph   = GLYPH(second.z);
    vec2 origin   = vec2(float(glyph.x & 0xFFFFu), float(glyph.x >> 16));
    vec2 extent   = vec2(float(glyph.y & 0xFFFFu), float(glyph.y >> 16));
    vec2 bearing  = vec2(uintBitsToFloat(glyph.z), -uintBitsToFloat(glyph.w));

    // Corners: top left, top right, bottom right, top left, bottom right, bottom left.
    vec2 along    = vec2((corner == 1u || corner == 2u || corner == 4u) ? 1.0 : 0.0,
                         (corner == 2u || corner == 4u || corner == 5u) ? 1.0 : 0.0);
    vec2 pen      = uintBitsToFloat(second.xy);
    vUv           = (origin + along * extent) / vec2(textureSize(FONT_ATLAS, 0));
    gl_Position   = offsetClip(snapClip(clip), pen + (bearing + along * extent) * vScale);
}
