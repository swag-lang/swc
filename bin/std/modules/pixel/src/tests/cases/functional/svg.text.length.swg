#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func rasterTextLengthFixture()->Image
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    let source   = expect File.readAllText(getTestFixturePath("svg.text.length.svg"))
    let drawing  = expect Svg.Drawing.parse(source, options)
    return drawing.rasterize(190, 150, 1)
}

private func measureTextLengthInk(image: *const Image, top: s32)->{width, widestGlyph: s32}
{
    var first   = image.width
    var last    = -1_s32
    var columns = 0_s32
    var result: #returntype
    for x in image.width
    {
        var covered = false
        for y in top until top + 30
        {
            covered = covered or image.pixelColor(x, y).a > 32
        }

        if covered
        {
            first   = Math.min(first, x)
            last    = x
            columns += 1
            result.widestGlyph = Math.max(result.widestGlyph, columns)
        }
        else
        {
            columns = 0
        }
    }

    result.width = Math.max(0, last - first + 1)
    return result
}

// The default spacing adjustment widens the run using gaps between unscaled glyphs.
#test
{
    let image    = rasterTextLengthFixture()
    let original = measureTextLengthInk(ref image, 0)
    let spaced   = measureTextLengthInk(ref image, 30)
    Swag.require(original.width > 0 and original.width < 25)
    Swag.require(spaced.width > 80 and spaced.width < 115)
    Swag.require(Math.abs(spaced.widestGlyph - original.widestGlyph) <= 1)
}

// The glyph-scaling adjustment changes the widths of both the run and its glyphs.
#test
{
    let image    = rasterTextLengthFixture()
    let original = measureTextLengthInk(ref image, 0)
    let scaled   = measureTextLengthInk(ref image, 60)
    Swag.require(original.widestGlyph > 0)
    Swag.require(scaled.width > 60 and scaled.width < 100)
    Swag.require(scaled.widestGlyph >= 2 * original.widestGlyph)
}

// A span owns its length. A length on a split parent leaves its runs at their normal sizes.
#test
{
    let image  = rasterTextLengthFixture()
    let scaled = measureTextLengthInk(ref image, 60)
    let span   = measureTextLengthInk(ref image, 90)
    let split  = measureTextLengthInk(ref image, 120)
    Swag.require(span.width == scaled.width and span.widestGlyph == scaled.widestGlyph)
    Swag.require(split.width > 0 and split.width < 25)
}
