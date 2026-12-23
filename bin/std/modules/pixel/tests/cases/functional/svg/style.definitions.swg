#global private

using Core

private struct ExpectedPixel
{
    x, y: s32
    argb: u32
}

// Compares pixels, multiplied by their opacity, with the values Chromium paints.
private func requirePixels(source: string, width, height: s32, pixels: [..] const ExpectedPixel)
{
    func isNear(value, alpha, expected, expectedAlpha: u8)->bool => Math.abs(cast(s32, value) * alpha - cast(s32, expected) * expectedAlpha) <= 3 * 255

    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(width, height, 1)
    for expected in pixels
    {
        let actual = image.pixelColor(expected.x, expected.y)
        let wanted = Color.fromArgb(expected.argb)
        Swag.require(Math.abs(cast(s32, actual.a) - wanted.a) <= 2)
        Swag.require(isNear(actual.r, actual.a, wanted.r, wanted.a) and
                     isNear(actual.g, actual.a, wanted.g, wanted.a) and
                     isNear(actual.b, actual.a, wanted.b, wanted.a))
    }
}

// A `use` supplies the paint that the referenced element leaves unset. The paint of the
// elements around the definition does not reach it.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='20'>\
        <g fill='red'><defs fill='lime'><rect id='a' width='20' height='20'/>\
        <g id='g' fill='orange'><rect id='b' width='20' height='20'/></g></defs></g>\
        <use href='#a'/><use href='#a' x='20' fill='purple'/>\
        <g fill='teal'><use href='#b' x='40'/><use href='#g' x='60'/></g>\
        <use href='#a' x='80' fill='blue' opacity='.5'/><use href='#a' x='100' fill='none'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10,  10, 0xFF000000},
        {30,  10, 0xFF800080},
        {50,  10, 0xFF008080},
        {70,  10, 0xFFFFA500},
        {90,  10, 0x800000FF},
        {110, 10, 0x00000000}]
    requirePixels(Source, 120, 20, Expected)
}

// A definition can paint nothing on its own and take both paints from its reference.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='90' height='30'>\
        <defs fill='none'><path id='p' d='M5 5h20v20h-20z' stroke-width='4'/></defs>\
        <use href='#p'/><use href='#p' x='30' fill='green' stroke='blue'/>\
        <g color='red' stroke='currentColor'><use href='#p' x='60' fill='currentColor'/></g>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {15, 15, 0xFF000000},
        {5,  5,  0xFF000000},
        {45, 15, 0xFF008000},
        {35, 5,  0xFF0000FF},
        {75, 15, 0xFFFF0000},
        {65, 5,  0xFFFF0000}]
    requirePixels(Source, 90, 30, Expected)
}

// References inside definitions pass on the paint of the outer reference.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='20'>\
        <defs><rect id='a' width='20' height='20'/>\
        <g id='n'><use href='#a' fill='red'/><use href='#a' x='20'/></g></defs>\
        <use href='#n'/><use href='#n' x='40' fill='blue'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0xFFFF0000},
        {30, 10, 0xFF000000},
        {50, 10, 0xFFFF0000},
        {70, 10, 0xFF0000FF}]
    requirePixels(Source, 80, 20, Expected)
}

// The visibility of a definition comes from its reference, and an undisplayed reference paints nothing.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='20'>\
        <g visibility='hidden'><defs><rect id='a' width='20' height='20'/></defs>\
        <use href='#a'/><use href='#a' x='20' visibility='visible'/></g><use href='#a' x='40' display='none'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0x00000000},
        {30, 10, 0xFF000000},
        {50, 10, 0x00000000}]
    requirePixels(Source, 60, 20, Expected)
}

// The shapes of a marker inherit the paint of the marker and of the elements around it, and share
// the opacity of the marked element.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='20'>\
        <style>.m{fill:#a33}</style>\
        <g fill='green' transform='scale(3)' opacity='.5'><marker class='m' id='m' markerWidth='10' markerHeight='10' refX='5' refY='5' markerUnits='userSpaceOnUse'><rect width='10' height='10'/></marker>\
        <marker id='k' markerWidth='10' markerHeight='10' refX='5' refY='5' markerUnits='userSpaceOnUse'><rect width='10' height='10'/></marker></g>\
        <g opacity='.4'><path d='M20 10H60' marker-start='url(#m)' marker-end='url(#k)'/></g>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {20, 10, 0x66AA3232},
        {60, 10, 0x66008000}]
    requirePixels(Source, 80, 20, Expected)
}

// The shapes of a symbol inherit the paint of the symbol, but not that of the elements around it.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='80' height='20'>\
        <g fill='yellow'><symbol id='s' fill='blue' viewBox='0 0 10 10'><rect width='10' height='10'/></symbol>\
        <symbol id='t' viewBox='0 0 10 10'><rect width='10' height='10'/></symbol></g>\
        <use href='#s' width='20' height='20'/><use href='#s' x='20' width='20' height='20' fill='red'/>\
        <use href='#t' x='40' width='20' height='20'/><use href='#t' x='60' width='20' height='20' fill='red'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 10, 0xFF0000FF},
        {30, 10, 0xFF0000FF},
        {50, 10, 0xFF000000},
        {70, 10, 0xFFFF0000}]
    requirePixels(Source, 80, 20, Expected)
}

// A clip follows its inherited clip rule. Its shapes clip without paint, unless they are hidden.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='40'>\
        <g fill='none' clip-rule='evenodd'><clipPath id='a'><path d='M5 5h30v30h-30zM12 12h16v16h-16z'/></clipPath></g>\
        <clipPath id='b'><path fill-rule='evenodd' d='M45 5h30v30h-30zM52 12h16v16h-16z'/><rect x='80' width='20' height='10' visibility='hidden'/>\
        <rect x='85' y='15' width='10' height='10' stroke='red' stroke-width='9'/></clipPath>\
        <rect width='40' height='40' fill='red' clip-path='url(#a)'/><rect x='40' width='60' height='40' fill='blue' clip-path='url(#b)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 20, 0xFFFF0000},
        {20, 20, 0x00000000},
        {60, 20, 0xFF0000FF},
        {50, 20, 0xFF0000FF},
        {90, 20, 0xFF0000FF},
        {90, 5,  0x00000000}]
    requirePixels(Source, 100, 40, Expected)
}

// The interior of a polyline is filled as if it were closed. A line has none.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='30'>\
        <polyline points='5,5 25,5 25,25' fill='red'/><line x1='35' y1='5' x2='55' y2='5' fill='red'/><path d='M35 5L55 5'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {20, 8,  0xFFFF0000},
        {22, 18, 0xFFFF0000},
        {50, 8,  0x00000000}]
    requirePixels(Source, 60, 30, Expected)
}

// A gradient is placed on the bounds of the whole path and follows its fill rule.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='200' height='60'>\
        <linearGradient id='g'><stop stop-color='red'/><stop offset='1' stop-color='blue' stop-opacity='.2'/></linearGradient>\
        <path d='M5 5h30v30h-30zM45 5h30v30h-30z' fill='url(#g)'/>\
        <path fill-rule='evenodd' d='M80 5h50v50h-50zM90 15h30v30h-30zM100 25h10v10h-10z' fill='url(#g)'/>\
        <path d='M140 5h50v50h-50zM150 15h30v30h-30zM160 25h10v10h-10zM189 54l.1 .1l0 .1z' fill='url(#g)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10,  20, 0xEFEB0014},
        {50,  20, 0x7A5A00A5},
        {85,  30, 0xE9E3001C},
        {97,  30, 0x00000000},
        {105, 30, 0x977D0082},
        {125, 30, 0x451A00ED},
        {137, 30, 0x00000000},
        {160, 30, 0xAB970068},
        {172, 30, 0x7A5800A5},
        {180, 30, 0x5A3000CC}]
    requirePixels(Source, 200, 60, Expected)
}

// Under the nonzero rule, contours nested in one direction do not paint their area twice.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='50' height='50'>\
        <path d='M5 5h40v40h-40zM15 15h20v20h-20zM20 20h10v10h-10z' fill='red' fill-opacity='.5'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {10, 25, 0x80FF0000},
        {18, 25, 0x80FF0000},
        {25, 25, 0x80FF0000}]
    requirePixels(Source, 50, 50, Expected)
}

// `pathLength` calibrates the dashes that a reference supplies.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='20'>\
        <defs><path id='a' d='M0 10H100' pathLength='10'/></defs><use href='#a' stroke='red' stroke-width='6' stroke-dasharray='1'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {5,  10, 0xFFFF0000},
        {15, 10, 0x00000000},
        {25, 10, 0xFFFF0000},
        {35, 10, 0x00000000}]
    requirePixels(Source, 100, 20, Expected)
}

// An unstated size of a symbol is that of the picture, its aspect ratio is kept, and its viewport hides
// the content outside it.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='200' height='100'>\
        <symbol id='s' viewBox='0 0 10 10'><rect width='10' height='10' fill='red'/><rect x='8' width='10' height='10' fill='blue'/></symbol>\
        <symbol id='v' viewBox='0 0 10 10' overflow='visible'><rect width='14' height='10' fill='lime'/></symbol>\
        <symbol id='d' viewBox='0 0 200 100'><rect x='100' y='80' width='30' height='20'/></symbol>\
        <use href='#s' width='60' height='30'/><use href='#s' x='70' width='20' height='60'/>\
        <use href='#v' x='120' width='30' height='30'/><use href='#d'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {5,   15, 0x00000000},
        {20,  15, 0xFFFF0000},
        {40,  15, 0xFF0000FF},
        {80,  50, 0x00000000},
        {80,  20, 0xFFFF0000},
        {130, 20, 0xFF00FF00},
        {155, 20, 0xFF00FF00},
        {110, 90, 0xFF000000},
        {190, 90, 0x00000000}]
    requirePixels(Source, 200, 100, Expected)
}

// The viewport of a marker hides its content outside it, unless its overflow is visible.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='100' height='60'>\
        <marker id='m' markerWidth='10' markerHeight='10' refX='5' refY='5' markerUnits='userSpaceOnUse'><rect x='-5' y='-5' width='20' height='20' fill='red'/></marker>\
        <marker id='n' overflow='visible' markerWidth='10' markerHeight='10' refX='5' refY='5' markerUnits='userSpaceOnUse'><rect x='-5' y='-5' width='20' height='20' fill='red'/></marker>\
        <path d='M30 20H70' marker-start='url(#m)' marker-end='url(#n)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {30, 20, 0xFFFF0000},
        {30, 12, 0x00000000},
        {70, 20, 0xFFFF0000},
        {70, 12, 0xFFFF0000}]
    requirePixels(Source, 100, 60, Expected)
}

// A corner sharper than the miter limit is beveled.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='60'>\
        <g fill='none' stroke='black' stroke-width='10'><path d='M10 55L26 13L42 55'/><path d='M77 60L86 19L95 60'/></g>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {26, 8,  0xFF000000},
        {86, 8,  0x00000000},
        {86, 22, 0xFF000000}]
    requirePixels(Source, 120, 60, Expected)
}

// The edges of an open contour are those of its closed form.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'>\
        <path d='M10 10H50V50'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {30, 20, 0xFF000000},
        {48, 30, 0xFF000000},
        {49, 20, 0xFF000000},
        {49, 11, 0xFF000000}]
    requirePixels(Source, 60, 60, Expected)
}

// A gradient does not throw a spike out of a contour that is much smaller than a pixel.
#test
{
    const Source = """\
        <svg xmlns='http://www.w3.org/2000/svg' width='200' height='200'>\
        <linearGradient id='g'><stop stop-color='#ffffff' stop-opacity='.4'/><stop offset='1' stop-color='#ffffff' stop-opacity='.4'/></linearGradient>\
        <path d='M10 10h80v180h-80zM150.028 100.694c.012.085.027.174.04.259l-.008-.026-.032-.233z' fill='url(#g)'/>\
        </svg>"""

    const Expected: [?] ExpectedPixel = [
        {50,  50,  0x66FFFFFF},
        {149, 97,  0x00000000},
        {151, 112, 0x00000000},
        {155, 138, 0x00000000}]
    requirePixels(Source, 200, 200, Expected)
}
