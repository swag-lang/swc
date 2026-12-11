#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Without a view box, absolute root lengths also establish the user-space viewport.
#test
{
    let source  = expect File.readAllText(getTestFixturePath("svg.root.absolute.svg"))
    let drawing = expect Svg.Drawing.parse(source.toString())
    let size    = Math.Vector2{96, 48}
    Swag.require((expect Svg.parseImageSize(source.toString())) == size)
    Swag.require(drawing.naturalSize() == size)
    Swag.require(drawing.width == size.x and drawing.height == size.y)

    let image = drawing.rasterize(96, 48, 1)
    Swag.require(image.isValid())
    let frame  = Color.fromArgb(0xFF2468AC)
    let center = Color.fromArgb(0xFFC86420)
    for y in 48
    {
        for x in 96
        {
            let pixel = image.pixelColor(x, y)
            if x >= 36 and x < 60 and y >= 18 and y < 30
            {
                Swag.require(pixel == center)
            }
            else if x >= 12 and x < 84 and y >= 6 and y < 42
            {
                Swag.require(pixel == frame)
            }
            else
            {
                Swag.require(pixel.a == 0)
            }
        }
    }
}

// An explicit view box continues to define the artwork's user units.
#test
{
    const Source = """
        <svg width="1in" height="36pt" viewBox="0 0 192 96">
          <rect x="24" y="12" width="144" height="72" fill="#2468ac"/>
        </svg>
        """
    let drawing = expect Svg.Drawing.parse(Source)
    Swag.require(drawing.naturalSize() == Math.Vector2{96, 48})
    Swag.require(drawing.width == 192 and drawing.height == 96)
    let image = drawing.rasterize(96, 48, 1)
    Swag.require(image.pixelColor(10, 10).a == 0)
    Swag.require(image.pixelColor(13, 10) == Color.fromArgb(0xFF2468AC))
}
