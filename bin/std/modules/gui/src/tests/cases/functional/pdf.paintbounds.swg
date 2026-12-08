#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Pdf

func paintTextTile(cpu: *RenderCpu, page: *Page, fonts: *RenderFontCache, placement: Math.Transform2, density: f32, cacheBounds: bool)->{image: Image, vertices: u64}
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
    expect drawPageItems(ref painter, page, placement, scale, scale, fonts, "", textures, textBoundsMode: cacheBounds ? .Measure : .Uncached)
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
    let expectedFirst = paintTextTile(ref renderer, ref page, ref uncached, first, 1, false)
    let paintedFirst  = paintTextTile(ref renderer, ref page, ref cached, first, 1, true)
    Swag.require(Slice.equals(paintedFirst.image.pixels.toSlice(), expectedFirst.image.pixels.toSlice()))
    Swag.require(paintedFirst.vertices > 0 and paintedFirst.vertices < expectedFirst.vertices)
    Swag.require(cached.textBounds[0].known and cached.textBounds[1].known and cached.textBounds[2].known)

    for density in [1.0_f32, 1.5_f32]
    {
        let next     = Math.Transform2{2, 0, 0, 2, -128 / density, 0}
        let expected = paintTextTile(ref renderer, ref page, ref uncached, next, density, false)
        let painted  = paintTextTile(ref renderer, ref page, ref cached, next, density, true)
        let warm     = paintTextTile(ref renderer, ref page, ref cached, next, density, true)
        Swag.require(Slice.equals(painted.image.pixels.toSlice(), expected.image.pixels.toSlice()))
        Swag.require(Slice.equals(warm.image.pixels.toSlice(), expected.image.pixels.toSlice()))
        Swag.require(painted.vertices < expected.vertices)
        Swag.require(warm.vertices < expected.vertices)
    }

    let zoomed   = Math.Transform2{2.4, 0, 0, 2.4, -111, 0}
    let expected = paintTextTile(ref renderer, ref page, ref uncached, zoomed, 1.5, false)
    let painted  = paintTextTile(ref renderer, ref page, ref cached, zoomed, 1.5, true)
    Swag.require(Slice.equals(painted.image.pixels.toSlice(), expected.image.pixels.toSlice()))
    Swag.require(painted.vertices < expected.vertices)

    // At unit scale a translated glyph snaps relative to the tile's exact origin.
    for origin in [-9.1_f32, -10.37_f32]
    {
        let placed         = Math.Transform2.createTranslation(origin, 0.375)
        let expectedOrigin = paintTextTile(ref renderer, ref page, ref uncached, placed, 1.5, false)
        let paintedOrigin  = paintTextTile(ref renderer, ref page, ref cached, placed, 1.5, true)
        Swag.require(Slice.equals(paintedOrigin.image.pixels.toSlice(), expectedOrigin.image.pixels.toSlice()))
        Swag.require(paintedOrigin.vertices < expectedOrigin.vertices)
    }
}
