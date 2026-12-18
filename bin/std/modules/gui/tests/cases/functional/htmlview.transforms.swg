#global private

using Core, Pixel

// A turned box keeps its original flow position and live text. Pointer hits and
// selection follow the painted run rather than the untransformed line box.
#test
{
    var host: Testing.HeadlessHost
    host.setup(260, 200)
    defer host.shutdown()
    let view = HtmlView.createText(ref host.root, """
        <style>
        body { margin: 0; background: #fff }
        #shape { position: absolute; left: 110px; top: 30px; width: 100px; height: 40px;
                 color: white; background: #9a0000; transform-origin: left top; transform: rotate(90deg) }
        #words { margin: 0 }
        </style>
        <div id="shape"><p id="words">Vertical <a id="link" href="#shape">Jump</a></p></div>
        """)
    view.resize(260, 200)
    view.applyLayout()
    view.rebuild()
    let image = host.render(view)
    Swag.require(image.pixelColor(82, 101) == Color.fromRgb(154, 0, 0))
    Swag.require(image.pixelColor(135, 49) == Color.fromRgb(255, 255, 255))

    // The white glyphs are painted in the turned strip, clear of the horizontal layout box.
    var visibleInk = false
    for y in 35 until 75
    {
        for x in 94 until 107 where image.pixelColor(x, y).b > 60
        {
            visibleInk = true
        }
    }

    Swag.require(visibleInk)
    let shape = view.layout.constBox(view.boxOfNode(view.elementById("shape")))
    let words = view.elementById("words")
    let text  = view.document.childAt(words, 0)
    let link  = view.document.childAt(view.elementById("link"), 0)
    Swag.require(shape.rect == Math.Rectangle{110, 30, 100, 40})
    let line = view.layout.constBox(view.boxOfNode(words))
    var start, end, linkPoint: Math.Point
    for ref item in line.items where item.kind == .Text and item.visible
    {
        let x = 110 - (item.y + item.ascent * 0.5 - 30)
        if item.node == text
        {
            start = {x, 30 + (item.x + 1 - 110)}
            end   = {x, 30 + (item.x + item.width - 1 - 110)}
        }
        else if item.node == link
        {
            linkPoint = {x, 30 + (item.x + item.width * 0.5 - 110)}
        }
    }

    var painter = view.painter()
    Swag.require(view.linkAt(painter.nodeAt(linkPoint)) == "#shape")
    Swag.require(painter.textPositionAt(start).node == text)
    host.drag(view.canvas.localToSurface(start), view.canvas.localToSurface(end))
    Swag.require(view.selectedText() == "Vertical")
    Swag.require(view.findText("Vertical"))
    painter = view.painter()
    var found: Math.Rectangle
    Swag.require(painter.searchMatchRect(ref found) and found.contains(start))
}

// Nested transforms compose in CSS list order. A descendant can paint past its
// original box, while an ancestor's untransformed clip still limits the ink.
#test
{
    var host: Testing.HeadlessHost
    host.setup(220, 150)
    defer host.shutdown()
    let view = HtmlView.createText(ref host.root, """
        <style>
        body { margin: 0; background: #fff }
        #clip { position: absolute; left: 40px; top: 40px; width: 80px; height: 60px; overflow: hidden }
        #turn { position: absolute; left: 50px; top: 10px; width: 20px; height: 15px;
                transform-origin: 0 0; transform: translate(-15px, 5px) scaleX(-1) }
        #mark { width: 20px; height: 15px; background: #00519a; transform: translateX(100%) }
        </style>
        <div id="clip"><div id="turn"><div id="mark"></div></div></div>
        """)
    view.resize(220, 150)
    view.applyLayout()
    view.rebuild()
    let image = host.render(view)

    // The local mark occupies [20, 40], reflected and translated to [35, 55] in the viewport.
    Swag.require(image.pixelColor(48, 60) == Color.fromRgb(0, 81, 154))
    Swag.require(image.pixelColor(36, 60) == Color.fromRgb(255, 255, 255))
    Swag.require(image.pixelColor(92, 56) == Color.fromRgb(255, 255, 255))
    Swag.require(view.painter().nodeAt({48, 60}) == view.elementById("mark"))
}
