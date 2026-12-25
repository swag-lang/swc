#global private

using Core, Pixel

#test
{
    const Tile = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwPCfkeE/w38GBgAc+AP+/XLlFAAAAABJRU5ErkJggg=="
    let source = Format.toString("""

        <style>
        body { margin: 0; background: white }
        .tile { position: absolute; background-image: url(%) }
        #horizontal { left: 10px; top: 8px; width: 38px; height: 20px; border-top: 2px solid transparent;
        background-repeat: REPEAT-X; background-repeat: round }
        #vertical { left: 60px; top: 8px; width: 18px; height: 25px; background-repeat: no-repeat repeat }
        #both { left: 10px; top: 42px; width: 38px; height: 14px; background-repeat: repeat }
        #reset { left: 60px; top: 42px; width: 32px; height: 12px; background-repeat: repeat;
        background: white; background-image: url(%) }
        </style>
        <div id=horizontal class=tile></div><div id=vertical class=tile></div>
        <div id=both class=tile></div><div id=reset class=tile></div>

        """, Tile, Tile)

    let page  = expect HtmlView.renderFixedImage(source.toString(), {100, 60}, {0, 0, 100, 60}, 1)
    let white = Color.fromArgb(Argb.White)
    let red   = Color.fromArgb(Argb.Red)
    let green = Color.fromArgb(Argb.Lime)
    let blue  = Color.fromArgb(Argb.Blue)
    Swag.require(page.pixelColor(10, 9) == white and page.pixelColor(10, 10) == red)
    Swag.require(page.pixelColor(31, 10) == blue and page.pixelColor(32, 11) == green)
    Swag.require(page.pixelColor(32, 12) == white)
    Swag.require(page.pixelColor(60, 16) == red and page.pixelColor(60, 17) == green)
    Swag.require(page.pixelColor(62, 17) == white)
    Swag.require(page.pixelColor(15, 49) == Color.fromArgb(Argb.Yellow))
    Swag.require(page.pixelColor(16, 48) == red)
    Swag.require(page.pixelColor(60, 42) == red and page.pixelColor(90, 53) == green)

    // The crop starts on the second column of a tile. Clipping must keep the phase at the box.
    let crop = expect HtmlView.renderFixedImage(source.toString(), {100, 60}, {19, 10, 21, 5}, 1)
    Swag.require(crop.pixelColor(0, 0) == blue and crop.pixelColor(1, 0) == red)
    Swag.require(crop.pixelColor(0, 2) == white)
}
