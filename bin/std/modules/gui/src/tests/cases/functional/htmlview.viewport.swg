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
    let display   = view.scroll.view.paddedClientRect()
    let transform = view.fixedViewportTransform()
    let scales    = transform.axisScale()
    Swag.require(Math.abs(scales.x - scales.y) < 0.001)
    let topLeft     = transform.transformPoint({0, 0})
    let bottomRight = transform.transformPoint({200, 100})
    Swag.require(Math.abs(topLeft.x - (display.width - 200 * scales.x) * 0.5) < 0.01)
    Swag.require(Math.abs(topLeft.y - (display.height - 100 * scales.y) * 0.5) < 0.01)
    Swag.require(Math.abs(bottomRight.x - topLeft.x - 200 * scales.x) < 0.01)
    Swag.require(Math.abs(bottomRight.y - topLeft.y - 100 * scales.y) < 0.01)

    let link         = view.elementById("target")
    let rect         = view.layout.constBox(view.boxOfNode(link)).rect
    let center       = Math.Point{rect.horzCenter(), rect.vertCenter()}
    let displayPoint = transform.transformPoint(center)
    let sourcePoint  = view.documentPoint(displayPoint)
    let hit          = view.painter().nodeAt(sourcePoint)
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

    let displayCenter = Math.Point{display.width * 0.5, display.height * 0.5}
    let zoomAnchor    = transform.inverse().transformPoint(displayCenter)
    Swag.require(view.setFixedViewportZoom(200))
    Swag.require(view.fixedViewportZoomPercent() == 200 and view.scroll.needH and view.scroll.needV)
    let zoomed      = view.fixedViewportTransform()
    let zoomDisplay = view.scroll.view.paddedClientRect()
    let zoomFit     = Math.min(zoomDisplay.width / 200, zoomDisplay.height / 100)
    Swag.require(Math.abs(zoomed.axisScale().x - zoomFit * 2) < 0.01)
    let zoomedAnchor = zoomed.transformPoint(zoomAnchor)
    Swag.require(Math.abs(zoomedAnchor.x - zoomDisplay.width * 0.5) < 0.01 and
                 Math.abs(zoomedAnchor.y - zoomDisplay.height * 0.5) < 0.01)
    view.scroll.setScrollPos(120, 80)
    let zoomedPoint = view.fixedViewportTransform().transformPoint(center)
    let zoomedHit   = view.painter().nodeAt(view.documentPoint(zoomedPoint))
    Swag.require(view.linkAt(zoomedHit) == "#next")
    Swag.require(view.searchMatchRect(ref screenMatch))
    Swag.require(view.scrollToNode(link, useScrollMargin: true))
    let revealed = view.fixedViewportTransform().transformBounds(rect)
    Swag.require(revealed.x >= 0 and revealed.y >= 0)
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

// Inline SVG images keep their pixels aligned to fixed-layout page zoom and clipping.
#test
{
    let fileName = Testing.tempFilePath("html-fixed-zoom-", ".svg")
    defer discard catch File.delete(fileName)
    expect File.writeAllText(fileName, "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><rect width='10' height='10' fill='#ff0000'/></svg>")
    let source = Format.toString("<html><head><style>body{margin:0}</style></head><body><img id='image' src='%' style='width:20px;height:20px'/></body></html>", fileName)
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.setFixedViewport(200, 100))
    let image = view.layout.constBox(view.boxOfNode(view.elementById("image"))).rect
    Swag.require(image.width == 20 and
                 image.height == 20 and
                 view.images.entries.count == 1 and
                 view.images.entries[0].loaded)

    var rendered = host.render(view)
    var fitPixels: u64
    for y in rendered.height
    {
        for x in rendered.width where rendered.pixelColor(cast(s32, x), cast(s32, y)).argb == 0xFFFF0000
        {
            fitPixels += 1
        }
    }

    Swag.require(fitPixels > 1000)

    Swag.require(view.setFixedViewportZoom(200))
    view.scroll.setScrollPos(0, 0)
    rendered = host.renderSettled(view)
    var zoomedPixels: u64
    for y in rendered.height
    {
        for x in rendered.width where rendered.pixelColor(cast(s32, x), cast(s32, y)).argb == 0xFFFF0000
        {
            zoomedPixels += 1
        }
    }

    Swag.require(zoomedPixels > fitPixels * 3 and zoomedPixels < fitPixels * 5)
}

// A zoomed fixed page keeps the document point at the viewport center through a resize.
#test
{
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, "<html><body><p>Fixed page anchor</p></body></html>")
    view.resize(500, 300)
    view.applyLayout()
    Swag.require(view.setFixedViewport(200, 100) and view.setFixedViewportZoom(200))
    view.scroll.setScrollPos(120, 60)

    let beforeDisplay  = view.scroll.view.paddedClientRect()
    let beforeCenter   = Math.Point{beforeDisplay.width * 0.5, beforeDisplay.height * 0.5}
    let documentAnchor = view.fixedViewportTransform().inverse().transformPoint(beforeCenter)
    view.resize(620, 380)
    view.applyLayout()

    let afterDisplay = view.scroll.view.paddedClientRect()
    let afterCenter  = Math.Point{afterDisplay.width * 0.5, afterDisplay.height * 0.5}
    let afterAnchor  = view.fixedViewportTransform().inverse().transformPoint(afterCenter)
    Swag.require(Math.abs(afterAnchor.x - documentAnchor.x) < 1 and
                 Math.abs(afterAnchor.y - documentAnchor.y) < 1,
                 Format.toString("anchor % -> %, scroll %", documentAnchor, afterAnchor, view.scroll.scrollPosition()))
    let scroll = view.scroll.scrollPosition()
    Swag.require(scroll.x >= 0 and
                 scroll.y >= 0 and
                 scroll.x <= view.scroll.scrollSize.x - afterDisplay.width + 0.1 and
                 scroll.y <= view.scroll.scrollSize.y - afterDisplay.height + 0.1)
}

// Raster replacements stay clipped to the fixed CSS page when the enlarged page is panned.
#test
{
    let fileName = Testing.tempFilePath("html-fixed-raster-", ".png")
    defer discard catch File.delete(fileName)
    var image = Image.create(1, 1, .RGBA8)
    let pixel = image.pixels.storage()
    pixel[0] = 255
    pixel[1] = 0
    pixel[2] = 0
    pixel[3] = 255
    expect image.save(fileName)

    let source = Format.toString("<html><head><style>body{margin:0}</style></head><body><img src='%' style='position:absolute;left:160px;top:20px;width:80px;height:60px'/></body></html>", fileName)
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.setFixedViewport(200, 100) and view.setFixedViewportZoom(200))
    view.scroll.setScrollPos(view.scroll.scrollSize.x, view.scroll.scrollSize.y)

    let client     = view.scroll.view.paddedClientRect()
    let page       = view.fixedViewportTransform().transformBounds(Math.Rectangle{0, 0, 200, 100})
    let rendered   = host.renderSettled(view)
    var count: u64
    var rightmost  = -1_s32
    var bottommost = -1_s32
    for y in rendered.height
    {
        for x in rendered.width where rendered.pixelColor(cast(s32, x), cast(s32, y)).argb == 0xFFFF0000
        {
            count      += 1
            rightmost  = Math.max(rightmost, cast(s32, x))
            bottommost = Math.max(bottommost, cast(s32, y))
        }
    }

    Swag.require(count > 0 and
                 rightmost < client.width and
                 bottommost < client.height and
                 rightmost <= page.right() and
                 bottommost <= page.bottom())
}

// A real pointer click on a zoomed, panned link still reaches the authored destination.
#test
{
    let source = "<html><head><style>body{margin:0}a{display:block;width:60px;height:30px}</style></head><body><a id='target' href='#next'>Open</a><p id='next' style='margin-top:400px'>Next</p></body></html>"
    var host: Testing.HeadlessHost
    host.setup(500, 300)
    let view = HtmlView.createText(ref host.root, source)
    view.resize(500, 300)
    view.applyLayout()
    view.rebuild()
    Swag.require(view.setFixedViewport(200, 100) and view.setFixedViewportZoom(200))
    view.scroll.setScrollPos(40, 20)

    var activated: String
    view.linkHandler = func|activated = ref activated|(_, url)->bool
    {
        deref activated = url
        return true
    }

    let box         = view.layout.constBox(view.boxOfNode(view.elementById("target"))).rect
    let localPoint  = view.fixedViewportTransform().transformPoint(Math.Point{box.horzCenter(), box.vertCenter()})
    var screenPoint = view.canvas.localToSurface(localPoint)
    view.surface!.surfaceToScreen(ref screenPoint)
    host.click(screenPoint)
    Swag.require(activated == "#next")
}
