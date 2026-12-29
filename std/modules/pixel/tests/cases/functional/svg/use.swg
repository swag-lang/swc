#global #[Swag.StrictSafety]
#global private

using Swag, Core

// The expected pixels are those that Chromium paints.

// A `use` finds an element outside `defs`, before or after it, and gives it the paint it leaves unset.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='30'>\
        <use href='#late' x='30' fill='blue'/>\
        <rect id='a' width='20' height='20' fill='red'/><use href='#a' x='60' fill='blue'/>\
        <defs><rect id='late' width='20' height='20' stroke='lime' stroke-width='6'/></defs>\
        <use href='#b' x='90' opacity='.5'/><g display='none' opacity='.2'><path id='b' d='M0 0h20v20h-20z' fill='red'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  10, 0xFFFF0000},
        {40,  10, 0xFF0000FF},
        {31,  10, 0xFF00FF00},
        {70,  10, 0xFFFF0000},
        {100, 10, 0x80FF0000},
        {115, 10, 0x00000000}]
    requirePixels(Source, 120, 30, Expected)
}

// References nest in both directions, and an element that holds itself through them ends.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='60'>\
        <use href='#outer' x='60'/><g id='outer' fill='green'><use href='#inner'/><use href='#inner' x='20' fill='red'/></g>\
        <defs><g id='inner'><rect width='10' height='10'/><rect y='10' width='10' height='10' fill='blue'/></g></defs>\
        <g id='self'><rect y='25' width='10' height='10'/><use href='#self' x='20'/></g>\
        <g id='b'><rect y='40' width='10' height='10' fill='red'/><use href='#c' x='20'/></g>\
        <g id='c'><rect y='50' width='10' height='10' fill='blue'/><use href='#b' x='20'/></g>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {5,  5,  0xFF008000},
        {25, 5,  0xFFFF0000},
        {5,  15, 0xFF0000FF},
        {65, 5,  0xFF008000},
        {85, 5,  0xFFFF0000},
        {85, 15, 0xFF0000FF},
        {5,  30, 0xFF000000},
        {25, 30, 0x00000000},
        {5,  45, 0xFFFF0000},
        {25, 45, 0xFFFF0000},
        {45, 45, 0x00000000},
        {5,  55, 0xFF0000FF},
        {25, 55, 0xFF0000FF},
        {45, 55, 0x00000000}]
    requirePixels(Source, 120, 60, Expected)
}

// Definitions that multiply through their references stop early.
#test
{
    var levels = String.from("<g id='g0'><rect width='1' height='1'/></g>")
    for level in 1 until 12
    {
        levels.append(Format.toString("<g id='g%'>", level))
        for _ in 10
        {
            levels.append(Format.toString("<use href='#g%'/>", level - 1))
        }

        levels.append("</g>")
    }

    // Without `defs`, each reference reads its element again.
    for source in ["<svg width='20' height='20'><defs>%</defs><use href='#g11'/></svg>", "<svg width='20' height='20'>%</svg>"]
    {
        let text    = Format.toString(source, levels)
        let drawing = expect Svg.Drawing.parse(text)
        Swag.require(drawing.shapeCount() < 1_000_000)
    }
}

// Pictures, clips, masks and markers of a definition stay with each copy of it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='160' height='60'>\
        <defs><clipPath id='k'><rect width='10' height='20'/></clipPath><mask id='m'><rect x='30' width='20' height='10' fill='white'/></mask>\
        <marker id='h' markerWidth='6' markerHeight='6' refX='3' refY='3'><rect width='6' height='6' fill='red'/></marker>\
        <g id='a'><rect width='20' height='20' clip-path='url(#k)'/><rect x='30' width='20' height='20' mask='url(#m)' fill='blue'/></g>\
        <path id='p' d='M0 0H20' stroke='black' stroke-width='2' marker-end='url(#h)'/>\
        <g id='i'><image width='20' height='20' href='data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC'/></g></defs>\
        <use href='#a' x='5' y='5'/><use href='#a' transform='translate(80 30)'/><use href='#p' x='10' y='45'/><use href='#i' x='140' y='5'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  15, 0xFF000000},
        {20,  15, 0x00000000},
        {45,  10, 0xFF0000FF},
        {45,  20, 0x00000000},
        {85,  40, 0xFF000000},
        {95,  40, 0x00000000},
        {120, 35, 0xFF0000FF},
        {120, 45, 0x00000000},
        {15,  45, 0xFF000000},
        {33,  48, 0xFFFF0000},
        {150, 15, 0xFF0000FF}]
    requirePixels(Source, 160, 60, Expected)
}

// A `symbol` and an `svg` take the size of the `use` that names them, and hide what they do not hold.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='200' height='50'>\
        <use href='#s' x='10' y='5' width='40' height='40'/>\
        <symbol id='s' viewBox='0 0 20 20' fill='red'><circle cx='10' cy='10' r='14'/><use href='#t'/></symbol>\
        <defs><rect id='t' x='8' y='8' width='4' height='4' fill='black'/>\
        <svg id='v' viewBox='0 0 10 10' width='20' height='20'><rect width='8' height='20' fill='blue'/></svg></defs>\
        <use href='#v' x='60'/><use href='#v' x='90' width='50' height='40'/>\
        <svg x='150' y='10' width='20' height='40' viewBox='0 0 10 10' preserveAspectRatio='xMinYMin'><rect x='-5' width='30' height='30' fill='lime'/></svg>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {11,  25, 0xFFFF0000},
        {9,   25, 0x00000000},
        {30,  6,  0xFFFF0000},
        {30,  25, 0xFF000000},
        {65,  10, 0xFF0000FF},
        {78,  10, 0x00000000},
        {65,  25, 0x00000000},
        {100, 35, 0xFF0000FF},
        {130, 35, 0x00000000},
        {100, 45, 0x00000000},
        {145, 20, 0x00000000},
        {155, 20, 0xFF00FF00},
        {155, 45, 0xFF00FF00},
        {175, 20, 0x00000000}]
    requirePixels(Source, 200, 50, Expected)
}

// An empty clip hides its element, and a clip can stand after the element that names it.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='20'>\
        <clipPath id='e'/><rect width='20' height='20' clip-path='url(#e)'/>\
        <rect x='30' width='20' height='20' clip-path='url(#late)'/><clipPath id='late'><use href='#c' x='30'/></clipPath>\
        <rect id='c' width='10' height='20' fill='none'/>\
        <clipPath id='n'><rect width='90' height='90' display='none'/></clipPath><rect x='60' width='20' height='20' clip-path='url(#n)'/>\
        <rect x='90' width='20' height='20' clip-path='url(#missing)'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  10, 0x00000000},
        {35,  10, 0xFF000000},
        {45,  10, 0x00000000},
        {70,  10, 0x00000000},
        {100, 10, 0xFF000000}]
    requirePixels(Source, 120, 20, Expected)
}

// Selectors see the copy that a `use` makes without the ancestors and the siblings of its element.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='120' height='20'><style>\
        .k rect { fill: red } #u rect { fill: blue } circle + path { fill: red } path:last-child { fill: cyan } #a rect { stroke: lime; stroke-width: 6 }</style>\
        <g class='k'><g id='a'><rect width='20' height='20'/></g></g><use id='u' href='#a' x='30'/>\
        <defs class='k'><rect id='r' width='20' height='20'/></defs><use href='#r' x='60' fill='yellow'/>\
        <circle r='1'/><path id='p' d='M90 0h10v10h-10z'/><use href='#p' x='15'/><circle r='1'/>\
        </svg>
        """

    const Expected: [?] ExpectedPixel = [
        {10,  10, 0xFFFF0000},
        {31,  10, 0xFF00FF00},
        {40,  10, 0xFF000000},
        {70,  10, 0xFFFFFF00},
        {95,  5,  0xFFFF0000},
        {110, 5,  0xFF00FFFF}]
    requirePixels(Source, 120, 20, Expected)
}

// The text of a definition is drawn at the place and in the color of each copy.
#test
{
    const Copied = """
        <svg width='80' height='40' font-size='20'><defs><g id='t'><text x='2' y='18'>A<tspan fill='red'>B</tspan></text></g></defs>\
        <use href='#t' fill='blue'/><use href='#t' x='40' y='20'/></svg>
        """
    const Direct = """
        <svg width='80' height='40' font-size='20'><text fill='blue' x='2' y='18'>A<tspan fill='red'>B</tspan></text>\
        <text x='42' y='38'>A<tspan fill='red'>B</tspan></text></svg>
        """

    let font    = getTestFixturePath("blocks.ttf")
    let options = Svg.ParseOptions{fontFileName: font}
    let copied  = expect Svg.Drawing.parse(Copied, options)
    let direct  = expect Svg.Drawing.parse(Direct, options)
    let image   = copied.rasterize(80, 40, 1)
    let wanted  = direct.rasterize(80, 40, 1)
    Swag.require(image.pixelColor(6, 14).b > 200 and image.pixelColor(46, 34).a > 200)
    Swag.require(image.pixels.toSlice() == wanted.pixels.toSlice())
}
