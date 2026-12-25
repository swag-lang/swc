#global internal
#global namespace Shading

// Em of the font atlas in texels, and the reach of its distance fields on each side of an outline.
private const AtlasEm     = 32.0_f32
private const AtlasSpread = 4.0_f32

// A glyph: its texels in the atlas, and its edges from the pen in atlas pixels.
private struct AtlasGlyph
{
    origin, extent: u32     // Column in the low half, row in the high one.
    bearing:        [2] f32
}

// A corner of the box of a glyph.
struct DebugGlyphVertex
{
    #[Swag.ShaderField(.Position)]
    position: F32x4
    uv:       F32x2

    #[Swag.ShaderField(.Flat)]
    color: F32x4

    #[Swag.ShaderField(.Flat)]
    world: F32x3

    #[Swag.ShaderField(.Flat)]
    fade: f32

    #[Swag.ShaderField(.Flat)]
    scale: f32     // Pixels on the view per texel of the atlas.
}

private func halves(packed: u32)->F32x2 => [cast(f32, packed & 0xFFFF), cast(f32, packed >> 16)]

// Expands each glyph record into the box of its glyph in the font atlas, scaled to its size and placed from its pen position in pixels
// from its anchor.
#[Swag.Shader(.Vertex)]
func placeGlyph(given: DebugPush)->DebugGlyphVertex
{
    let push     = ref given
    let vertex   = Swag.Gpu.vertexIndex()
    let index    = vertex / DebugRecordVertices
    let corner   = vertex - index * DebugRecordVertices
    let record   = debugRecord(push, index)
    let style    = debugStyle(push, index / DebugBlockRecords)
    let isScreen = isOnScreen(style)
    let world    = placeRecord(push, positionOf(record.place), isScreen)
    let scale    = cast #bit (f32, record.rest.w) / AtlasEm
    var result   = DebugGlyphVertex{position: DebugCulled, color: Swag.Gpu.unpackUnorm4x8(record.place.w), world: world, fade: style.fade, scale: scale}
    let clip     = anchorClip(push, world, isScreen)
    if not isScreen and clip.w < push.eye.w
    {
        return result
    }

    let glyph = bufferAt!{AtlasGlyph}(push.glyphs)[record.rest.z]
    let along = boxCorner(corner) * halves(glyph.extent)
    let pen   = cast #bit (F32x4, record.rest).xy
    let bearing: F32x2 = [glyph.bearing[0], -glyph.bearing[1]]
    result.uv       = (halves(glyph.origin) + along) / cast(F32x2, Swag.Gpu.extent(textureAt(push.atlas)))
    result.position = offsetFromCorner(push, clip, pen + (bearing + along) * scale)
    return result
}

// Covers the inside of a glyph from the multi-channel distance field of the font atlas.
#[Swag.Shader(.Fragment)]
func paintGlyph(vertex: DebugGlyphVertex, given: DebugPush)->F32x4
{
    // The median of the three channels is the distance to the outline, positive inside: 128 texel units on the outline, 127 more for
    // each spread of atlas pixels.
    let push     = ref given
    let texel    = Swag.Gpu.sample(textureAt(push.atlas), samplerAt(push.sampler), vertex.uv).xyz
    let median   = Swag.max(Swag.min(texel.x, texel.y), Swag.min(Swag.max(texel.x, texel.y), texel.z))
    let distance = (median * 255 - 128) / 127 * AtlasSpread * vertex.scale
    return storedColor(push, vertex.color, distanceFade(push, clamp(distance + 0.5, 0.0_f32, 1.0_f32), vertex.world, vertex.fade))
}
