using Swag, Core

// Filter primitives compose in declaration order: blur first, then offset the result.
#test
{
    const Source = """\
        <svg width='32' height='20'><defs><filter id='soft-shift'>\
        <feGaussianBlur stdDeviation='2'/><feOffset dx='5' dy='0'/>\
        </filter></defs><rect x='4' y='6' width='8' height='8' fill='#ff0000' filter='url(#soft-shift)'/></svg>"""

    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(32, 20, 1)
    let before  = image.pixelColor(3, 10)
    let center  = image.pixelColor(13, 10)
    let feather = image.pixelColor(18, 10)
    Swag.require(before.a < 16)
    Swag.require(center.r > 80 and center.a > 80)
    Swag.require(feather.a > 0 and feather.a < center.a)
}

// SourceAlpha covers the whole group and only the leftmost covered pixels receive the shadow.
#test
{
    const Source = """\
        <svg width='28' height='20' xmlns='http://www.w3.org/2000/svg'>
          <defs><filter id='inside' filterUnits='userSpaceOnUse' x='0' y='0' width='28' height='20' color-interpolation-filters='sRGB'>
            <feFlood flood-opacity='0' result='clear'/>
            <feBlend in='SourceGraphic' in2='clear' result='shape'/>
            <feColorMatrix in='SourceAlpha' values='0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0' result='hard'/>
            <feOffset dx='2'/>
            <feComposite in2='hard' operator='arithmetic' k2='-1' k3='1'/>
            <feColorMatrix values='0 0 0 0 1  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0'/>
            <feBlend in2='shape'/>
          </filter></defs>
          <g filter='url(#inside)'>
            <rect x='5' y='5' width='8' height='10' fill='#0000ff'/>
            <rect x='10' y='5' width='8' height='10' fill='#00ff00'/>
          </g>
        </svg>"""
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(28, 20, 1)
    assertImage(image, 28, 20, .BGRA8)
    assertPixel(image, 5, 9, Color.fromRgb(255, 0, 0))
    assertPixel(image, 8, 9, Color.fromRgb(0, 0, 255))
    assertPixel(image, 10, 9, Color.fromRgb(0, 255, 0))
    assertPixel(image, 17, 9, Color.fromRgb(0, 255, 0))
    Swag.require(image.pixelColor(4, 9).a == 0 and image.pixelColor(18, 9).a == 0)
}

// Named inputs and filters retain the same coordinate system in a cropped viewport.
#test
{
    const Source = """\
        <svg width='30' height='22' xmlns='http://www.w3.org/2000/svg'>
          <defs><filter id='edge' filterUnits='userSpaceOnUse' x='0' y='0' width='30' height='22' color-interpolation-filters='sRGB'>
            <feOffset in='SourceAlpha' dx='2' result='shift'/>
            <feGaussianBlur in='shift' stdDeviation='1.25 0.75' result='blur'/>
            <feComposite in='blur' in2='SourceAlpha' operator='out' result='fringe'/>
            <feColorMatrix in='fringe' values='0 0 0 0 1  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0'/>
          </filter></defs>
          <rect x='5' y='5' width='8' height='10' fill='#0000ff' filter='url(#edge)'/>
        </svg>"""
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(30, 22, 1)
    let region  = drawing.rasterizeRegion(10, 6, 9, 10, 1)
    assertImage(region, 9, 10, .BGRA8)
    Swag.require(image.pixelColor(9, 9).a == 0)
    let center = image.pixelColor(13, 9)
    let fringe = image.pixelColor(15, 9)
    Swag.require(center.r > 240 and center.a > fringe.a and fringe.a > 0)
    Swag.require(image.pixelColor(20, 9).a == 0)
    for y in region.height
    {
        for x in region.width
        {
            Swag.require(region.pixelColor(x, y) == image.pixelColor(x + 10, y + 6))
        }
    }
}

// An unresolved input cannot move or blur the source through a partial chain.
#test
{
    const Source = """\
        <svg width='24' height='16' xmlns='http://www.w3.org/2000/svg'>
          <defs><filter id='missing' filterUnits='userSpaceOnUse' x='0' y='0' width='24' height='16' color-interpolation-filters='sRGB'>
            <feOffset dx='9' result='shift'/>
            <feBlend in='not-defined' in2='shift'/>
          </filter></defs>
          <g filter='url(#missing)'><rect x='2' y='3' width='6' height='6' fill='#ff0000'/></g>
        </svg>"""
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(24, 16, 1)
    assertPixel(image, 4, 5, Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(13, 5).a == 0)
}

// Without units, a region is a share of the box, and the graph works on linear light.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='40'>\
        <filter id='f'><feFlood flood-color='#804020' flood-opacity='.5' result='c'/><feBlend in='SourceGraphic' in2='c'/></filter>\
        <rect x='10' y='10' width='30' height='20' fill='#4080c0' filter='url(#f)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {20, 20, 0xFF4080C0},
        {12, 20, 0xFF4080C0},
        {8,  20, 0x80814222},
        {50, 20, 0x00000000},
        {40, 20, 0x80814222},
        {4,  4,  0x00000000}]
    requirePixels(Source, 60, 40, Expected)
}

// Percentages of a user-space region measure the view box.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'>\
        <filter id='f' filterUnits='userSpaceOnUse' x='0%' y='0%' width='50%' height='50%'><feColorMatrix in='SourceGraphic' values='0.5 0 0 0 0 0 0.5 0 0 0 0 0 0.5 0 0 0 0 0 1 0'/></filter>\
        <rect width='40' height='40' fill='#c08040' filter='url(#f)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0xFF8C5C2C},
        {30, 10, 0x00000000},
        {10, 30, 0x00000000}]
    requirePixels(Source, 40, 40, Expected)
}
