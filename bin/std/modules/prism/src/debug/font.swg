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
sharp at every size. The font is Roboto Mono reduced to printable ASCII.
*/
struct FontAtlas
{
    pixels:     Array!{u8}     // RGBA8 texels, rows from the top.
    width:      u32
    height:     u32
    glyphs:     [GlyphCount] FontGlyph     // By character, from [[FirstChar]].
    advances:   [GlyphCount] f32           // Pen advance of each character, in atlas pixels.
    ascender:   f32                        // Height above the baseline, in atlas pixels.
    descender:  f32                        // Depth below the baseline, positive, in atlas pixels.
    lineHeight: f32                        // Distance between baselines, in atlas pixels.
    ready:      bool                       // Whether the font was built.
}

// First character of the font, and the number of characters it holds.
const FirstChar  = 32_u32
const GlyphCount = 95_u32

// Character drawn in place of one the font does not hold.
const MissingChar = 63_u32

// Em of the atlas in pixels, the reach of its distance fields, and its width.
const AtlasEm     = 32_u32
const AtlasSpread = 4_u32
const AtlasWidth  = 256_u32

private const FontBytes = #include("fonts/robotomono-ascii.ttf")

private var g_FontMutex: Swag.Mutex
private var g_FontBuilt: bool
private var g_Font:      FontAtlas

// Returns the debug font, built on first use from any thread.
//
// A font that does not build is returned not ready, and text draws nothing.
func debugFont()->*const FontAtlas
{
    Sync.scopedLock(ref g_FontMutex)
    if not g_FontBuilt
    {
        g_FontBuilt = true
        catch buildFont(ref g_Font)
        {
            g_Font.ready = false
        }
    }

    return ref g_Font
}

// Returns the glyph of a character in the font, the missing glyph for any other.
func glyphIndex(char: u32)->u32
{
    if char >= FirstChar and char < FirstChar + GlyphCount
    {
        return char - FirstChar
    }

    return MissingChar - FirstChar
}

// Renders every character of the font into `atlas`, row after row of glyphs.
private func buildFont(atlas: *FontAtlas) fail
{
    let face = try TrueType.Face.load(cast([..] const u8, FontBytes))
    defer face.destroy()
    try face.setPixelSize(0, AtlasEm)

    let metrics = face.size.metrics
    atlas.ascender   = cast(f32, metrics.ascender) / 64
    atlas.descender  = -cast(f32, metrics.descender) / 64
    atlas.lineHeight = cast(f32, metrics.height) / 64
    atlas.width      = AtlasWidth

    var x, y, rowHeight: u32
    for i in GlyphCount
    {
        try face.loadChar(cast(rune, FirstChar + i))
        atlas.advances[i] = cast(f32, face.glyph.advance.x) / 64
        try face.renderGlyphMsdf(AtlasSpread)

        let bitmap = face.glyph.bitmap
        if not bitmap.width or not bitmap.rows or not bitmap.buffer
        {
            continue
        }

        // A glyph that does not fit on the row starts the next one, a texel apart.
        if x + bitmap.width > AtlasWidth
        {
            x         = 0
            y         += rowHeight + 1
            rowHeight = 0
        }

        // New texels start at zero, far outside every outline.
        let needed = cast(u64, y + bitmap.rows) * AtlasWidth * 4
        if needed > atlas.pixels.count
        {
            atlas.pixels.resize(needed)
        }

        let source = bitmap.buffer
        for row in bitmap.rows
        {
            let from = source + cast(s64, row) * bitmap.pitch
            Memory.copy(unwrap atlas.pixels.buffer + (cast(u64, y + row) * AtlasWidth + x) * 4, from, cast(u64, bitmap.width) * 4)
        }

        atlas.glyphs[i] = {cast(u16, x), cast(u16, y), cast(u16, bitmap.width), cast(u16, bitmap.rows), cast(f32, face.glyph.bitmapLeft), cast(f32, face.glyph.bitmapTop)}
        x               += bitmap.width + 1
        rowHeight       = Math.max(rowHeight, bitmap.rows)
    }

    // Rows past the last glyph read as outside every outline.
    atlas.height = Math.max(4, (y + rowHeight + 3) & ~3_u32)
    atlas.pixels.resize(cast(u64, atlas.height) * AtlasWidth * 4)
    atlas.ready = true
}
