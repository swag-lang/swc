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

// Text follows a path. A letter stands with its middle on the path, and disappears past the ends.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='120' font-size='20'>\
        <text><textPath href='#down'>AA A</textPath></text>\
        <text><textPath href='#across' startOffset='50%' text-anchor='middle'>A<tspan fill='red'>B</tspan></textPath></text>\
        <defs><path id='down' d='M20 10V95'/><path id='across' d='M60 40H100L100 100' transform='translate(20,0)'/></defs>\
        </svg>
        """

    // The first path goes down, so letters 8 pixels high reach to its right.
    const Expected: [?] ExpectedPixel = [
        {24, 20, 0xFF000000},
        {24, 40, 0xFF000000},
        {24, 54, 0},     // The space.
        {24, 70, 0xFF000000},
        {24, 84, 0},
        {16, 20, 0},     // The other side of the path.
        {31, 20, 0},
        {124, 45, 0xFF000000},     // The second path has 100 pixels, and the text the 30 around its middle.
        {124, 59, 0xFFFF0000},
        {124, 68, 0},
        {100, 36, 0}]
    requirePixelsWithFont(Source, 160, 120, Expected)
}

// Text after the element starts where the path ends, and a missing path only hides its own text.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='100' font-size='20'>\
        <path id='p' d='M10 30H70' fill='none'/>\
        <text><textPath href='#p' startOffset='20'>A</textPath>A</text>\
        <text x='10' y='80'>A<textPath href='#none'>AAA</textPath>A</text>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20, 26, 0},
        {40, 26, 0xFF000000},
        {60, 26, 0},
        {80, 26, 0xFF000000},
        {20, 76, 0xFF000000},
        {40, 76, 0xFF000000},
        {60, 76, 0}]
    requirePixelsWithFont(Source, 160, 100, Expected)
}

// Oblique text has smooth edges.
#test
{
    const Source = "<svg xmlns='http://www.w3.org/2000/svg' width='80' height='80' font-size='20'><text transform='translate(20,20) rotate(20)'>AA</text></svg>"
    let drawing = expect Svg.Drawing.parse(Source, {fontFileName: getTestFixturePath("blocks.ttf")})
    let image   = drawing.rasterize(80, 80, 1)
    var soft: u64
    for y in 80
    {
        for x in 80
        {
            let alpha = image.pixelColor(x, y).a
            soft += alpha > 24 and alpha < 232 ? 1_u64 : 0
        }
    }

    Swag.require(soft >= 40, Format.toString("%", soft).toString())
}

// The spaces around the elements of a text collapse into one.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='40' font-size='20'>\
        <text x='10' y='20'> A <tspan> A</tspan> <tspan>A </tspan></text>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {20,  16, 0xFF000000},
        {35,  16, 0},
        {50,  16, 0xFF000000},
        {65,  16, 0},
        {80,  16, 0xFF000000},
        {100, 16, 0}]
    requirePixelsWithFont(Source, 160, 40, Expected)
}
