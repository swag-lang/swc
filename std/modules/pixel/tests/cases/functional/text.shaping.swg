#global #[Swag.StrictSafety]
using Swag, Core

func makeShapingTestFont(cache: *FontCache)->*Font
    where waits
{
    let face = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    return cache.createFont(face, 32, .Bitmap)
}

// Typeface outline builders return complete values, including the rune advance.
#test
{
    let face  = expect TypeFace.load(getTestFixturePath("segoeui.ttf"))
    let glyph = expect face.buildRuneOutline('A', 32)
    Swag.require(glyph.outline.count() != 0)
    Swag.require(glyph.advance > 0)

    let text = expect face.buildStringOutline("AB", 32)
    Swag.require(text.count() >= glyph.outline.count())
}

#test
{
    var cache: FontCache
    let font   = makeShapingTestFont(ref cache)
    let text   = "A\u00E9"
    var shaped = Painter.shapeRun(text, font)

    Swag.require(shaped.font == font)
    Swag.require(shaped.glyphs.count == 2)
    Swag.require(shaped.glyphs[0].cluster == 0)
    Swag.require(shaped.glyphs[1].cluster == 1)
    Swag.require(shaped.glyphs[0].glyphIndex == font.glyphIndex('A'))
    Swag.require(shaped.glyphs[1].glyphIndex == font.glyphIndex('\u00E9'_rune))
    Swag.require(shaped.metrics.width > 0)
    Swag.require(shaped.hasInk)
    Swag.require(shaped.inkBounds.width > 0)
    Swag.require(shaped.inkBounds.height > 0)
    Swag.require(shaped.inkBounds.x <= shaped.metrics.width)

    let glyphA = font.getGlyphDescByIndex(font.glyphIndex('A'))
    Swag.require(shaped.glyphs[0].desc == glyphA)
    Swag.require(font.getGlyphDesc('A') == glyphA)

    let measured = Painter.measureString(text, font)
    Swag.require(Math.isEqualEpsilon(measured.width, shaped.metrics.width, 0.001))
    Swag.require(Math.isEqualEpsilon(measured.height, shaped.metrics.height, 0.001))

    let normalABC         = Painter.shapeRun("ABC", font)
    let spacedABC         = Painter.shapeRun("ABC", font, 4, 1.5_f32)
    let measuredSpacedABC = Painter.measureString("ABC", font, 4, 1.5_f32)
    Swag.require(spacedABC.metrics.width > normalABC.metrics.width + 2.9)
    Swag.require(Math.isEqualEpsilon(measuredSpacedABC.width, spacedABC.metrics.width, 0.001))
    Swag.require(spacedABC.letterSpacing == 1.5_f32)

    let spaces = Painter.shapeRun("    ", font)
    let tab    = Painter.shapeRun("\t", font)
    Swag.require(tab.glyphs.count == 1)
    Swag.require(tab.glyphs[0].isTab)
    Swag.require(not tab.hasInk)
    Swag.require(Math.isEqualEpsilon(tab.metrics.width, spaces.metrics.width, 0.001))

    var tab8 = Painter.shapeRun("\t", font, 8)
    Swag.require(tab8.metrics.width > tab.metrics.width)

    let msdfFont = font.owner.createFont(font.cache.typeFace, 32, .Msdf)
    let reshaped = Painter.shapeRunForFont(ref shaped, msdfFont)
    Swag.require(reshaped.font == msdfFont)
    Swag.require(reshaped.glyphs.count == shaped.glyphs.count)
    Swag.require(reshaped.glyphs[0].glyphIndex == shaped.glyphs[0].glyphIndex)
    Swag.require(reshaped.glyphs[1].cluster == shaped.glyphs[1].cluster)

    let reshapedTab = Painter.shapeRunForFont(ref tab8, msdfFont)
    Swag.require(reshapedTab.tabSize == 8)
    Swag.require(reshapedTab.glyphs[0].isTab)

    let largeFont = font.owner.createFont(font.cache.typeFace, 48, .Bitmap)
    var richText  = RichString.fromMarkup("<b>A</b>\nA")
    var format: RichStringFormat
    format.font.regular = font
    format.font.bold    = largeFont
    format.lineGap      = 3

    richText.compute()
    Painter.computeLayout({0, 0, 300, 300}, ref richText, format)
    Swag.require(richText.boundRect.height >= largeFont.height + font.height + format.lineGap)
    Swag.require(richText.chunks[0].pos.y < richText.chunks[richText.chunks.count - 1].pos.y)

    var paragraphText:   RichString = "A\nB\nC"
    var paragraphFormat: RichStringFormat
    paragraphFormat.font.regular  = font
    paragraphFormat.lineGap       = 2
    paragraphFormat.paragraphGap  = 7
    paragraphFormat.minLineHeight = font.height + 6.0
    paragraphFormat.maxLines      = 2

    paragraphText.compute()
    Painter.computeLayout({0, 0, 300, 300}, ref paragraphText, paragraphFormat)
    Swag.require(paragraphText.boundRect.height >= paragraphFormat.minLineHeight * 2 + cast(f32, paragraphFormat.lineGap) + cast(f32, paragraphFormat.paragraphGap))

    var visibleChunks = 0
    for ref chunk in paragraphText.chunks
    {
        if chunk.visible and not chunk.isEol
        {
            visibleChunks += 1
        }
    }

    Swag.require(visibleChunks == 2)
    Swag.require(not paragraphText.chunks[paragraphText.chunks.count - 1].visible)

    var forced = RichString.fromMarkup("<b>A</b>")
    forced.compute()
    forced.chunks.clear()
    forced.compute(true)
    Swag.require(not forced.chunks.isEmpty())
    Swag.require(forced.chunks[0].fontStyle == .Bold)

    var lineBreaks: RichString = "A\r\nB\rC\nD"
    lineBreaks.compute()
    var eolCount   = 0
    var spaceCount = 0
    for ref chunk in lineBreaks.chunks
    {
        if chunk.isEol
        {
            eolCount += 1
        }

        if chunk.isSpace
        {
            spaceCount += 1
        }
    }

    Swag.require(eolCount == 3)
    Swag.require(spaceCount == 0)

    var styledUrl = RichString.fromMarkup("<a>A<b>B</b><span class=\"p1\">C</span></a>D")
    styledUrl.compute()
    Swag.require(styledUrl.hasUrl)
    Swag.require(styledUrl.chunks.count == 4)
    Swag.require(styledUrl.chunks[0].isUrl)
    Swag.require(styledUrl.chunks[1].isUrl)
    Swag.require(styledUrl.chunks[1].fontStyle == .Bold)
    Swag.require(styledUrl.chunks[2].isUrl)
    Swag.require(styledUrl.chunks[2].colorIdx == 1)
    Swag.require(not styledUrl.chunks[3].isUrl)

    var urlFormat: RichStringFormat
    urlFormat.font.regular = font
    urlFormat.font.bold    = largeFont
    Painter.computeLayout({0, 0, 300, 100}, ref styledUrl, urlFormat)
    let hotChunk = styledUrl.getUrlChunkAt(Math.Point{styledUrl.chunks[1].pos.x + styledUrl.chunks[1].boundRect.width * 0.5, styledUrl.chunks[1].pos.y + styledUrl.chunks[1].boundRect.height * 0.5})
    Swag.require(hotChunk != null)
}

// A run too wide to break keeps the line it opens, instead of being taken for a trailing space.
//
// Closing a line drops the space it would have ended on, and the flag saying so was only advanced
// on the chunks that reached the bottom of the loop. A chunk that wrapped left it describing the
// chunk before last, so the next wrap read a stale `true` and cut the run off the line it had just
// been given: a path or a URL standing between two spaces disappeared from the layout entirely.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.horzAlignment = .Left
    format.flags         |= .WordWrap

    var text: RichString = "over abcdefghijklmnopqrstuvwxyz0123456789 now"
    text.compute()

    // Narrow enough that the middle run has to take a line of its own, and too narrow for it.
    Painter.computeLayout({0, 0, 120, 400}, ref text, format)

    var longChunk: maybe *RichChunk
    for ref c in text.chunks where c.count > 20
    {
        longChunk = c
    }

    Swag.require(longChunk != null)
    Swag.require(longChunk.visible)

    // Every word survives the wrap, not only the one that could not break.
    var visibleWords = 0
    for ref c in text.chunks where c.visible and not c.isSpace and not c.isEol
    {
        visibleWords += 1
    }

    Swag.require(visibleWords == 3)
}

// A line wider than its rectangle is cut and finished with an ellipsis.
//
// Wrapping cannot break a run carrying no space — a path, a URL — so that run decided the width
// of everything measured against it, and a box sized from the measurement grew as wide as the
// text was long.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.horzAlignment = .Left
    format.flags         |= .Ellipsis

    // One unbreakable run, laid out in a rectangle a fraction of its own width.
    let long = "abcdefghijklmnopqrstuvwxyz0123456789"
    let full = Painter.measureStringSnapped(long, font)

    var text: RichString = long
    text.compute()
    Swag.require(text.chunks.count == 1)

    let room = full * 0.4
    Painter.computeLayout(Math.Rectangle{0, 0, room, 200}, ref text, format)
    Swag.require(text.boundRect.width <= room)
    Swag.require(text.chunks[0].shaped.glyphs.count < long.count)

    // The mark is the last thing drawn, and the text it was cut from is left intact so the next
    // layout starts from the whole run again.
    let glyphs = text.chunks[0].shaped.glyphs
    Swag.require(glyphs.back().glyphIndex == font.glyphIndex('\u2026'_rune))
    Swag.require(text.chunkText(ref text.chunks[0]) == long)

    // The same run in a rectangle that holds it keeps every glyph and gains no mark.
    Painter.computeLayout(Math.Rectangle{0, 0, full + 10, 200}, ref text, format)
    Swag.require(text.chunks[0].shaped.glyphs.count == long.count)

    // Without the flag the line still overflows, which is what the flag exists to change.
    var plainFormat = format
    plainFormat.flags.remove(.Ellipsis)
    Painter.computeLayout(Math.Rectangle{0, 0, room, 200}, ref text, plainFormat)
    Swag.require(text.boundRect.width > room)
}

// The line a budget stops on is marked too, so a text cut from below reports it.
//
// A cap on the line count used to drop the rest in silence, which reads as a paragraph that
// simply ended there. A box capped by its height — a tool tip — is what this exists for.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.horzAlignment = .Left
    format.flags         |= .Ellipsis
    format.maxLines      = 1

    // Two authored lines in a rectangle wide enough for either, so nothing but the budget can
    // shorten the first one.
    var text: RichString = "alpha\nbeta"
    text.compute()
    Painter.computeLayout({0, 0, 400, 200}, ref text, format)

    let kept = text.chunks[0]
    Swag.require(text.chunkText(ref kept) == "alpha")
    Swag.require(kept.shaped.glyphs.count == ("alpha").count + 1)

    let glyphs = kept.shaped.glyphs
    Swag.require(glyphs.back().glyphIndex == font.glyphIndex('…'_rune))
    Swag.require(not text.chunks[text.chunks.count - 1].visible)

    // A budget the text stays under leaves every line alone.
    format.maxLines = 2
    Painter.computeLayout({0, 0, 400, 200}, ref text, format)
    Swag.require(text.chunks[0].shaped.glyphs.count == ("alpha").count)
    Swag.require(text.chunks[text.chunks.count - 1].visible)
}

// One plain line drawn at a known width — a name, a path — keeps all its words when they fit, and
// otherwise as many as fit before an ellipsis, never a space before the mark.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    let text  = "alpha beta gamma"
    let whole = Painter.measureString(text, font).width
    Swag.require(Painter.elideString(text, font, whole + 1) == text)

    let room  = Painter.measureString("alpha beta", font).width
    let short = Painter.elideString(text, font, room)
    Swag.require(Utf8.endsWith(short, "…"))
    Swag.require(not Utf8.endsWith(short, " …"))
    Swag.require(Painter.measureStringSnapped(short, font) <= room)

    // A room too narrow for even the mark leaves the mark alone, never a word cut by it.
    Swag.require(Painter.elideString(text, font, 1) == "…")
}

// A file name cut in its middle keeps its start and its extension around the mark.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    let text  = "transparency-intersection.glb"
    let whole = Painter.measureString(text, font).width
    Swag.require(Painter.elideStringMiddle(text, font, whole + 1) == text)

    let room  = whole * 0.6
    let short = Painter.elideStringMiddle(text, font, room)
    Swag.require(Utf8.startsWith(short, "tra"))
    Swag.require(Utf8.endsWith(short, ".glb"))
    Swag.require(Utf8.contains(short, "…"))
    Swag.require(Painter.measureStringSnapped(short, font) <= room)

    // A room too narrow for anything but the mark keeps the mark alone.
    Swag.require(Painter.elideStringMiddle(text, font, 1) == "…")
}

// A style boundary is not a place to break a line.
//
// Markup splits one word into several chunks — '<a>here</a>.' is three of them — and a wrap
// that fell between two of them put the closing period alone on the next line. The whole word
// moves down together instead.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.horzAlignment = .Left
    format.flags         |= .WordWrap

    var text = RichString.fromMarkup("alpha <a>beta</a>.")
    text.compute()

    // Room for 'alpha beta' and not for the period after it, which is where the break used to go.
    let room = Painter.measureStringSnapped("alpha ", font) + Painter.measureStringSnapped("beta", font) + 1
    Painter.computeLayout(Math.Rectangle{0, 0, room, 400}, ref text, format)

    var alphaChunk, betaChunk, dotChunk: maybe *RichChunk
    for ref c in text.chunks
    {
        switch text.chunkText(c)
        {
        case "alpha": alphaChunk = c
        case "beta":  betaChunk = c
        case ".":     dotChunk = c
        }
    }

    Swag.require(alphaChunk != null and betaChunk != null and dotChunk != null)
    Swag.require(alphaChunk.visible and betaChunk.visible and dotChunk.visible)

    // The period stays on the line of the run it closes, and that run left the first line.
    Swag.require(dotChunk.pos.y == betaChunk.pos.y)
    Swag.require(dotChunk.pos.x > betaChunk.pos.x)
    Swag.require(betaChunk.pos.y > alphaChunk.pos.y)
}

// A word split into styled chunks can overflow at the start of a line, but the style boundary
// does not become a line break.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.font.bold     = font
    format.font.italic   = font
    format.horzAlignment = .Left
    format.flags         |= .WordWrap

    var text = RichString.fromMarkup("<b>alpha</b><i>beta</i>")
    text.compute()
    let room = Painter.measureStringSnapped("alpha", font) + 1
    Painter.computeLayout({0, 0, room, 200}, ref text, format)

    Swag.require(text.chunks.count == 2)
    Swag.require(text.chunks[0].visible and text.chunks[1].visible)
    Swag.require(text.chunks[0].pos.y == text.chunks[1].pos.y)
}

// A hit-test cannot return a link chunk whose text and layout were invalidated by mutation.
#test
{
    var cache:  FontCache
    let font = makeShapingTestFont(ref cache)
    var format: RichStringFormat
    format.font.regular = font

    var text = RichString.fromMarkup("<a>old</a>")
    text.compute()
    Painter.computeLayout({0, 0, 200, 80}, ref text, format)
    let chunk = text.chunks[0]
    let point = Math.Point{chunk.pos.x + chunk.boundRect.width * 0.5,
                           chunk.pos.y + chunk.boundRect.height * 0.5}
    Swag.require(text.getUrlChunkAt(point) != null)

    text.set("new")
    Swag.require(text.getUrlChunkAt(point) == null)
}

// A no-break space keeps its neighbours in one chunk, so a wrap can never fall on it, while an
// ordinary space still separates two words.
#test
{
    var text: RichString = "A\u00A0B C"
    text.compute()
    var spaceCount = 0
    for ref chunk in text.chunks where chunk.isSpace
    {
        spaceCount += 1
    }

    Swag.require(spaceCount == 1)
    Swag.require(text.chunks.count == 3)
}

// Rich-text chunk boundaries keep the tracking a shaped run applies between glyphs.
#test
{
    var cache: FontCache
    let font = makeShapingTestFont(ref cache)

    var format: RichStringFormat
    format.font.regular  = font
    format.vertAlignment = .OpticalCenter
    format.flags         |= .Ellipsis
    format.letterSpacing = 1.5

    var text: RichString = "IN THIS FILE · 3"
    text.compute()
    Painter.computeLayout({0, 0, 1000, 80}, ref text, format)

    for ref chunk, index in text.chunks
    {
        Swag.require(chunk.visible)
        if not index
        {
            continue
        }

        let previous = ref text.chunks[index - 1]
        let gap      = chunk.pos.x - previous.pos.x - previous.boundRect.width
        Swag.require(Math.isEqualEpsilon(gap, format.letterSpacing, 0.01))
    }

    const NarrowWidth = 120.0_f32
    Painter.computeLayout({0, 0, NarrowWidth, 80}, ref text, format)
    Swag.require(text.boundRect.width <= NarrowWidth)

    var endsWithEllipsis = false
    for ref chunk in text.chunks where chunk.visible
    {
        endsWithEllipsis = chunk.shaped.glyphs.back().glyphIndex == font.glyphIndex('\u2026'_rune)
    }

    Swag.require(endsWithEllipsis)

    const WrapWidth = 100.0_f32
    format.flags = .WordWrap
    Painter.computeLayout({0, 0, WrapWidth, 400}, ref text, format)
    Swag.require(text.boundRect.width <= WrapWidth)
    for ref chunk in text.chunks where not chunk.isSpace
    {
        Swag.require(chunk.visible)
    }
}
