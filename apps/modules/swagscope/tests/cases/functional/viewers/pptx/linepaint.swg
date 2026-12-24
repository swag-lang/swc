#global private

using Core, Gui, Gui.Testing, Pixel, Viewers

func near(value, expected: f32, tolerance: f32 = 0.01)->bool => Math.abs(value - expected) <= tolerance

// Heads keep their authored type and size, and lines with heads are drawn from their path.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/paint/arrows-patterns.pptx"))
    let page = ref deck.slides[0]
    Swag.require(not page.simplified)
    var kinds: [5] u32
    for ref shape in page.shapes where shape.connectorLine and shape.lineHead
    {
        Swag.require(shape.pathStroke and shape.headArrow.kind == shape.tailArrow.kind)
        for kind, index in ["triangle", "stealth", "diamond", "oval", "arrow"] where shape.headArrow.kind == kind
        {
            kinds[index] += 1
        }
    }

    Swag.require(kinds[0] == 5 and kinds[1] == 5 and kinds[2] == 5 and kinds[3] == 5 and kinds[4] == 5)

    // A medium head of a line of four pixels is twelve pixels long and wide; one of a hairline keeps the size of two points.
    let mark    = Pptx.SlideArrow{"triangle", 3, 3}
    let outline = mark.outline({100, 50}, {0, 50}, 4)
    Swag.require(outline.count == 3 and near(outline[0].x, 100) and near(outline[1].x, 88))
    Swag.require(near(Math.abs(outline[1].y - outline[2].y), 12))
    Swag.require(near(100 - mark.outline({100, 50}, {0, 50}, 0.5)[1].x, 7.937))
    Swag.require(near(mark.trim(4), 4) and Pptx.SlideArrow{"oval", 3, 3}.trim(4) == 0)

    // A custom outline carries its heads in its own picture.
    let shapes  = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/drawing/shapes.pptx"))
    let waves   = expect HtmlView.renderFixedImage(shapes.slides[1].canvasHtml(1280, 720), {1280, 720}, {0, 0, 1280, 720}, 1)
    var strokes = 0
    for x in 300 until 540
    {
        for y in 40 until 180
        {
            let pixel = waves.pixelColor(x, y)
            strokes += pixel.b > 200 and pixel.r < 80 ? 1 : 0
        }
    }

    Swag.require(strokes > 800, Format.toString("%", strokes))

    // The stroke stops inside the head, across a short last segment when it must.
    let points: [3] Math.Vector2 = [{0, 0}, {10, 0}, {12, 0}]
    let path = Pptx.trimPolyline(points, 4, true)
    Swag.require(path.count == 2 and near(path[1].x, 8))
}

// Pattern fills of shapes and theme backgrounds draw in the colors that they name.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("pptx/paint/arrows-patterns.pptx"))
    let page = ref deck.slides[1]
    Swag.require(not page.simplified and page.themeBackgroundHtml.toSlice().count)
    var patterns = 0
    for ref shape in page.shapes where not shape.patternTile.isEmpty()
    {
        patterns += 1
        Swag.require(shape.fill.isEmpty() and not shape.fillImage.isEmpty())
    }

    Swag.require(patterns == 12)

    let gradient = ref deck.slides[2]
    let tiles    = ref deck.slides[3]
    Swag.require(not gradient.simplified and not tiles.simplified)
    let ramp = expect HtmlView.renderFixedImage(gradient.canvasHtml(1280, 720), {1280, 720}, {0, 0, 1280, 720}, 1)
    let last = ramp.pixelColor(20, 715)
    Swag.require(last.r < 55 and last.g > 105 and last.g < 120 and last.b > 170 and last.b < 185)
    let tiled = expect HtmlView.renderFixedImage(tiles.canvasHtml(1280, 720), {1280, 720}, {0, 0, 1280, 720}, 1)
    for column in 3
    {
        Swag.require(tiled.pixelColor(cast(s32, column) * 80 + 20, 20) == Color.fromRgb(47, 111, 176))
        Swag.require(tiled.pixelColor(cast(s32, column) * 80 + 55, 37) == Color.fromRgb(216, 162, 31))
    }

    var theme = Pptx.SlideTheme.defaults()
    Swag.require(Pptx.drawingPatternTile("<a:pattFill prst=\"unknown\"/>", ref theme).isEmpty())
}

// A picture that is too large for a page, or in a format that a page cannot hold, is drawn smaller or converted.
#test
{
    var pixels: Array!{u8}
    var state = 12345_u32
    pixels.resize(1000 * 900 * 4)
    for index in 1000 * 900
    {
        state = cast(u32, (cast(u64, state) * 1664525 + 1013904223) & 0xFFFFFFFF)
        pixels[index * 4]     = cast(u8, (state >> 24) & 255)
        pixels[index * 4 + 1] = cast(u8, (state >> 16) & 255)
        pixels[index * 4 + 2] = cast(u8, (state >> 8) & 255)
        pixels[index * 4 + 3] = 255
    }

    let noise  = Image.create(1000, 900, .RGBA8, pixels.toSlice())
    let small  = Image.create(2, 1, .RGBA8, [10, 20, 30, 255, 40, 50, 60, 255])
    let photo  = expect Png.encodeToBytes(noise)
    let bitmap = expect small.encodeToBytes(".bmp")
    Swag.require(photo.count > 2 * 1024 * 1024)

    const Relations = """
        <Relationships><Relationship Id="photo" Target="media/photo.png" Type="urn:test/image"/>
          <Relationship Id="bitmap" Target="media/small.bmp" Type="urn:test/image"/></Relationships>
        """
    var entries: Array!{ZipFixtureEntry}
    for name, index in ["ppt/_rels/slide.xml.rels", "ppt/media/photo.png", "ppt/media/small.bmp"]
    {
        var entry: ZipFixtureEntry
        entry.name = name
        if index == 0
        {
            entry.plain.add(Relations)
        }
        else
        {
            entry.plain = index == 1 ? photo : bitmap
        }

        entry.packed = entry.plain
        entries.add(#move entry)
    }

    let path = tempFilePath("scope-pptx-large-picture-", ".pptx")
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    let zip     = expect Archive.Zip.load(path)
    var images  = expect Package.ImageCatalog.load(path, ref zip, "ppt", "ppt/_rels/slide.xml.rels", "Invalid", "Too large")
    var mediaType: string = ""
    var natural:   Math.Vector2
    let reduced = images.encoded("photo", ref mediaType, ref natural)
    Swag.require(mediaType == "image/jpeg" and reduced.count and reduced.count <= 2 * 1024 * 1024)
    Swag.require(natural.x == 1000 and natural.y == 900)
    Swag.require(Utf8.contains(images.html("bitmap", 0, 0, "Two dots"), "data:image/png;base64,"))
}
