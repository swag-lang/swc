#global private

using Core

// A no-wrap line extends the scroll surface while CSS sizes still use the viewport.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1050, 240)
    let view = HtmlView.createText(ref host.root, """

        <style>body,pre{margin:0}#fraction{width:50%;height:12px}</style>
        <div id="fraction"></div><pre id="code">012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789<a id="link" href="#destination">link</a> <span id="tail">TAIL_VALUE</span></pre>
        <p id="destination">After the wide line</p>

        """)
    view.resize(400, 240)
    view.applyLayout()
    view.rebuild()
    discard host.render(view)
    let viewport = view.viewportSize()
    let width    = view.layout.documentWidth
    Swag.require(width > viewport.x and view.scroll.scrollableClientRect().width == width)
    Swag.require(view.scroll.showBarH and view.scroll.horizontalThumbRect().width > 0)
    let percentBox = view.boxOfNode(view.elementById("fraction"))
    Swag.require(view.layout.constBox(percentBox).content.width == viewport.x * 0.5)

    host.focus(view)
    host.keyPress(.Right)
    let partial = view.scroll.scrollPosition()
    Swag.require(partial.x > 0 and partial.y == 0)
    view.scroll.setScrollPos(width, 0)
    let scroll = view.scroll.scrollPosition()
    Swag.require(scroll.x > partial.x and scroll.y == 0)

    let tail = view.document.childAt(view.elementById("tail"), 0)
    let code = view.layout.constBox(view.boxOfNode(view.elementById("code")))
    var run: Math.Rectangle
    for ref item in code.items where item.visible and item.node == tail
    {
        run = {item.x - scroll.x, item.y, item.width, item.ascent + item.descent}
    }

    let painter = view.painter()
    Swag.require(run.width > 0 and run.right() <= viewport.x)
    Swag.require(painter.textPositionAt(run.center()).node == tail)

    let link = view.document.childAt(view.elementById("link"), 0)
    var linkPoint: Math.Point
    for ref item in code.items where item.visible and item.node == link
    {
        linkPoint = {item.x - scroll.x + item.width * 0.5, item.y + item.ascent * 0.5}
    }

    Swag.require(view.linkAt(painter.nodeAt(linkPoint)) == "#destination")
    let start = view.canvas.localToSurface(Math.Point{run.x + 1, run.vertCenter()})
    let end   = view.canvas.localToSurface(Math.Point{run.right() - 1, run.vertCenter()})
    host.drag(start, end)
    Swag.require(view.selectedText() == "TAIL_VALUE")

    view.scroll.setScrollPos(0, 0)
    Swag.require(view.findText("TAIL_VALUE"))
    var match: Math.Rectangle
    Swag.require(view.painter().searchMatchRect(ref match))
    Swag.require(view.scroll.scrollPosition().x > 0 and match.x >= 0 and match.right() <= viewport.x + 1)

    Swag.require(view.navigateToFragment("#destination") and view.scroll.scrollPosition().x == 0)

    view.resize(1050, 240)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.layout.documentWidth == view.viewportSize().x and view.scroll.scrollPosition().x == 0)
    Swag.require(not view.scroll.showBarH)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(400, 180)
    let view = HtmlView.createText(ref host.root, """

        <style>body{margin:0}section{width:180px}pre{width:750px;margin:0}</style>
        <section style="overflow:hidden"><pre>This content is wider than its clip.</pre></section>
        <section style="overflow:auto"><pre>Another independently clipped region.</pre></section>

        """)
    view.resize(400, 180)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.layout.documentWidth == view.viewportSize().x)
    Swag.require(not view.scroll.showBarH)
    var right = KeyEvent{kind: .Pressed, key: .Right}
    Swag.require(not scrollDocumentWithKey(view.scroll, ref right))
}
