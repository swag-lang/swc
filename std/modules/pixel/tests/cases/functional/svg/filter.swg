#global #[Swag.StrictSafety]
using Swag, Core

// Filter primitives compose in declaration order: blur first, then offset the result.
#test
{
    const Source = """
        <svg width='32' height='20'><defs><filter id='soft-shift' x='-1' width='3'>\
        <feGaussianBlur stdDeviation='2'/><feOffset dx='5' dy='0'/>\
        </filter></defs><rect x='4' y='6' width='8' height='8' fill='#ff0000' filter='url(#soft-shift)'/></svg>
        """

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
    const Source = """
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
        </svg>
        """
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
    const Source = """
        <svg width='30' height='22' xmlns='http://www.w3.org/2000/svg'>
        <defs><filter id='edge' filterUnits='userSpaceOnUse' x='0' y='0' width='30' height='22' color-interpolation-filters='sRGB'>
        <feOffset in='SourceAlpha' dx='2' result='shift'/>
        <feGaussianBlur in='shift' stdDeviation='1.25 0.75' result='blur'/>
        <feComposite in='blur' in2='SourceAlpha' operator='out' result='fringe'/>
        <feColorMatrix in='fringe' values='0 0 0 0 1  0 0 0 0 0  0 0 0 0 0  0 0 0 1 0'/>
        </filter></defs>
        <rect x='5' y='5' width='8' height='10' fill='#0000ff' filter='url(#edge)'/>
        </svg>
        """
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
    const Source = """
        <svg width='24' height='16' xmlns='http://www.w3.org/2000/svg'>
        <defs><filter id='missing' filterUnits='userSpaceOnUse' x='0' y='0' width='24' height='16' color-interpolation-filters='sRGB'>
        <feOffset dx='9' result='shift'/>
        <feBlend in='not-defined' in2='shift'/>
        </filter></defs>
        <g filter='url(#missing)'><rect x='2' y='3' width='6' height='6' fill='#ff0000'/></g>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(24, 16, 1)
    assertPixel(image, 4, 5, Color.fromRgb(255, 0, 0))
    Swag.require(image.pixelColor(13, 5).a == 0)
}

// Without units, a region is a share of the box, and the graph works on linear light.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='40'>\
        <filter id='f'><feFlood flood-color='#804020' flood-opacity='.5' result='c'/><feBlend in='SourceGraphic' in2='c'/></filter>\
        <rect x='10' y='10' width='30' height='20' fill='#4080c0' filter='url(#f)'/>\
        </svg>
        """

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
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'>\
        <filter id='f' filterUnits='userSpaceOnUse' x='0%' y='0%' width='50%' height='50%'><feColorMatrix in='SourceGraphic' values='0.5 0 0 0 0 0 0.5 0 0 0 0 0 0.5 0 0 0 0 0 1 0'/></filter>\
        <rect width='40' height='40' fill='#c08040' filter='url(#f)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0xFF8C5C2C},
        {30, 10, 0x00000000},
        {10, 30, 0x00000000}]
    requirePixels(Source, 40, 40, Expected)
}

// Every operator and every blend mode combines a picture with the one behind it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='300' height='80' fill='#c06040' fill-opacity='.8'>\
        <filter id='over'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feComposite in='SourceGraphic' in2='o' operator='over'/></filter><rect x='15' y='10' width='30' height='20' filter='url(#over)'/>\
        <filter id='in'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feComposite in='SourceGraphic' in2='o' operator='in'/></filter><rect x='75' y='10' width='30' height='20' filter='url(#in)'/>\
        <filter id='out'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feComposite in='SourceGraphic' in2='o' operator='out'/></filter><rect x='135' y='10' width='30' height='20' filter='url(#out)'/>\
        <filter id='atop'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feComposite in='SourceGraphic' in2='o' operator='atop'/></filter><rect x='195' y='10' width='30' height='20' filter='url(#atop)'/>\
        <filter id='xor'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feComposite in='SourceGraphic' in2='o' operator='xor'/></filter><rect x='255' y='10' width='30' height='20' filter='url(#xor)'/>\
        <filter id='normal'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feBlend in='SourceGraphic' in2='o' mode='normal'/></filter><rect x='15' y='50' width='30' height='20' filter='url(#normal)'/>\
        <filter id='multiply'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feBlend in='SourceGraphic' in2='o' mode='multiply'/></filter><rect x='75' y='50' width='30' height='20' filter='url(#multiply)'/>\
        <filter id='screen'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feBlend in='SourceGraphic' in2='o' mode='screen'/></filter><rect x='135' y='50' width='30' height='20' filter='url(#screen)'/>\
        <filter id='darken'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feBlend in='SourceGraphic' in2='o' mode='darken'/></filter><rect x='195' y='50' width='30' height='20' filter='url(#darken)'/>\
        <filter id='lighten'><feFlood flood-color='#4080c0' flood-opacity='.7'/><feOffset dx='6' result='o'/><feBlend in='SourceGraphic' in2='o' mode='lighten'/></filter><rect x='255' y='50' width='30' height='20' filter='url(#lighten)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {16,  20, 0xCCC0603E},
        {30,  20, 0xF0B56662},
        {76,  20, 0x00000000},
        {90,  20, 0x8FC1603E},
        {136, 20, 0xCCC0603E},
        {150, 20, 0x3EC15F3E},
        {196, 20, 0x00000000},
        {210, 20, 0xB2B0676A},
        {256, 20, 0xCCC0603E},
        {270, 20, 0x61A06E83},
        {16,  60, 0xCCC0603E},
        {30,  60, 0xF0B56662},
        {76,  60, 0xCCC0603E},
        {90,  60, 0xF06E505C},
        {136, 60, 0xCCC0603E},
        {150, 60, 0xF0B788AD},
        {196, 60, 0xCCC0603E},
        {210, 60, 0xF0746662},
        {256, 60, 0xCCC0603E},
        {270, 60, 0xF0B579AA}]
    requirePixels(Source, 300, 80, Expected)
}

// A color matrix has short forms, and a primitive can work in another color space than its inputs.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='250' height='30' fill='#c06040'>\
        <filter id='a' color-interpolation-filters='sRGB'><feColorMatrix type='saturate' values='.3'/></filter><rect x='10' y='5' width='30' height='20' filter='url(#a)'/>\
        <filter id='b'><feColorMatrix type='hueRotate' values='70'/></filter><rect x='60' y='5' width='30' height='20' filter='url(#b)'/>\
        <filter id='c' color-interpolation-filters='sRGB'><feColorMatrix type='luminanceToAlpha'/></filter><rect x='110' y='5' width='30' height='20' filter='url(#c)'/>\
        <filter id='d'><feColorMatrix/></filter><rect x='160' y='5' width='30' height='20' filter='url(#d)'/>\
        <filter id='e'><feFlood flood-color='#808080' result='f' color-interpolation-filters='sRGB'/><feFlood flood-color='#c04040' flood-opacity='.5' result='g'/><feBlend in='g' in2='f'/></filter><rect x='210' y='5' width='30' height='20' filter='url(#e)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {25,  15, 0xFF8A6D63},
        {75,  15, 0xFF738700},
        {125, 15, 0x72000000},
        {175, 15, 0xFFC06040},
        {225, 15, 0xFFA46666}]
    requirePixels(Source, 250, 30, Expected)
}

// A blur, narrow or wide, ends at the region of its filter. Layers merge in order, and a shadow has its own color.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='300' height='100'>\
        <filter id='a'><feGaussianBlur stdDeviation='4'/></filter><rect x='20' y='30' width='40' height='30' fill='red' filter='url(#a)'/>\
        <filter id='b' x='-1' y='-1' width='3' height='3'><feGaussianBlur stdDeviation='15 9'/></filter><rect x='110' y='30' width='40' height='30' fill='red' filter='url(#b)'/>\
        <filter id='c' x='-1' y='-1' width='3' height='3'><feOffset in='SourceAlpha' dx='6' dy='6' result='s'/><feMerge><feMergeNode in='s'/><feMergeNode in='SourceGraphic'/></feMerge></filter><rect x='190' y='20' width='20' height='20' fill='red' filter='url(#c)'/>\
        <filter id='d' x='-1' y='-1' width='3' height='3'><feDropShadow dx='6' dy='6' stdDeviation='1' flood-color='blue' flood-opacity='.5'/></filter><rect x='240' y='20' width='20' height='20' fill='red' filter='url(#d)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {14,  45, 0x00000000},
        {40,  45, 0xFFFF0000},
        {130, 45, 0xC3FF0000},
        {90,  45, 0x15FF0000},
        {130, 20, 0x1DFF0000},
        {195, 25, 0xFFFF0000},
        {213, 43, 0xFF000000},
        {245, 25, 0xFFFF0000},
        {263, 42, 0x800000FF},
        {243, 43, 0x00000000}]
    requirePixels(Source, 300, 100, Expected)
}

// A filter without a primitive or without an area hides its element. One that does not exist changes nothing.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='20'><filter id='a'/><rect width='20' height='20' filter='url(#a)'/>\
        <filter id='b' width='0'><feOffset/></filter><rect x='20' width='20' height='20' filter='url(#b)'/><rect x='40' width='20' height='20' filter='url(#c)'/>\
        <filter id='d'><feMerge/></filter><rect x='60' width='20' height='20' filter='url(#d)'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0x00000000},
        {30, 10, 0x00000000},
        {50, 10, 0xFF000000},
        {70, 10, 0x00000000}]
    requirePixels(Source, 80, 20, Expected)
}

// The clip of an element, of its parents and of their viewports cuts the filtered picture, not its source.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='60'><clipPath id='c'><rect x='30' y='10' width='30' height='40'/></clipPath>\
        <filter id='a' x='-1' y='-1' width='3' height='3'><feOffset dx='20'/></filter>\
        <g clip-path='url(#c)'><rect x='5' y='15' width='30' height='20' fill='red' clip-path='url(#c)' filter='url(#a)'/><rect y='40' width='80' height='20'/></g>\
        <svg x='90' width='30' height='60'><rect width='15' height='20' y='15' fill='red' filter='url(#a)'/></svg></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {27,  25, 0x00000000},
        {33,  25, 0xFFFF0000},
        {50,  25, 0xFFFF0000},
        {57,  25, 0x00000000},
        {27,  45, 0x00000000},
        {45,  45, 0xFF000000},
        {65,  45, 0x00000000},
        {95,  25, 0x00000000},
        {115, 25, 0xFFFF0000},
        {123, 25, 0x00000000}]
    requirePixels(Source, 160, 60, Expected)
}

// Filters in filters end, whatever they ask for.
#test
{
    for attributes in ["stdDeviation='1e30'", "stdDeviation='nan 1e400'", "stdDeviation='9'"]
    {
        var source = String.from("<svg width='40' height='40'><filter id='a' x='-1e30' y='-1e30' width='2e30' height='2e30'>")
        source.append(Format.toString("<feGaussianBlur %/><feOffset dx='1e9'/><feMerge><feMergeNode in='x'></filter>", attributes))
        source.append(Format.toString("<filter id='b' x='-1' y='-1' width='3' height='3'><feGaussianBlur %/></filter><rect width='30' height='30' filter='url(#a)'/>", attributes))
        for _ in 40
        {
            source.append("<g filter='url(#b)' transform='rotate(9)'>")
        }

        source.append("<rect width='30' height='30'/></svg>")
        let drawing = expect Svg.Drawing.parse(source)
        Swag.require(drawing.rasterize(40, 40, 1).isValid())
    }
}
