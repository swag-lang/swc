#global private

using Core, Pixel

// The pinned content stays at both viewport coordinates when its flow ancestor has left the screen.
#test
{
    var host: Testing.HeadlessHost
    host.setup(520, 240)
    let view = HtmlView.createText(ref host.root, """

        <style>
        body { margin: 0 }
        section { height: 40px; position: relative; z-index: 1 }
        #fixed { position: fixed; left: 25px; top: 15px; width: 210px; height: 110px; background: #9a0000; color: white }
        #panel { height: 35px; overflow: auto }
        #target { width: 1000px; margin-top: 450px; height: 1100px }
        </style>
        <section id="ancestor"><div id="fixed"><a id="link" href="#target">Fixed jump</a><div id="words">Pinned selection</div><div id="panel"><div style="height:180px">Panel</div></div></div></section>
        <div id="target">Later content</div>

        """)
    view.resize(520, 240)
    view.applyLayout()
    view.rebuild()
    let before = host.render(view)
    Swag.require(before.pixelColor(220, 110) == Color.fromRgb(154, 0, 0))

    let ancestor = view.layout.constBox(view.boxOfNode(view.elementById("ancestor")))
    Swag.require(ancestor.hasFixedDescendant)
    let fixedBox = view.layout.constBox(view.boxOfNode(view.elementById("fixed")))
    Swag.require(fixedBox.viewportFixed)
    view.scroll.setScrollPos(125, 245)
    let scroll = view.scroll.scrollPosition()
    Swag.require(scroll.x > 0 and scroll.y > ancestor.rect.bottom())

    let after = host.render(view)
    Swag.require(after.pixelColor(220, 110) == before.pixelColor(220, 110))

    let wordsId = view.elementById("words")
    let text    = view.document.childAt(wordsId, 0)
    let words   = view.layout.constBox(view.boxOfNode(wordsId))
    var selectionStart: Math.Point
    var selectionEnd:   Math.Point
    for ref item in words.items where item.node == text and item.visible
    {
        let y = item.y + item.ascent * 0.5
        if selectionStart.x == 0
        {
            selectionStart = {item.x + 1, y}
        }

        selectionEnd = {item.x + item.width - 1, y}
    }

    Swag.require(view.painter().textPositionAt(selectionStart).node == text)
    host.drag(view.canvas.localToSurface(selectionStart), view.canvas.localToSurface(selectionEnd))
    Swag.require(view.selectedText() == "Pinned selection")

    Swag.require(view.findText("Pinned selection") and view.scroll.scrollPosition() == scroll)
    var match: Math.Rectangle
    Swag.require(view.painter().searchMatchRect(ref match) and match.contains(selectionStart))

    let panelId = view.elementById("panel")
    let panel   = view.boxOfNode(panelId)
    let area    = view.layout.constBox(panel).rect
    Swag.require(view.painter().scrollBarAt(Math.Point{area.right() - 2, area.y + 5}).box == panel)
    host.mouseWheel(view.canvas.localToSurface(area.center()), -1)
    Swag.require(view.layout.constBox(panel).scrollTop > 0 and view.scroll.scrollPosition() == scroll)

    let linkText = view.document.childAt(view.elementById("link"), 0)
    var point: Math.Point
    for box in view.layout.boxes
    {
        for ref item in box.items where item.node == linkText and item.visible
        {
            point = {item.x + item.width * 0.5, item.y + item.ascent * 0.5}
        }
    }

    Swag.require(view.linkAt(view.painter().nodeAt(point)) == "#target")
    host.click(view.canvas.localToSurface(point))
    Swag.require(view.scroll.scrollPosition().y > scroll.y)
}

// A viewport-fixed outlier does not expand the scrolling canvas.
#test
{
    var host: Testing.HeadlessHost
    host.setup(480, 210)
    let view = HtmlView.createText(ref host.root, """

        <style>body{margin:0}#fixed{position:fixed;left:700px;top:800px;width:150px;height:100px}</style>
        <p>One short paragraph</p><div id="fixed">Outside the viewport</div>

        """)
    view.resize(480, 210)
    view.applyLayout()
    view.rebuild()
    Swag.require(not view.scroll.showBarH and not view.scroll.showBarV)
}
