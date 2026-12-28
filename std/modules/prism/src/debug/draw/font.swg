#global namespace DebugDraw
#global internal

using Core, Core.Math

// Where one glyph of the debug font lies in the atlas, and where it is drawn from the pen.
struct FontGlyph
{
    x:      u16     // Left column in the atlas.
    y:      u16     // Top row in the atlas.
    width:  u16     // Columns, the distance field margin included.
    height: u16     // Rows, the distance field margin included.
    left:   f32     // Left edge from the pen, in atlas pixels.
    top:    f32     // Top edge above the baseline, in atlas pixels.
}

/*
The debug font: its glyphs as multi-channel signed distance fields in one RGBA8 atlas.

Each glyph is rendered once by TrueType at an em of [[AtlasEm]] pixels, with a distance field
reaching [[AtlasSpread]] pixels on each side of the outline: a texel stores
`128 + distance * 127 / AtlasSpread`, positive inside. The shader reads the median of the three
color channels as the distance to the outline, scaled to the size it draws at, so the edges stay
sharp at every size. The atlas holds three faces of Roboto Mono and the in-view icons.
*/
struct FontAtlas
{
    pixels:     Array!{u8}     // RGBA8 texels, rows from the top.
    width:      u32
    height:     u32
    glyphs:     [AtlasGlyphCount] FontGlyph      // One range per text face, then the icons.
    advances:   [GlyphCount * FaceCount] f32     // Pen advances of the text faces, in atlas pixels.
    ascender:   f32                              // Height above the baseline, in atlas pixels.
    descender:  f32                              // Depth below the baseline, positive, in atlas pixels.
    lineHeight: f32                              // Distance between baselines, in atlas pixels.
    ready:      bool                             // Whether the font was built.
}

// First character of the font, and the number of characters it holds.
const FirstChar       = 32_u32
const GlyphCount      = 95_u32
const FaceCount       = 3_u32
const AtlasGlyphCount = GlyphCount * FaceCount + IconCount

// Character drawn in place of one the font does not hold.
const MissingChar = 63_u32

// Em of the atlas in pixels, the reach of its distance fields, and its width.
const AtlasEm     = cast(u32, Shading.AtlasEm)
const AtlasSpread = cast(u32, Shading.AtlasSpread)
const AtlasWidth  = 512_u32

private const FontBytes   = #include("fonts/robotomono-ascii.ttf")
private const BoldBytes   = #include("fonts/robotomono-bold-ascii.ttf")
private const ItalicBytes = #include("fonts/robotomono-italic-ascii.ttf")

private var g_Font: Swag.Once!{FontAtlas}

// Returns the debug font, built on first use from any thread.
//
// A font that does not build is returned not ready, and text draws nothing.
func debugFont()->*const FontAtlas
{
    return g_Font.get(func()->FontAtlas
    {
        var result: FontAtlas
        catch buildFont(ref result)
        {
            result.ready = false
        }

        return result
    })
}

// Returns the glyph of a character in the font, the missing glyph for any other.
func glyphIndex(char: u32, face: TextFace = .Regular)->u32
{
    let code = char >= FirstChar and char < FirstChar + GlyphCount ? char : MissingChar
    return cast(u32, face) * GlyphCount + code - FirstChar
}

// Packs the font faces and icon distance fields into a shared texture.
private func buildFont(atlas: *FontAtlas) fail
{
    atlas.width = AtlasWidth
    var packer: AtlasPacker
    try packer.addFace(atlas, .Regular, cast([..] const u8, FontBytes))
    try packer.addFace(atlas, .Bold, cast([..] const u8, BoldBytes))
    try packer.addFace(atlas, .Italic, cast([..] const u8, ItalicBytes))

    var pixels: [IconBitmapBytes] u8
    for icon in HudIcon where icon != .None
    {
        bakeIcon(icon, pixels)
        let extent = cast(u16, IconBitmapSize)
        packer.add(atlas,
                   iconGlyph(icon),
                   pixels,
                   cast(s32, IconBitmapSize * 4),
                   {width: extent, height: extent, left: -cast(f32, AtlasSpread), top: cast(f32, AtlasSpread)})
    }

    atlas.height = Math.max(4, (packer.y + packer.rowHeight + 3) & ~3_u32)
    atlas.pixels.resize(cast(u64, atlas.height) * AtlasWidth * 4)
    atlas.ready = true
}

private struct AtlasPacker
{
    x, y, rowHeight: u32
}

private impl AtlasPacker
{
    mtd addFace(atlas: *FontAtlas, variant: TextFace, bytes: [..] const u8) fail
    {
        let face = try TrueType.Face.load(bytes)
        defer face.destroy()
        try face.setPixelSize(0, AtlasEm)

        if variant == .Regular
        {
            let metrics = face.size.metrics
            atlas.ascender   = cast(f32, metrics.ascender) / 64
            atlas.descender  = -cast(f32, metrics.descender) / 64
            atlas.lineHeight = cast(f32, metrics.height) / 64
        }

        for i in GlyphCount
        {
            try face.loadChar(cast(rune, FirstChar + i))
            let index = cast(u32, variant) * GlyphCount + i
            atlas.advances[index] = cast(f32, face.glyph.advance.x) / 64
            try face.renderGlyphMsdf(AtlasSpread)

            let bitmap = ref face.glyph.bitmap
            if not bitmap.width or not bitmap.rows
            {
                continue
            }

            .add(atlas, index, bitmap.buffer.toSlice(), bitmap.pitch, {width: cast(u16, bitmap.width), height: cast(u16, bitmap.rows),
                                                                       left: cast(f32, face.glyph.bitmapLeft), top: cast(f32, face.glyph.bitmapTop)})
        }
    }

    // Copies a glyph to the next free part of the row, leaving a texel between glyphs.
    mtd add(atlas: *FontAtlas, index: u32, source: [..] const u8, pitch: s32, glyph: FontGlyph)
    {
        if .x + glyph.width > AtlasWidth
        {
            .x         = 0
            .y         += .rowHeight + 1
            .rowHeight = 0
        }

        // New texels start at zero, far outside every outline.
        let needed = cast(u64, .y + glyph.height) * AtlasWidth * 4
        if needed > atlas.pixels.count
        {
            atlas.pixels.resize(needed)
        }

        for row in cast(u32, glyph.height)
        {
            let from  = cast(u64, row) * cast(u64, pitch)
            let start = (cast(u64, .y + row) * AtlasWidth + .x) * 4
            let bytes = cast(u64, glyph.width) * 4
            Slice.copy(atlas.pixels.toSlice()[start until start + bytes], source[from until from + bytes])
        }

        atlas.glyphs[index]   = glyph
        atlas.glyphs[index].x = cast(u16, .x)
        atlas.glyphs[index].y = cast(u16, .y)
        .x                    += glyph.width + 1
        .rowHeight            = Math.max(.rowHeight, cast(u32, glyph.height))
    }
}
