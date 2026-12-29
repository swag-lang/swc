#global #[Swag.StrictSafety]
#global private

using Swag, Core

// The expected pixels are those that Chromium paints. Each row holds eight squares under one rule.

private const Row = """
    <rect width='10' height='10'/><circle class='a' cx='15' cy='5' r='5'/><rect class='a b' x='20' width='10' height='10'/>\
    <rect id='i' x='30' width='10' height='10'/>\
    <circle cx='45' cy='5' r='5'/><rect class='x:1 2y' x='50' width='10' height='10'/><circle class='b' cx='65' cy='5' r='5'/>\
    <rect x='70' width='10' height='10'/>
    """

func requireSelected(selector: string, expected: string)
{
    let source  = Format.toString("<svg xmlns='http://www.w3.org/2000/svg' width='80' height='10'><style>@namespace s url(http://www.w3.org/2000/svg);@namespace o url(urn:o);% {fill:red}</style><g>%</g></svg>", selector, Row)
    let drawing = expect Svg.Drawing.parse(source)
    let image   = drawing.rasterize(80, 10, 1)
    for index in expected.count
    {
        let isRed = image.pixelColor(cast(s32, index) * 10 + 5, 5).argb == 0xFFFF0000
        Swag.require(isRed == (expected[index] == 'x'), Format.toString("% %", selector, image.pixelColor(cast(s32, index) * 10 + 5, 5)).toString())
    }
}

// Lists, places, namespaces and escapes select the elements that a browser selects.
#test
{
    requireSelected("rect:not(.a)", "x..x.x.x")
    requireSelected("circle:not(.a, .b)", "....x...")
    requireSelected("g > :not(:hover, #i)", "xxx.xxxx")
    requireSelected("g > :is(#i, .b)", "..xx..x.")
    requireSelected("rect:where(.b, ::before)", "..x.....")
    requireSelected("g > :nth-child(odd)", "x.x.x.x.")
    requireSelected("g > :nth-child( 3n + 2 )", ".x..x..x")
    requireSelected("g > :nth-child(-n+3)", "xxx.....")
    requireSelected(":nth-last-child(2)", "......x.")
    requireSelected("rect:nth-of-type(2)", "..x.....")
    requireSelected("rect:nth-last-of-type(2n)", "..x..x..")
    requireSelected("circle:first-of-type", ".x......")
    requireSelected("rect:last-of-type", ".......x")
    requireSelected("rect:only-of-type", "........")
    requireSelected("g:only-of-type > rect", "x.xx.x.x")
    requireSelected("s|rect", "x.xx.x.x")
    requireSelected("*|circle", ".x..x.x.")
    requireSelected("o|rect", "........")
    requireSelected("|rect", "........")
    requireSelected("g > :not(|rect)", "xxxxxxxx")
    requireSelected(".x\\:1", ".....x..")
    requireSelected(".\\32 y", ".....x..")
    requireSelected("rect:not(", "........")
    requireSelected("rect:nth-child(x)", "........")
    requireSelected(":not(.a:not(.b)) + rect", "...x.x.x")
}

// A layer yields to the ones after it and to the rules outside any layer, except for important declarations.
#test
{
    const Source = """
        <svg xmlns='http://www.w3.org/2000/svg' width='60' height='10'><style>@layer late, early; @layer early{.a{fill:red}.b{fill:red!important}#c{fill:red}} @layer late{.a.a{fill:blue}.b{fill:blue!important}}\
        .c{fill:lime} @layer deep{.d{fill:red} @layer in{.d.d{fill:blue}}} @layer{.d{fill:lime}}\
        @supports (fill:red) and (not (-moz-x:none)){.e{fill:lime}} @supports not (fill:red){.e{fill:red}}</style>\
        <rect class='a' width='10' height='10'/><rect class='b' x='10' width='10' height='10'/><rect class='c' id='c' x='20' width='10' height='10'/>\
        <rect class='d' x='30' width='10' height='10'/><rect class='e' x='40' width='10' height='10'/></svg>
        """

    const Expected: [?] ExpectedPixel = [
        {5,  5, 0xFFFF0000},
        {15, 5, 0xFF0000FF},
        {25, 5, 0xFF00FF00},
        {35, 5, 0xFF00FF00},
        {45, 5, 0xFF00FF00}]
    requirePixels(Source, 60, 10, Expected)
}
