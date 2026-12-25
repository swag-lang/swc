#global private

using Core, Pixel

// A double border keeps its two outer strokes and leaves the middle third open.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 40px; height: 30px; border: 9px double red }
        </style>
        <div id=box></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    let red    = Color.fromArgb(Argb.Red)
    let white  = Color.fromArgb(Argb.White)
    Swag.require(image.pixelColor(21, 40) == red)
    Swag.require(image.pixelColor(24, 40) == white)
    Swag.require(image.pixelColor(27, 40) == red)
    Swag.require(image.pixelColor(40, 21) == red)
    Swag.require(image.pixelColor(40, 24) == white)
    Swag.require(image.pixelColor(40, 27) == red)
    Swag.require(image.pixelColor(40, 40) == white)
}

// A border thinner than three pixels has no room for a gap and stays solid.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 40px; height: 30px; border: 2px double red }
        </style>
        <div id=box></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    Swag.require(image.pixelColor(20, 40) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(21, 40) == Color.fromArgb(Argb.Red))
}

// A rounded double border draws two rings.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 40px; height: 30px; border: 9px double red; border-radius: 6px }
        </style>
        <div id=box></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    Swag.require(image.pixelColor(21, 42) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(24, 42) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(27, 42) == Color.fromArgb(Argb.Red))
}

// A dashed side keeps its gaps when its undrawn neighbours would have a different colour.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 60px; height: 20px; border-top: 3px dashed red; color: blue }
        </style>
        <div id=box></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    Swag.require(image.pixelColor(22, 21) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(31, 21) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(36, 21) == Color.fromArgb(Argb.Red))
}

// Sides of different colours still meet on the diagonal when every one of them is solid.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 0; height: 0; border: 20px solid; border-top-color: red; border-right-color: blue; border-bottom-color: blue; border-left-color: blue }
        </style>
        <div id=box></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    Swag.require(image.pixelColor(40, 22) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(22, 40) == Color.fromArgb(Argb.Blue))
}

// A border width in viewport units resolves against the viewport, in the shorthand and in `border-width`.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #box { position: absolute; left: 20px; top: 20px; width: 60px; height: 40px; box-sizing: border-box; border: 5vw solid red }
        #side { position: absolute; left: 20px; top: 70px; width: 60px; height: 10px; border-left: 0 solid red; border-left-width: 5vw; border-left-style: solid }
        </style>
        <div id=box></div>
        <div id=side></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    let red    = Color.fromArgb(Argb.Red)
    let white  = Color.fromArgb(Argb.White)
    Swag.require(image.pixelColor(20, 40) == red)
    Swag.require(image.pixelColor(25, 40) == red)
    Swag.require(image.pixelColor(26, 40) == white)
    Swag.require(image.pixelColor(40, 25) == red)
    Swag.require(image.pixelColor(40, 26) == white)
    Swag.require(image.pixelColor(25, 75) == red)
    Swag.require(image.pixelColor(26, 75) == white)
}
