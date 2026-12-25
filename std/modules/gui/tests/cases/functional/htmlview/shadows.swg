#global private

using Core, Pixel

// Exterior shadow ink stays outside a transparent rounded caster. The final text color
// supplies currentColor, even when a later unsupported declaration follows the usable one.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        #card { position: absolute; left: 20px; top: 20px; width: 40px; height: 30px; border-radius: 5px;
        box-shadow: currentColor 12px 6px 0 3px; box-shadow: inset 2px 2px black; color: red }
        </style>
        <div id=card></div>

        """
    let image  = expect HtmlView.renderFixedImage(source, {120, 90}, {0, 0, 120, 90}, 1)
    Swag.require(image.pixelColor(40, 39) == Color.fromArgb(Argb.White))
    Swag.require(image.pixelColor(67, 39) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(79, 39) == Color.fromArgb(Argb.White))
}

// A raster tile that sees only the soft shadow still draws it, and a CSS-wide reset removes it.
#test
{
    let source = """

        <style>
        body { margin: 0; background: white }
        main { position: absolute; top: 20px; left: 20px; width: 60px; height: 30px; background: white;
        box-shadow: rgba(0, 0, 0, 0.15) 5px 5px 5px;
        box-shadow: 8px 8px -2px black }
        #reset { top: 70px; left: 100px; box-shadow: initial }
        </style>
        <main></main><main id=reset></main>

        """
    let full   = expect HtmlView.renderFixedImage(source, {200, 140}, {0, 0, 200, 140}, 1)
    let crop   = expect HtmlView.renderFixedImage(source, {200, 140}, {25, 51, 40, 12}, 1)
    let dark   = full.pixelColor(50, 51)
    let soft   = full.pixelColor(50, 56)
    Swag.require(dark.r < soft.r and soft.r < 255)
    Swag.require(crop.pixelColor(25, 0) == dark and crop.pixelColor(25, 5) == soft)
    Swag.require(full.pixelColor(140, 101).r == 255)
}

// Outset shadows contribute ink while leaving document size and pointer targets to the boxes.
#test
{
    var host: Testing.HeadlessHost
    host.setup(340, 225)
    let view = HtmlView.createText(ref host.root, """

        <style>
        body { margin: 0; background: white }
        #finish { width: 140px; height: 70px; background: red; box-shadow: 225px 190px 6px 32px black }
        </style>
        <div id=finish></div>

        """)
    view.resize(340, 225)
    view.applyLayout()
    view.rebuild()
    let element = view.elementById("finish")
    let box     = view.layout.constBox(view.boxOfNode(element))
    Swag.require(box.inkBounds.right() > view.viewportSize().x and box.inkBounds.bottom() > view.viewportSize().y)
    Swag.require(not view.scroll.showBarH and not view.scroll.showBarV)
    Swag.require(view.painter().nodeAt({136, 67}) == element)
    let pixels = host.render(view)
    Swag.require(pixels.pixelColor(240, 190) == Color.fromArgb(Argb.Black))
    Swag.require(pixels.pixelColor(196, 162).r < 255)
    Swag.require(view.painter().nodeAt({240, 190}) != element)
}
