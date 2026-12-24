using Swag, Core

// A user-space pattern repeats its vector tile and clips it to the painted geometry.
#test
{
    const Source = """\
        <svg width='20' height='12'><defs>\
        <pattern id='bars' patternUnits='userSpaceOnUse' width='4' height='4'>\
        <rect width='2' height='4' fill='#ff0000'/><rect x='2' width='2' height='4' fill='#0000ff'/>\
        </pattern></defs><rect x='2' y='2' width='16' height='8' fill='url(#bars)'/></svg>"""

    var source  = String.from(Source)
    let drawing = expect Svg.Drawing.parse(source.toString())

    // Paint references belong to the drawing after parsing.
    for ref byte in source.toSlice()
    {
        deref byte = ' '
    }

    let image = drawing.rasterize(20, 12, 1)
    Swag.require(image.pixelColor(0, 6).a == 0)
    let red  = image.pixelColor(4, 6)
    let blue = image.pixelColor(6, 6)
    Swag.require(red.r > 200 and red.b < 32 and red.a == 255)
    Swag.require(blue.b > 200 and blue.r < 32 and blue.a == 255)
    Swag.require(image.pixelColor(19, 6).a == 0)
}

// Strokes paint in a tile, over a fill or over nothing, and keep their opacity.
#test
{
    const Source = """\
        <svg width='40' height='20'><defs>\
        <pattern id='over' patternUnits='userSpaceOnUse' width='10' height='10'>\
        <rect width='10' height='10' fill='#ff0000'/><path stroke='#0000ff' stroke-width='4' d='M0 5H10'/></pattern>\
        <pattern id='alone' patternUnits='userSpaceOnUse' width='10' height='10'>\
        <path stroke='#0000ff' stroke-opacity='0.5' stroke-width='4' d='M0 5H10'/></pattern></defs>\
        <rect width='20' height='20' fill='url(#over)'/><rect x='20' width='20' height='20' fill='url(#alone)'/></svg>"""

    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(40, 20, 1)
    for y in [0, 10]
    {
        Swag.require(image.pixelColor(5, y + 1).argb == 0xFFFF0000 and image.pixelColor(5, y + 5).argb == 0xFF0000FF)
        let half = image.pixelColor(25, y + 5)
        Swag.require(image.pixelColor(25, y + 1).a == 0)
        Swag.require(half.a >= 126 and half.a <= 130 and half.b >= 253 and half.r <= 2, Format.toString("%", half).toString())
    }
}
