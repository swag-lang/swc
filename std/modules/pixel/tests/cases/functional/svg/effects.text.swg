#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Box units measure text between the ascent and the descent of its font: here ten units above the
// baseline and two below it. The expected pixels are those that Chromium paints with the same font.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='200' height='60' font-family='Blocks' font-size='10'>\
        <mask id='m' x='0' y='0' width='1' height='1' maskContentUnits='objectBoundingBox'><rect width='.5' height='1' fill='white'/></mask>\
        <g mask='url(#m)'><text x='10' y='20'>AAAA</text></g>\
        <text x='100' y='20' text-anchor='middle' mask='url(#m)'>AA<tspan dx='10'>A</tspan></text>\
        <filter id='f' x='0' y='0' width='1' height='1'><feFlood flood-color='blue'/></filter><text x='150' y='20' filter='url(#f)'>AAA</text>\
        <clipPath id='c' clipPathUnits='objectBoundingBox'><rect width='1' height='.5'/></clipPath>\
        <g clip-path='url(#c)'><text x='10' y='50'>A</text><rect x='20' y='40' width='10' height='20' fill='red'/></g>\
        <text filter='url(#f)' transform='translate(100 30) rotate(90)'>AA</text></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {15,  18, 0xFF000000},
        {25,  18, 0xFF000000},
        {35,  18, 0x00000000},
        {45,  18, 0x00000000},
        {85,  18, 0xFF000000},
        {95,  18, 0xFF000000},
        {115, 18, 0x00000000},
        {155, 15, 0xFF0000FF},
        {175, 21, 0xFF0000FF},
        {175, 25, 0x00000000},
        {145, 15, 0x00000000},
        {15,  48, 0xFF000000},
        {25,  45, 0xFFFF0000},
        {25,  52, 0x00000000},
        {99,  40, 0xFF0000FF},
        {107, 40, 0xFF0000FF},
        {95,  40, 0x00000000},
        {111, 40, 0x00000000}]

    let font    = getTestFixturePath("blocks.ttf")
    let drawing = expect Svg.Drawing.parse(Source, {fontFileName: font.toString()})
    let image   = drawing.rasterize(200, 60, 1)
    for pixel in Expected
    {
        let actual = image.pixelColor(pixel.x, pixel.y)
        Swag.require(actual.argb == pixel.argb or actual.a | cast(u8, pixel.argb >> 24) == 0, Format.toString("pixel %, %", pixel.x, pixel.y).toString())
    }
}
