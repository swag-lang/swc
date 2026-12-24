#global private

using Core, Pixel

#test
{
    let markup = """
        <style>
            html,body { margin: 0; background: #e8eee8; width: 100vw; height: 100vh; overflow: hidden }
            h1 { margin: 0; font-size: 15px }
            span { position: absolute; left: 50vw; top: 50vh; width: 20px; height: 12px; background: #a02160 }
        </style>
        <h1>Fixed page</h1><span></span>
        """
    let size   = Math.Point{120, 80}
    let full   = expect HtmlView.renderFixedImage(markup, size, {0, 0, 120, 80}, 1)
    let crop   = expect HtmlView.renderFixedImage(markup, size, {58, 38, 24, 16}, 2)
    Swag.require(full.width == 120 and full.height == 80 and crop.width == 48 and crop.height == 32)
    Swag.require(full.pixelColor(70, 45) == Color.fromRgb(160, 33, 96))
    Swag.require(crop.pixelColor(24, 14) == full.pixelColor(70, 45))
    Swag.require(crop.pixelColor(0, 0) == full.pixelColor(58, 38))
    Swag.require(full.pixelColor(119, 79) == Color.fromRgb(232, 238, 232))

    let clipped = expect HtmlView.renderFixedImage(markup, size, {-5, -8, 15, 20}, 1)
    Swag.require(clipped.width == 10 and clipped.height == 12)
    Swag.require(clipped.pixelColor(5, 5) == full.pixelColor(5, 5))
    var titlePainted = false
    for y in 20
    {
        for x in 90 where full.pixelColor(x, y) != Color.fromRgb(232, 238, 232)
        {
            titlePainted = true
        }
    }

    Swag.require(titlePainted)
}

#test
{
    const Embedded = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGNQzAr7D8IMMAYAPoYHgTM1UAcAAAAASUVORK5CYII="
    let markup = Format.toString("<style>body{margin:0}img{position:absolute;left:40px;top:24px;width:16px;height:12px}</style><img src='data:image/png;base64,%'>", Embedded)
    let image  = expect HtmlView.renderFixedImage(markup, {80, 60}, {38, 22, 24, 16}, 2)
    Swag.require(image.pixelColor(20, 12) == Color.fromRgb(33, 106, 86))
    Swag.require(image.pixelColor(0, 0) == Color.fromArgb(Argb.White))
    let transparent = expect HtmlView.renderFixedImage(markup, {80, 60}, {38, 22, 24, 16}, 2, paper: Color{})
    Swag.require(transparent.pixelColor(0, 0).a == 0)
    Swag.require(transparent.pixelColor(20, 12) == Color.fromRgb(33, 106, 86))
}

#test
{
    requireError(try HtmlView.renderFixedImage("", {120, 80}, {121, 0, 1, 1}, 1), Errors.BadParameterError)
    requireError(try HtmlView.renderFixedImage("", {8192, 8192}, {0, 0, 8192, 8192}, 1), Errors.OverflowError)
}

// A picture in Display P3 shows its sRGB colors.
#test
{
    let bytes  = expect File.readAllBytes(guiTestFixturePath("icc-p3.jpg"))
    let markup = Format.toString("<style>body { margin: 0 } img { position: absolute; left: 0; top: 0 }</style>" +
                                 "<img src='data:image/jpeg;base64,%' width='64' height='8'>",
                                 Base64.encode(bytes.toSlice()))
    let image = expect HtmlView.renderFixedImage(markup, {64, 8}, {0, 0, 64, 8}, 1)
    let color = image.pixelColor(20, 4)
    Swag.require(Math.abs(cast(s32, color.r) - 0xD9) <= 2 and
                 Math.abs(cast(s32, color.g) - 0x2A) <= 2 and
                 Math.abs(cast(s32, color.b) - 0x17) <= 2,
                 Format.toString("%", color).toString())
}
