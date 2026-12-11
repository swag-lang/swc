#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Inline declarations override presentation and stylesheet values before opacity and paint are resolved.
#test
{
    let source   = expect File.readAllText(getTestFixturePath("svg.style.cascade.svg"))
    let drawing  = expect Svg.Drawing.parse(source.toString())
    let image    = drawing.rasterize(64, 16, 1)
    let expected = image.pixelColor(4, 4)
    Swag.require(expected.r == 255 and expected.g == 0 and expected.b == 0)
    Swag.require(Math.abs(cast(s32, expected.a) - 128) <= 1)
    Swag.require(image.pixelColor(20, 4) == expected)
    Swag.require(image.pixelColor(36, 4) == expected)
    Swag.require(image.pixelColor(52, 4) == expected)
    Swag.require(image.pixelColor(52, 13) == expected)
}

// A child composes its own opacity and transform onto the enclosing group once.
#test
{
    const Source = """
        <svg width="32" height="16">
          <g opacity=".5" transform="translate(2 0)">
            <rect width="8" height="8" opacity=".5" transform="translate(4 0)"/>
            <rect y="8" width="8" height="8" style="opacity: .5; transform: translate(4 0)"/>
          </g>
        </svg>
        """
    let drawing  = expect Svg.Drawing.parse(Source)
    let image    = drawing.rasterize(32, 16, 1)
    let expected = image.pixelColor(7, 4)
    Swag.require(Math.abs(cast(s32, expected.a) - 64) <= 1)
    for y in 8
    {
        for x in 32
        {
            Swag.require(image.pixelColor(x, y + 8) == image.pixelColor(x, y))
        }
    }
}

// Font-relative spacing uses the winning size regardless of inline declaration order.
#test
{
    let fontPath = getTestFixturePath("segoe-ui.ttf")
    let options  = Svg.ParseOptions{fontFileName: fontPath.toString()}
    const Source = #stringof("<svg width='100' height='26'><text x='2' y='19'>",
                             "<tspan style='letter-spacing:.25em;word-spacing:12.5%;font-size:20;",
                             "fill:currentColor;color:red;opacity:.5'>AB C</tspan></text></svg>")
    const Control = #stringof("<svg width='100' height='26'><text x='2' y='19'>",
                              "<tspan font-size='20' letter-spacing='5' word-spacing='2.5' ",
                              "fill='red' opacity='.5'>AB C</tspan></text></svg>")
    let styled   = expect Svg.Drawing.parse(Source, options)
    let control  = expect Svg.Drawing.parse(Control, options)
    let image    = styled.rasterize(100, 26, 1)
    let expected = control.rasterize(100, 26, 1)
    var painted  = false
    for y in 26
    {
        for x in 100
        {
            let pixel = image.pixelColor(x, y)
            Swag.require(pixel == expected.pixelColor(x, y))
            painted = painted or pixel.a > 0
        }
    }

    Swag.require(painted)
}
