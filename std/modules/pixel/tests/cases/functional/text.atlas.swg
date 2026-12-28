using Swag, Core

// A new upload starts a fresh rectangle; empty glyphs never dirty a clean page.
#test
{
    var atlas: GlyphAtlas
    atlas.markDirty(2, 5, 3, 4)
    atlas.markDirty(9, 1, 2, 6)
    Swag.require(atlas.dirty)
    Swag.require(atlas.dirtyMinX == 2 and atlas.dirtyMinY == 1)
    Swag.require(atlas.dirtyMaxX == 11 and atlas.dirtyMaxY == 9)

    atlas.dirty = false
    atlas.markDirty(20, 30, 0, 4)
    atlas.markDirty(20, 30, 4, 0)
    Swag.require(not atlas.dirty)
    atlas.markDirty(20, 30, 4, 5)
    Swag.require(atlas.dirtyMinX == 20 and atlas.dirtyMinY == 30)
    Swag.require(atlas.dirtyMaxX == 24 and atlas.dirtyMaxY == 35)
}

// Reconstruct the atlas exactly as an incremental texture upload does. This checks row stride,
// the vertical storage flip, multi-channel offsets, and glyphs wrapping onto the next shelf.
private func testAtlasUpload(mode: FontRenderMode)
{
    var cache: FontCache
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font = cache.createFont(face, 24, mode)
    discard font.getGlyphDesc('A')
    let atlas = ref font.cache.atlases[0]
    var uploaded: Array!{u8}
    uploaded.add(atlas.data.toSlice())
    atlas.dirty      = false
    font.cache.dirty = false

    discard font.getGlyphDesc('B')
    Swag.require(atlas.dirty and font.cache.dirty)
    let changedPixels = (atlas.dirtyMaxX - atlas.dirtyMinX) * (atlas.dirtyMaxY - atlas.dirtyMinY)
    Swag.require(changedPixels * 4 < atlas.width / atlas.bytesPerPixel * atlas.height)

    // Force the next glyph to start a shelf without filling the entire page with test text.
    atlas.curX = cast(s32, atlas.width)
    discard font.getGlyphDesc('g')
    Swag.require(font.cache.atlases.count == 1)
    let rowBytes = (atlas.dirtyMaxX - atlas.dirtyMinX) * atlas.bytesPerPixel
    for y in atlas.dirtyMinY until atlas.dirtyMaxY
    {
        let offset = cast(u64, y) * atlas.width + atlas.dirtyMinX * atlas.bytesPerPixel
        Memory.copy(uploaded.storage() + offset, atlas.data.storage() + offset, rowBytes)
    }

    for value, index in uploaded
    {
        Swag.require(value == atlas.data[index])
    }

    atlas.dirty      = false
    font.cache.dirty = false
    discard font.getGlyphDesc('B')
    Swag.require(not atlas.dirty and not font.cache.dirty)
}

#test { testAtlasUpload(.Bitmap) }
#test { testAtlasUpload(.Msdf) }

// One upload command covers glyphs added by later draws in the same recording.
#test
{
    var cache: FontCache
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let font = cache.createFont(face, 24, .Bitmap)

    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    renderer.begin({width: 96, height: 48})
    var painter = Painter.create(renderer)
    painter.begin()
    painter.drawString(2, 0, "A", font, Color.fromArgb(Argb.White))
    let glyphsAfterFirstDraw = font.cache.glyphRef.count
    painter.drawString(32, 0, "B", font, Color.fromArgb(Argb.White))
    Swag.require(font.cache.glyphRef.count > glyphsAfterFirstDraw)
    painter.end()

    var uploadCommands: u64
    for command in painter.commandBuffer where command.op is .UpdateFont
    {
        uploadCommands += 1
    }

    Swag.require(uploadCommands == 1)
    expect renderer.draw(ref painter)
    renderer.end()
}

// The same reference advance is available before a glyph allocates atlas storage.
#test
{
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    for mode in [FontRenderMode.Bitmap, .Msdf]
    {
        var cache: FontCache
        let font    = cache.createFont(face, 24, mode)
        let glyph   = font.glyphIndex('A')
        let advance = expect font.referenceGlyphAdvance(glyph)
        Swag.require(advance > 0 and font.cache.atlases.isEmpty())
        Swag.require(advance == font.getGlyphDescByIndex(glyph).advanceX)
        Swag.require(advance == expect font.referenceGlyphAdvance(glyph))
    }
}

// Measuring a text renders no distance field: a glyph enters the atlas when something draws it, and
// its metrics are those of its rendering. An automatic font drawn small never renders one.
#test
{
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let text = "Measured, then drawn: {[(fi) 0%"
    for bold in [false, true]
    {
        var cache, drawn: FontCache
        let font  = cache.createFont(face, 48, .Auto, bold)
        let other = drawn.createFont(face, 48, .Msdf, bold)
        discard Painter.measureString(text, font)
        Swag.require(font.cache.glyphRef.count > 0 and font.cache.atlases.isEmpty())
        for c in text
        {
            let measured = font.getGlyphMetrics(font.glyphIndex(c))
            let rendered = other.getGlyphDesc(c)
            Swag.require(measured.atlasIndex == -1)
            Swag.require(measured.advanceX == rendered.advanceX and measured.advanceY == rendered.advanceY)
            Swag.require(measured.width == rendered.width and measured.height == rendered.height)
            Swag.require(measured.shiftX == rendered.shiftX and measured.shiftY == rendered.shiftY)
        }

        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        var painter = Painter.create(renderer)
        painter.begin()
        painter.drawString(0, 0, text, cache.createFont(face, 16, .Auto, bold), Argb.Black)
        Swag.require(font.cache.atlases.isEmpty())

        painter.drawString(0, 24, "drawn", font, Argb.Black)
        painter.end()
        Swag.require(font.getGlyphMetrics(font.glyphIndex('w')).atlasIndex >= 0)
        Swag.require(font.getGlyphMetrics(font.glyphIndex('%')).atlasIndex == -1)
    }
}

// Returns where `desc` stands in its atlas of `font`, in texels, and the bytes of its first texel.
private func glyphCell(font: *Font, desc: *const GlyphDesc)->struct {x: u64, y: u64, atlas: *GlyphAtlas}
{
    let atlas = ref font.cache.atlases[desc.atlasIndex]
    let x     = cast(u64, Math.round(desc.uv.x * cast(f32, atlas.width))) / cast(u64, atlas.bytesPerPixel)
    let y     = cast(u64, Math.round(desc.uv.y * cast(f32, atlas.height)))
    return {x, y, atlas}
}

// A distance-field atlas is mipmapped: every glyph starts on a cell of the spread and takes whole
// cells, so a mip level never averages two glyphs together, and a glyph's texels are the same
// whatever was packed before it. A text drawn after other texts renders as it does alone.
#test
{
    let face   = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    var alone, crowded: FontCache
    let first  = alone.createFont(face, 40, .Msdf)
    let second = crowded.createFont(face, 40, .Msdf)
    for c in "Wide glyphs arrive first, then the title."
    {
        discard second.getGlyphDesc(c)
    }

    for c in "Ownership"
    {
        let a     = first.getGlyphDesc(c)
        let b     = second.getGlyphDesc(c)
        let cellA = glyphCell(first, a)
        let cellB = glyphCell(second, b)
        Swag.require(cellA.x % RefEmSpread == 0 and cellA.y % RefEmSpread == 0)
        Swag.require(cellB.x % RefEmSpread == 0 and cellB.y % RefEmSpread == 0)

        // The same glyph holds the same texels in both atlases.
        let bpp      = cast(u64, cellA.atlas.bytesPerPixel)
        let rowBytes = cast(u64, a.width) * bpp
        for row in cast(u64, a.height)
        {
            let rowA = (cast(u64, cellA.atlas.height) - 1 - cellA.y - row) * cast(u64, cellA.atlas.width) + cellA.x * bpp
            let rowB = (cast(u64, cellB.atlas.height) - 1 - cellB.y - row) * cast(u64, cellB.atlas.width) + cellB.x * bpp
            for i in rowBytes
            {
                Swag.require(cellA.atlas.data[rowA + i] == cellB.atlas.data[rowB + i])
            }
        }
    }
}

// Draws one glyph at `x` on white, slightly smaller than its distance field is stored.
private func renderAtlasGlyph(font: *Font, c: rune, x: f32)->Image
{
    var text: String
    text.append(c)

    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    var painter = Painter.create(renderer)
    painter.begin()
    painter.clear(Argb.White)
    painter.drawString(x, 8, text, font, Argb.Black)
    painter.end()
    return renderCpu(72, 64, ref painter)
}

// A sample at the border of a glyph blends its outermost texels with the texels beyond them. The
// channels of a distance field disagree far from the ink, so blending two glyphs there can put a
// false edge in the margin. A glyph drawn from a crowded atlas shades every pixel as it does alone.
#test
{
    // `N` and `X` fill whole atlas cells, so the next glyph of the text starts right at their border.
    let face   = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let text   = "NEXD"
    var crowded: FontCache
    let packed = crowded.createFont(face, 33, .Msdf)
    for c in text
    {
        discard packed.getGlyphDesc(c)
    }

    for c in text
    {
        var single: FontCache
        let alone = single.createFont(face, 33, .Msdf)

        // The phase of the glyph on the pixel grid decides how close to its border a pixel samples.
        for phase in 8
        {
            let x        = 12 + cast(f32, phase) / 8
            let expected = renderAtlasGlyph(alone, c, x)
            let actual   = renderAtlasGlyph(packed, c, x)
            Swag.require(Slice.equals(expected.pixels.toSlice(), actual.pixels.toSlice()))
        }
    }
}
