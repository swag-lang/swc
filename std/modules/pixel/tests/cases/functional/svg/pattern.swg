#global #[Swag.StrictSafety]
#global private

using Swag, Core

// A user-space pattern repeats its vector tile and clips it to the painted geometry.
#test
{
    const Source = """
        <svg width='20' height='12'><defs>\
        <pattern id='bars' patternUnits='userSpaceOnUse' width='4' height='4'>\
        <rect width='2' height='4' fill='#ff0000'/><rect x='2' width='2' height='4' fill='#0000ff'/>\
        </pattern></defs><rect x='2' y='2' width='16' height='8' fill='url(#bars)'/></svg>
        """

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
    const Source = """
        <svg width='40' height='20'><defs>\
        <pattern id='over' patternUnits='userSpaceOnUse' width='10' height='10'>\
        <rect width='10' height='10' fill='#ff0000'/><path stroke='#0000ff' stroke-width='4' d='M0 5H10'/></pattern>\
        <pattern id='alone' patternUnits='userSpaceOnUse' width='10' height='10'>\
        <path stroke='#0000ff' stroke-opacity='0.5' stroke-width='4' d='M0 5H10'/></pattern></defs>\
        <rect width='20' height='20' fill='url(#over)'/><rect x='20' width='20' height='20' fill='url(#alone)'/></svg>
        """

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

// The expected pixels below are those that Chromium paints.

// The tiles follow the space of the element, the offset of a `use`, and `patternTransform`.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='60'><defs>\
        <pattern id='p' width='10' height='10' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern>\
        <pattern id='q' href='#p' x='2' patternTransform='rotate(90) scale(2 1)'/>\
        <rect id='r' width='20' height='20' fill='url(#p)'/></defs>\
        <rect width='20' height='20' fill='url(#p)' transform='translate(3 4)'/><use href='#r' x='37' y='6'/>\
        <g transform='translate(100 5) rotate(90)'><rect width='30' height='30' fill='url(#p)'/></g>\
        <rect x='110' width='40' height='50' fill='url(#q)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {4,   5,  0xFFFF0000},
        {9,   5,  0xFFFFFF00},
        {9,   10, 0xFFFFFF00},
        {14,  15, 0xFFFF0000},
        {39,  8,  0xFFFF0000},
        {44,  8,  0xFFFFFF00},
        {44,  13, 0xFFFFFF00},
        {49,  18, 0xFFFF0000},
        {98,  7,  0xFFFF0000},
        {93,  7,  0xFFFFFF00},
        {93,  12, 0xFFFFFF00},
        {88,  17, 0xFFFF0000},
        {112, 6,  0xFFFFFF00},
        {112, 16, 0xFFFFFF00},
        {117, 6,  0xFFFF0000},
        {117, 16, 0xFFFFFF00},
        {122, 26, 0xFFFFFF00},
        {127, 26, 0xFFFF0000}]
    requirePixels(Source, 160, 60, Expected)
}

// Tiles and their content measure the box of the element, or the view box of the pattern.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='180' height='50'>\
        <pattern id='a' x='.1' width='.5' height='.5'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern><rect x='10' y='5' width='40' height='40' fill='url(#a)'/>\
        <pattern id='b' width='.5' height='1' patternContentUnits='objectBoundingBox'><rect width='.25' height='.5' fill='lime'/></pattern>\
        <rect x='60' y='5' width='40' height='40' fill='url(#b)'/>\
        <pattern id='c' width='20' height='10' viewBox='0 0 10 10' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern>\
        <rect x='110' width='20' height='20' fill='url(#c)' transform='translate(-10 0)'/>\
        <pattern id='d' width='.5' height='1' viewBox='0 0 10 10' preserveAspectRatio='none'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern>\
        <rect x='135' width='40' height='40' fill='url(#d)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {12,  7,  0x00000000},
        {15,  7,  0xFFFF0000},
        {21,  7,  0xFFFFFF00},
        {21,  13, 0xFFFFFF00},
        {27,  7,  0x00000000},
        {35,  7,  0xFFFF0000},
        {41,  33, 0xFFFFFF00},
        {65,  10, 0xFF00FF00},
        {65,  30, 0x00000000},
        {75,  10, 0x00000000},
        {85,  10, 0xFF00FF00},
        {85,  30, 0x00000000},
        {102, 2,  0xFFFFFF00},
        {107, 2,  0x00000000},
        {112, 2,  0x00000000},
        {112, 7,  0x00000000},
        {117, 2,  0xFFFF0000},
        {137, 10, 0xFFFF0000},
        {147, 10, 0xFFFFFF00},
        {137, 30, 0xFFFFFF00},
        {157, 10, 0xFFFF0000}]
    requirePixels(Source, 180, 50, Expected)
}

// A pattern takes the attributes and the content that it leaves out from the pattern it names.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='70' height='20'>\
        <pattern id='a' href='#b' width='20'/><pattern id='b' height='10' xlink:href='#c'/>\
        <pattern id='c' href='#a' width='10' height='20' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern>\
        <rect width='30' height='20' fill='url(#a)'/>\
        <pattern id='e' href='#c'><circle cx='5' cy='5' r='5' fill='blue'/></pattern><rect x='40' width='20' height='20' fill='url(#e)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {2,  2,  0xFFFF0000},
        {7,  7,  0xFFFFFF00},
        {15, 5,  0x00000000},
        {22, 2,  0xFFFF0000},
        {2,  12, 0xFFFF0000},
        {7,  17, 0xFFFFFF00},
        {45, 5,  0xFF0000FF},
        {45, 15, 0x00000000},
        {55, 5,  0xFF0000FF}]
    requirePixels(Source, 70, 20, Expected)
}

// A stroke shows the tiles, and keeps its width under a transform that changes them.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='50' fill='none' stroke-width='10'>\
        <pattern id='p' width='10' height='10' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern><rect x='10' y='10' width='30' height='30' stroke='url(#p)'/>\
        <pattern id='q' href='#p' patternTransform='scale(1 2)'/><path d='M60 10h30v30h-30z' stroke='url(#q)'/>\
        <path d='M10 0h40' stroke='url(#p)' transform='translate(110 0) rotate(90)' stroke-opacity='.5'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {7,   7,  0xFFFFFF00},
        {12,  7,  0xFFFFFF00},
        {7,   12, 0xFFFFFF00},
        {22,  7,  0xFFFFFF00},
        {25,  25, 0x00000000},
        {4,   25, 0x00000000},
        {57,  7,  0xFFFFFF00},
        {57,  15, 0xFFFFFF00},
        {62,  7,  0xFFFF0000},
        {57,  22, 0xFFFFFF00},
        {57,  35, 0xFFFFFF00},
        {75,  25, 0x00000000},
        {53,  25, 0x00000000},
        {97,  25, 0x00000000},
        {112, 12, 0x80FFFF00},
        {112, 17, 0x80FFFF00},
        {107, 12, 0x80FF0000},
        {107, 17, 0x80FFFF00},
        {104, 12, 0x00000000}]
    requirePixels(Source, 160, 50, Expected)
}

// Each tile hides what it does not hold, and it can show text, pictures, masks and other patterns.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='30'>\
        <pattern id='o' width='10' height='10' patternUnits='userSpaceOnUse' overflow='visible'><circle r='6' fill='red'/></pattern><rect width='30' height='30' fill='url(#o)'/>\
        <pattern id='i' width='1' height='1' patternContentUnits='objectBoundingBox'><use href='#k' transform='scale(.05 .025)'/></pattern>\
        <rect x='40' width='20' height='30' fill='url(#i)'/>\
        <defs><image id='k' width='20' height='20' preserveAspectRatio='none' href='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC'/></defs>\
        <pattern id='n' width='20' height='20' patternUnits='userSpaceOnUse'><rect width='15' height='15' fill='url(#f)' mask='url(#m)'/></pattern>\
        <pattern id='f' width='4' height='4' patternUnits='userSpaceOnUse'><rect width='2' height='4' fill='red'/></pattern>\
        <mask id='m'><rect width='15' height='8' fill='white'/></mask><rect x='80' width='30' height='30' fill='url(#n)'/>\
        <pattern id='s' width='10' height='10' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='url(#s)'/><rect width='4' height='4'/></pattern>\
        <rect x='120' width='30' height='30' fill='url(#s)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {2,   2,  0xFFFF0000},
        {8,   8,  0x00000000},
        {12,  12, 0xFFFF0000},
        {9,   5,  0x00000000},
        {50,  5,  0xFF0000FF},
        {50,  20, 0x00000000},
        {81,  5,  0xFFFF0000},
        {83,  5,  0x00000000},
        {85,  5,  0xFFFF0000},
        {81,  12, 0x00000000},
        {97,  5,  0x00000000},
        {101, 5,  0xFFFF0000},
        {122, 2,  0xFF000000},
        {126, 6,  0x00000000},
        {132, 12, 0xFF000000}]
    requirePixels(Source, 150, 30, Expected)
}

// A paint server that is missing or not valid leaves its place to the fallback color.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='150' height='20'>\
        <rect width='20' height='20' fill='url(#none)'/><rect x='25' width='20' height='20' fill='url(#none) red'/>\
        <pattern id='e' width='10' height='10' patternUnits='userSpaceOnUse'/><rect x='50' width='20' height='20' fill='url(#e) blue' fill-opacity='.5'/>\
        <pattern id='z'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern><rect x='75' width='20' height='20' fill='url(#z) lime'/>\
        <pattern id='p' width='10' height='10' patternUnits='userSpaceOnUse'><rect width='10' height='10' fill='yellow'/><rect width='5' height='5' fill='red'/></pattern><rect x='100' width='20' height='20' fill='url(#p) blue'/>\
        <path d='M125 10h20' stroke='url(#none) red' stroke-width='10'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  10, 0x00000000},
        {35,  10, 0xFFFF0000},
        {60,  10, 0x800000FF},
        {85,  10, 0xFF00FF00},
        {102, 2,  0xFFFF0000},
        {107, 7,  0xFFFFFF00},
        {135, 10, 0xFFFF0000}]
    requirePixels(Source, 150, 20, Expected)
}

// Extreme sizes and references without end finish without paint.
#test
{
    const Content = "<rect width='3000' height='5'/>"
    for attributes in ["width='1e-6' height='1e-6'", "width='1e38' height='1e38' x='1e38' patternTransform='scale(1e30)'",
                       "width='nan' height='1e400'", "width='5' height='5' patternTransform='scale(0)'",
                       "width='5' height='5' viewBox='0 0 0 1'"]
    {
        let source  = Format.toString("<svg width='20' height='20'><pattern id='p' patternUnits='userSpaceOnUse' %>%</pattern><rect width='9' height='9' fill='url(#p)' stroke='url(#p)'/></svg>", attributes, Content)
        let drawing = expect Svg.Drawing.parse(source)
        Swag.require(drawing.rasterize(20, 20, 1).isValid())
    }

    // Each pattern of a chain fills ten shapes with the next one.
    var chain = String.from("<svg width='60' height='60'>")
    for level in 12
    {
        chain.append(Format.toString("<pattern id='p%' width='1' height='1'>", level))
        for size in 10
        {
            chain.append(Format.toString("<rect width='%' height='%' fill='url(#p%)'/>", 40 + size, 50 - size, level + 1))
        }

        chain.append("</pattern>")
    }

    chain.append("<rect width='60' height='60' fill='url(#p0)'/></svg>")
    let drawing = expect Svg.Drawing.parse(chain)
    Swag.require(drawing.rasterize(60, 60, 1).isValid())
}
