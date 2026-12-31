#global #[Swag.StrictSafety]
#global private

using Core, Pixel, Gui

// Non-Latin OpenType outlines and TrueType collections supply different glyph coverage.
#test
{
    var service: ThumbnailService
    let cjk    = expect service.render(scopeTestFixturePath("otf/cjk.otf"))
    let arabic = expect service.render(scopeTestFixturePath("ttc/arabic.ttc"))
    for image in [ref cjk, ref arabic]
    {
        Swag.require(image.isValid() and image.width <= 320 and image.height <= 320)
        var colors: ThemeColors
        colors.setLight()
        let ground = colors.view_Bk
        Swag.require(image.pixelColor(0, 0) == ground)
        var ink: u64
        for y in image.height
        {
            for x in image.width where image.pixelColor(cast(s32, x), cast(s32, y)) != ground
            {
                ink += 1
            }
        }

        Swag.require(ink > 0)
    }

    Swag.require(not Slice.equals(cjk.pixels.toSlice(), arabic.pixels.toSlice()))
}

// A damaged face and a face above the read budget produce no specimen.
#test
{
    let oversized = Testing.tempFilePath("scope-font-thumbnail-budget-", ".otf")
    defer discard catch File.delete(oversized)
    let source = expect File.readAllBytes(scopeTestFixturePath("otf/cjk.otf"))
    expect File.writeAllBytes(oversized, source.toSlice())
    scope
    {
        var file = expect File.open(oversized, .Open, .Write, .Zero)
        expect file.resize(32 * 1024 * 1024_u64 + 1)
    }

    var service: ThumbnailService
    for path in [scopeTestFixturePath("otf/damaged.otf"), oversized]
    {
        let fallback = expect service.render(path.toString())
        Swag.require(not fallback.isValid())
    }
}

// Each palette captures its own specimen surface and keeps it through the PNG cache.
#test
{
    var service:       ThumbnailService
    let source = scopeTestFixturePath("otf/cjk.otf")
    var encre, papier: ThemeColors
    encre.setDark()
    papier.setLight()
    service.palette = .Encre
    var dark = expect service.render(source)
    service.palette = .Papier
    let light = expect service.render(source)
    Swag.require(dark.pixelColor(0, 0) == encre.view_Bk)
    Swag.require(light.pixelColor(0, 0) == papier.view_Bk)

    let path = Testing.tempFilePath("scope-font-thumbnail-", ".png")
    defer discard catch File.delete(path)
    expect ThumbnailCache.write(path, ref dark)
    let cached = ThumbnailCache.read(path)
    Swag.require(cached.pixelColor(0, 0) == encre.view_Bk)
}
