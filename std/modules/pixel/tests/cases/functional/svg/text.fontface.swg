#global #[Swag.StrictSafety]
#global private

using Swag, Core

private func requirePixelsWithFont(source: string, width, height: s32, pixels: [..] const ExpectedPixel)
{
    let drawing = expect Svg.Drawing.parse(source, {fontFileName: getTestFixturePath("blocks.ttf")})
    let image   = drawing.rasterize(width, height, 1)
    for expected in pixels
    {
        let actual = image.pixelColor(expected.x, expected.y)
        Swag.require(Math.abs(cast(s32, actual.a) - cast(s32, expected.argb >> 24)) <= 24 and
                     (actual.a < 24 or actual.r == cast(u8, (expected.argb >> 16) & 255)),
                     Format.toString("% %: %", expected.x, expected.y, actual).toString())
    }
}

// Text uses the faces that the document brings. The letters of each face are blocks of their own height, so the
// first free row above a letter names the face.
#test
{
    let source = expect File.readAllText(getTestFixturePath("embedded-faces.svg"))
    const Expected: [?] ExpectedPixel = [
        {25, 34, 0xFF000000},     // The face of normal weight, 12 pixels high.
        {25, 24, 0},
        {47, 34, 0xFF000000},
        {60, 34, 0},     // A space has the width of its face too.
        {85, 34, 0xFF000000},
        {25, 56, 0xFF000000},     // The bold face, 27 pixels high.
        {25, 49, 0},
        {25, 104, 0xFF000000},     // A WOFF face after two sources that cannot be read, 18 pixels high.
        {25, 99, 0},
        {25, 142, 0xFF000000},     // The face for Greek letters, 21 pixels high.
        {25, 136, 0},
        {25, 184, 0xFF000000},     // The family after one whose data is damaged.
        {25, 179, 0}]
    requirePixelsWithFont(source.toString(), 240, 220, Expected)
}

// A face that cannot be read leaves the text to the fallback face.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='60' font-size='30'>\
        <style>@font-face { font-family: Broken; src: url(data:font/ttf;base64,AAAA) }\
        @font-face { font-family: Remote; src: url(https://example.com/a.ttf) }\
        @font-face { font-family: Open</style>\
        <text x='10' y='20' font-family='Broken'>A</text>\
        <text x='10' y='50' font-family='Remote'>A</text>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {25, 14, 0xFF000000},
        {25, 4,  0},
        {25, 44, 0xFF000000},
        {25, 34, 0}]
    requirePixelsWithFont(Source, 60, 60, Expected)
}
