#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Pdf

func paintTextTile(cpu: *RenderCpu, page: *Page, fonts: *RenderFontCache, placement: Math.Transform2, density: f32, mode: TextBoundsMode)->{image: Image, vertices: u64}
{
    cpu.begin(128, 96, Color.fromArgb(Argb.White))
    let renderer: IRenderer = cpu
    defer renderer.end()

    var painter = Painter.create(renderer)
    painter.setContentScale(density)
    painter.begin()
    painter.pushClippingSurfaceRect({0, 0, 128 / density, 96 / density})
    let textures = func(_: *const Item, _: u64)->Texture { return {} }
    let scale    = placement.m11 * density
    expect drawPageItems(ref painter, page, placement, scale, scale, fonts, "", textures, textBoundsMode: mode)
    painter.popClippingRect()
    painter.end()
    expect painter.render()

    var result: #returntype
    result.vertices = painter.vertexBuffer.count
    result.image    = #move cpu.takeSurfaceImage()
    return #move result
}

// Reusing paint bounds omits distant runs, but keeps glyphs that cross tile edges, including
// italic overhangs and transformed runs. A scale or density change must use fresh bounds.
#test
{
    var page = Page.create(500, 300)
    page.addText("flying", 51, 10, 20, font: .HelveticaOblique)
    page.addText("slanted", 53, 24, 17)
    let slanted = page.itemAt(1)
    slanted.transform.m12 = 0.18
    slanted.transform.m21 = -0.22
    page.addText("far away", 200, 190, 18)

    var renderer: RenderCpu
    var cached:   RenderFontCache
    var uncached: RenderFontCache
    cached.prepare(0)
    uncached.prepare(0)

    let first         = Math.Transform2{2, 0, 0, 2, 0, 0}
    let expectedFirst = paintTextTile(ref renderer, ref page, ref uncached, first, 1, .Uncached)
    let paintedFirst  = paintTextTile(ref renderer, ref page, ref cached, first, 1, .Measure)
    Swag.require(Slice.equals(paintedFirst.image.pixels.toSlice(), expectedFirst.image.pixels.toSlice()))
    Swag.require(paintedFirst.vertices > 0 and paintedFirst.vertices < expectedFirst.vertices)
    Swag.require(cached.textBounds[0].known and cached.textBounds[1].known and cached.textBounds[2].known)

    for density in [1.0_f32, 1.5_f32]
    {
        let next     = Math.Transform2{2, 0, 0, 2, -128 / density, 0}
        let expected = paintTextTile(ref renderer, ref page, ref uncached, next, density, .Uncached)
        let painted  = paintTextTile(ref renderer, ref page, ref cached, next, density, .Measure)
        let warm     = paintTextTile(ref renderer, ref page, ref cached, next, density, .Measure)
        Swag.require(Slice.equals(painted.image.pixels.toSlice(), expected.image.pixels.toSlice()))
        Swag.require(Slice.equals(warm.image.pixels.toSlice(), expected.image.pixels.toSlice()))
        Swag.require(painted.vertices < expected.vertices)
        Swag.require(warm.vertices < expected.vertices)
    }

    let zoomed   = Math.Transform2{2.4, 0, 0, 2.4, -111, 0}
    let expected = paintTextTile(ref renderer, ref page, ref uncached, zoomed, 1.5, .Uncached)
    let painted  = paintTextTile(ref renderer, ref page, ref cached, zoomed, 1.5, .Measure)
    Swag.require(Slice.equals(painted.image.pixels.toSlice(), expected.image.pixels.toSlice()))
    Swag.require(painted.vertices < expected.vertices)

    // At unit scale a translated glyph snaps relative to the tile's exact origin.
    for origin in [-9.1_f32, -10.37_f32]
    {
        let placed         = Math.Transform2.createTranslation(origin, 0.375)
        let expectedOrigin = paintTextTile(ref renderer, ref page, ref uncached, placed, 1.5, .Uncached)
        let paintedOrigin  = paintTextTile(ref renderer, ref page, ref cached, placed, 1.5, .Measure)
        Swag.require(Slice.equals(paintedOrigin.image.pixels.toSlice(), expectedOrigin.image.pixels.toSlice()))
        Swag.require(paintedOrigin.vertices < expectedOrigin.vertices)
    }
}

// A fitted page's uniformly scaled embedded text must follow the bitmap's phase as it moves.
#test
{
    const FontBytes = #include("../../../theme/inter-regular.ttf")
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /Font /Subtype /TrueType /BaseFont /Inter /Encoding /WinAnsiEncoding /FirstChar 79 /LastChar 79 /Widths [1000] /FontDescriptor 6 0 R >>")
    addObject(ref objects, 6, "<< /Type /FontDescriptor /FontName /Inter /FontFile2 7 0 R >>")
    addStreamObject(ref objects, 7, "", FontBytes)

    let text     = "BT /F0 12 Tf 1 0 0 1 61 49 Tm (OO) Tj ET"
    let source   = singlePagePdf("/Font << /F0 5 0 R >>", cast([..] const u8, text), objects.toSlice(), "[0 0 128 96]")
    let document = expect Document.decode(source.toSlice())
    var page     = document.pages[0]

    var renderer: RenderCpu
    var uncached: RenderFontCache
    uncached.prepare(page.fonts.count)
    let fitScale = 576.0_f32 / 612
    for mode in [TextBoundsMode.Record, .Measure]
    {
        var cached: RenderFontCache
        cached.prepare(page.fonts.count)
        for origin in [-9.1_f32, -10.37_f32]
        {
            let placement = Math.Transform2{fitScale, 0, 0, fitScale, origin, 0.375}
            let expected  = paintTextTile(ref renderer, ref page, ref uncached, placement, 1, .Uncached)
            let actual    = paintTextTile(ref renderer, ref page, ref cached, placement, 1, mode)
            Swag.require(Slice.equals(actual.image.pixels.toSlice(), expected.image.pixels.toSlice()))
            Swag.require(cached.textBounds[0].known and cached.textBounds[0].horizontalScale == 1)
            var item = page.itemAt(0).transform
            item.multiply(placement)
            Swag.require(cached.textBounds[0].snapOrigin == Math.Point{item.tx, item.ty})
        }
    }
}
