#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Pixel

// The HTML canvas reflows into the real viewport when the vertical bar reserves its gutter.
#test
{
    var source: String = "<html><body>"
    for index in 35
    {
        source += Format.toString("<p>Paragraph %. A little air makes the chapter pleasant to read.</p>", index)
    }

    source += "</body></html>"
    var host: Testing.HeadlessHost
    host.setup(560, 400)
    var style = HtmlStyle.theme()
    style.bodyFontSize = 18
    let view = HtmlView.createText(ref host.root, source, style)
    view.resize(510, 191)
    view.applyLayout()
    Swag.require(view.scroll.needV and view.scroll.view.position.width < view.scroll.position.width)
    Swag.require(view.canvas.position.width == view.scroll.view.position.width,
                 Format.toString("canvas %; visible %", view.canvas.position.width, view.scroll.view.position.width))
    for box in view.layout.boxes
    {
        for item in box.items where item.visible and item.kind == .Text
        {
            Swag.require(item.x + item.width <= view.scroll.view.position.width + 0.6)
        }
    }

    view.resize(510, 5000)
    view.applyLayout()
    Swag.require(not view.scroll.needV and view.canvas.position.width == view.scroll.view.position.width)
    Swag.require(view.canvas.position.width == 510)
}

// A fixed CSS viewport fits the display while preserving the page ratio and input mapping.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    var source: String = "<html><head><style>body{margin:0} a{display:block;width:120px;height:40px}</style></head>"
    source += "<body><a id='target' href='#next'>Open</a><p id='next'>Next passage</p></body></html>"
    let view = HtmlView.createText(ref host.root, source)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()

    Swag.require(view.setFixedViewport(200, 100))
    Swag.require(view.layout.viewport.x == 200 and view.layout.viewport.y == 100)
    Swag.require(view.setHorizontalPagination(true) == .Unsupported and view.pageCount() == 0)
    let display = view.scroll.view.paddedClientRect()
    let transform = view.fixedViewportTransform()
    let scales = transform.axisScale()
    Swag.require(Math.abs(scales.x - scales.y) < 0.001)
    let topLeft = transform.transformPoint({0, 0})
    let bottomRight = transform.transformPoint({200, 100})
    Swag.require(Math.abs(topLeft.x - (display.width - 200 * scales.x) * 0.5) < 0.01)
    Swag.require(Math.abs(topLeft.y - (display.height - 100 * scales.y) * 0.5) < 0.01)
    Swag.require(Math.abs(bottomRight.x - topLeft.x - 200 * scales.x) < 0.01)
    Swag.require(Math.abs(bottomRight.y - topLeft.y - 100 * scales.y) < 0.01)

    let link = view.elementById("target")
    let rect = view.layout.constBox(view.boxOfNode(link)).rect
    let center = Math.Point{rect.horzCenter(), rect.vertCenter()}
    let displayPoint = transform.transformPoint(center)
    let sourcePoint = view.documentPoint(displayPoint)
    let hit = view.painter().nodeAt(sourcePoint)
    Swag.require(view.linkAt(hit) == "#next")

    var textNode = HtmlNoNode
    for index in view.document.nodes.count
    {
        let node = view.document.constNode(cast(u32, index))
        if node.kind == .Text and view.document.textOf(cast(u32, index)) == "Open"
        {
            textNode = cast(u32, index)
            break
        }
    }

    Swag.require(textNode != HtmlNoNode)
    view.searchNode  = textNode
    view.searchStart = 0
    view.searchEnd   = 4
    var sourceMatch: Math.Rectangle
    Swag.require(view.painter().searchMatchRect(ref sourceMatch))
    var screenMatch: Math.Rectangle
    Swag.require(view.searchMatchRect(ref screenMatch))
    let expectedMatch = view.canvas.localToSurface(transform.transformBounds(sourceMatch))
    Swag.require(screenMatch == expectedMatch)

    Swag.require(view.setFixedViewportZoom(200))
    Swag.require(view.fixedViewportZoomPercent() == 200 and view.scroll.needH and view.scroll.needV)
    let zoomed = view.fixedViewportTransform()
    let zoomDisplay = view.scroll.view.paddedClientRect()
    let zoomFit = Math.min(zoomDisplay.width / 200, zoomDisplay.height / 100)
    Swag.require(Math.abs(zoomed.axisScale().x - zoomFit * 2) < 0.01)
    view.scroll.setScrollPos(120, 80)
    let zoomedPoint = view.fixedViewportTransform().transformPoint(center)
    let zoomedHit = view.painter().nodeAt(view.documentPoint(zoomedPoint))
    Swag.require(view.linkAt(zoomedHit) == "#next")
    Swag.require(view.searchMatchRect(ref screenMatch))
    Swag.require(view.setFixedViewportZoom(100))
    Swag.require(view.fixedViewportZoomPercent() == 100 and not view.scroll.needH and not view.scroll.needV)

    Swag.require(not view.setFixedViewport(100_001, 100))
    Swag.require(view.layout.viewport.x == 200)
    Swag.require(view.setFixedViewport(0, 0))
    view.resize(400, 320)
    view.applyLayout()
    Swag.require(view.layout.viewport.x == view.scroll.view.paddedClientRect().width and
                 view.layout.viewport.y == view.scroll.view.paddedClientRect().height)
    view.clearFixedViewport()
    Swag.require(view.layout.viewport.x == view.scroll.view.paddedClientRect().width)
}
