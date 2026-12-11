#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel, Gui

// Non-Latin OpenType outlines and TrueType collections supply different glyph coverage.
#test
{
    var service: ThumbnailService
    let cjk    = expect service.render(scopeTestDataPath("font-fixture-cjk.otf"))
    let arabic = expect service.render(scopeTestDataPath("viewer.arabic.ttc"))
    for image in [ref cjk, ref arabic]
    {
        Swag.require(image.isValid() and image.width <= 320 and image.height <= 320)
        Swag.require(image.pixelColor(0, 0).a == 0)
        Swag.require(ThumbnailFraming.fromImage(image).specimen)

        var ink: u64
        for y in image.height
        {
            for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)).a != 0
            {
                ink += 1
            }
        }

        Swag.require(ink > 0)
    }

    Swag.require(not Slice.equals(cjk.pixels.toSlice(), arabic.pixels.toSlice()))
}

// A damaged face and a valid face above the read budget both keep the ordinary file card.
#test
{
    let oversized = Testing.tempFilePath("scope-font-thumbnail-budget-", ".otf")
    defer discard catch File.delete(oversized)
    let source = expect File.readAllBytes(scopeTestDataPath("font-fixture-cjk.otf"))
    expect File.writeAllBytes(oversized, source.toSlice())
    scope
    {
        var file = expect File.open(oversized, .Open, .Write, .Zero)
        expect file.resize(32 * 1024 * 1024_u64 + 1)
    }

    var service: ThumbnailService
    for path in [scopeTestDataPath("font-fixture-damaged.otf"), oversized]
    {
        let fallback = expect service.render(path.toString())
        Swag.require(fallback.isValid() and not ThumbnailFraming.fromImage(ref fallback).specimen)
        Swag.require(fallback.width == 256 and fallback.height == 320)
    }
}

// The same cached outline follows Explorer ink in both palettes, even with cropping disabled.
#test
{
    var service: ThumbnailService
    let source = scopeTestDataPath("font-fixture-cjk.otf")
    var mask   = expect service.render(source)
    ThumbnailFraming.labelImage(ref mask)
    let path = Testing.tempFilePath("scope-font-thumbnail-", ".png")
    defer discard catch File.delete(path)
    expect ThumbnailCache.write(path, ref mask)
    let cached  = ThumbnailCache.read(path)
    let framing = ThumbnailFraming.fromImage(ref cached)
    Swag.require(framing.specimen and cached.pixelColor(0, 0).a == 0)

    for light in [false, true]
    {
        var host: Testing.HeadlessHost
        let window   = boardWindow(ref host, light, films: false)
        let explorer = unwrap window.explorer
        explorer.entries.add({name: "Specimen.otf", path: source, framing: framing, attempted: true,
                              texture: host.app.renderer.addImage(ref cached)})
        explorer.forceBoard(true, .Grid)
        showBoard(ref host, window, "Fonts", "Specimens")
        window.sendCommandEvent(ViewerCommands.ThumbnailCrops[3])

        let grid   = explorer.grid
        let tile   = grid.tileRect(0)
        let center = grid.localToSurface(tile.center())
        let shot   = host.renderSettled(ref host.surfaceWnd)
        let colors = grid.themeColors()
        Swag.require((colors.raised.relativeLuminance() > 0.5) == light)
        var ink: u64
        for y in cast(s32, center.y - 20) until cast(s32, center.y + 20)
        {
            for x in cast(s32, center.x - 20) until cast(s32, center.x + 20) where shot.pixelColor(x, y) == colors.softText
            {
                ink += 1
            }
        }

        Swag.require(ink > 0)
        let inset = grid.localToSurface(Math.Point{tile.x + 10, tile.y + 10})
        Swag.require(shot.pixelColor(cast(s32, inset.x), cast(s32, inset.y)) == colors.raised)
    }
}
